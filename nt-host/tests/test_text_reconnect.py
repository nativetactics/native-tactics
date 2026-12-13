"""macOS only. Pass the staged host tree. Reconnect P1 with a text button held while P2 stays active."""
import argparse
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
TESTS = HERE


def check(tree, front, work):
    host = tree / 'dm/host'
    helper = runpy.run_path(str(TESTS/'test_text_dialog.py'))
    route = helper['routes'](front.read_text())
    template = (TESTS/'text_dialog_fixture.m.in').read_text()
    # Reuse the production test's shielded NSApplication, AppKit loop, callback
    # delivery and guards. Replace only the test scenarios in main.
    prefix, _ = template.split('    for(cycles=0;cycles<10;cycles++)@autoreleasepool{')
    prefix = helper['replace_one'](prefix, 'localSnapshots=@[pad];pads_changed(nil);', '''
    GCController *peer=[GCController controllerWithExtendedGamepad];
    GCController *peerWriter=[GCController controllerWithExtendedGamepad];
    assert(peer.isSnapshot && peerWriter.isSnapshot && peer!=pad);
    peer.handlerQueue=callbackQueue;
    localSnapshots=@[pad,peer];pads_changed(nil);
    assert(g_held[0]==pad && g_held[1]==peer && peer.extendedGamepad.valueChangedHandler);''')
    # A previous detached controller may still be alive. Its weak table
    # entry says nothing about the identity which closed this modal.
    prefix = helper['replace_one'](prefix, 'cycles>=4 || nt_text_held.count==1',
                                   'cycles>=4 || [nt_text_held containsObject:pad]')
    prefix = helper['replace_one'](prefix, 'system snapshots=%d', 'connected snapshots=%d')
    prefix = helper['replace_one'](prefix,'/*ROUTES*/',route)
    (work / 'dialog.m').write_text(prefix + (HERE/'text_reconnect.m.in').read_text())
    common, _ = (TESTS/'test_pad_replay.c').read_text().split('static void check_order(void) {')
    (work/'readout.c').write_text(common + '''
void setup_hid(void) {
    g_mode = 1;
    ids((uint32_t[]){0,1,2,3}, 4);
    h_hid_SetStyles(STYLE_JOYLEFT | STYLE_JOYRIGHT | STYLE_JOYDUAL | STYLE_FULLKEY);
}
uint64_t sample_buttons(int p) { return buttons_of(p, STYLE_FULLKEY); }
''')
    env = dict(PATH='/usr/bin:/bin', HOME=str(work), CFFIXED_USER_HOME=str(work),
               TMPDIR=str(work), CLANG_MODULE_CACHE_PATH=str(work/'modules'))
    if os.environ.get('DEVELOPER_DIR'):
        env['DEVELOPER_DIR'] = os.environ['DEVELOPER_DIR']
    game = '010085500130A000'
    cc = ['clang', '-O1', '-Wall', '-Wno-unused-function', '-Wno-unused-variable',
          '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
          '-I', host, '-I', host/'gen'/game, '-I', tree/'dm/games'/game]
    objects = []
    for source in (work/'readout.c', host/'hle_haptics.c', host/'hle_bigstack.c'):
        obj = work/(source.name + '.o')
        subprocess.run(cc + ['-c', source, '-o', obj], cwd=work, env=env, check=True, timeout=90)
        objects.append(obj)
    subprocess.run(cc + ['-fobjc-arc', 'dialog.m', *objects,
                         '-framework', 'AppKit', '-framework', 'GameController', '-framework', 'IOKit',
                         '-o', 'dialog'], cwd=work, env=env, check=True, timeout=90)
    return subprocess.run([work/'dialog'], cwd=work, env=env, timeout=20).returncode


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tree',type=Path)
    parser.add_argument('--front',type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nt-reconnect-') as scratch:
        raise SystemExit(check(args.tree.resolve(), args.front or args.tree/'dm/host/front_mac.m', Path(scratch)))
