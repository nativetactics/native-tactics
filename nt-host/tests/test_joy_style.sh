#!/bin/sh
set -eu
h=$(cd "$1/dm/host" && pwd)
cd "$(dirname "$0")"
w=$(mktemp -d "${TMPDIR:-/tmp}/nt-joy-style.XXXXXX")
trap 'rm -f "$w/pair" "$w/xcrun_db" "$w/tests/t_hid.c" "$w/hle_hid.c" && rmdir "$w/tests" "$w"' EXIT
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
PY
clang -O1 -Werror -Wno-unused-function -fsanitize=address,undefined -fno-sanitize-recover=all -I "$w" -I "$h" -I "$h/tests" -I "$h/gen/$game" -I "$h/../games/$game" test_joy_style.c "$h/hle_haptics.c" "$h/hle_bigstack.c" -o "$w/pair"
"$w/pair"
if [ "${3-}" = full ]; then "$w/pair" full; fi
