#!/usr/bin/env python3
"""Switch to Mac: game-data-free RomFS overlay patches (per game profile).

A RomFS overlay (runtime/romfs.c: <dir>/manifest.tsv + replacement files) is stored as a patch against the player's own
merged RomFS: every replacement file = copy ranges of its original (read from romfs.bin) + literal bytes (literals.bin).
Applying needs the same game version (each original slice is SHA-256 checked) and writes the exact overlay again
(each result SHA-256 checked). Files without an original (metadata) are stored verbatim under extra/. Optional "derived" files are rebuilt from
pieces of the player's romfs.bin (absolute offset + stored size, zstd/zlib-compressed or plain, then cut [skip:]),
for runtime data that is a decoded copy of game bytes (e.g. the original button textures); each result is SHA-256 checked.

  romfs_patch.py make  --overlay DIR --romfs-index index.json --romfs romfs.bin --out PATCH_DIR
  romfs_patch.py apply --patch PATCH_DIR --romfs romfs.bin --out OVERLAY_DIR
"""
import argparse, hashlib, json, shutil, sys
from pathlib import Path

BLOCK = 4096


def sha(b):
    return hashlib.sha256(b).hexdigest()


def read_slice(romfs, offset, size):
    with open(romfs, 'rb') as f:
        f.seek(offset)
        b = f.read(size)
    if len(b) != size:
        raise SystemExit(f'romfs_patch: {romfs} too short for slice {offset}+{size}')
    return b


def decode_piece(b, plain):
    if len(b) == plain:
        return b
    if b[:4] in (b'\x28\xb5\x2f\xfd', b'\x82\x5b\xf2\xdf'):
        try:
            from compression import zstd
        except ImportError:
            raise SystemExit('romfs_patch: this patch needs Python 3.14+ with compression.zstd')
        out = zstd.decompress(b)
    else:
        import zlib
        out = zlib.decompress(b)
    if len(out) != plain:
        raise SystemExit('romfs_patch: decoded piece has the wrong size')
    return out


def diff(orig, new):
    shift = len(new) - len(orig)
    ops = []   # ['c', orig_offset, length] | ['l', literal_offset, length]
    lit = bytearray()
    def add(kind, a, n):
        if ops and ops[-1][0] == kind and ops[-1][1] + ops[-1][2] == a:
            ops[-1][2] += n
        else:
            ops.append([kind, a, n])
    p = 0
    while p < len(new):
        blk = new[p:p + BLOCK]; n = len(blk)
        if orig[p:p + n] == blk:
            add('c', p, n)
        elif 0 <= p - shift and orig[p - shift:p - shift + n] == blk:
            add('c', p - shift, n)
        else:
            add('l', len(lit), n); lit += blk
        p += n
    return ops, bytes(lit)


def make(a):
    overlay = Path(a.overlay); out = Path(a.out)
    index = {e['path']: e for e in json.loads(Path(a.romfs_index).read_text())['files']}
    names = {}
    for line in (overlay / 'manifest.tsv').read_text().splitlines():
        if line and not line.startswith('#'):
            rel, size, new_sha, orig_sha = line.split('\t')[:4]
            names[rel] = (int(size), new_sha, orig_sha)
    if out.exists():
        shutil.rmtree(out)
    (out / 'extra').mkdir(parents=True)
    literals = bytearray(); files = []
    for rel, (size, new_sha, orig_sha) in names.items():
        new = (overlay / rel).read_bytes()
        assert len(new) == size and sha(new) == new_sha, f'{rel}: overlay file does not match its manifest'
        e = index.get(rel)
        if orig_sha == '-' or not e:
            raise SystemExit(f'{rel}: new files are not supported by this patch format')
        orig = read_slice(a.romfs, e['offset'], e['size'])
        assert sha(orig) == orig_sha, f'{rel}: RomFS original differs from the overlay manifest'
        ops, lit = diff(orig, new)
        for op in ops:
            if op[0] == 'l':
                op[1] += len(literals)
        literals += lit
        files.append(dict(path=rel, orig=dict(offset=e['offset'], size=e['size'], sha256=orig_sha),
                          new=dict(size=size, sha256=new_sha), ops=ops))
    extra = []
    for f in sorted(overlay.rglob('*')):
        rel = f.relative_to(overlay).as_posix()
        if f.is_file() and rel not in names:
            dst = out / 'extra' / rel; dst.parent.mkdir(parents=True, exist_ok=True); shutil.copy2(f, dst); extra.append(rel)
    (out / 'literals.bin').write_bytes(literals)
    (out / 'patch.json').write_text(json.dumps(dict(format=1, literals_sha256=sha(literals), files=files, extra=extra), indent=1) + '\n')
    print(f'patch {out}: {len(files)} files, {len(literals)} literal bytes, {len(extra)} extra')


def apply(a):
    patch = Path(a.patch); out = Path(a.out)
    meta = json.loads((patch / 'patch.json').read_text())
    if meta.get('format') != 1:
        raise SystemExit('romfs_patch: unknown patch format')
    literals = (patch / 'literals.bin').read_bytes()
    if sha(literals) != meta['literals_sha256']:
        raise SystemExit('romfs_patch: literals.bin is damaged')
    tmp = out.with_name(out.name + '.partial')
    if tmp.exists():
        shutil.rmtree(tmp)
    tmp.mkdir(parents=True)
    for f in meta['files']:
        o = f['orig']
        orig = read_slice(a.romfs, o['offset'], o['size'])
        if sha(orig) != o['sha256']:
            shutil.rmtree(tmp)
            raise SystemExit(f'romfs_patch: {f["path"]}: this game data differs from the version the patch was made for '
                             f'(RomFS SHA-256 mismatch); use the verified game version')
        buf = bytearray()
        for kind, start, n in f['ops']:
            buf += (orig if kind == 'c' else literals)[start:start + n]
        if len(buf) != f['new']['size'] or sha(buf) != f['new']['sha256']:
            shutil.rmtree(tmp)
            raise SystemExit(f'romfs_patch: {f["path"]}: result check failed')
        dst = tmp / f['path']; dst.parent.mkdir(parents=True, exist_ok=True); dst.write_bytes(buf)
    for f in meta.get('derived', []):
        buf = b''.join(decode_piece(read_slice(a.romfs, off, packed), plain) for off, packed, plain in f['pieces'])
        buf = buf[f.get('skip', 0):]
        if len(buf) != f['size'] or sha(buf) != f['sha256']:
            shutil.rmtree(tmp)
            raise SystemExit(f'romfs_patch: {f["path"]}: derived file check failed (same game version?)')
        dst = tmp / f['path']; dst.parent.mkdir(parents=True, exist_ok=True); dst.write_bytes(buf)
    for rel in meta['extra']:
        dst = tmp / rel; dst.parent.mkdir(parents=True, exist_ok=True); shutil.copy2(patch / 'extra' / rel, dst)
    if out.exists():
        shutil.rmtree(out)
    tmp.rename(out)
    print(f'overlay {out}: {len(meta["files"])} files patched and verified, {len(meta.get("derived", []))} derived, {len(meta["extra"])} extra')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest='cmd', required=True)
    m = sp.add_parser('make'); m.add_argument('--overlay', required=True); m.add_argument('--romfs-index', required=True)
    m.add_argument('--romfs', required=True); m.add_argument('--out', required=True)
    p = sp.add_parser('apply'); p.add_argument('--patch', required=True); p.add_argument('--romfs', required=True)
    p.add_argument('--out', required=True)
    a = ap.parse_args()
    make(a) if a.cmd == 'make' else apply(a)


if __name__ == '__main__':
    main()
