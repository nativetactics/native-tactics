"""Exercise the macOS numeric Enter / P2 focus path with in-process keyboard fixtures.
Run against an overlaid engine tree after building the LEGO City host.
No window, physical input or access to user settings is required.
"""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE=Path(__file__).resolve().parent
GAME="010085500130A000"

def part(s,a,b):
    st=s.index(a)
    return s[st:s.index(b,st+len(a))]
def func(s,f):
    m=re.search(r'^static [^\n;{]+\b'+f+r'\([^;\n]*?\) \{',s,re.M)
    assert m,f
    line=s[m.start():s.index('\n',m.end())]
    return line+'\n' if '}' in line and not line.endswith('{') else s[m.start():s.index('\n}',m.end())+2]+'\n'
def render(f):
    methods="static void push(void){int32_t lx,ly,rx,ry;"
    methods+=part(f,'    key_state_sticks(g_key_state.held','    if (g_w || g_a || g_s || g_d)')
    methods+="    uint64_t buttons = btn;\n"+part(f,'    if (g_kbd_sep) {','static NtHidKbmState g_nt_hid_kbm;')
    methods+=part(f,'static int kbd_next_slot(void) {','// AppKit validates the menu')
    methods+=part(f,'static void pads_start(void) {','    LOG("front end: %s", g_merge')+'}\n'
    methods+=''.join(func(f,k) for k in ('nt_lego_shared_publish','nt_lego_shared_reset','nt_lego_shared_key','fn_shortcut'))
    methods+=part(f,'static void on_key(NSEvent *e, int down) {','    if (nier_kbd) {')+'    abort();\n}\n'
    methods+='static NSEvent *localKey(NSEvent *e, NSWindow *win){\n'+part(f,'            if (e.window != win) return e;   // Only swallow','        }];')+'}\n'
    methods+='static void kbd_reset(void) { nt_lego_shared_reset(); key_state_clear(&g_key_state); push(); }\n'
    methods+=func(f,'kbd_release')+func(f,'input_apply')+func(f,'input_sync')
    methods=methods.replace('GCController.shouldMonitorBackgroundEvents','mockMonitor')
    assert all(x not in methods for x in ['GCController.', 'NSApp.', 'IOHIDDevice', 'NSCursor'])
    return (HERE/'keyboard_focus.m.in').read_text().replace('/*METHODS*/',methods)

def glue():
    replay=(HERE/'test_pad_replay.c').read_text().split('static void check_order(void) {')[0]
    return replay+("""
void setup_hid(void){g_mode=1;ids((uint32_t[]){0,1,2,3},4);h_hid_SetStyles(STYLE_JOYLEFT|STYLE_JOYRIGHT|STYLE_JOYDUAL|STYLE_FULLKEY);}
uint64_t sample_buttons(int p){return buttons_of(p,STYLE_FULLKEY);}
uint64_t pending(int p){return atomic_load(&g_pad_latch[p]);}
uint64_t now_held(int p){return atomic_load(&g_pad_btn[p]);}
""")

def run(tree):
    host=tree.resolve()/'dm/host'
    with tempfile.TemporaryDirectory(prefix='nt-key-focus-') as name:
        work=Path(name).resolve()
        source=(host/'front_mac.m').read_text()
        (work/'test.m').write_text(render(source))
        (work/'read.c').write_text(glue())
        env=dict(HOME=str(work), CFFIXED_USER_HOME=str(work), TMPDIR=str(work)+'/',
                 PATH='/usr/bin:/bin', CLANG_MODULE_CACHE_PATH=str(work/'modules'))
        if os.getenv('DEVELOPER_DIR'):
            env['DEVELOPER_DIR']=os.environ['DEVELOPER_DIR']
        opts=['-O1','-fsanitize=address,undefined','-fno-sanitize-recover=all',
              '-I'+str(host),'-I'+str(host/'gen'/GAME),'-I'+str(host.parent/'games'/GAME)]
        subprocess.run(['clang',*opts,'-fobjc-arc','test.m','read.c',host/'hle_haptics.c',
                        host/'hle_bigstack.c','-framework','AppKit','-framework','Carbon',
                        '-framework','IOKit','-o','test'],env=env,cwd=work,check=True)
        for mode in ('split','each','separate'):
            for bg in ('0','1'):
                for key in (('',) if mode=='separate' else ('','Plus=76')):
                    cfg=dict(env,DM_LEGO_PC_KEYS='1',DM_PAD_BACKGROUND=bg,DM_LEGO_KEYMAP_P2=key,
                             DM_KBD_PLAYER=mode,DM_KEYMAP='Plus=76' if mode=='separate' else '')
                    subprocess.run([work/'test'],env=cfg,cwd=work,check=True,timeout=15)
        print('PASS 10 focus changes, held and tapped keys, HID rejoin and unrelated slot')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tree',type=Path)
    run(parser.parse_args().tree)
