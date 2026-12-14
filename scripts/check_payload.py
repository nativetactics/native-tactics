"""Audit the assembled app, including generated files, before signing."""
import hashlib
import os
from pathlib import Path
import re
import stat
import sys

# Synthetic paths intentionally built into diagnostic redaction tests.
FIXTURES = {b'/Users/alice/foo', b'/Users/alice/prod.keys', b'/Users/alice/game',
            b'/Users/bob/app', b'/Users/test/Applications/Mario.app', b'/Users/foreign/Downloads/Game.app'}
PRIVATE = re.compile(rb'/(?:Users|home)/[\w.\x80-\xff-][^/\x00\r\n]{0,254}/[^\s"\x00\x27]*')
GAME_DATA = {'.nsp', '.nsz', '.xci', '.xcz', '.nup', '.nca', '.nro', '.nso', '.romfs',
             '.npdm', '.nacp', '.keys', '.ipsw', '.tfc', '.upk', '.sav', '.dmg', '.iso'}
XLATE = 'Contents/Resources/nt-host/include/dmsh_xlate'
XLATE_SHA256 = '927e83314690508c2c3bbff03484c4de0c92ee1d9ffa22ee785778f2309bdee1'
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


def audit(root):
    root = Path(root).resolve(strict=True)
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
        if rel == XLATE and (not (st.st_mode & stat.S_IXUSR) or hashlib.sha256(data).hexdigest() != XLATE_SHA256):
            yield 'unexpected shader translator: ' + rel
        if any(m[0] not in FIXTURES or rel != 'Contents/MacOS/NativeTactics'
               for m in PRIVATE.finditer(data)):
            yield 'absolute home path inside ' + rel


if __name__ == '__main__':
    problems = list(audit(sys.argv[1]))
    for issue in problems:
        print('check_payload: ' + issue, file=sys.stderr)
    sys.exit(bool(problems))
