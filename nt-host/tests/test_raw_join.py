"""Run the raw press-to-join checks against an overlaid host. No device I/O.

Use python3 -IB test_raw_join.py /path/to/tree [--front path/to/front_mac.m].
The C harness supplies synthetic decoded reports. Route ownership, remapping,
button decoding, slot bookkeeping and haptic routing come from the host.
"""
import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile


def between(src, start, end):
    i = src.index(start)
    return src[i:src.index(end, i + len(start))]


def function(src, name):
    head = re.search(r'^static [^;{\n]*\b' + name + r'\([^;\n]*?\) \{', src, re.M)
    if not head:
        raise ValueError(f'No function {name}')
    i = head.start()
    # Functions selected here contain no braces inside literals or comments.
    depth = 1
    for j in range(head.end(), len(src)):
        depth += (src[j] == '{') - (src[j] == '}')
        if not depth:
            return src[i:j+1] + '\n'
    raise ValueError(f'Incomplete {name}')


def routes(host, src):
    raw = (host/'pad_hid_mac.h').read_text()
    code = ''.join(function(raw, n) for n in ('hidpad_is_pro', 'hidpad_pro_active', 'hidpad_full', 'hidpad_rumbles'))
    code += function((host/'pad_jc1_mac.h').read_text(), 'jc1_pad_state')
    # Preserve the input-to-output transform without UI activity, hints or screen timers.
    send = function(src, 'pad_set')
    code += between(send, 'static void pad_set(', '    const int32_t dead') + send[send.index('    dm_pad_set_player('):]
    for name in ('pad_join', 'merge_rumble_to', 'hidpad_first_press', 'hidpad_player',
                 'hidpad_show_player', 'hidpad_read', 'hidpad_attach', 'gippad_read', 'gippad_attach',
                 'jc1pad_player', 'jc1pad_read', 'jc1pad_attach'):
        code += function(src, name)
    # Keep the actual reset, pending button filters and mode change. Only raw
    # devices exist in this isolated test, no keyboard/GC/Switch 2 or GUI.
    reset = function(src, 'pads_reassign')
    code += between(reset, 'static void pads_reassign(void) {', '    nt_lego_shared_reset();')
    code += between(reset, '    pad_slots_reset(', '    if (g_lego_shared_keyboard)')
    holds = reset[reset.index('    for (GCController *c'):]
    code += between(holds, '    for (hid_pad *d', '    for (s2_pad *d')
    code += between(holds, '    for (jc1_pad *d', '    if (g_kbd_own)')
    code += between(holds, '    g_press_to_join = 1;', '    for (jc1_pad *d = g_jc1_pads; d; d = d->next) jc1_pad_sync(d);') + '}\n'
    if any(t in code for t in ('GCController', 'IOHID', 'NSApp', 'UserDefaults')):
        raise ValueError('The selected routes must remain isolated')
    return code


HARNESS = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include "input_map.h"
#include "pad_slots.h"
#include "pad_hid.h"
#include "pad_ds3.h"
#include "pad_gip.h"
#include "pad_jc1.h"

typedef struct hid_pad {
    struct hid_pad *next;
    const char *name;
    int twin, virtual_hid, vid, pid, full, steam, ds3, proto, talks, nin, sink;
    pad_ds3 ds;
    pad_hid st;
    uint64_t pro_m;
    int32_t pro_s[4];
} hid_pad;
typedef struct gip_pad {struct gip_pad *next; const char *name; pad_gip st;} gip_pad;
typedef struct {int have; uint64_t buttons; int32_t st[2];} jc1_dev;
typedef struct jc1_pad {struct jc1_pad *next; const char *name; jc1_dev *side[2];} jc1_pad;
static hid_pad *g_hidpads;
static gip_pad *g_gippads;
static jc1_pad *g_jc1_pads;
static pad_slots g_slots;
static pad_map g_padmap;
static int g_merge, g_press_to_join, g_press_to_join_env;
static struct { int pad_on; } g_in = {1};
#define hq_blocks_input(...) 0
#define hq_poll() ((void)0)
#define cp_poll() ((void)0,0)
#define LOG(...) ((void)0)
#define npad_name(p,nb,n) ((void)nb)
#define hidpad_lights(...) ((void)0)

