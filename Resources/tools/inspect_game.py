#!/usr/bin/env python3
"""Switch to Mac: read-only inspection of the player's own files (prints one JSON object, never key material).
  inspect_game.py --engine <engine checkout> --keys prod.keys game <file.nsp|file.xci> [--icon-out icon.jpg]
  inspect_game.py --engine <engine checkout> --keys prod.keys firmware <folder>
  inspect_game.py --engine <engine checkout> --keys prod.keys keys
Uses the engine's own parsers (games/totk/scripts: extract_exefs, extract_romfs, extract_shared_fonts)."""
import argparse, json, os, re, struct, sys, tempfile
from pathlib import Path

LANGS = ['AmericanEnglish', 'BritishEnglish', 'Japanese', 'French', 'German', 'LatinAmericanSpanish', 'Spanish',
         'Italian', 'Dutch', 'CanadianFrench', 'Portuguese', 'Russian', 'Korean', 'TraditionalChinese', 'SimplifiedChinese',
         'BrazilianPortuguese']


def kind_of(tid):
    v = int(tid, 16); low = v & 0xFFF
    if low == 0: return f'{v:016X}', 'base'
    if low == 0x800: return f'{v & ~0xFFF:016X}', 'update'
    return f'{(v & ~0xFFF) - 0x1000:016X}', 'dlc'


# Content Meta Type from CNMT header @0xC (not Title ID low bits alone).
META_ROLE = {0x80: 'base', 0x81: 'update', 0x82: 'dlc'}


def role_of(title_id, meta_type=None):
    """Application ID + role: prefer CNMT meta_type when known, else Title ID bits."""
    app, bit_role = kind_of(title_id)
    if meta_type is not None and int(meta_type) in META_ROLE:
        return app, META_ROLE[int(meta_type)]
    return app, bit_role


def nacp_info(data, application_id=''):
    import unicodedata

    # Both the wizard and CLI use this title as the default bundle name.
    # Leave room for .app, UUID staging, .partial and cross-volume publication.
    max_bytes = 180
    title_id = application_id if re.fullmatch('[0-9A-Fa-f]{16}', application_id) else ''

    def title(field):
        try:
            text = field.split(b'\0', 1)[0].decode('utf-8')
        except UnicodeDecodeError:
            return ''  # prefer a valid localization over a string of replacement characters
        text = unicodedata.normalize('NFC', text)
        text = ''.join(' ' if unicodedata.category(c) in ('Cc', 'Zl', 'Zp') else c for c in text)
        text = text.replace('/', '-').replace('\\', '-').strip().lstrip(' .-').rstrip(' .')
        if not text.strip(' :.-'):
            return ''
        encoded = text.encode('utf-8')
        if len(encoded) > max_bytes:
            # Distinguish games with a common long prefix. Decode only complete scalars.
            suffix = ' ' + title_id if title_id else ''
            text = encoded[:max_bytes - len(suffix)].decode('utf-8', 'ignore').rstrip(' .-\u200d') + suffix
        return text

    names = []
    for i in range(16):
        n = title(data[i * 0x300:i * 0x300 + 0x200])
        p = data[i * 0x300 + 0x200:i * 0x300 + 0x300].split(b'\0', 1)[0].decode('utf-8', 'replace')
        names.append((LANGS[i], n, p))
    first = next(((n, p) for _, n, p in names if n), (title_id, ''))
    ru = next((n for l, n, _ in names if l == 'Russian' and n), '')
    disp = data[0x3060:0x3070].split(b'\0', 1)[0].decode('ascii', 'replace')
    return dict(name=first[0], name_ru=ru, publisher=first[1], display_version=disp)


