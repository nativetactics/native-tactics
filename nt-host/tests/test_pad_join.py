"""Compile the controller assignment/input path and sample its actual guest HID."""
import argparse
import hashlib
import pathlib
import runpy
import subprocess
import tempfile

Path = pathlib.Path
here = Path(__file__).resolve().parent
tests = here
cli = argparse.ArgumentParser(description=__doc__)
cli.add_argument('tree', type=Path)
cli.add_argument('--front', type=Path)
opts = cli.parse_args()
host = opts.tree.resolve()/'dm/host'
front = opts.front or host/'front_mac.m'
src = front.read_text()
print('front_mac.m SHA256', hashlib.sha256(front.read_bytes()).hexdigest(), flush=True)
helper = runpy.run_path(str(tests/'test_text_dialog.py'))
between, function = helper['between'], helper['function']
code = ''.join(function(src, name) for name in ('nt_rdr_prompts_is_sony','pad_join','pad_set'))
code += helper['HID_OBSERVER']
code += between(src, '// Opt in per launch.', helper['GC_HANDLER'])
code += helper['gc_callback'](src)
code += function(src, 'pads_changed')
# Keep the real startup config reads and parser. No keyboard hardware, window,
# notification subscriptions or controller transports in this process.
code += between(src, 'static void pads_start(void) {', '    e = getenv("DM_KBD_PLAYER");')
code += between(src, '    e = getenv("DM_PAD_PRESS_TO_JOIN");', '    if (g_in.gc_bg)')
code += '    pads_changed(nil);\n}\n'
reassign = function(src, 'pads_reassign')
hold = between(reassign[reassign.index('pad_slots_reset(&g_slots)'):],
               '    for (GCController *c in GCController.controllers)',
               '    for (hid_pad *d = g_hidpads;')
assert 'pad_slot_hold_until_release' in hold and 'pad_gc_buttons(' in hold
code += 'static void keep_held(void) {\n'+hold+'}\n'
code = code.replace('GCController.controllers', 'fakeControllers')
for term in ('GCController.', '[GCController ', 'NSCursor','NSWindow.shared','[NSApp activate','UserDefaults','IOHIDDevice',' runModal]'):
    assert term not in code, term
with tempfile.TemporaryDirectory(prefix="nt-join-") as folder:
    tmp = Path(folder)
    env = dict(PATH='/usr/bin:/bin',HOME=str(tmp),CFFIXED_USER_HOME=str(tmp),TMPDIR=str(tmp),CLANG_MODULE_CACHE_PATH=str(tmp/'modules'))
    (tmp/'join.m').write_text((here/'pad_join.m.in').read_text())
    (tmp/'routes.h').write_text(code)
    replay = (tests/'test_pad_replay.c').read_text().split('static void check_order(')[0]
    (tmp/'readout.c').write_text(replay+'''void setup_hid(void) {
    g_mode=1;
    ids((uint32_t[]){0,1,2,3},4);
    h_hid_SetStyles(STYLE_JOYLEFT | STYLE_JOYRIGHT | STYLE_JOYDUAL | STYLE_FULLKEY);
}
uint64_t sample_buttons(int p) { return buttons_of(p,STYLE_FULLKEY); }
''')
    game = '010085500130A000'
    cc = ['clang','-O1','-Wall','-Wno-unused-variable','-Wno-unused-function','-fsanitize=address,undefined','-fno-sanitize-recover=all',
          '-I', host, '-I', host/'gen'/game, '-I', host.parent/'games'/game, '-I', tmp]
    def run(*cmd, check=True):
        return subprocess.run(cmd, check=check, cwd=tmp, env=env, timeout=90)
    for source in (tmp/'readout.c',host/'hle_haptics.c',host/'hle_bigstack.c'):
        run(*cc, '-c',source,'-o',tmp/(source.name+'.o'))
    run(*cc,'-fobjc-arc',tmp/'join.m',*tmp.glob('*.o'),'-framework','AppKit','-framework','GameController','-framework','IOKit','-o',tmp/'host')
    raise SystemExit(run(tmp/'host', check=False).returncode)
