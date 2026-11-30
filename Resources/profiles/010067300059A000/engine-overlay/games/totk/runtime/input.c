#include <math.h>
/* Native keyboard and macOS gamepad backed full-key controller. State ABI follows libnx HID. */
#include <TargetConditionals.h>
#include "runtime.h"
#include "autoload.h"
#include "world_survey.h"
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include "../third_party/d2r_gfx/gfx/nvn/totk_glyph_sets.h"   /* TOTK_GLYPH_* (button prompt sets) */
typedef struct{int64_t sampling;uint64_t buttons;int32_t lx,ly,rx,ry;uint32_t attributes,pad;} NpadState;
_Static_assert(sizeof(NpadState)==40,"Npad full-key ABI");
static pthread_mutex_t inputLock=PTHREAD_MUTEX_INITIALIZER;
static unsigned char keys[128],nativeKeys[128],scriptKeys[128],keyPulses[128];static uint64_t pending;
static int nativeKeyboard;
static uint32_t styles=1;static bool enabled,allowed=true;static int holdType;
static int64_t sample;static uint64_t padSeen;
/* Face / shoulder / D-pad from Mac virtual key codes (Carbon kVK_* / HID keyboard usage positions).
   These are physical key positions on an ANSI keyboard — independent of input source (RU/EN/DE/…).
   Never map via characters. Labels below are QWERTY engravings of those positions only.
   J/Enter=A, K/Space=B, I=X, U=Y, Z/C=stick click, Q/E=L/R, Opt/Shift=ZL/ZR, keypad Enter=Plus,
   Tab/Esc=Minus, F/T/H/G and arrows=D-pad. WASD+arrows drive left stick in pad_states. */
static uint64_t button(unsigned code){switch(code){case 38:case 36:return 1;case 40:case 49:return 2;case 34:return 4;case 32:return 8;case 6:return 16;case 8:return 32;case 12:return 64;case 14:return 128;case 58:case 61:return 256;case 56:case 60:return 512;case 76:return 1024;case 48:case 53:return 2048;case 3:case 123:return 4096;case 17:case 126:return 8192;case 4:case 124:return 16384;case 5:case 125:return 32768;default:return 0;}}
/* Real user input (a window key, a controller button, a stick pushed past half) stops TOTK_AUTOLOAD and is logged at most
   once a minute. In an agent's test session (TOTK_SLOT_OWNER other than user) the line says the user is playing it: its
   save is a copy, its scripted measurement is void, and its script must not close the game under the user
   (2026-10-15: the user played 12 minutes in a test window and the script closed it at its time limit). */
/* Button prompts of the last used device (third_party/d2r_gfx/gfx/nvn/totk_glyph_sets.h): a window key or mouse click
   wants the keyboard set, a controller press the set of that controller's type (runtime_gamepad_activity). */
static _Atomic int glyphSet=-1;static _Atomic unsigned glyphPadSeen;
static const char *const glyphNames[TOTK_GLYPH_SETS_N]={"switch","keyboard","playstation"};
void runtime_input_glyph_device(int set){if(set<0||set>=TOTK_GLYPH_SETS_N)return;if(atomic_exchange(&glyphSet,set)!=set)fprintf(stderr,"[glyph-sets] last used device wants %s prompts\n",glyphNames[set]);}
int runtime_input_glyph_set(void){int set=-1;unsigned n=runtime_gamepad_activity(&set);if(n!=atomic_exchange(&glyphPadSeen,n))runtime_input_glyph_device(set);return atomic_load(&glyphSet);}
static void user_input(const char *what){
 runtime_survey_cancel_user();
 runtime_autoload_user_input();
 static _Atomic uint64_t last;uint64_t now=runtime_now_ns(),prev=atomic_load(&last);
 if(prev&&now-prev<60000000000ull)return;if(!atomic_compare_exchange_strong(&last,&prev,now))return;
 const char *owner=getenv("TOTK_SLOT_OWNER");bool agent=owner&&*owner&&strcmp(owner,"user");
 fprintf(stderr,"[input] user input (%s)%s%s\n",what,agent?": the user is playing this test session of ":"",agent?owner:"");
}
/* Keys from the window are the user's; scripted and auto-load presses use the synthetic entry.
   Key 1 toggles the shortcut reminder in frontend.m. Key 2 (Mac key code 19) cycles MetalFX frame interpolation:
   off -> 30+30 -> half the refresh rate -> uncapped (totk_mfx.m). Key 3 (key code 20) cycles 2K modes:
   MetalFX 2K -> native 2K -> off (runtime_output_mode_cycle). Key 6 (key code 22) cycles the controller type: auto -> Xbox ->
   PlayStation -> Switch (runtime_gamepad_type_cycle, gamepad.m). Key 7 (key code 26) turns mouse mode on / off
   (runtime_mouse_toggle, gamepad.m; the window holds the pointer: frontend.m). Held-key repeats do not cycle. */
