#!/bin/sh
set -eu
h=$(cd "$1/dm/host" && pwd)
cd "$(dirname "$0")"
w=$(mktemp -d "${TMPDIR:-/tmp}/nt-joy-style.XXXXXX")
trap 'rm -f "$w/pair" "$w/seats" "$w/legacy.c" "$w/player_stubs.h" "$w/xcrun_db" "$w/tests/t_hid.c" "$w/hle_hid.c" && rmdir "$w/tests" "$w"' EXIT
export HOME=$w TMPDIR=$w/ CFFIXED_USER_HOME=$w
game=010085500130A000
mkdir "$w/tests"
cp "$h/tests/t_hid.c" "$w/tests/t_hid.c"
python3 -IB - "$h" "$w" "${2-}" <<'PY'
import json,pathlib,sys
h,w=map(pathlib.Path,sys.argv[1:3])
src=(h/'hle_hid.c').read_text()
if sys.argv[3]:
    for r in json.load(open(sys.argv[3]))['replacements']:
        assert src.count(r['old'])==1 and r['new'] not in src
        src=src.replace(r['old'],r['new'])
(w/'hle_hid.c').write_text(src)
stubs=pathlib.Path('test_pad_replay.c').read_text().split('#undef main\n',1)[1]
assert stubs.count('static void check_order(')==1
(w/'player_stubs.h').write_text(stubs.split('static void check_order(')[0])
legacy=pathlib.Path('test_joy_style.c').read_text()
assert legacy.count('#undef main\n')==1
(w/'legacy.c').write_text(legacy.replace('#undef main\n','#undef main\n#include "player_stubs.h"\n'))
PY
for target in pair seats; do
    src="$w/legacy.c"
    if [ "$target" = seats ]; then src=test_joy_seats.c; fi
    clang -O1 -Werror -Wno-unused-function -fsanitize=address,undefined -fno-sanitize-recover=all -I "$w" -I "$h" -I "$h/tests" -I "$h/gen/$game" -I "$h/../games/$game" "$src" "$h/hle_haptics.c" "$h/hle_bigstack.c" -o "$w/$target"
    "$w/$target"
done
if [ "${3-}" = full ]; then "$w/pair" full; fi
