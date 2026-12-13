"""Run with python3 -B test_pad_replay.py /path/to/overlaid/tree. No host launches."""
import sys
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

START = b"[dm] DM_KEYS: 2 steps, all in frames: applied at the game's input reads of their frames\n"
RELEASE = b"[dm] DM_KEYS: the 2 frame steps were played, the last let go at frame 7\n"


@unittest.skipUnless(__name__ == '__main__', 'pass the staged tree on the command line')
class ReplayTests(unittest.TestCase):
    def watched(self, spec, released_at=None, *, hang=100, stall_at=None, start=True):
        with tempfile.TemporaryDirectory() as td, ExitStack() as stack:
            root = Path(td)
            log = root / 'log.txt'
            frames = root / 'frames.tsv'
            now = 0.0
            stopped = []
            child = SimpleNamespace(pid=4242, poll=lambda: None, send_signal=lambda sig: stopped.append(now),
                                    wait=lambda _: None)
            def popen(cmd, **kwargs):
                if cmd[0] == 'caffeinate':
                    return SimpleNamespace(poll=lambda: 0)
                self.assertEqual(cmd, ['fake-host'])
                if start:
                    kwargs['stdout'].write(START.decode())
                return child

            def step(dt):
                nonlocal now
                now += dt
                self.assertLess(now, 40)
                if stall_at is None or now <= stall_at:
                    with frames.open('a') as f:
                        f.write(f"{int(now * 10)}\t@t_s\t{now}\n")
                if now == released_at:
                    with log.open('ab') as f:
                        f.write(RELEASE)

            for name, result in (('check_disk', None), ('wait_idle', True), ('take_lock', None),
                                 ('footprint', None), ('hang_evidence', None)):
                stack.enter_context(patch.object(regress, name, return_value=result))
            stack.enter_context(patch.object(regress.subprocess, 'Popen', side_effect=popen))
            stack.enter_context(patch.object(regress.time, 'monotonic', side_effect=lambda: now))
            stack.enter_context(patch.object(regress.time, 'sleep', side_effect=step))
            result = regress.run_watched(['fake-host'], {'DM_KEYS': spec}, root, log,
                                         SimpleNamespace(min_free_gb=0, wait_idle=0, lock=None),
                                         limit=1.0, hang=hang, kind='nvn', what='fixture', frames=frames)
            self.assertEqual(stopped, [now])
            result['stopped_at'] = stopped[0]
            return result

    def test_recording_extends_only_to_release(self):
        r = self.watched('@route', 3)
        self.assertEqual(r['stopped_at'], 3)
        self.assertFalse(r['replay_incomplete'])
        self.assertEqual(self.watched('@route', 0.5)['stopped_at'], 1.25)
        self.assertEqual(self.watched('@blanks', start=False)['stopped_at'], 1.25)
        self.assertEqual(self.watched('f1:A~f7')['stopped_at'], 1.25)

    def test_missing_release_still_obeys_watchdogs(self):
        r = self.watched('@route')
        self.assertEqual(r['stopped_at'], 1.25 + regress.bench.ReplayTail.MAX_EXTRA)
        self.assertTrue(r['replay_incomplete'])
        self.assertFalse(regress.bench.run_ok(dict(frames=1, replay_incomplete=True)))
        self.assertIsNotNone(self.watched('@route', hang=1, stall_at=0.5)['hang_at_s'])
        self.assertEqual(self.watched('@route', stall_at=0)['stopped_at'], 1.0)

    def test_split_log(self):
        with tempfile.TemporaryDirectory() as td:
            log = Path(td) / 'log'
            log.write_bytes(START + b"noise \xff\n" + RELEASE[:-2])
            replay = regress.bench.ReplayTail({'DM_KEYS': '@route'}, log)
            self.assertTrue(replay.wait(0.0))
            with log.open('ab') as f:
                f.write(RELEASE[-2:])
            self.assertFalse(replay.wait(0.25))
            self.assertFalse(replay.pending)


if __name__ == '__main__':
    sys.path.insert(0, str(Path(sys.argv.pop(1)).resolve() / 'scripts'))
    import regress
    unittest.main()
