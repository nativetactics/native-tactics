"""Portable CLI tests. Run python3 -IB test_import_touch.py with Python 3 on macOS."""
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest

TOOL = Path(__file__).resolve().with_name('import_touch.py')
PAD = dict(DmPadLayout=2, DmPadScale=120, DmPadOpacity=50, DmPadSwapFace=True,
           DmPadShow=[1, 0, 1, 0], DmMenuPosition='{0.25, 0.75}')
A = {'DmPadScale': 80, 'launcher.DM_LANG': 'ja', 'other': {'opaque': b'\x00\x01'}}
B = {'DmPadShow': [0, 1, 0, 1], 'DmPadLayout': 1, 'DmPadSwapFace': False, 'other': [23, 'B']}
SHARED = {'launcher.DM_KEYMAP': 'A=40', 'launcher.DM_PAD_MAP': 'GL=B,GR=A'}


class Copies(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.write('from.plist', {**PAD, 'other': 'never copy', 'launcher.DM_LANG': 'ru', **SHARED})
        self.write('a.plist', A, plistlib.FMT_BINARY)
        self.write('b.plist', B)
        self.write('common.plist', SHARED)

    def write(self, name, obj, fmt=plistlib.FMT_XML):
        (self.root/name).write_bytes(plistlib.dumps(obj, fmt=fmt))

    def snapshot(self):
        return {p.name: (p.stat().st_ino, p.stat().st_mtime_ns, p.read_bytes())
                for p in self.root.iterdir() if p.is_file()}

    def run_tool(self, source='from.plist', game='a.plist', result='out.plist',
                 fill=False, reject=False, where=None):
        before = self.snapshot()
        args = [sys.executable, '-IB', str(TOOL), '--copies', str(where or self.root)]
        if fill:
            args.append('--fill-missing')
        run = subprocess.run([*args, source, game, result], capture_output=True, timeout=5)
        self.assertEqual(run.returncode, 2 if reject else 0, run.stderr.decode())
        after = self.snapshot()
        if not reject:
            self.assertNotIn(result, before)
            data = after.pop(result)[2]
        self.assertEqual(before, after)
        if not reject:
            self.assertEqual(data.startswith(b'bplist00'), before[game][2].startswith(b'bplist00'))
            return plistlib.loads(data)

    def test_import_only_six_keys_and_leave_shared_and_second_game_unchanged(self):
        result = self.run_tool()
        self.assertEqual(result, {**A, **PAD})
        self.assertNotIn('launcher.DM_KEYMAP', result)

    def test_fill_missing_preserves_other_game_priority_and_false(self):
        self.assertEqual(self.run_tool(game='b.plist', fill=True), {**PAD, **B})

    def test_absent_settings_do_not_reset_the_game(self):
        self.write('partial.plist', {'DmPadOpacity': 25, 'unrelated': True})
        self.assertEqual(self.run_tool('partial.plist'), {**A, 'DmPadOpacity': 25})

    def test_reject_entire_import_on_invalid_value(self):
        bad = {'DmPadScale': [True, 81, 80.5], 'DmPadLayout': [[], 3], 'DmPadSwapFace': [2, '1'],
               'DmPadShow': [[1, 1, 1], [1, True, 0, 0], [1, 0, 0, 2]],
               'DmPadOpacity': [0, 101, float('nan')],
               'DmMenuPosition': ['{0, 0', '{0.1, 0.3garbage', '{nan, 0}', '{1.1, 0}']}
        for key, values in bad.items():
            for value in values:
                with self.subTest(key=key, value=value):
                    self.write('bad.plist', {**PAD, key:value})
                    self.run_tool('bad.plist', reject=True)

    def test_reject_wrong_input_without_clobber(self):
        self.run_tool('common.plist', reject=True)
        self.run_tool(result='common.plist', reject=True)
        self.run_tool(result='a.plist', reject=True)
        self.run_tool('../from.plist', reject=True)
        self.write('bad.plist', {'DmPadScale': '120'})
        self.run_tool(game='bad.plist', reject=True)
        (self.root/'bad.plist').write_bytes(b'not a plist')
        self.run_tool('bad.plist', reject=True)
        self.write('bad.plist', [])
        self.run_tool('bad.plist', reject=True)

    def test_reject_links_and_preferences_paths(self):
        (self.root/'link.plist').symlink_to('from.plist')
        self.run_tool('link.plist', reject=True)
        os.link(self.root/'a.plist', self.root/'hardlink.plist')
        self.run_tool(game='hardlink.plist', reject=True)
        prefs = self.root/'Preferences'
        prefs.mkdir()
        for name, value in [('from.plist', PAD), ('a.plist', A)]:
            (prefs/name).write_bytes(plistlib.dumps(value))
        self.run_tool(reject=True, where=prefs)
        self.assertFalse((prefs/'out.plist').exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
