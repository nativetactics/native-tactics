"""Audit the assembled app, including generated files, before signing."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys

# Synthetic paths intentionally built into diagnostic redaction tests.
FIXTURES = {b'/Users/alice/foo', b'/Users/alice/prod.keys', b'/Users/alice/game',
            b'/Users/bob/app', b'/Users/test/Applications/Mario.app', b'/Users/foreign/Downloads/Game.app'}
PRIVATE = re.compile(rb'/(?:Users|home)/[\w.\x80-\xff-][^/\x00\r\n]{0,254}/[^\s"\x00\x27]*')
GAME_DATA = {'.nsp', '.nsz', '.xci', '.xcz', '.nup', '.nca', '.nro', '.nso', '.romfs',
             '.npdm', '.nacp', '.keys', '.ipsw', '.tfc', '.upk', '.sav', '.dmg', '.iso'}
XLATE = 'Contents/Resources/nt-host/include/dmsh_xlate'
PIN = 'Contents/Resources/nt-host/UPSTREAM_PIN'
LOCK = Path(__file__).with_name('engine_kit_lock.json')
BIG = {XLATE: 10, 'Contents/MacOS/NativeTactics': 48, 'Contents/Resources/Assets.car': 16,
       'Contents/Resources/nt-intro-glow.mp4': 16, 'Contents/Resources/AppIcon.icns': 8}
REQUIRED_99Y = (
    'Resources/nt-host/patches/99y_container_stream.json',
    'Resources/nt-host/patches/99y_cps_clock.json',
    'Resources/nt-host/patches/99y_keyboard_detach.json',
    'Resources/nt-host/patches/99y_mesh_check.json',
    'Resources/nt-host/patches/99y_profile_controls.json',
    'Resources/nt-host/patches/99y_ps_confirm.json',
    'Resources/nt-host/patches/99y_ps_toggle.json',
    'Resources/nt-host/patches/99y_record_offset.json',
    'Resources/nt-host/patches/99y_shader_guard.json',
    'Resources/nt-host/patches/99y_shader_scan.json',
    'Resources/nt-host/patches/99y_sm86_xlate.json',
    'Resources/nt-host/patches/99y_sparse_retry.json',
    'Resources/nt-host/patches/99y_text_pad.json',
    'Resources/nt-host/patches/99y_thread_core.json',
    'Resources/nt-host/patches/99y_user_maps.json',
    'Resources/nt-host/patches/99y_vertex_guard.json',
    'Resources/nt-host/patches/99y_view_slices.json',
    'Resources/nt-host/patches/99y_views.json',
    'Resources/nt-host/patches/99y_vk_subpass.json',
    'Resources/nt-host/patches/99y_zero_copies.json',
)
REQUIRED = (
    'MacOS/NativeTactics',
    'Info.plist',
    'Resources/nt-host/UPSTREAM_PIN',
    'Resources/nt-host/apply_nt_host.py',
    'Resources/nt-host/include/dmsh_xlate',
    'Resources/Localizable.xcstrings',
) + REQUIRED_99Y


def reviewed_engine():
    # Read the same author-side approval as engine_kit.py. The app being checked
    # must never be able to supply its own expected digest.
    if LOCK.is_symlink() or not LOCK.is_file():
        raise ValueError('missing engine lock')
    expected = json.loads(LOCK.read_bytes())
    if not isinstance(expected, dict):
        raise ValueError('invalid engine lock')
    for key, length in [('upstream', 40), ('translatorSHA256', 64)]:
        value = expected.get(key)
        if not isinstance(value, str) or not re.fullmatch('[a-f0-9]{%d}' % length, value):
            raise ValueError('invalid engine lock field ' + key)
    return expected['upstream'].encode('ascii'), expected['translatorSHA256']


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', value):
        raise ValueError('invalid macOS version')
    return tuple(map(int, (value.split('.') + ['0', '0'])[:3]))


def deployment_targets(binary):
    def run(*args):
        return subprocess.check_output(['/usr/bin/xcrun', *args], text=True,
                                       stderr=subprocess.PIPE, timeout=30)
    arches = run('lipo', '-archs', str(binary)).split()
    if not arches or len(arches) != len(set(arches)):
        raise ValueError('missing or duplicate architecture')
    result = {}
    for arch in arches:
        info = run('vtool', '-arch', arch, '-show-build', str(binary))
        if re.findall(r'(?m)^\s*platform\s+(\S+)', info) != ['MACOS']:
            raise ValueError('missing macOS load command')
        minimum, = re.findall(r'(?m)^\s*minos\s+(\S+)', info)
        result[arch] = minimum
    return result


def target_issues(root):
    try:
        plist = plistlib.loads((root / 'Contents/Info.plist').read_bytes())
        if not isinstance(plist, dict) or plist.get('CFBundleExecutable') != 'NativeTactics':
            raise ValueError('wrong executable')
        minimum = plist['LSMinimumSystemVersion']
        version(minimum)
        overrides = plist.get('LSMinimumSystemVersionByArchitecture', {})
        if not isinstance(overrides, dict):
            raise ValueError('invalid architecture map')
        main = deployment_targets(root / 'Contents/MacOS/NativeTactics')
        tool = deployment_targets(root / XLATE)
        for arch, target in main.items():
            floor = overrides.get(arch, minimum)
            if arch not in tool:
                yield f'shader translator missing architecture {arch}'
                continue
            for name, actual in [('NativeTactics', target), ('dmsh_xlate', tool[arch])]:
                if version(floor) < version(actual):
                    yield f'LSMinimumSystemVersion {floor} below {name} {arch} minimum {actual}'
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError):
        yield 'cannot verify deployment target for launcher and shader translator'


def audit(root):
    root = Path(root).resolve(strict=True)
    try:
        revision, translator = reviewed_engine()
    except (OSError, ValueError):
        yield 'missing or malformed approval: engine_kit_lock.json'
        return
    for name in REQUIRED:
        f = root / 'Contents' / name
        if not f.is_file() or not f.stat().st_size:
            yield 'missing required file: ' + name
    if not any((root / 'Contents/Resources/nt-host/patches').glob('*.json')):
        yield 'missing host patches'
    for f in root.rglob('*'):
        rel = f.relative_to(root).as_posix()
        sparkle = rel.startswith('Contents/Frameworks/Sparkle.framework/')
        if f.is_symlink():
            try:
                if sparkle and not os.path.isabs(os.readlink(f)):
                    f.resolve(strict=True).relative_to(root / 'Contents/Frameworks/Sparkle.framework')
                    continue
            except (ValueError, RuntimeError, OSError):
                pass
            yield 'unexpected link: ' + rel
            continue
        st = f.stat()
        if stat.S_ISDIR(st.st_mode):
            continue
        if not stat.S_ISREG(st.st_mode):
            yield 'special file: ' + rel
            continue
        if (f.suffix.lower() in GAME_DATA or f.name.lower() in
                {'romfs.img', 'exefs.img', 'literals.bin', 'prod.keys', 'title.keys', '.env', 'main.npdm'}
                or f.suffix.lower() == '.bin' and '/glyph-sets/extra/' not in rel):
            yield 'private data or game file: ' + rel
            continue
        if st.st_size > BIG.get(rel, 16 if sparkle else 4) * 1024**2:
            yield 'unexpected file size: ' + rel
            continue
        data = f.read_bytes()
        if rel == PIN and data not in (revision, revision + b'\n'):
            yield 'unexpected engine revision: ' + rel
        if rel == XLATE and (not (st.st_mode & stat.S_IXUSR) or hashlib.sha256(data).hexdigest() != translator):
            yield 'unexpected shader translator: ' + rel
        if any(m[0] not in FIXTURES or rel != 'Contents/MacOS/NativeTactics'
               for m in PRIVATE.finditer(data)):
            yield 'absolute home path inside ' + rel
    targets = [root / name for name in ('Contents/Info.plist', 'Contents/MacOS/NativeTactics', XLATE)]
    if all(p.is_file() and p.resolve() == p for p in targets):
        yield from target_issues(root)


if __name__ == '__main__':
    problems = list(audit(sys.argv[1]))
    for issue in problems:
        print('check_payload: ' + issue, file=sys.stderr)
    sys.exit(bool(problems))
