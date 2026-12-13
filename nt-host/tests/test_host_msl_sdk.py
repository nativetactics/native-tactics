"""Exercise the actual host_msl.py generator without Xcode or a GPU."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

tree = os.environ.get('NT_HOST_SOURCE')
if __name__ == '__main__' and len(sys.argv) > 1 and not sys.argv[1].startswith('-'):
    tree = sys.argv.pop(1)
if not tree:
    if __name__ == '__main__':
        raise SystemExit('Pass the derived engine tree as the first argument.')
    raise unittest.SkipTest('Set NT_HOST_SOURCE to a trusted derived engine tree')
root = Path(tree).resolve()


XCRUN = """#!/bin/sh
set -eu
if [ "$1" = --kill-cache ]; then shift; fi
[ "$1" = -sdk ] && [ "$2" = "$SDK" ] || exit 90
shift 2
case "$1" in
    --show-sdk-path) echo "/fixed/$SDK.sdk" ;;
    --show-sdk-version) echo "$VERSION" ;;
    --show-sdk-build-version)
        echo "$BUILD"  # stale stdout on error must not count as a successful query
        [ "$MODE" != unknown ] ;;
    metal)
        [ "$MODE" != absent ] || exit 1
        if [ "$2" = --version ]; then echo "Metal 1"; exit 0; fi
        while [ "$1" != -o ]; do shift; done
        printf M > "$2"
        echo compiled >> calls ;;
    *) exit 91 ;;
esac
"""


class HostMSL(unittest.TestCase):
    def test_sdk_identity(self):
        for sdk in ('macosx', 'iphoneos'):
            with self.subTest(sdk=sdk), tempfile.TemporaryDirectory() as tmp:
                work = Path(tmp)
                tool = work / 'xcrun'
                tool.write_text(XCRUN)
                tool.chmod(0o700)
                (work / 'one.metal').write_text('// sample source\n')
                calls, header = work / 'calls', work / 'host.h'
                calls.touch()
                cmd = [sys.executable, '-B', str(root / 'dm/gfx/tools/host_msl.py'),
                       '--sdk', sdk, '--min', '26.6', str(header), 'one.metal']
                counts = []
                for version, build, mode in [
                    ('27.1', 'A', 'ok'), ('27.1', 'A', 'ok'),
                    ('27.2', 'A', 'ok'), ('27.2', 'B', 'ok'),
                    ('27.2', 'B', 'unknown'), ('27.2', 'B', 'unknown'),
                    ('27.2', 'B', 'absent'), ('27.2', 'B', 'ok'),
                ]:
                    env = dict(os.environ, PATH=tmp, SDK=sdk, VERSION=version,
                               BUILD=build, MODE=mode, TMPDIR=tmp)
                    before = calls.stat().st_size
                    run = subprocess.run(cmd, cwd=tmp, env=env, capture_output=True, text=True)
                    self.assertEqual(run.returncode, 0, run.stderr)
                    counts.append(len(calls.read_bytes()[before:].splitlines()))
                    text = header.read_text()
                    self.assertIn('// sample source', text)
                    self.assertIn('k_host_msl_lib_one, %d}' % (mode != 'absent'), text)
                self.assertEqual(counts, [1, 0, 1, 1, 1, 1, 0, 1],
                                 'cold, warm, version, build, unknown x2, source-only, restored')


if __name__ == '__main__':
    unittest.main()
