"""Verify the eight-byte directory probe on synthetic packed and loose shader files."""
import argparse
import os
from pathlib import Path
import struct
import sys
import tempfile
from unittest.mock import patch

ap = argparse.ArgumentParser(description=__doc__)
ap.add_argument("tree", type=Path, help="Applied host tree")
HOST = ap.parse_args().tree.resolve()
os.environ.setdefault("DM_GAME", "010085500130A000")
sys.path[:0] = [str(HOST / "dm/gfx/tools"), str(HOST / "dm/tools")]
import romfs
import romfs_image
import vk_shaders as vk

TEXTURE_SIZE = 64 * 1024


def program(binding):
    return struct.pack('<9I', vk.MAGIC, 0x10000, 0, 64, 0,
                       (4 << 16) | vk.OP_DECORATE, 1, vk.DEC_BINDING, binding)


def chunk(tag, data):
    return struct.pack('<4sI', tag, len(data)) + data + bytes(-len(data) % 4)


def fixture(root):
    (root / 'nested/leaf').mkdir(parents=True)
    (root / 'shader.asset').write_bytes(program(3))
    (root / 'nested/shader.asset').write_bytes(program(4))
    (root / 'nested/leaf/shader.asset').write_bytes(program(3))
    data = program(5)
    record = chunk(b'VS__', struct.pack('<I', len(data)) + data)
    (root / 'nested/stage.blob').write_bytes(chunk(b'ucfb', record))
    (root / 'nested/empty').touch()
    (root / 'short.spv').write_bytes(vk.SPIRV_MAGIC[:3])
    for i in range(64):
        (root / f'texture-{i:02}.spv').write_bytes(b'TEXTURE\0' + bytes(TEXTURE_SIZE - 8))


def read_benchmark(module, root):
    sample = {'bytes': 0, 'reads': 0}
    original = romfs._File._read_at

    def counted(file, count):
        data = original(file, count)
        sample['bytes'] += len(data)
        sample['reads'] += 1
        return data

    with patch.object(romfs._File, '_read_at', counted):
        candidates = [(Path(p).relative_to(root).as_posix(), k)
                      for p, k in module.shader_inputs(root)]
        discovery = dict(sample)
        sample.update(bytes=0, reads=0)
        sources = list(module.spirv_sources([root]))
    return candidates, sources, {'discovery': discovery, 'sources': sample}


def main():
    with tempfile.TemporaryDirectory() as working:
        work = Path(working)
        source = work / 'files'
        fixture(source)
        image = str(work / 'RomFS.img')
        romfs_image.pack(source, image)
        assert romfs.isdir(image)
        packed = read_benchmark(vk, image)
        loose = read_benchmark(vk, str(source))

        assert packed[:2] == loose[:2], (packed[:2], loose[:2])
        assert packed[0] == [
            ('shader.asset', 'spirv'),
            ('nested/shader.asset', 'spirv'),
            ('nested/stage.blob', 'ucfb'),
            ('nested/leaf/shader.asset', 'spirv'),
        ]
        assert [row[1:] for row in packed[1]] == [
            ('/shader.asset', program(3)),
            ('/nested/shader.asset', program(4)),
            ('/nested/stage.blob@0x14', program(5)),
        ]
        expected_probe = 68 * 8 + 3  # four shaders, 64 textures, one short file and one empty
        assert packed[2]['discovery']['bytes'] == expected_probe
        print("PASS: packed and loose sources agree, 547 header bytes, 4 candidates, 3 results")


if __name__ == "__main__":
    main()
