"""The extraction lock belongs to the builder, even with live child tools."""
from pathlib import Path
import os, subprocess, sys, tempfile, unittest

TOOLS = Path(sys.argv.pop(1)).resolve() / 'dm/tools'
sys.path.insert(0,str(TOOLS))
import tree_tar


class ExtractionLock(unittest.TestCase):
    def contender(self, path):
        program = """import sys
sys.path.insert(0,sys.argv[1])
import tree_tar
print(int(tree_tar._lock(sys.argv[2])))"""
        return subprocess.check_output(
            [sys.executable,'-IB','-c',program,str(TOOLS),str(path)], timeout=15).strip()

    def test_owner_with_running_tool(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)/'build'
            path.mkdir()
            self.assertTrue(tree_tar._lock(path))
            try:
                self.assertFalse(os.get_inheritable(tree_tar._locks[str(path.parent)]))
                with subprocess.Popen([sys.executable,'-IB','-c','import sys; sys.stdin.buffer.read(1)'],
                                      stdin=subprocess.PIPE, close_fds=False) as helper:
                    try:
                        self.assertEqual(self.contender(path), b'0')
                        tree_tar._unlock(path)
                        self.assertEqual(self.contender(path), b'1')
                        self.assertIsNone(helper.poll())
                    finally:
                        helper.communicate(b'x',timeout=10)
            finally:
                tree_tar._unlock(path)
            self.assertEqual(helper.returncode,0)


if __name__ == '__main__':
    unittest.main()