enum { KEY_INTERP_TOGGLE = 19, KEY_OUTPUT_MODE_CYCLE = 20, KEY_ASPECT_TOGGLE = 21, KEY_PAD_TYPE_CYCLE = 22, KEY_TAA_TOGGLE = 23, KEY_MOUSE_TOGGLE = 26 };   /* 21: key 4, 16:9 -> fit to the window -> 21:9 (aspect_patch.h); 22: key 6; 23: key 5, MetalFX temporal anti-aliasing (totk_taa.m) */
static void input_key_source(unsigned code,int down,int native){if(code>=128)return;pthread_mutex_lock(&inputLock);unsigned char *source=native?nativeKeys:scriptKeys;source[code]=(unsigned char)!!down;int held=nativeKeys[code]||scriptKeys[code],press=held&&!keys[code];if(press){keyPulses[code]=1;if(!nativeKeyboard)pending|=button(code);}keys[code]=(unsigned char)held;int pc=nativeKeyboard;pthread_mutex_unlock(&inputLock);
 if(pc)return; /* This game's own PC bindings also use number keys. */
 if(press&&code==18){extern void runtime_shortcut_help_toggle(void);runtime_shortcut_help_toggle();}
 if(press&&code==KEY_INTERP_TOGGLE){extern void dm_gfx_set_flag(const char *name,int v);dm_gfx_set_flag("mfx_interp",-1);}
 if(press&&code==KEY_OUTPUT_MODE_CYCLE)runtime_output_mode_cycle();
 if(press&&code==KEY_ASPECT_TOGGLE)runtime_aspect_toggle();
 if(press&&code==KEY_TAA_TOGGLE){extern void taa_toggle(void);taa_toggle();}
 if(press&&code==KEY_PAD_TYPE_CYCLE)runtime_gamepad_type_cycle();
 if(press&&code==KEY_MOUSE_TOGGLE)runtime_mouse_toggle();}
void runtime_input_key_synthetic(unsigned code,int down){input_key_source(code,down,0);}
void runtime_input_key(unsigned code,int down){if(down&&code<128){user_input("keyboard");runtime_input_glyph_device(TOTK_GLYPH_KEYBOARD);}
 if(getenv("TOTK_INPUT_LOG"))fprintf(stderr,"[totk-input] physical key %u %s\n",code,down?"down":"up");
 input_key_source(code,down,1);}
void runtime_input_read_keyboard(unsigned char out[128]){pthread_mutex_lock(&inputLock);for(unsigned i=0;i<128;i++)out[i]=keys[i]||keyPulses[i];memset(keyPulses,0,sizeof(keyPulses));pthread_mutex_unlock(&inputLock);}
void runtime_input_keyboard_takeover(int on){pthread_mutex_lock(&inputLock);nativeKeyboard=!!on;pending=0;pthread_mutex_unlock(&inputLock);}
int runtime_input_uses_native_keyboard(void){pthread_mutex_lock(&inputLock);int on=nativeKeyboard;pthread_mutex_unlock(&inputLock);return on;}
void runtime_input_clear(void){pthread_mutex_lock(&inputLock);memset(keys,0,sizeof(keys));memset(nativeKeys,0,sizeof(nativeKeys));memset(scriptKeys,0,sizeof(scriptKeys));memset(keyPulses,0,sizeof(keyPulses));pending=0;pthread_mutex_unlock(&inputLock);runtime_gamepad_clear();runtime_touch_clear();}
static void initialize(void){pthread_mutex_lock(&inputLock);enabled=true;pthread_mutex_unlock(&inputLock);fprintf(stderr,"[totk] native keyboard controller initialized (physical key codes; layout-independent)\n");}
/* Docked: one full-key controller as player 1 (id 0, style bit 0). Handheld (TOTK_OPERATION_MODE=handheld, the iPhone):
   the same input is the handheld controller (id 0x20, style bit 1, joy-cons attached) and player 1 is not connected;
   the game reads only the handheld controller in that mode. */
/* TOTK_INPUT_LOG=1: one line per new (state kind, controller id, style set) the game reads (which pad the game uses). */
static void input_log(const char *what,uint32_t id){static int on=-1;static uint64_t seen[64];static unsigned n;if(on<0)on=getenv("TOTK_INPUT_LOG")!=NULL;if(!on)return;
 uint64_t k=(uint64_t)(uintptr_t)what<<32^id^(uint64_t)styles<<48;for(unsigned i=0;i<n;i++)if(seen[i]==k)return;if(n<64)seen[n++]=k;
 fprintf(stderr,"[totk-input] game reads %s for controller %#x (supported styles %#x, ids allowed %d)\n",what,id,styles,allowed);}
static uint32_t pad_id(void){return runtime_handheld_mode()?0x20u:0u;}
static uint32_t pad_style(void){return runtime_handheld_mode()?2u:1u;}
static void supported_ids(const uint32_t *ids,uint64_t n){if(n>10||(!ids&&n))runtime_fail("invalid controller ids");
 if(getenv("TOTK_INPUT_LOG")){char b[128];size_t o=0;for(uint64_t i=0;i<n&&o<100;i++)o+=(size_t)snprintf(b+o,sizeof b-o," %#x",ids[i]);b[o]=0;fprintf(stderr,"[totk-input] game supports controller ids:%s\n",b);}pthread_mutex_lock(&inputLock);allowed=false;for(uint64_t i=0;i<n;i++)if(ids[i]==pad_id())allowed=true;pthread_mutex_unlock(&inputLock);}
