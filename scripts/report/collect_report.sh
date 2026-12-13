#!/bin/zsh
# Native Tactics problem report collector.
# Builds one zip on the Desktop with what is needed to look into a player's problem: a crash, a freeze, or something
# that "just does not work" (mouse, keyboard, gamepad) without any error. Plain macOS tools only (no Python needed).
#
#   collect_report.sh find-app [<folder>]       print the game app to report on (running one first, then apps in <folder>)
#   collect_report.sh snap <App.app>            if that game is running: ask it for a picture of the current game frame;
#                                               prints a temporary folder to pass to "collect" (call this first, before
#                                               any dialog, so the picture shows the moment of the problem)
#   collect_report.sh collect <App.app> <category> <note> [<snap folder>]
#                                               writes ~/Desktop/NativeTactics-report-<date>.zip and prints its path
#
# What goes in: the game log of this run and of the previous run (start + last 40 MB each, home folder shown as ~),
# a short list of error lines, input lines (mouse/keyboard/pad) from the end of the log, app/runtime version and flags,
# macOS / Mac model / displays / keyboard layout, crash reports of the game runtime from the last 7 days, the game frame.
# What never goes in: saves/profile, game slot, keys, shader caches, other apps' windows (the picture is the game's own
# frame, not a screen capture). Game commands: only "shot" and "threads" are sent (the game stops on unknown commands).
set -u
export LC_ALL=C
RUNTIME_GLOB='Contents/Resources/*/build/*-native'

