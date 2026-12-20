"""Exercise the CC4 shader index with two synthetic hash collisions."""

import struct
import sys
import tempfile
import unittest
from pathlib import Path

dm = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(dm / "tools"), str(dm / "gfx/tools")]
import ttdat


def archive_with_collision(duplicate_index):
    names = b"shaders\0sample.nnx_shaders\0unrelated.bin\0"
    names_table = b"".join(struct.pack(">I4H", offset, parent, 0, 0, file_id)
                           for offset, parent, file_id in ((0xffffffff, 0, 0), (0, 0, 0),
                                                            (8, 1, 1), (27, 0, 2)))
    kind, index_offset, shader_offset = -11, 0x200, 0x100
    keys = [ttdat.name_hash(name, kind) for name in ("unrelated.bin", "shaders/sample.nnx_shaders")]
    records = [(8, 4, 4), (shader_offset, 4, 4)]
    keys.append(keys[duplicate_index])
    records.append(records[duplicate_index])
    body = (names + bytes(4) + names_table + struct.pack(">iI", kind, len(records))
            + b"".join(struct.pack(">QII", *record) for record in records)
            + b"".join(struct.pack(">I", key) for key in keys))
    index = struct.pack(">I8si4I", 28 + len(body), ttdat.MAGIC, kind, 2, len(records), 4, len(names)) + body
    return struct.pack("<II", index_offset, len(index)) + bytes(index_offset - 8) + index


class CollisionTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.path = Path(scratch.name) / "GAME.DAT"

    def test_unrelated_collision_still_finds_shader(self):
        self.path.write_bytes(archive_with_collision(0))
        self.assertEqual(ttdat.entries(self.path), [("shaders/sample.nnx_shaders", 0x100, 4, 4)])

    def test_shader_collision_is_rejected(self):
        self.path.write_bytes(archive_with_collision(1))
        with self.assertRaisesRegex(ValueError, r"shaders/sample\.nnx_shaders: its CC4 file hash is shared by several files"):
            ttdat.entries(self.path)


if __name__ == "__main__":
    unittest.main()