static void supported_styles(uint32_t value){pthread_mutex_lock(&inputLock);styles=value;pthread_mutex_unlock(&inputLock);}
static uint32_t style(const uint32_t *id){if(!id)runtime_fail("controller id pointer");input_log("style set",*id);pthread_mutex_lock(&inputLock);uint32_t v=enabled&&allowed&&*id==pad_id()?(styles&pad_style()):0;pthread_mutex_unlock(&inputLock);return v;}
static int pad_states(NpadState *out,int max,const uint32_t *id,uint32_t want_style);
static int disconnected_states(NpadState *out,int max,const uint32_t *id);
static int full_states(NpadState *out,int max,const uint32_t *id){return pad_states(out,max,id,1);}
static int handheld_states(NpadState *out,int max,const uint32_t *id){return pad_states(out,max,id,2);}
/* Singular GetNpadState: same ABI as one sample of GetNpadStates. */
static void full_state(NpadState *out,const uint32_t *id){(void)pad_states(out,1,id,1);}
static void handheld_state(NpadState *out,const uint32_t *id){(void)pad_states(out,1,id,2);}
static void disconnected_state(NpadState *out,const uint32_t *id){(void)disconnected_states(out,1,id);}
static int pad_states(NpadState *out,int max,const uint32_t *id,uint32_t want_style){if(max<=0)return 0;if(id)input_log(want_style==2?"handheld state":"full-key state",*id);if(!out||!id)runtime_fail("controller output pointer");
 static int once;if(!once){once=1;fprintf(stderr,"[totk-input] HLE GetNpadState(s) first call (style %u)\n",want_style);}
 pthread_mutex_lock(&inputLock);NpadState state={.sampling=++sample};if(enabled&&allowed&&*id==pad_id()&&want_style==pad_style()&&(styles&want_style)){
 state.attributes=1;if(!nativeKeyboard){for(unsigned i=0;i<128;i++)if(keys[i])state.buttons|=button(i);state.buttons|=pending;}pending=0;
 int x=nativeKeyboard?0:(int)keys[2]-(int)keys[0]+(int)keys[124]-(int)keys[123],y=nativeKeyboard?0:(int)keys[13]-(int)keys[1]+(int)keys[126]-(int)keys[125];
 state.lx=32767*(x>0?1:x<0?-1:0);state.ly=32767*(y>0?1:y<0?-1:0);state.rx=0;state.ry=0; /* arrows→left stick+D-pad; right stick unused on keys */
 RuntimeGamepadState pad;runtime_gamepad_read(&pad);state.buttons|=pad.buttons;
 if(pad.buttons&~padSeen||abs(pad.lx)>16384||abs(pad.ly)>16384||abs(pad.rx)>16384||abs(pad.ry)>16384)user_input("controller");padSeen=pad.buttons;
 if(abs(pad.lx)>abs(state.lx))state.lx=pad.lx;if(abs(pad.ly)>abs(state.ly))state.ly=pad.ly;
 if(abs(pad.rx)>abs(state.rx))state.rx=pad.rx;if(abs(pad.ry)>abs(state.ry))state.ry=pad.ry;
 }*out=state;pthread_mutex_unlock(&inputLock);return 1;}
static int disconnected_states(NpadState *out,int max,const uint32_t *id){if(id)input_log("joy-con state",*id);if(max<=0)return 0;if(!out)runtime_fail("controller output pointer");pthread_mutex_lock(&inputLock);*out=(NpadState){.sampling=++sample};pthread_mutex_unlock(&inputLock);return 1;}
static void hold_type(int type){if(type<0||type>1)runtime_fail("invalid joy hold type");holdType=type;(void)holdType;}
static void disconnect(const uint32_t *id){if(!id)runtime_fail("disconnect id");input_log("disconnect",*id);if(*id==pad_id()){   /* only the pad in use: in handheld mode TOTK disconnects player 1 */pthread_mutex_lock(&inputLock);allowed=false;pthread_mutex_unlock(&inputLock);runtime_input_clear();}}
/* Mouse + keyboard HID. Mac keyboard → Npad (physical keyCodes). Mac cursor → nn::hid Mouse
   at 1280×720 panel coords (Mario UI: Gfx_MousePosition / LocalWidgetMousePosition) AND TouchScreen.
   Attributes bit1 = IsConnected. Button bit0 = Left. */
