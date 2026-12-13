// No devices. Compile as test_pad_replay.c, using the same staged host and profile.
#define main nt_unused_hid_fixture
#include "tests/t_hid.c"
#undef main
NtRdrPromptMode nt_rdr_prompts_current(void) { return NT_RDR_PROMPTS_AUTO; }
NtRdrConfirmScreen nt_rdr_fui_confirm_screen(void) { return NT_RDR_SCREEN_NONE; }

static void split_pair(void) {
    g_mode = 1; ids((uint32_t[]){0,1,2,3}, 4);
    h_hid_SetStyles(STYLE_JOYLEFT | STYLE_JOYRIGHT | STYLE_JOYDUAL | STYLE_FULLKEY);
    dm_pad_players(3); dm_joy_attach(0, 1|DM_JOY_2); dm_joy_attach(1, 2|DM_JOY_2);
    CHECK((h_hid_GetStyle(&(uint32_t){0}) & STYLE_JOYLEFT) && (h_hid_GetStyle(&(uint32_t){1}) & STYLE_JOYRIGHT), "split players");
    dm_joy_set(1, 1, DM_BTN_A, 1200, 0);
    dm_joy_attach(1, 0); dm_pad_players(1); dm_joy_attach(0, 3|DM_JOY_2);
    CHECK((h_hid_GetStyle(&(uint32_t){0}) & STYLE_JOYDUAL) && !h_hid_GetStyle(&(uint32_t){1}), "pair on player 1");
    CHECK(!buttons_of(0, STYLE_JOYDUAL), "old player 2 press gone");
    dm_joy_set(0, 1, DM_BTN_R, 0, 900);
    dm_joy_attach(0, 1|DM_JOY_2); dm_pad_players(3); dm_joy_attach(1, 2|DM_JOY_2);
    CHECK((h_hid_GetStyle(&(uint32_t){0}) & STYLE_JOYLEFT) && (h_hid_GetStyle(&(uint32_t){1}) & STYLE_JOYRIGHT), "restored players");
    CHECK(!buttons_of(0, STYLE_JOYLEFT) && !buttons_of(1, STYLE_JOYRIGHT), "no restored press");
    CHECK(!atomic_load(&g_joy_axes[0][1]) && !atomic_load(&g_joy_axes[1][1]), "old sticks gone");
    dm_joy_attach(1, 0); dm_pad_players(1); dm_joy_attach(0, 3|DM_JOY_2);
}

static void sensors(void) {
    const uint32_t hr=0x100, hl=0;
    uint64_t handles[2], right=NMOUSE_TAG|1;
    JcmsState q[16]; NmouseState ns;
    CHECK(!h_hid_NmouseHandles(handles, 2, 0), "no reports yet");
    dm_joy_mouse(0, 1, 8, -4, 3);
    CHECK(h_hid_NmouseHandles(handles, 2, 0)==1 && handles[0]==right, "right pointer only");
    CHECK(h_hid_JcmsStates(q, 16, &hr)==1 && q[0].dx==8 && q[0].dy==-4, "first delta");
    int64_t first=q[0].sampling;
    for (int i=0;i<100;i++) (void)buttons_of(0, STYLE_JOYDUAL);
    CHECK(h_hid_JcmsStates(q, 16, &hr)==1 && q[0].sampling==first && q[0].dx==8, "reads do not synthesize samples");
    CHECK(!h_hid_JcmsStates(q, 16, &hl), "independent left side");
    dm_joy_mouse(0, 1, -3, 5, 3);
    CHECK(h_hid_JcmsStates(q, 16, &hr)==2 && q[0].sampling==first+1 && q[1].sampling==first &&
        q[0].dx+q[1].dx==5 && q[0].dy+q[1].dy==1, "two distinct deltas");
    dm_joy_attach(0, 1|DM_JOY_2);
    CHECK(!h_hid_NmouseState(&ns, right) && !h_hid_JcmsStates(q,16,&hr), "detached sensor retired");
    CHECK(!strcmp(nt_jcms_status(0,1),"absent"), "absent");
    dm_joy_attach(0, 3|DM_JOY_2);
    CHECK(!strcmp(nt_jcms_status(0,1),"connected-no-report"), "attached awaiting report");
    dm_joy_mouse(0,1,2,3,3);
    CHECK(!strcmp(nt_jcms_status(0,1),"report"), "report");
    CHECK(h_hid_JcmsStates(q,16,&hr)==1 && q[0].sampling==first+2, "fresh history and monotonically increasing IDs");
    dm_joy_set(0,1,DM_BTN_ZR,0,0);
    CHECK(h_hid_NmouseState(&ns,right) && ns.buttons==2, "physical mapping");
    dm_joy_mouse(0,1,3,6,nt_window_joy_state(0,1));
    CHECK(h_hid_NmouseState(&ns,right) && !ns.buttons && ns.dx && ns.dy, "window motion isolated");
    dm_joy_mouse(0,1,0,0,nt_window_joy_state(DM_BTN_ZR,1));
    CHECK(h_hid_NmouseState(&ns,right) && ns.buttons==1 && ns.attributes==3, "left click");
    int64_t down=ns.sampling;
    dm_joy_mouse(0,1,12,12,3);
    CHECK(h_hid_NmouseState(&ns,right) && ns.buttons==1 && ns.sampling==down, "physical cannot overwrite captured click");
    CHECK(!h_hid_JcmsStates(q,16,&hl) && h_hid_JcmsStates(q,16,&hr)==3 && q[0].attributes==3, "single right channel, no private bits");
    dm_joy_mouse(0,1,0,0,nt_window_joy_state(DM_BTN_ZR,0));
    CHECK(h_hid_NmouseState(&ns,right) && !ns.buttons && ns.attributes==2, "focus loss releases");
    dm_joy_mouse(0,1,0,0,nt_window_joy_state(0,1));
    CHECK(h_hid_NmouseState(&ns,right) && !ns.buttons, "recapture neutral");
    dm_joy_mouse(0,1,0,0,nt_window_joy_state(DM_BTN_R,1));
    CHECK(h_hid_NmouseState(&ns,right) && ns.buttons==2, "right click");
    dm_joy_mouse(0,1,0,0,nt_window_joy_state(0,0));
    dm_joy_set(0,1,DM_BTN_R,0,0); dm_joy_mouse(0,1,1,1,3);
    CHECK(h_hid_NmouseState(&ns,right) && ns.buttons==1, "physical resumes");
}
int main(void) {
    split_pair(); sensors();
    printf("Joy-Con devices: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}
