"""Run production on_key with real keyboard maps, HID state and XCOM queue. No window."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def function(s, signature):
    i = s.index(signature)
    return s[i:s.index('\n}', i)+2]


def run(front, headers):
    source = front.read_text()
    loader = (headers/'nt_xcom_mouse_host.inc').read_text()
    functions = [function(loader, sig) for sig in ('bool nt_xcom_mouse_enabled(void) {',
                                                    'void nt_xcom_mouse_feed(', 'void nt_xcom_mouse_feed_key(')]
    functions += [function(source, sig) for sig in ('static int nt_key_bit_default(',
                  'static int nt_mario_key_bit(', 'static void nt_sw2_jmouse_release(void) {',
                  'static void nt_sb_kbm_release(void) {')]
    if 'static bool nt_game_keyboard_event(' in source:
        functions.append(function(source, 'static bool nt_game_keyboard_event('))
    functions.append(function(source, 'static void on_key(NSEvent *e, int down) {'))
    # Exercise the actual controller prompt entry even when the game window keeps focus.
    prompt = function(source, 'int front_ctrl_support(int min, int max) {')
    entry = prompt.split('dispatch_async(dispatch_get_main_queue(), ^{', 1)[1].split('if (g_mouse_down)', 1)[0]
    assert 'kbd_reset();' in entry and 'kbd_hid_release();' in entry
    functions.append('static void prompt_open(void){' + entry + 'g_cp.phase=CP_OPEN; }')
    functions.append(function(loader, 'static void nt_xcom_release_all('))
    tick = function(loader, 'static void nt_xcom_viewport_tick(')
    branch = tick[tick.index('if (s.kind == NT_XCOM_EV_RESET)'):tick.index('/* An up received after cancellation')]
    assert 'nt_xcom_release_all(' in branch and 'continue;' in branch
    functions.append('''static void consume_reset(void){
        NtXcomKeyFn send_key=record_release;
        const uintptr_t *client=NULL; const void *viewport=NULL;
        uint64_t lmb=256, rmb=257, mmb=258;
        for (size_t i=0;i<g_xcom_queue.count;i++){
            const NtXcomSample s=g_xcom_queue.items[i];
    '''+branch+''' } g_xcom_queue.count=0; }''')
    fixture = Path(__file__).with_suffix('.m.in').read_text()
    with tempfile.TemporaryDirectory(prefix='nt-keys-') as name:
        d = Path(name)
        (d/'keys.m').write_text(fixture.replace('/*METHODS*/', '\n'.join(functions)))
        env = dict(PATH='/usr/bin:/bin', HOME=name, CFFIXED_USER_HOME=name,
                   TMPDIR=name+'/', CLANG_MODULE_CACHE_PATH=str(d/'modules'))
        if os.getenv('DEVELOPER_DIR'):
            env['DEVELOPER_DIR'] = os.getenv('DEVELOPER_DIR')
        subprocess.run(['clang','-std=gnu11','-fobjc-arc','-fsanitize=address,undefined',
                        '-fno-sanitize-recover=all','-I',headers,'-I',front.parent,
                        'keys.m','-framework','Foundation','-o','keys'],
                       env=env,cwd=d,check=True,timeout=90)
        return subprocess.run([d/'keys'],env=env,cwd=d,timeout=15).returncode


if __name__ == '__main__':
    a = argparse.ArgumentParser(description=__doc__)
    a.add_argument('front_mac', type=Path)
    a.add_argument('--headers', type=Path)
    args = a.parse_args()
    raise SystemExit(run(args.front_mac.resolve(), (args.headers or args.front_mac.parent).resolve()))