typedef struct{int64_t sampling;int32_t x,y,dx,dy,wx,wy;uint32_t buttons,attributes;} MouseState;
typedef struct{int64_t sampling;uint32_t modifiers,attributes;uint64_t keys[4];} KeyboardState;
_Static_assert(sizeof(MouseState)==40&&sizeof(KeyboardState)==48,"mouse/keyboard ABI");
static bool mouseReady,keyboardReady;
static int32_t mouseX, mouseY, mousePrevX, mousePrevY;
static uint32_t mouseBtn,mousePending;
static uint64_t mouseSerial;
static int mouseActive;
static void *hidShared; static size_t hidSharedSize;
static void hid_shm_write_mouse(void);
static void initialize_mouse(void){
 pthread_mutex_lock(&inputLock); mouseReady=true;
 fprintf(stderr,"[totk-input] InitializeMouse (cursor → nn::hid Mouse 1280x720)\n");
 pthread_mutex_unlock(&inputLock);
}
static void initialize_keyboard(void){pthread_mutex_lock(&inputLock);keyboardReady=true;pthread_mutex_unlock(&inputLock);}
void runtime_hid_pointer_set(float nx, float ny, unsigned buttons){
 if(nx<0)nx=0; if(nx>0.999f)nx=0.999f; if(ny<0)ny=0; if(ny>0.999f)ny=0.999f;
 int32_t x=(int32_t)(nx*1280.f), y=(int32_t)(ny*720.f);
 if(x>1279)x=1279; if(y>719)y=719;
 pthread_mutex_lock(&inputLock);
 mouseReady=true;
 mousePrevX=mouseX; mousePrevY=mouseY;
 if(!mouseActive||mouseX!=x||mouseY!=y||mouseBtn!=buttons)++mouseSerial;
 mouseActive=1; mousePending|=buttons&~mouseBtn; mouseX=x; mouseY=y; mouseBtn=buttons;
 pthread_mutex_unlock(&inputLock);
 hid_shm_write_mouse();
}
void runtime_hid_pointer_clear_buttons(void){
 pthread_mutex_lock(&inputLock); mouseBtn=mousePending=0; mouseActive=0; ++mouseSerial; pthread_mutex_unlock(&inputLock);
 hid_shm_write_mouse();
}
void runtime_hid_pointer_read(RuntimePointerState *out){
 pthread_mutex_lock(&inputLock);
 *out=(RuntimePointerState){mouseX+.5f,mouseY+.5f,mouseBtn|mousePending,mouseSerial,mouseActive};
 mousePending=0;
 pthread_mutex_unlock(&inputLock);
}
/* Mouse wheel (Snowdrop mouse channel 11 MOUSE_WHEEL). AppKit deltaY in lines is accumulated and
   handed to the game as whole notches (like WHEEL_DELTA on PC), up positive, remainder kept. */
static float mouseWheelAcc;
void runtime_hid_wheel_add(float lines){
 if(!(lines==lines)||lines>1000.f||lines<-1000.f)return;
 pthread_mutex_lock(&inputLock);mouseWheelAcc+=lines;pthread_mutex_unlock(&inputLock);
}
float runtime_hid_wheel_take(void){
 pthread_mutex_lock(&inputLock);
 float n=mouseWheelAcc>=1.f?floorf(mouseWheelAcc):mouseWheelAcc<=-1.f?ceilf(mouseWheelAcc):0.f;
 mouseWheelAcc-=n;pthread_mutex_unlock(&inputLock);
 return n;
}
void runtime_hid_shared_attach(void *mem, size_t size){
 hidShared=mem; hidSharedSize=size;
 fprintf(stderr,"[totk-input] hid shared memory attached %p size %#zx (will fill TouchScreen+Mouse lifos)\n", mem, size);
}
static void fill_mouse_state(MouseState *out){
 *out=(MouseState){
  .sampling=++sample,
  .x=mouseX,.y=mouseY,
  .dx=mouseX-mousePrevX,.dy=mouseY-mousePrevY,
  .buttons=mouseBtn,
  .attributes=2u
 };
 mousePrevX=mouseX; mousePrevY=mouseY;
}
static int mouse_states(MouseState *out,int max){
 if(max<=0)return 0; if(!out)runtime_fail("mouse output pointer");
 pthread_mutex_lock(&inputLock);
 if(!mouseReady){ mouseReady=true; fprintf(stderr,"[totk-input] GetMouseStates before InitializeMouse — auto-init\n"); }
 static unsigned long long polls; polls++;
 if(polls==1||polls==100||polls==1000||(polls%10000)==0)
  fprintf(stderr,"[totk-input] GetMouseStates polls=%llu pos=%d,%d buttons=%u\n", polls, mouseX, mouseY, mouseBtn);
 fill_mouse_state(out);
 pthread_mutex_unlock(&inputLock);
 return 1;
}
static void mouse_state(MouseState *out){
 if(!out)runtime_fail("mouse output pointer");
 pthread_mutex_lock(&inputLock);
 if(!mouseReady){ mouseReady=true; fprintf(stderr,"[totk-input] GetMouseState before InitializeMouse — auto-init\n"); }
 static unsigned long long polls; polls++;
 if(polls==1||polls==100||polls==1000||(polls%10000)==0)
  fprintf(stderr,"[totk-input] GetMouseState polls=%llu pos=%d,%d buttons=%u\n", polls, mouseX, mouseY, mouseBtn);
 fill_mouse_state(out);
 pthread_mutex_unlock(&inputLock);
}
static void keyboard_state(KeyboardState *out){if(!out)runtime_fail("keyboard output pointer");pthread_mutex_lock(&inputLock);if(!keyboardReady)runtime_fail("keyboard used before InitializeKeyboard");*out=(KeyboardState){.sampling=++sample};pthread_mutex_unlock(&inputLock);}
static void hid_shm_write_mouse(void){
 if(!hidShared || hidSharedSize < 0x3400 + 0x100) return;
 uint8_t *base = (uint8_t *)hidShared + 0x3400;
 uint64_t bufcnt=17, tail=0, count=1, samp;
 int32_t x,y,dx=0,dy=0,wx=0,wy=0; uint32_t buttons, attr=2;
 pthread_mutex_lock(&inputLock);
 samp = ++sample; x=mouseX; y=mouseY; buttons=mouseBtn;
 pthread_mutex_unlock(&inputLock);
 memset(base, 0, 0x50);
 memcpy(base+8,&bufcnt,8); memcpy(base+16,&tail,8); memcpy(base+24,&count,8);
 uint8_t *slot = base + 32;
 memcpy(slot,&samp,8);
 memcpy(slot+8,&samp,8);
 memcpy(slot+16,&x,4); memcpy(slot+20,&y,4);
 memcpy(slot+24,&dx,4); memcpy(slot+28,&dy,4);
 memcpy(slot+32,&wx,4); memcpy(slot+36,&wy,4);
 memcpy(slot+40,&buttons,4); memcpy(slot+44,&attr,4);
}
/* Controller support applet (the Switch's "connect controllers" screen). TOTK opens it in handheld mode; there is
   exactly one controller here, so it returns at once: one player, on the controller in use (ControllerSupportResultInfo:
   int8 player count, 3 bytes padding, uint32 selected id). */
