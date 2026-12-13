from pathlib import Path
import struct
import tempfile
import unittest
import zipfile
import zlib

from frame_bundle import pack


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))


class FrameReport(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = self.root / "result.zip"
        self.bad = self.frame(500)

    def frame(self, i, size=1):
        f = self.root / f"private-name-{i}.png"
        f.write_bytes(b"\x89PNG\r\n\x1a\n" +
                      chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)) +
                      chunk(b"tEXt", b"sample\0" + b"x" * size) +
                      chunk(b"IDAT", zlib.compress(bytes([0, i % 256, 1, 2]))) +
                      chunk(b"IEND", b""))
        return f

    def test_overflow(self):
        frames = [self.frame(n, 2000 if n in (493, 497) else 1) for n in range(1000) if n != 500]
        names = pack(self.out, self.bad, reversed(frames), 1500)
        self.assertEqual(names[:6], ["failed-500.png", "ok-499.png", "ok-501.png",
                                     "ok-498.png", "ok-502.png", "ok-503.png"])
        self.assertLessEqual(self.out.stat().st_size, 1500)
        with zipfile.ZipFile(self.out) as z:
            self.assertIsNone(z.testzip())
            self.assertEqual(names, z.namelist())
            self.assertEqual(z.read(names[0]), self.bad.read_bytes())
            self.assertEqual(z.read(names[1]), frames[499].read_bytes())

    def test_exact_limit(self):
        paths = [self.frame(497), self.frame(501)]
        pack(self.out, self.bad, paths[1:])
        limit = self.out.stat().st_size
        self.out.unlink()
        with self.assertRaises(ValueError):
            pack(self.out, self.bad, paths, limit - 1)
        self.assertFalse(self.out.exists())
        self.assertEqual(pack(self.out, self.bad, paths, limit), ["failed-500.png", "ok-501.png"])

    def test_mandatory_pair(self):
        for good in ([], [self.bad], [self.frame(501, 2000), self.frame(503)]):
            with self.assertRaises(ValueError):
                pack(self.out, self.bad, good, 1024)
            self.assertFalse(self.out.exists())

    def test_incomplete(self):
        path = self.frame(499)
        path.write_bytes(path.read_bytes()[:-1])
        with self.assertRaises(ValueError):
            pack(self.out, self.bad, [path])
        path.unlink()
        path.symlink_to(self.bad)
        with self.assertRaises(ValueError):
            pack(self.out, self.bad, [path])
        self.assertFalse(self.out.exists())

    def test_no_overwrite(self):
        self.out.write_bytes(b"existing")
        with self.assertRaises(FileExistsError):
            pack(self.out, self.bad, [self.frame(499)])
        self.assertEqual(self.out.read_bytes(), b"existing")


if __name__ == "__main__":
    unittest.main()