typedef void (*sink_t)(const dm_haptic_state *);
static sink_t g_merge_sink, recorded_sink;
static unsigned sink_calls;
static void previous(const dm_haptic_state *s){abort();}
static void dm_hidpad_rumble(const dm_haptic_state *s){abort();}
static void dm_jc1_rumble(const dm_haptic_state *s){abort();}
static void dm_haptics_apple_set_sink(int p, sink_t sink){
    assert(p==0); recorded_sink=sink; sink_calls++;
}
static uint64_t sent;
static uint32_t advertised;
void dm_pad_players(uint32_t mask){advertised=mask;}
void dm_pad_set_player(int p,uint64_t m,int32_t x,int32_t y,int32_t z,int32_t w){
    assert(p==0 && !x && !y && !z && !w);
    sent=m;
}
/*ROUTES*/

enum {HID, PRO, GIP, PAIR, RIGHT, DS3, PRO_FALLBACK, PRO_TWIN, VIRTUAL_HID, CASES};
static const char *names[]={"HID-elements","HID-full","GIP","JC1-pair","JC1-right",
    "DS3-USB","Pro-silent-GC","Pro-twin","virtual-elements"};
static int kind;
static bool automatic(void){return kind==GIP || kind==PRO_FALLBACK || kind==PRO_TWIN || kind==VIRTUAL_HID;}
static bool is_raw(void){return kind==HID || kind==PRO || kind>=DS3;}
static hid_pad h;
static gip_pad g;
static jc1_pad j;
static jc1_dev left,right;
static void *owner;