typedef struct{int8_t players;uint8_t pad[3];uint32_t selected;} ControllerSupportResult;
_Static_assert(sizeof(ControllerSupportResult)==8,"controller support result ABI");
static uint32_t show_controller_support(ControllerSupportResult *out,const void *arg){
 (void)arg;if(out)*out=(ControllerSupportResult){.players=1,.selected=pad_id()};
 static int once;if(!once++)fprintf(stderr,"[totk] controller support applet: one player on controller %#x\n",pad_id());
 return 0;
}
/* Vibration devices and the six-axis sensor: runtime/hid_feedback.c (none unless TOTK_RUMBLE=1 / TOTK_GYRO=1). */
#ifdef GAME_BOTW
/* SDK 7 (Breath of the Wild 1.6.0, botw.md). The console's own seven-axis sensor (Labo VR) is absent on a Mac: it starts and
   stops without states. Gyroscope zero-drift mode and the dual Joy-Con assignment change nothing for the host controller.
   The one-argument controller applet returns at once, as the two-argument one does (one player). */
static uint32_t seven_axis_init(void *work,unsigned long size){(void)work;(void)size;fprintf(stderr,"[botw] seven-axis sensor: not present\n");return 0;}
static uint32_t seven_axis_ok(void){return 0;}
static void seven_axis_reset(void){}
static int seven_axis_states(void *out,int count){(void)out;(void)count;return 0;}
static void zero_drift_mode(const void *handle,const int *mode){(void)handle;(void)mode;}
static void joy_dual(const uint32_t *id){(void)id;}
static uint32_t show_controller_support_v1(const void *arg){return show_controller_support(NULL,arg);}
#endif
void *runtime_input_override(const char *name){
 void *touch=runtime_touch_override(name);if(touch)return touch;
 void *feedback=runtime_hid_feedback_override(name);if(feedback)return feedback;
 static const struct{const char *name;void *fn;} entries[]={
 {"_ZN2nn3hid14InitializeNpadEv",initialize},{"_ZN2nn3hid22SetSupportedNpadIdTypeEPKjm",supported_ids},{"_ZN2nn3hid24SetSupportedNpadStyleSetENS_4util10BitFlagSetILi32ENS0_12NpadStyleTagEEE",supported_styles},
 {"_ZN2nn3hid15GetNpadStyleSetERKj",style},{"_ZN2nn3hid13GetNpadStatesEPNS0_16NpadFullKeyStateEiRKj",full_states},
 {"_ZN2nn3hid13GetNpadStatesEPNS0_16NpadJoyDualStateEiRKj",disconnected_states},{"_ZN2nn3hid13GetNpadStatesEPNS0_16NpadJoyLeftStateEiRKj",disconnected_states},
 {"_ZN2nn3hid13GetNpadStatesEPNS0_17NpadJoyRightStateEiRKj",disconnected_states},{"_ZN2nn3hid13GetNpadStatesEPNS0_17NpadHandheldStateEiRKj",handheld_states},
 {"_ZN2nn3hid12GetNpadStateEPNS0_16NpadFullKeyStateERKj",full_state},
 {"_ZN2nn3hid12GetNpadStateEPNS0_16NpadJoyLeftStateERKj",disconnected_state},
 {"_ZN2nn3hid12GetNpadStateEPNS0_17NpadJoyRightStateERKj",disconnected_state},
 {"_ZN2nn3hid12GetNpadStateEPNS0_17NpadHandheldStateERKj",handheld_state},
 {"_ZN2nn3hid12GetNpadStateEPNS0_16NpadJoyDualStateERKj",disconnected_state},
 {"_ZN2nn3hid18SetNpadJoyHoldTypeENS0_15NpadJoyHoldTypeE",hold_type},{"_ZN2nn3hid14DisconnectNpadERKj",disconnect},
 {"_ZN2nn3hid21ShowControllerSupportEPNS0_27ControllerSupportResultInfoERKNS0_20ControllerSupportArgE",show_controller_support},
 {"_ZN2nn3hid15InitializeMouseEv",initialize_mouse},{"_ZN2nn3hid18InitializeKeyboardEv",initialize_keyboard},
 {"_ZN2nn3hid13GetMouseStateEPNS0_10MouseStateE",mouse_state},
 {"_ZN2nn3hid14GetMouseStatesEPNS0_10MouseStateEi",mouse_states},{"_ZN2nn3hid16GetKeyboardStateEPNS0_13KeyboardStateE",keyboard_state}
#ifdef GAME_BOTW
 ,{"_ZN2nn3hid28InitializeSevenSixAxisSensorEPvm",seven_axis_init},{"_ZN2nn3hid26FinalizeSevenSixAxisSensorEv",seven_axis_ok},
 {"_ZN2nn3hid23StartSevenSixAxisSensorEv",seven_axis_ok},{"_ZN2nn3hid22StopSevenSixAxisSensorEv",seven_axis_ok},
 {"_ZN2nn3hid32ResetSevenSixAxisSensorTimestampEv",seven_axis_reset},
 {"_ZN2nn3hid27GetSevenSixAxisSensorStatesEPNS0_23SevenSixAxisSensorStateEi",seven_axis_states},
 {"_ZN2nn3hid25SetGyroscopeZeroDriftModeERKNS0_19SixAxisSensorHandleERKNS0_22GyroscopeZeroDriftModeE",zero_drift_mode},
 {"_ZN2nn3hid28SetNpadJoyAssignmentModeDualERKj",joy_dual},
 {"_ZN2nn3hid21ShowControllerSupportERKNS0_20ControllerSupportArgE",show_controller_support_v1}
#endif
 };
 for(unsigned i=0;i<sizeof(entries)/sizeof(*entries);i++)if(!strcmp(name,entries[i].name))return entries[i].fn;return NULL;
}