def cnmt_record(f, record, hdr, keys, tickets):
    """One CNMT from a Meta NCA: type/title_id/version from the same blob; reads clamped to section + NCA."""
    from extract_exefs import decrypt, nca_ctr_key, partition_entries, read_at, record_offset
    from cryptography.hazmat.primitives.ciphers import modes
    import hashlib, io
    ctr_key = nca_ctr_key(hdr, keys, tickets)
    nca_size = int(record.get('size') or 0)
    nca_base = record_offset(record)
    for i in range(4):
        start, end = struct.unpack_from('<II', hdr, 0x240 + 16 * i)
        if not start or end <= start:
            continue
        fs = hdr[0x400 + 512 * i:0x600 + 512 * i]
        if hashlib.sha256(fs).digest() != hdr[0x280 + 32 * i:0x2A0 + 32 * i]:
            continue
        if fs[2:4] != b'\x01\x02' or fs[4] != 3:
            continue
        blocksize, levels = struct.unpack_from('<II', fs, 0x28)
        hashoff, hashsize, pfsoff, pfssize = struct.unpack_from('<QQQQ', fs, 0x30)
        secstart = start * 512
        secend = end * 512
        if nca_size and secend > nca_size:
            continue
        if levels != 2 or blocksize <= 0 or pfssize > 512 * 1024 * 1024:
            continue
        seclen = secend - secstart
        if seclen <= 0:
            continue

        def section_read(relative, size, _fs=fs, _secstart=secstart, _seclen=seclen, _secend=secend, _ctr=ctr_key):
            # Reject an out-of-section/NCA source range entirely BEFORE read and BEFORE any truncate.
            # Do not silently shorten with min(...) or hash a truncated slice.
            if relative < 0 or size < 0 or relative >= _seclen:
                return None
            if size == 0:
                return b''
            if relative + size > _seclen:
                return None
            absolute = _secstart + relative
            aligned = absolute & ~15
            want = size + (absolute - aligned)
            if aligned < _secstart or aligned + want > _secend:
                return None
            if nca_size and aligned + want > nca_size:
                return None
            iv = _fs[0x140:0x148][::-1] + (aligned // 16).to_bytes(8, 'big')
            data = read_at(f, nca_base + aligned, want)
            if len(data) < absolute - aligned + size:
                return None
            return decrypt(_ctr, modes.CTR(iv), data)[absolute - aligned:absolute - aligned + size]

        hashes = section_read(hashoff, hashsize)
        if hashes is None or hashlib.sha256(hashes).digest() != fs[8:40]:
            continue
        pfs = section_read(pfsoff, pfssize)
        if pfs is None or len(pfs) < pfssize:
            continue
        bad = False
        for index, pos in enumerate(range(0, pfssize, blocksize)):
            expected = hashes[index * 32:(index + 1) * 32]
            if hashlib.sha256(pfs[pos:pos + blocksize]).digest() != expected:
                bad = True
                break
        if bad:
            continue
        files = {name: pfs[off:off + size] for name, off, size in
                 partition_entries(io.BytesIO(pfs), 0, len(pfs))}
        for name, blob in files.items():
            if name.endswith('.cnmt') and len(blob) >= 0x10:
                # Same CNMT: title_id u64 @0, title_version u32 @8, content meta type u8 @0xC
                tid = struct.unpack_from('<Q', blob, 0)[0]
                ver = struct.unpack_from('<I', blob, 8)[0]
                meta_type = blob[0xC]
                return dict(title_id=f'{tid:016X}', version_number=int(ver), meta_type=int(meta_type))
    return None


def cmd_game(a, keys):
    from extract_exefs import container_entries, common_tickets, nca_inventory, read_at, read_nca_header, record_offset
    from extract_romfs import index_romfs
    from extract_shared_fonts import Slice, nca_romfs
    g = Path(a.path)
    out = dict(file=str(g), size=g.stat().st_size)
    with g.open('rb') as f:
        kind, entries = container_entries(f, out['size'])
        tickets = common_tickets(f, entries)
        records = nca_inventory(f, entries, keys)
        # R51: type + title_id + version_number from one CNMT blob (never mix Meta NCAs).
        cnmt_rows = []
        for r, h in records:
            if r['content_type'] != 1:
                continue
            row = cnmt_record(f, r, h, keys, tickets)
            if row is not None:
                cnmt_rows.append(row)
    out['container'] = kind
    titles = sorted({r['title_id'] for r, _ in records})
    out['titles'] = titles
    out['ncas'] = [dict(title_id=r['title_id'], content_type=r['content_type'], size=r['size']) for r, _ in records]
    # Primary identity: prefer a complete CNMT row (same record for id/version/meta_type→role).
    def role_rank_row(r):
        _, role = role_of(r['title_id'], r.get('meta_type'))
        return {'base': 0, 'update': 1, 'dlc': 2}.get(role, 9)
    def role_rank_tid(tid):
        return {'base': 0, 'update': 1, 'dlc': 2}[kind_of(tid)[1]]
    if cnmt_rows:
        cnmt_rows.sort(key=role_rank_row)
        prim_row = cnmt_rows[0]
        prim = prim_row['title_id']
        app, role = role_of(prim, prim_row.get('meta_type'))
        out.update(title_id=prim, application_id=app, role=role, version_number=prim_row['version_number'],
                   meta_type=prim_row.get('meta_type'))
    else:
        order = sorted(titles, key=role_rank_tid)
        metas = [r['title_id'] for r, _ in records if r['content_type'] == 1]
        prim = metas[0] if metas else (order[0] if order else '')
        app, role = kind_of(prim) if prim else ('', '')
        out.update(title_id=prim, application_id=app, role=role)
        out['version_number'] = 0 if role == 'base' else None
    controls = [r for r, _ in records if r['content_type'] == 2]   # an update's control NCA carries the application ID
    if controls:
        with tempfile.TemporaryDirectory() as t:
            image = Path(t) / 'control.romfs'
            nca_romfs(Slice(g, controls[-1]['nca_offset']), keys, image, tickets)
            ents = {e['path']: e for e in index_romfs(image)}
            with image.open('rb') as f:
                if 'control.nacp' in ents:
                    e = ents['control.nacp']; out.update(nacp_info(read_at(f, e['offset'], e['size']), app))
                icon = next((ents[f'icon_{l}.dat'] for l in LANGS if f'icon_{l}.dat' in ents), None)
                if icon and a.icon_out:
                    Path(a.icon_out).parent.mkdir(parents=True, exist_ok=True)
                    Path(a.icon_out).write_bytes(read_at(f, icon['offset'], icon['size'])); out['icon'] = a.icon_out
    return out


def cmd_firmware(a, keys):
    from extract_exefs import read_nca_header, read_at
    from extract_romfs import index_romfs
    from extract_shared_fonts import nca_romfs
    d = Path(a.path)
    ncas = [p for p in d.iterdir() if p.suffix == '.nca' and not p.name.endswith('.cnmt.nca')]
    out = dict(folder=str(d), nca_count=len(ncas))
    for p in ncas:
        with p.open('rb') as f:
            try: hdr = read_nca_header(f, 0, p.stat().st_size, keys)
            except Exception: continue
        if struct.unpack_from('<Q', hdr, 0x210)[0] != 0x0100000000000809: continue
        with tempfile.TemporaryDirectory() as t:
            image = Path(t) / 'sv.romfs'; nca_romfs(p, keys, image, {})
            e = {x['path']: x for x in index_romfs(image)}.get('file')
            if e:
                with image.open('rb') as f: data = read_at(f, e['offset'], e['size'])
                out['version'] = data[0x68:0x80].split(b'\0', 1)[0].decode('ascii', 'replace')
                out['version_numbers'] = list(data[0:3])
        break
    fonts = 0
    needed = []   # what a build uses: SystemVersion (0x809) + the shared-font data NCAs (0x810-0x814)
    for p in ncas:
        with p.open('rb') as f:
            try: hdr = read_nca_header(f, 0, p.stat().st_size, keys)
            except Exception: continue
        title = struct.unpack_from('<Q', hdr, 0x210)[0]
        if 0x0100000000000810 <= title <= 0x0100000000000814: fonts += 1
        if hdr[0x205] == 4 and (title == 0x0100000000000809 or 0x0100000000000810 <= title <= 0x0100000000000814):
            needed.append(dict(file=p.name, title=f'{title:016x}', size=p.stat().st_size))
    out['font_ncas'] = fonts
    out['needed'] = sorted(needed, key=lambda n: n['title'])
    return out


def cmd_keys(a, keys):
    def gens(prefix):
        return sorted(int(k[len(prefix):], 16) for k in keys if re.fullmatch(prefix + '[0-9a-f]{2}', k))
    out = dict(count=len(keys), header_key=len(keys.get('header_key', b'')) == 32,
               master_keys=gens('master_key_'), titlekeks=gens('titlekek_'), key_area_app=gens('key_area_key_application_'))
    problems = []
    if not out['header_key']: problems.append('header_key missing or not 32 bytes')
    if not out['master_keys']: problems.append('no master_key_XX')
    if not out['titlekeks']: problems.append('no titlekek_XX (needed for NSP titles)')
    if not out['key_area_app']: problems.append('no key_area_key_application_XX')
    if a.path and not problems:
        # A plain header is not evidence that the supplied keys work. Only
        # validate the material against a readable encrypted sample. Package
        # structure is checked separately by the game inspector.
        from extract_exefs import read_nca_header
        p = Path(a.path)
        def candidates():
            if p.is_dir():
                for n in p.iterdir():
                    if n.suffix.lower() == '.nca' and n.is_file():
                        with n.open('rb') as f:
                            yield f, 0, os.fstat(f.fileno()).st_size
            else:
                from extract_exefs import container_entries
                with p.open('rb') as f:
                    _, entries = container_entries(f, os.fstat(f.fileno()).st_size)
                    for name, pos, size in entries:
                        if name.lower().endswith('.nca'):
                            yield f, pos, size

        plain = False
        out['nca_check'] = 'sample-invalid'
        try:
            for f, pos, size in candidates():
                if pos < 0 or size < 0xc00 or pos + size > os.fstat(f.fileno()).st_size:
                    break
                f.seek(pos + 0x200)
                if f.read(4) in (b'NCA2', b'NCA3'):
                    plain = True
                    continue
                try:
                    read_nca_header(f, pos, size, keys)
                except ValueError:
                    out['nca_check'] = 'failed'
                    problems.append('NCA header check failed')
                else:
                    out['nca_check'] = 'ok'
                break
            else:
                if plain:
                    out['nca_check'] = 'sample-plain'
        except (OSError, ValueError, RuntimeError, AssertionError, EOFError, struct.error):
            out['nca_check'] = 'sample-invalid'
    out['problems'] = problems; out['ok'] = not problems
    return out


def resolve_scripts(engine: Path) -> Path:
    """Prefer bundled nsp_probe (works with nxnative-only), else engine games/totk|botw/scripts."""
    here = Path(__file__).resolve().parent
    bundled = here / 'nsp_probe'
    if (bundled / 'extract_exefs.py').is_file():
        return bundled
    for rel in ('games/totk/scripts', 'games/botw/scripts'):
        p = engine / rel
        if (p / 'extract_exefs.py').is_file():
            return p
    raise FileNotFoundError(
        f'no Switch 1 inspect parsers beside {engine} '
        f'(need Resources/tools/nsp_probe or games/totk/scripts)'
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--engine', required=True); ap.add_argument('--keys', required=True); ap.add_argument('--icon-out')
    ap.add_argument('what', choices=['game', 'firmware', 'keys']); ap.add_argument('path', nargs='?')
    a = ap.parse_args()
    scripts = resolve_scripts(Path(a.engine))
    sys.path.insert(0, str(scripts))
    sys.dont_write_bytecode = True
    from extract_exefs import load_keys
    try:
        keys = load_keys(Path(a.keys))
        out = {'game': cmd_game, 'firmware': cmd_firmware, 'keys': cmd_keys}[a.what](a, keys)
        out['ok'] = out.get('ok', True)
        out['scripts'] = str(scripts)
    except Exception as e:
        out = dict(ok=False, error=f'{type(e).__name__}: {e}')
    print(json.dumps(out, ensure_ascii=False))


if __name__ == '__main__':
    main()
