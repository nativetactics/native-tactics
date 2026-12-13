/* No window, no event injection. Reuse host HID stubs and exercise both applet entry points. */
#define main original_tests
#include "tests/t_hid.c"
#undef main
static int bad, seen;
static void probe(const char *label, int lo, int hi, int expected, int count) {
    int32_t info[2] = {-1,-1};
    int8_t arg[8] = {lo,hi};
    uint32_t result=h_hid_ShowCtrl(info,arg), again=h_hid_ShowCtrl0(arg);
    int ok= (result==(expected?RES_OK:RES_CTRL_CANCELED) && again==result &&
        info[0]==count && info[1]==(int32_t)connected_id());
    printf("%-17s mask=%08x rc=%x count=%d P1=%04x P2=%04x %s\n", label,
           atomic_load(&g_styles_supported),result,info[0],h_hid_GetStyle((uint32_t[]){connected_id()}),
           h_hid_GetStyle((uint32_t[]){1}),ok?"ok":"mismatch");
    seen++; bad+=!ok;
}
int main(int argc, char **argv) {
    if (argc>1) return original_tests();
    const int left=1|DM_JOY_2,right=2|DM_JOY_2,pair=3|DM_JOY_2;
    g_mode=1; ids((uint32_t[]){0,1, NPAD_HANDHELD},3); dm_pad_players(1);
    const uint32_t mask[]={STYLE_JOYDUAL2, STYLE_FULLKEY|STYLE_JOYDUAL2, 0xffffffffu};
    for (unsigned k=0;k<3;k++) {
        h_hid_SetStyles(mask[k]);
        for (int i=1;i<=3;i++) {
            dm_joy_attach(0,i|DM_JOY_2);
            probe(i==1?"left":i==2?"right":"pair",1,1,k || i==3,1);
        }
    }
    h_hid_SetStyles(STYLE_JOYDUAL2);
    dm_joy_attach(0,3); probe("generation 1",1,1,0,1);
    dm_joy_attach(0,0); probe("ordinary pad",1,1,0,1);
    h_hid_SetStyles(STYLE_FULLKEY); dm_pad_set(DM_BTN_X,0,0,0,0); probe("back to pad",1,1,1,1);
    CHECK(buttons_of(0,STYLE_FULLKEY)==DM_BTN_X,"pad press after canceled request");
    dm_pad_set(0,0,0,0,0); CHECK(!buttons_of(0,STYLE_FULLKEY),"pad release");
    dm_joy_attach(0,pair); h_hid_SetStyles(STYLE_JOYDUAL2); probe("rejoin",1,1,1,1);
    CHECK((h_hid_GetStyle((uint32_t[]){0})&STYLE_JOYDUAL2)!=0,"pair is visible");
    dm_pad_players(3); dm_joy_attach(1,right); probe("pair + right",2,2,0,2);
    probe("optional right",1,2,1,1);
    probe("no min",0,2,1,2);
    probe("benched right",1,1,1,1);
    dm_joy_attach(1,pair); probe("two pairs",2,2,1,2);
    dm_joy_attach(0,left); probe("left + pair",2,2,0,2);
    probe("P1 not pair",1,2,0,2);
    dm_joy_attach(1,right); probe("separate slots",2,2,0,2);
    dm_joy_attach(0,pair); dm_joy_attach(1,0); probe("pair + pad",2,2,0,2);
    probe("optional pad",1,2,1,1);
    CHECK(dm_players_reported()==2 && h_hid_GetStyle((uint32_t[]){1})==STYLE_FULLKEY,"optional P2 remains connected");
    CHECK(h_hid_GetStyles()==STYLE_JOYDUAL2,"request stored unmodified");
    h_hid_SetStyles(STYLE_FULLKEY|STYLE_JOYDUAL2); probe("mixed allowed",2,2,1,2);
    dm_pad_set_player(1,DM_BTN_B,0,0,0,0);
    CHECK(buttons_of(1,STYLE_FULLKEY)==DM_BTN_B,"second pad is usable");
    dm_pad_set_player(1,0,0,0,0,0); CHECK(!buttons_of(1,STYLE_FULLKEY),"second pad release");
    h_hid_SetStyles(STYLE_JOYDUAL|STYLE_JOYDUAL2); probe("old dual allowed",2,2,1,2);
    dm_pad_players(1); g_mode=0; dm_hid_opmode_changed(); h_hid_SetStyles(STYLE_JOYDUAL2);
    probe("handheld",1,1,0,1); h_hid_SetStyles(STYLE_JOYDUAL2|STYLE_HANDHELD);
    probe("handheld allowed",1,1,1,1);
    g_mode=1; dm_hid_opmode_changed(); h_hid_SetStyles(STYLE_JOYDUAL2); probe("back docked",1,1,1,1);
    printf("cases=%d mismatch=%d controls=%d failed=%d\n",seen,bad,checks,fails);
    return bad||fails;
}