static void start(int press,int merge){
    pad_slots_reset(&g_slots);
    g_merge=merge;
    g_press_to_join=g_press_to_join_env=press;
    sent=advertised=0;
    recorded_sink=g_merge_sink=previous; sink_calls=0;
    g_hidpads=NULL; g_gippads=NULL; g_jc1_pads=NULL;
    if(is_raw()){
        h=(hid_pad){.name=names[kind],.full=kind==PRO};
        if(kind==HID || kind==PRO){h.proto=h.talks=1; h.nin=PAD_NIN_RUMBLE;}
        if(kind==PRO_FALLBACK || kind==PRO_TWIN){
            h.vid=0x057e; h.pid=0x2009; h.twin=kind==PRO_TWIN;
        }
        h.virtual_hid=kind==PRO_FALLBACK || kind==VIRTUAL_HID;
        if(kind==DS3){h.vid=PAD_DS3_VID; h.pid=PAD_DS3_PID; h.ds3=pad_ds3_is(h.vid,h.pid);}
        assert(hidpad_pro_active(&h)==(kind==PRO_TWIN || kind==PRO_FALLBACK));
        pad_hid_init(&h.st,NULL,PAD_HID_NINTENDO);
        owner=g_hidpads=&h; hidpad_attach(&h);
    }else if(kind==GIP){
        g=(gip_pad){.name="GIP"};
        owner=g_gippads=&g;gippad_attach(&g);
    }else{
        left=right=(jc1_dev){.have=1};
        j=(jc1_pad){.name="JC1",.side={kind==PAIR?&left:NULL,&right}};
        owner=g_jc1_pads=&j;jc1pad_attach(&j);
    }
    assert(!sent && !sink_calls);
}
#define A DM_BTN_A
#define B DM_BTN_B
#define X DM_BTN_X
// Each synthetic report must resolve to the requested pre-map mask.
static void report(uint64_t m){
    if(is_raw()){
        bool full=kind!=HID && kind!=VIRTUAL_HID;
        assert(hidpad_full(&h)==full);
        h.st.buttons=(m&A?2:0)|(m&B?1:0)|(m&X?8:0);
        assert(pad_hid_buttons(&h.st)==m);
        // Keep the inactive channel neutral to catch routing through the wrong reader.
        if(full) h.st.buttons=0;
        h.pro_m=full ? m : 0;
        if(kind==DS3){
            uint8_t bytes[PAD_DS3_REPORT_LEN]={PAD_DS3_REPORT};
            bytes[3]=(m&A?32:0)|(m&B?64:0)|(m&X?16:0);
            memset(bytes+6,128,4);
            pad_ds3_decode(&h.ds,bytes,sizeof bytes);
            assert(h.ds.heard && h.ds.buttons==m);
            h.pro_m=h.ds.buttons; memcpy(h.pro_s,h.ds.s,sizeof h.pro_s);
        }
        hidpad_read(&h);
    }else if(kind==GIP){
        uint8_t bytes[18]={GIP_CMD_INPUT,0,1,14,(m&A?32:0)|(m&B?16:0)|(m&X?128:0)};
        uint8_t ack[GIP_PACKET_MAX]; size_t len;
        pad_gip_decode(&g.st,bytes,sizeof bytes,ack,&len);
        assert(!len && g.st.buttons==m);gippad_read(&g);
    }else{
        uint8_t bytes[JC1_REPORT_LEN]={0x30};
        bytes[3]=kind==PAIR ? ((m&A?8:0)|(m&B?4:0)|(m&X?2:0)) : ((m&A?2:0)|(m&B?8:0)|(m&X?1:0));
        right.buttons=jc1_joy_buttons(bytes,1);
        uint64_t check;int32_t sticks[4];
        assert(jc1_pad_state(&j,&check,sticks) && check==m);
        jc1pad_read(&j);
    }
}
static int joined(void){return pad_slot_of(&g_slots,owner)==0 && pad_slot_mask(&g_slots)==1 && advertised==1;}
static int blocked(void){
    for(int i=0;i<sizeof g_slots.held/sizeof *g_slots.held;i++)if(g_slots.held[i]==owner)return 1;
    return 0;
}
static void reassign(void){
    sent=advertised=0;
    pads_reassign();
    assert(g_press_to_join && !pad_slot_mask(&g_slots));
}
static int join(int press){
    start(press,0);
    // GIP, twins and promoted HID profiles already own a seat in auto mode.
    int immediate=automatic() && !press;
    assert(joined()==immediate);
    report(A);assert(!sent);
    int ok=joined()==immediate;
    report(X|A);assert(joined() && sent==A);
    report(A);assert(!sent);report(0);
    report(B);assert(sent==B);report(0);assert(!sent);
    return ok;
}
static int holds(int noop,int masked){
    start(1,0);report(X);assert(joined() && sent==A);
    uint64_t rest=masked?A:0, state=rest|(noop?0:X);
    report(state);reassign();
    int ok=blocked()==!noop;
    report(state);ok&=!joined() && !sent;
    if(!noop){
        // Releasing X leaves either nothing or only the ignored A held.
        report(rest);ok&=!blocked() && !joined() && !sent;
    }
    report(rest|X);ok&=joined() && sent==A;
    report(0);assert(!sent);
    // A completely fresh input after neutral must always work.
    report(X);assert(joined() && sent==A);report(0);assert(!sent);
    return ok;
}
static int rumble(void){
    start(0,1);report(A);assert(!sent);
    int ok=!sink_calls && recorded_sink==previous && g_merge_sink==previous;
    report(A|X);assert(sent==A);
    sink_t want=(kind==HID || kind==PRO)?dm_hidpad_rumble:
                (kind==PAIR || kind==RIGHT)?dm_jc1_rumble:previous;
    assert(recorded_sink==want && g_merge_sink==want && sink_calls==(want!=previous));
    report(0);assert(!sent && recorded_sink==want && sink_calls==(want!=previous));
    return ok;
}
int main(void){
    setbuf(stdout,NULL);
    pad_map_default(&g_padmap);
    assert(!pad_map_parse(&g_padmap,"A=NONE,X=A"));
    int failures=0;
    for(kind=0;kind<CASES;kind++){
        int a=join(1),b=join(0),c=holds(1,1),d=holds(0,1),e=holds(0,0),f=rumble();
        int bad=6-a-b-c-d-e-f;failures+=bad;
        printf("%s %s press=%d auto=%d reassignMasked=%d releaseXKeepingA=%d releaseAll=%d merge=%d\n",
               bad?"FAIL":"PASS",names[kind],a,b,c,d,e,f);
    }
    printf("checks=%d failures=%d map=A=NONE,X=A\n",6*CASES,failures);
    return !!failures;
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tree', type=Path)
    parser.add_argument('--front', type=Path)
    a = parser.parse_args()
    host = a.tree.resolve()/'dm/host'
    source = (a.front or host/'front_mac.m').read_text()
    print('front_mac.m sha256', hashlib.sha256(source.encode()).hexdigest(), flush=True)
    program = HARNESS.replace('/*ROUTES*/', routes(host,source))
    with tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parent) as d:
        env = dict(PATH='/usr/bin:/bin', HOME=d, TMPDIR=d, CFFIXED_USER_HOME=d)
        subprocess.run(['clang','-x','c','-std=gnu11','-O1','-Wall','-Wno-unused-function',
                        '-fsanitize=address,undefined','-fno-sanitize-recover=all',
                        '-I', host, '-', '-o','raw'], input=program, text=True,
                       cwd=d, env=env, timeout=60, check=True)
        return subprocess.run(['./raw'], cwd=d, env=env, timeout=10).returncode


if __name__ == '__main__':
    raise SystemExit(main())