/* TOTK_INPUT_SCRIPT="sec:keycode:ms,...": press Mac key codes at given seconds after start (diagnostics without a
   picture: does the game react to a button). Key codes are the frontend's (J=38 / Enter=36 are A (confirm); keypad Enter=76 is Plus). */
#include <unistd.h>
static void *input_script(void *arg) {
    const char *p = arg; uint64_t t0 = runtime_now_ns();
    while (p && *p) {
        double at = strtod(p, (char **)&p); if (*p++ != ':') break;
        unsigned code = (unsigned)strtoul(p, (char **)&p, 10); if (*p++ != ':') break;
        unsigned ms = (unsigned)strtoul(p, (char **)&p, 10); if (*p == ',') p++;
        while ((runtime_now_ns() - t0) / 1e9 < at) usleep(10000);
        fprintf(stderr, "[totk-input] script: key %u down for %u ms at %.1f s\n", code, ms, at);
        runtime_input_key_synthetic(code, 1); usleep(ms * 1000); runtime_input_key_synthetic(code, 0);
    }
    return NULL;
}
__attribute__((constructor)) static void input_script_start(void) {
    const char *e = getenv("TOTK_INPUT_SCRIPT"); if (!e) return;
    pthread_t t; pthread_create(&t, NULL, input_script, (void *)e); pthread_detach(t);
}

/* Optional local integration-test command stream. Appending complete lines lets tests inspect each
   actual frame before choosing the next input, instead of guessing load/menu timings. Disabled normally.
   Commands: key <Mac keycode> <milliseconds>, tap <nx> <ny> [ms] (TouchScreen only), menuclick <nx> <ny> (any-game mouse click), pointer <nx> <ny> <buttons> (Mouse only), wheel <notches> (Mouse wheel only), down/up <Mac keycode>, shot <path>, wshot <path>, passdump <frames>, querylog <frames>, anomdump,
   glyphdevice <switch|keyboard|playstation> (button prompts as if that device was used), kbtest / kbtype <text> / kbenter / kbesc / kbshot <path> (the text entry bar), threads (dump every guest thread's wait), hletrace <0|1|2> (host calls the game makes), framestep <ms> (pin the frame step), close. */
