"""macOS only. python3 -IB test_text_dialog.py /path/to/overlaid/tree

Compile the staged host's controller and text-entry paths in isolation. No
hardware, game, live controller enumeration, visible UI or foreground app.
"""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def between(text, begin, end):
    start = text.index(begin)
    return text[start:text.index(end, start + len(begin))]


def function(text, name):
    declaration = re.search(r'^static [^\n;{]+\b' + name + r'\([^;\n]*?\) \{', text, re.M)
    if not declaration:
        raise ValueError(f'Missing function {name}')
    return text[declaration.start():text.index('\n}', declaration.end()) + 2] + '\n'


def replace_one(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f'Expected exactly one occurrence of {before!r}')
    return text.replace(before, after)


GC_HANDLER = 'static GCExtendedGamepadValueChangedHandler const pad_gc_value_changed = ^'


def gc_callback(text):
    # Keep the real GameController block. Only the raw HID observer is replaced:
    # no physical device, IOKit subscription or live controller enumeration.
    handler = between(text, GC_HANDLER, '\n};') + '\n};\n'
    if handler.count('pad_read(g);') != 1:
        raise ValueError('Check GameController callback forwarding')
    return handler


HID_OBSERVER = '''static unsigned hid_observations;
static __weak GCController *last_observed;
static void hidpad_gc_event(GCController *c) {
    if (!NSThread.isMainThread) {
        fprintf(stderr, "HID observer received a background callback\\n");
        _Exit(90);
    }
    assert(c && c.extendedGamepad.valueChangedHandler);
    last_observed = c;
    ++hid_observations;
}
'''


def routes(text):
    # Keep the actual valueChangedHandler, main-thread delivery, input guards,
    # button mapping, modal transition and acknowledgement logic.
    route = function(text, 'nt_rdr_prompts_is_sony') + function(text, 'pad_join')
    route += between(text, '// Opt in per launch.', 'static void pad_read(GCExtendedGamepad *g) {')
    route += HID_OBSERVER + function(text, 'pad_set') + function(text, 'pad_read')
    route += gc_callback(text) + function(text, 'pads_changed')
    # No HID / Bluetooth transports. Keep GameController release and resume.
    for name in ('pads_release', 'pads_reread'):
        route += between(text, 'static void ' + name + '(void) {', '    for (hid_pad *d') + '}\n'
    for name in ('input_apply', 'input_sync', 'input_modal_begin', 'input_modal_end'):
        route += function(text, name)
    route += between(text, 'int front_text_input(const char *title,', '// Error applet dialog')

    for a, b in [('GCController.controllers', 'localSnapshots'),
                 ('GCController.shouldMonitorBackgroundEvents', 'localGCBackground'),
                 ('[NSCursor setHiddenUntilMouseMoves:NO];', ''),
                 ('NSApp.isActive', 'simActive'), ('NSApp.keyWindow', 'simKey'),
                 ('previousWindow.visible', 'simVisible')]:
        route = route.replace(a, b)
    # Transfer the NSAlert content to a protected panel. AppKit still owns
    # modalWindow, runModalForWindow, stopModalWithCode and firstResponder.
    route = replace_one(route, 'nt_text_window = a.window;', 'nt_text_window = shield(a);')
    route = replace_one(route, '[a runModal]', 'present(a)')
    # Count only SDK callbacks. A direct pad_read during mapping is not an event.
    start = GC_HANDLER + '(GCExtendedGamepad *g, GCControllerElement *el) {'
    route = replace_one(route, start, start + '\n    if (!NSThread.isMainThread) recordCallback(g);')
    for required in ('NSApp.modalWindow == nt_text_window', '[NSApp stopModalWithCode:ok ?',
                     'previousWindow makeFirstResponder:previousResponder'):
        if required not in route:
            raise ValueError(f'Check changed production route {required!r}')
    for forbidden in ('GCController.', '[GCController ', 'NSCursor', ' runModal]', 'makeKeyAndOrderFront',
                      'orderFront', 'activateIgnoringOtherApps', 'UserDefaults', 'IOHIDDevice'):
        if forbidden in route:
            raise ValueError(f'Unexpected host side effect {forbidden!r}')
    return route


def run(tree, replay, work):
    host = tree / 'dm/host'
    route = routes((host / 'front_mac.m').read_text())
    template = (HERE / 'text_dialog_fixture.m.in').read_text()
    # Share the HID fixture and applet stubs from the existing replay test.
    common = replay.read_text().split('static void check_order(void) {')
    if len(common) != 2:
        raise ValueError('Check replay fixture boundaries')
    (work / 'readout.c').write_text(common[0] + r'''
void setup_hid(void) {
    g_mode = 1;
    ids((uint32_t[]){0,1,2,3}, 4);
    h_hid_SetStyles(STYLE_JOYLEFT | STYLE_JOYRIGHT | STYLE_JOYDUAL | STYLE_FULLKEY);
}
uint64_t sample_buttons(int p) { return buttons_of(p, STYLE_FULLKEY); }
''')
    env = dict(PATH='/usr/bin:/bin', HOME=str(work), CFFIXED_USER_HOME=str(work),
               TMPDIR=str(work), CLANG_MODULE_CACHE_PATH=str(work / 'modules'))
    if os.environ.get('DEVELOPER_DIR'):
        env['DEVELOPER_DIR'] = os.environ['DEVELOPER_DIR']
    game = '010085500130A000'
    cc = ['clang', '-O1', '-Wall', '-Wno-unused-function', '-Wno-unused-variable',
          '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
          '-I', host, '-I', host / 'gen' / game, '-I', tree / 'dm/games' / game]
    objects = []
    for source in (work / 'readout.c', host / 'hle_haptics.c', host / 'hle_bigstack.c'):
        obj = work / (source.name + '.o')
        subprocess.run(cc + ['-c', source, '-o', obj], cwd=work, env=env, check=True, timeout=90)
        objects.append(obj)
    for negative in (True, False):
        variant = route
        if negative:
            # Drop protection only once the panel closes, causing the
            # still-held acknowledgement to reappear during pads_reread.
            variant = replace_one(route, 'if ([nt_text_held containsObject:c]) return YES;',
                                  'if ([nt_text_held containsObject:c]) return nt_text_window != nil;')
        (work / 'dialog.m').write_text(replace_one(template, '/*ROUTES*/', variant))
        subprocess.run(cc + ['-fobjc-arc', f'-DNEGATIVE={int(negative)}', 'dialog.m', *objects,
                             '-framework', 'AppKit', '-framework', 'GameController', '-framework', 'IOKit',
                             '-o', 'dialog'], cwd=work, env=env, check=True, timeout=90)
        subprocess.run([work / 'dialog'], cwd=work, env=env, check=True, timeout=20)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tree', type=Path)
    parser.add_argument('--replay', type=Path, default=HERE / 'test_pad_replay.c')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nt-dialog-') as scratch:
        run(args.tree.resolve(), args.replay.resolve(), Path(scratch))