runtime_root() {   # the app's runtime folder: the one with game_env.json (stm-native / macnativegames)
  local app=$1 d
  for d in "$app"/Contents/Resources/*(N/); do [[ -f $d/game_env.json ]] && { print -r -- $d; return 0; }; done
  return 1
}
app_kind() {       # stm | nxnative | wizard
  local app=$1
  if runtime_root "$app" >/dev/null 2>&1; then print -r -- stm; return 0; fi
  if [[ -x "$app/Contents/MacOS/dmhost" && -d "$app/Contents/Resources/dm" ]]; then print -r -- nxnative; return 0; fi
  if [[ -x "$app/Contents/MacOS/NativeTactics" ]]; then print -r -- wizard; return 0; fi
  return 1
}
nx_title_id() {    # read "game": "0100..." from Contents/Resources/dm/launcher.json
  local lj="$1/Contents/Resources/dm/launcher.json"
  [[ -f $lj ]] && sed -n 's/.*"game"[[:space:]]*:[[:space:]]*"\([0-9A-Fa-f]*\)".*/\1/p' "$lj" | head -1
}
running_app() {    # app bundle of a running game runtime (stm-native or nxnative dmhost), if any
  local line
  line=$(pgrep -fl 'Contents/Resources/[^/]*/build/[^/]*-native' 2>/dev/null | head -1)
  if [[ -n $line ]]; then
    line=${line#* }; line=${line%%/Contents/Resources/*}
    [[ -d $line ]] && { print -r -- $line; return 0; }
  fi
  line=$(pgrep -fl 'Contents/MacOS/dmhost' 2>/dev/null | head -1)
  if [[ -n $line ]]; then
    line=${line#* }; line=${line%%/Contents/MacOS/dmhost*}
    [[ -d $line ]] && { print -r -- $line; return 0; }
  fi
  return 1
}
env_value() {      # env_value <game_env.json> <NAME>: a string value from the flat JSON object (no Python on purpose)
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$1" | head -1
}
data_dir() {       # same rule as the loader (app/launcher.m): MACNATIVE_DATA_DIR, relative = under Application Support
  local root=$1 d
  d=$(env_value $root/game_env.json MACNATIVE_DATA_DIR)
  if [[ -n $d ]]; then [[ $d == /* ]] || d="$HOME/Library/Application Support/$d"; print -r -- $d; return; fi
  print -r -- ""   # default data folder name is compiled into the loader; logs then live in ~/Library/Logs/MacNativeGames
}
logs_dir() {         # STM_REPORT_LOGS_DIR: tests only
  [[ -n ${STM_REPORT_LOGS_DIR:-} ]] && { print -r -- $STM_REPORT_LOGS_DIR; return; }
  local data; data=$(data_dir $1)
  [[ -n $data ]] && print -r -- "$data/logs" || print -r -- "$HOME/Library/Logs/MacNativeGames"
}
command_file() {     # STM_REPORT_COMMAND_FILE: tests only
  [[ -n ${STM_REPORT_COMMAND_FILE:-} ]] && { print -r -- $STM_REPORT_COMMAND_FILE; return; }
  local root=$1 f data
  f=$(env_value $root/game_env.json TOTK_INPUT_FILE); [[ -n $f ]] && { print -r -- $f; return; }
  data=$(data_dir $root); [[ -n $data ]] && print -r -- "$data/input.txt"
}
is_running() {     # is_running <App.app> (fixed-string match so '+' in "Mario + Rabbids" works)
  local exe procs
  procs=$(ps -ax -o command= 2>/dev/null) || return 1
  for exe in "$1"/${~RUNTIME_GLOB}(N); do print -r -- "$procs" | grep -F -q -- "$exe" && return 0; done
  [[ -x "$1/Contents/MacOS/dmhost" ]] && print -r -- "$procs" | grep -F -q -- "$1/Contents/MacOS/dmhost" && return 0
  return 1
}
supports() {       # supports <App.app> <command>: the runtime binary knows this exact diagnostic command
  local exe
  for exe in "$1"/${~RUNTIME_GLOB}(N); do tr '\0' '\n' < $exe | grep -qx -- "$2" && return 0; done
  return 1
}
png_done() {       # a complete PNG (the game writes it at a later frame)
  [[ -s $1 ]] && [[ $(tail -c 8 "$1" | od -An -tx1 | tr -d ' \n') == 49454e44ae426082 ]]
}
send() {           # send <App.app> <line>: append one command line to the game's command file
  local root cf; root=$(runtime_root "$1") || return 1; cf=$(command_file $root)
  [[ -n $cf && -f $cf ]] || return 1
  print -r -- "$2" >> "$cf"
}
redact() {         # strict PII scrubber: home -> ~, /Users/<name>, /Volumes/<volume>, username, emails, tokens, key files
  local u=${USER:-$(id -un 2>/dev/null || print "")}
  sed -E \
    -e "s|$HOME|~|g" \
    -e 's|/Users/[A-Za-z0-9._-]+|/Users/<user>|g' \
    -e 's|/Volumes/[^/"'\'':;]+|/Volumes/<volume>|g' \
    -e 's|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|<email>|g' \
    -e 's|gh[pous]_[A-Za-z0-9_]{10,}|<redacted-token>|g' \
    -e 's|github_pat_[A-Za-z0-9_]{10,}|<redacted-token>|g' \
    -e 's|Bearer[[:space:]]+[A-Za-z0-9._-]{8,}|Bearer <redacted>|g' \
    ${u:+-e "s|$u|<user>|g"} \
  | grep -v -i -E 'prod\.keys|title\.keys|titlekey'
}
log_part() {       # log_part <log> <out>: whole log if small, else first 2 MB + last 40 MB
  local size; size=$(stat -f %z "$1" 2>/dev/null || echo 0)
  if (( size <= 42000000 )); then redact < "$1" > "$2"
  else { head -c 2000000 "$1"; print -r -- "
... [report: $(( (size - 42000000) / 1000000 )) MB from the middle of this log left out] ..."; tail -c 40000000 "$1"; } | redact > "$2"; fi
}

# Count observations in one already-redacted log at a time. Never echo a shader,
# thread name or resource path. No flags are enabled and no extra data is read.
runtime_signals() {
  awk '
    /\[RED\].*shader .* is not in the shader map/ { missing++ }
    /program has no vertex shader \(or it is not mapped\)/ { vertex++ }
    /\[RED\].*command buffer error details fence=/ { buffers++ }
    /\[RED\].*MTLCompilerService/ { compiler++ }
    /by guest priority.* ms\/s; top:/ {
      windows++
      if (match($0, /OptimizeChangeBanc. priority [0-9]+ [0-9]+ ms\/s/)) {
        split(substr($0, RSTART, RLENGTH), a, " ")
        if (match($0, /ParallelDecompThread. priority [0-9]+ [0-9]+ ms\/s/)) {
          split(substr($0, RSTART, RLENGTH), b, " ")
          paired++
          if (a[4]+b[4] > peak) peak=a[4]+b[4]
        }
      }
    }
    /fs open \[[0-9]+\.[0-9]+s\] .*\.zs mode=/ {
      zs++
      s=$0
      sub(/^.*fs open \[/, "", s)
      sec=int(s+0)
      sub(/^[0-9]+\.[0-9]+s\] /, "", s)
      sub(/ mode=.*/, "", s)
      # Bound memory even for very large archives. Group only within the
      # same second of guest time. No duration inferred across a log gap.
      if (sec!=prev || !bucket) { split("", hits); n=0; prev=sec; bucket=1 }
      if (!(s in hits) && n>=4096) { limited=1; next }
      if (!(s in hits)) n++
      if (++hits[s]>repeat_max) repeat_max=hits[s]
    }
    /\[report: .*left out\]/ { gap=1; bucket=0 }
    END {
      printf "unmapped_shader_lines=%d no_vertex_lines=%d gpu_error_lines=%d compiler_service_lines=%d\n", missing, vertex, buffers, compiler
      printf "thread_samples=%d paired_loader_samples=%d paired_loader_peak_ms_per_s=%d\n", windows, paired, peak
      printf "zs_open_lines=%d max_same_zs_per_clock_second=%d bucket_limited=%d log_gap=%d\n", zs, repeat_max, limited, gap
    }
  '
}

# Report only the explicit hexadecimal build stamps, including apps made
# before DMUpstreamCommit. Do not treat the wrapper revision as upstream.
build_stamp() {
  local value
  value=$(/usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null) || value=""
  if [[ $value =~ '^[0-9A-Fa-f]{7,64}$' ]]; then print -r -- "$value"; else print -- "-"; fi
}

cmd=${1:-}
case $cmd in
find-app)
  dir=${2:-$PWD}
  # 1. If invoked from inside a game's Contents/Resources/report/, always prefer THAT exact game!
  if [[ $dir == *.app/* ]]; then
    enclosing="${dir%%.app/*}.app"
    kind=$(app_kind "$enclosing" 2>/dev/null) || kind=""
    if [[ $kind == stm || $kind == nxnative ]]; then print -r -- "$enclosing"; exit 0; fi
  fi
  # 2. Otherwise prefer a currently running game runtime.
  app=$(running_app) && { print -r -- $app; exit 0; }
  # 3. Otherwise scan folder, NativeTactics Games, Applications, Downloads.
  for app in "$dir"/*.app(N/) "$HOME/Library/Application Support/NativeTactics/Games"/*.app(N/) /Applications/*.app(N/) "$HOME"/Downloads/*.app(N/); do
    kind=$(app_kind "$app" 2>/dev/null) || continue
    [[ $kind == stm || $kind == nxnative ]] && { print -r -- $app; exit 0; }
  done
  # 4. Fallback to Native Tactics wizard app itself.
  if [[ $dir == *.app/* ]]; then
    enclosing="${dir%%.app/*}.app"
    [[ $(app_kind "$enclosing" 2>/dev/null) == wizard ]] && { print -r -- "$enclosing"; exit 0; }
  fi
  [[ -d "/Applications/Native Tactics.app" ]] && { print -r -- "/Applications/Native Tactics.app"; exit 0; }
  exit 1 ;;
snap)
  app=$2; tmp=$(mktemp -d "${TMPDIR:-/tmp}/stm-report.XXXXXX") || exit 1
  if is_running "$app" && send "$app" "shot $tmp/game-frame.png"; then
    for i in {1..40}; do png_done $tmp/game-frame.png && break; sleep 0.25; done
  fi
  print -r -- $tmp ;;
collect)
  app=${2%/}; category=${3:-"(not given)"}; note=${4:-""}; snapdir=${5:-""}
  kind=$(app_kind "$app") || { print -u2 "not a Native Tactics game app: $app"; exit 2; }
  stamp=$(date +%Y%m%d-%H%M%S); name="NativeTactics-report-$stamp"
  work=$(mktemp -d "${TMPDIR:-/tmp}/stm-report.XXXXXX")/$name; mkdir -p $work/logs $work/crash
  running=no; is_running "$app" && running=yes
  root=""; logs=""; exe=""; tid=""
  if [[ $kind == stm ]]; then
    root=$(runtime_root "$app")
    logs=$(logs_dir $root)
    exe=$(print -r -- "$app"/${~RUNTIME_GLOB}(N[1]))
    # a freeze: ask every game thread what it waits for (lands in the log), when this runtime knows the command
    if [[ $running == yes ]] && [[ $category == *авис* || $category == *[Ff]reeze* ]] && supports "$app" threads; then
      send "$app" threads && sleep 2
    fi
    if [[ -n $snapdir && -f $snapdir/game-frame.png ]] && png_done $snapdir/game-frame.png; then cp $snapdir/game-frame.png $work/
    elif [[ $running == yes ]] && send "$app" "shot $work/game-frame.png"; then
      for i in {1..40}; do png_done $work/game-frame.png && break; sleep 0.25; done
    fi
    for f in $logs/*.log(N); do log_part $f $work/logs/${f:t}; done
  elif [[ $kind == nxnative ]]; then
    logs=${STM_REPORT_LOGS_DIR:-$HOME/Library/Logs/nxnative}
    exe="$app/Contents/MacOS/dmhost"
    tid=$(nx_title_id "$app")
    if [[ -n $tid ]]; then
      for f in $logs/${tid}*.log(N); do log_part $f $work/logs/${f:t}; done
    else
      for f in $logs/*.log(Nom[1,3]); do log_part $f $work/logs/${f:t}; done
    fi
  else
    logs=${STM_REPORT_LOGS_DIR:-$HOME/Library/Logs/nxnative}
    exe="$app/Contents/MacOS/NativeTactics"
    for f in $logs/*.log(Nom[1,5]); do log_part $f $work/logs/${f:t}; done
  fi
  if [[ -f "$HOME/Library/Logs/NativeTactics/launcher.log" ]]; then
    log_part "$HOME/Library/Logs/NativeTactics/launcher.log" "$work/logs/nt-launcher.log"
  fi
  { print "== error lines (first 300) =="
    for f in $work/logs/*.log(N); do
      hits=$(grep -n -i -E '\[[a-z-]+\] signal=|FAIL:|host abort|runtime_fail|fatal|panic|assert|crash|exception|exited with [1-9]' "$f" 2>/dev/null | grep -v 'crash observer initialized' | head -150)
      if [[ -n $hits ]]; then
        print -r -- "-- ${f:t} --"
        print -r -- "$hits"
      fi
      crash_ctx=$(grep -n -A 25 'CRASH sig=' "$f" 2>/dev/null | head -60)
      if [[ -n $crash_ctx ]]; then
        print -r -- "-- ${f:t} CRASH context --"
        print -r -- "$crash_ctx"
      fi
    done | head -300
  } > $work/errors.txt
  {
    print 'Counts in captured log fragments, in log order. Zero can mean tracing was off.'
    print 'Paired loader samples count OptimizeChangeBanc and ParallelDecompThread in the same sample.'
    print 'Repeated opens alone do not prove damaged data or thermal throttling.'
    i=0
    for f in $work/logs/*.log(N); do
      (( ++i ))
      print -r -- "-- log $i --"
      runtime_signals < "$f"
    done
  } > $work/runtime-signals.txt
  { print "== input lines, last 400 (mouse / keyboard / pad / click-walk) =="
    for f in $work/logs/*.log(N); do
      print -r -- "-- ${f:t}: $(grep -c -E '\[(mario-mouse|mario-point|mario-nav|mario-input|totk-input|input|nt-report)\]|rdr (mouse|ui mouse|prompts|wheel)' $f) input line(s) in the saved part"
      grep -E '\[(mario-mouse|mario-point|mario-nav|mario-input|totk-input|input|nt-report)\]|rdr (mouse|ui mouse|prompts|wheel)' $f | tail -400
    done
  } > $work/input-summary.txt
  for f in $HOME/Library/Logs/DiagnosticReports/*-native*.ips(N.mh-168) $HOME/Library/Logs/DiagnosticReports/dmhost*.ips(N.mh-168) $HOME/Library/Logs/DiagnosticReports/NativeTactics*.ips(N.mh-168); do
    redact < $f > $work/crash/${f:t}
  done
  plist=$app/Contents/Info.plist
  pv() { /usr/libexec/PlistBuddy -c "Print :$1" $plist 2>/dev/null || print -- "-"; }
  layouts() { defaults read com.apple.HIToolbox $1 2>/dev/null | grep -E 'KeyboardLayout Name|Input Mode|Bundle ID' | sed 's/^ *//' | tr '\n' ' '; }
  {
    print "Native Tactics problem report / отчёт о проблеме"
    print "time: $(date '+%Y-%m-%d %H:%M:%S %z')"
    print "category / что случилось: $category"
    print "player note / описание: $note"
    print "kind / тип сборки: $kind${tid:+ (title_id=$tid)}"
    print "game running when collected / игра была запущена: $running"
    print "game frame picture / снимок кадра: $([[ -f $work/game-frame.png ]] && print yes || print 'no (game not running or not drawing)')"
    print ""
    print "app: ${app:t}  version $(pv CFBundleShortVersionString) ($(pv CFBundleVersion))  revision $(pv STMControlsRevision)"
    print "engine: $(build_stamp "$plist" DMUpstreamCommit)  build: $(build_stamp "$plist" DMCommit)  shader chain: $(build_stamp "$plist" DMChain)"
    print "runtime: ${exe:t}  sha256 $(shasum -a 256 $exe 2>/dev/null | cut -c1-64)"
    print "log folder: ${logs/#$HOME/~}"
    if [[ $kind == stm && -f $root/game_env.json ]]; then
      print "game_env flags:"; sed -e 's/^/  /' $root/game_env.json
    elif [[ $kind == nxnative ]]; then
      if [[ -f "$app/Contents/Resources/dm/main.cuts.tsv" ]]; then
        print "applied patch cuts (main.cuts.tsv): $(wc -l < "$app/Contents/Resources/dm/main.cuts.tsv" | tr -d ' ') lines"
        grep -i 'Native Tactics:' "$app/Contents/Resources/dm/main.cuts.tsv" 2>/dev/null | sed 's/^/  /' || true
      fi
      if [[ -d "$app/Contents/Resources/romfs-overlay" ]]; then
        print "romfs-overlay files:"; (cd "$app/Contents/Resources/romfs-overlay" && find . -type f | sed 's/^/  /')
      fi
      print "launcher flags (from log):"
      grep -h -m 40 '^launcher: ' $work/logs/*.log(N) </dev/null 2>/dev/null | sed 's/^/  /' || true
      if [[ -n $tid ]]; then
        print "saved launcher overrides (defaults):"
        defaults read "org.nxnative.${tid:l}" 2>/dev/null | head -40 | sed 's/^/  /' || true
      fi
    fi
    print ""
    ram="-"
    mem=$(sysctl -n hw.memsize 2>/dev/null)
    if [[ $mem == <-> ]]; then ram="$(( mem / 1073741824 )) GB"; fi
    print "macOS: $(sw_vers -productVersion) ($(sw_vers -buildVersion))   Mac: $(sysctl -n hw.model 2>/dev/null)   chip: $(sysctl -n machdep.cpu.brand_string 2>/dev/null)   RAM: $ram"
    print "keyboard layout now: $(layouts AppleSelectedInputSources)"
    print "keyboard layouts enabled: $(layouts AppleEnabledInputSources)"
    print "displays:"; system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Resolution|Main Display|Refresh|Retina|UI Looks like' | sed 's/^ */  /'
    print ""
    print "files: logs/ (game log + NativeTactics launcher log), errors.txt, runtime-signals.txt, input-summary.txt, crash/ (macOS crash reports, last 7 days), game-frame.png"
    print "not included: saves/profile, game slot, keys, shader cache, personal paths, screen capture of other windows"
  } | redact > $work/report.txt
  out=${STM_REPORT_OUT:-$HOME/Desktop}/$name.zip   # STM_REPORT_OUT: another folder (tests)
  if ditto -c -k --norsrc --keepParent $work $out; then
    rm -rf ${work:h}
    [[ -n $snapdir && -d $snapdir && $snapdir == ${TMPDIR:-/tmp}*stm-report.* ]] && rm -rf $snapdir
    print -r -- $out
  else
    rm -rf ${work:h}
    [[ -n $snapdir && -d $snapdir && $snapdir == ${TMPDIR:-/tmp}*stm-report.* ]] && rm -rf $snapdir
    exit 1
  fi ;;
*)
  sed -n '2,12p' $0; exit 2 ;;
esac