extern void dm_gfx_shot_at(long frames, const char *path);
extern void runtime_front_request_close(void);
static void *input_file(void *arg) {
    FILE *f = fopen((const char *)arg, "r"); if (!f) runtime_fail("cannot open TOTK_INPUT_FILE");
    char line[1200];
    for (;;) {
        if (!fgets(line, sizeof line, f)) { if (ferror(f)) runtime_fail("diagnostic input read"); clearerr(f); usleep(100000); continue; }
        if (runtime_survey_command(line)) continue;
        unsigned code, ms; int used = 0;
        if (sscanf(line, "down %u %n", &code, &used) == 1 && used && !line[used] && code < 128) {
            fprintf(stderr,"[totk-input] file: key %u down\n",code);runtime_input_key_synthetic(code,1);
        } else if (sscanf(line, "up %u %n", &code, &used) == 1 && used && !line[used] && code < 128) {
            fprintf(stderr,"[totk-input] file: key %u up\n",code);runtime_input_key_synthetic(code,0);
        } else if (sscanf(line, "key %u %u %n", &code, &ms, &used) == 2 && used && !line[used] && code < 128 && ms > 0 && ms <= 5000) {
            fprintf(stderr, "[totk-input] file: key %u for %u ms\n", code, ms);
            runtime_input_key_synthetic(code, 1); usleep(ms * 1000); runtime_input_key_synthetic(code, 0);
        } else if (!strncmp(line, "pointer ", 8)) {
            float nx, ny; unsigned buttons;
            if (sscanf(line + 8, "%f %f %u %n", &nx, &ny, &buttons, &used) != 3 || !used || line[8+used] ||
                !(nx >= 0 && nx < 1 && ny >= 0 && ny < 1) || buttons > 255)
                runtime_fail("pointer <nx> <ny> <buttons> with nx,ny in [0,1) and buttons in [0,255]");
            fprintf(stderr, "[totk-input] file: pointer (%.3f,%.3f) buttons=%u (Mouse only)\n", nx, ny, buttons);
            runtime_hid_pointer_set(nx, ny, buttons);
        } else if (!strncmp(line, "wheel ", 6)) {
            /* "wheel <notches>": mouse wheel, + up / - down (Mouse channel 11 only) */
            float n = 0; if (sscanf(line + 6, "%f", &n) != 1 || !(n >= -20 && n <= 20)) runtime_fail("wheel <notches> in [-20,20]");
            fprintf(stderr, "[totk-input] file: wheel %.2f (Mouse wheel only)\n", n);
            runtime_hid_wheel_add(n);
        } else if (!strncmp(line, "tap ", 4)) {
            /* "tap <nx> <ny> [ms]": TouchScreen finger 0 at normalized [0,1) top-left of the 16:9 panel — never A. */
            float nx, ny; unsigned hold = 80; int n = sscanf(line + 4, "%f %f %u", &nx, &ny, &hold);
            if (n < 2 || nx < 0 || nx >= 1 || ny < 0 || ny >= 1 || hold < 1 || hold > 2000) runtime_fail("tap <nx> <ny> [ms] with nx,ny in [0,1)");
            RuntimeTouch tp = {0, nx, ny};
            fprintf(stderr, "[totk-input] file: tap (%.3f,%.3f) for %u ms (TouchScreen only)\n", nx, ny, hold);
            runtime_touch_set(&tp, 1); usleep(hold * 1000); runtime_touch_clear();
        } else if (!strncmp(line, "menuclick ", 10)) {
            /* A coordinate-based pointer/touch event; no Npad input. */
            float nx = 0, ny = 0; if (sscanf(line + 10, "%f %f", &nx, &ny) != 2 || nx < 0 || nx >= 1 || ny < 0 || ny >= 1)
                runtime_fail("menuclick <nx> <ny> with nx,ny in [0,1)");
            RuntimeTouch tp = {0, nx, ny};
            fprintf(stderr, "[totk-input] file: menuclick touch+mouse (%.3f,%.3f)\n", nx, ny);
            runtime_hid_pointer_set(nx, ny, 1u);
            runtime_touch_set(&tp, 1); usleep(80 * 1000);
            runtime_touch_clear();
            runtime_hid_pointer_set(nx, ny, 0u);
            usleep(40 * 1000);
        
        } else if (sscanf(line, "passdump %u %n", &code, &used) == 1 && used && !line[used] && code > 0 && code < 16) {
            extern void dm_gfx_passdump_next(long n); dm_gfx_passdump_next((long)code);
        } else if (!strncmp(line, "anomdump", 8) && (line[8] == '\n' || line[8] == '\r' || !line[8])) {   /* TOTK_ANOMALY=<dir>: write the per-draw records (with GPU sample counts) of the last frames now */
            extern void dm_gfx_anomdump(void); dm_gfx_anomdump();
        } else if (sscanf(line, "querylog %u %n", &code, &used) == 1 && used && !line[used] && code > 0 && code <= 600) {
            extern void dm_gfx_querylog_next(long n); dm_gfx_querylog_next((long)code);   /* occlusion query results of the next n frames */
        } else if (!strncmp(line, "flag ", 5)) {
            /* "flag <name> <0|1>": switch a graphics behaviour while the game runs (A/B without restarting); rumble / gyro mute and unmute those */
            char name[64]; int v; if (sscanf(line + 5, "%63s %d", name, &v) != 2) runtime_fail("diagnostic flag needs <name> <0|1>");
            extern void dm_gfx_set_flag(const char *name, int v); if (!runtime_hid_feedback_flag(name, v)) dm_gfx_set_flag(name, v);
        } else if (!strncmp(line, "texdump ", 8)) {
            extern void dm_gfx_texdump_next(const char *path);
            line[strcspn(line, "\r\n")] = 0; if (!line[8] || !strstr(line + 8, "%d")) runtime_fail("diagnostic texdump path needs %d");
            dm_gfx_texdump_next(line + 8);
        } else if (sscanf(line, "shotn %u %n", &code, &used) == 1 && used && code > 0 && code <= 60) {
            /* "shotn <n> <path with %d>": screenshots of n consecutive game frames (frame flicker); %d = 0..n-1 */
            line[strcspn(line, "\r\n")] = 0; const char *fmt = line + used;
            if (!*fmt || !strstr(fmt, "%d") || strchr(strstr(fmt, "%d") + 2, '%')) runtime_fail("diagnostic shotn path needs one %d");
            for (unsigned i = 0; i < code; i++) { char p[1200]; snprintf(p, sizeof p, fmt, (int)i); dm_gfx_shot_at(2 + (long)i, p); }
        } else if (!strncmp(line, "shot ", 5)) {
            line[strcspn(line, "\r\n")] = 0; if (!line[5]) runtime_fail("diagnostic screenshot path");
            dm_gfx_shot_at(2, line + 5);
        } else if (!strncmp(line, "wshot ", 6)) {   /* "wshot <path>": the next shown picture as the window shows it (FPS box and the bottom-left box included) */
            line[strcspn(line, "\r\n")] = 0; if (!line[6]) runtime_fail("diagnostic window screenshot path");
            extern void dm_gfx_window_shot(const char *path); dm_gfx_window_shot(line + 6);
#ifdef GAME_BOTW
        } else if (!strncmp(line, "ashot ", 6)) {   /* "ashot <path>": the next game frame, written in the background, its present time logged (botw.md) */
            line[strcspn(line, "\r\n")] = 0; if (!line[6]) runtime_fail("diagnostic ashot path");
            extern void dm_gfx_ashot(const char *path); dm_gfx_ashot(line + 6);
#endif
        } else if (!strcmp(line, "kbtest\n")) {   /* text entry bar the way the game names a horse (runtime/swkbd_host.c) */
            runtime_swkbd_selftest();
        } else if (!strncmp(line, "kbtype ", 7)) {   /* "kbtype <text>": typed into the open bar */
            line[strcspn(line, "\r\n")] = 0; runtime_front_text_test("type", line + 7);
        } else if (!strncmp(line, "kbshot ", 7)) {   /* "kbshot <path>": the open bar as a PNG */
            line[strcspn(line, "\r\n")] = 0; runtime_front_text_test("shot", line + 7);
        } else if (!strcmp(line, "kbenter\n") || !strcmp(line, "kbesc\n")) {
            runtime_front_text_test(line[2] == 'e' && line[3] == 'n' ? "enter" : "esc", NULL);
        } else if (sscanf(line, "hletrace %u %n", &code, &used) == 1 && used && !line[used] && code <= 2) {
            runtime_hle_trace_set((int)code);   /* 1 count host calls, 2 also log the first call of each, 0 stop and print the counts */
        } else if (!strncmp(line, "framestep ", 10)) {   /* "framestep <ms>": pin the real-time frame step, 0 = back to real time */
            char *end; double ms = strtod(line + 10, &end); if (end == line + 10 || ms < 0 || ms > 100) runtime_fail("framestep takes milliseconds (0 = real time)");
            runtime_frame_step_pin(ms);
#if defined(TOTK_GAME_V143) && !TARGET_OS_IPHONE   /* high-frame-rate diagnostics (game_patches_v143.c) */
        } else if (!strncmp(line, "frmwatch ", 9) || !strncmp(line, "frmwatchx ", 10)) {   /* "frmwatch[x] <seconds> [hex offset]": who reads a time value */
            extern void runtime_diag_frm_watch(double secs, unsigned off, int in_x);
            int in_x = line[8] == 'x'; double secs; unsigned off = 0x10;
            if (sscanf(line + 9 + in_x, "%lf %x", &secs, &off) < 1 || secs <= 0 || off > 0x400 || off % 4) runtime_fail("frmwatch[x] <seconds> [hex offset, a multiple of 4]");
            runtime_diag_frm_watch(secs, off, in_x);
        } else if (!strncmp(line, "xpoke ", 6)) {   /* "xpoke <hex offset> <value>": a float into the game's time object */
            extern void runtime_diag_xpoke(unsigned off, float value);
            unsigned off; float value; if (sscanf(line + 6, "%x %f", &off, &value) != 2 || off > 0x400 || off % 4) runtime_fail("xpoke <hex offset, a multiple of 4> <value>");
            runtime_diag_xpoke(off, value);
#endif
        } else if (!strcmp(line, "threads\n")) {   /* every guest thread's wait state and guest return chain, now (a hang: what is each thread waiting for) */
            runtime_dump_threads();
        } else if (!strncmp(line, "glyphdevice ", 12)) {   /* "glyphdevice <switch|keyboard|playstation>": as if that device was just used (button prompts) */
            int set = -1; for (int i = 0; i < TOTK_GLYPH_SETS_N; i++) if (!strncmp(line + 12, glyphNames[i], strlen(glyphNames[i])) && (line[12 + strlen(glyphNames[i])] == '\n' || !line[12 + strlen(glyphNames[i])])) set = i;
            if (set < 0) runtime_fail("glyphdevice switch|keyboard|playstation");
            fprintf(stderr, "[totk-input] file: glyph device %s\n", glyphNames[set]); runtime_input_glyph_device(set);
        } else if (!strcmp(line, "close\n")) { runtime_front_request_close(); break; }
        else runtime_fail("invalid diagnostic input command");
    }
    fclose(f); return NULL;
}
__attribute__((constructor)) static void input_file_start(void) {
    const char *e = getenv("TOTK_INPUT_FILE"); if (!e || !*e) return;
    pthread_t t; if (pthread_create(&t, NULL, input_file, (void *)e)) runtime_fail("diagnostic input thread"); pthread_detach(t);
}
