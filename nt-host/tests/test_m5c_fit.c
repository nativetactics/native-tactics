/* Independent fixture for the single-position exploration camera. */
#define main run_existing_m5c
#include "test_m5c.c"
#undef main

static void put_float(uint8_t *p, size_t i, float f) { memcpy(p + i, &f, sizeof f); }
static void fake_pose(uint8_t *p) {
    float a = nt_m5c_view_value(p, 0x18);
    float v[3] = {cosf(a), sinf(a), 0};
    for (size_t j = 0; j < 4; ++j) {
        for (size_t i = 0; i < 3; ++i)
            put_float(p, 0xe0 + j*16 + i*4, v[(i+j)%3]);
    }
    put_float(p, 0x118, 4.f * sinf(a));
    put_float(p, 0x100, 0);
}
static void bad_pose(uint8_t *p) {
    fake_pose(p);
    if (nt_m5c_view_value(p, 0x18) > 0.48f) put_float(p, 0x118, NAN);
}
static void check_fit(void) {
    uint8_t c[0x1d0] = {0}, b[sizeof c];
    uintptr_t base = 32768, vt = base + NT_M5C_FIT_VT, key = 16;
    int n = 1;
    memcpy(c, &vt, sizeof vt);
    memcpy(c + 0x1b8, &n, sizeof n);
    memcpy(c + 0x1b0, &key, sizeof key);
    put_float(c, 0x18, 0.471238898f);
    check(nt_m5c_fit_source(c,base) == (void *)key, "single exploration view");
    check(!nt_m5c_fit_source(NULL,base) && !nt_m5c_fit_source(c,base+8), "missing or other view");
    c[0x1b8] = 2;
    check(!nt_m5c_fit_source(c,base), "do not replace multi-preset behavior");
    c[0x1b8] = 1; c[0x1a0] = 1;
    check(!nt_m5c_fit_source(c,base), "native animation");
    c[0x1a0] = 0;
    put_float(c, 0x18, 0.5f);
    check(!nt_m5c_fit_source(c,base), "other base pitch");
    put_float(c, 0x18, 0.471238898f);
    fake_pose(c);
    memcpy(c+0x8c, c+0x110, 12);
    memcpy(b,c,sizeof b);
    check(!nt_m5c_present_look(c,0,fake_pose) && !nt_m5c_present_look(c,8,fake_pose) &&
          !nt_m5c_present_look(c,NAN,fake_pose), "invalid or absent gesture");
    check(!nt_m5c_present_look(c,4,bad_pose) && !memcmp(c,b,sizeof b), "invalid solution stays atomic");
    c[0x8c] ^= 1;
    check(!nt_m5c_present_look(c,3,fake_pose), "post-filter eye mismatch");
    memcpy(c,b,sizeof b);
    put_float(c,0x114,3); put_float(c,0x90,3);
    check(!nt_m5c_present_look(c,3,fake_pose), "native eye offset preserved");
    memcpy(c,b,sizeof b);
    check(nt_m5c_present_look(c,4,fake_pose) && memcmp(c+0xe0,b+0xe0,12) &&
          !memcmp(c+0x8c,c+0x110,12), "orientation and both positions change together");
    for (size_t j=0;j<4;j++) memcpy(c+0xe0+16*j,b+0xe0+16*j,12);
    memcpy(c+0x8c,b+0x8c,12);
    check(!memcmp(c,b,sizeof b), "native angles, padding, clocks and presets untouched");

    nt_m5c_previous_view prev = { .camera=c };
    nt_m5c_load_pose(&prev.native,c);
    check(nt_m5c_present_look(c,-4,fake_pose), "downward view");
    nt_m5c_load_pose(&prev.displayed,c);
    check(!nt_m5c_resume_view(&prev,b) && prev.camera==c, "different camera is ignored");
    check(nt_m5c_resume_view(&prev,c) && !memcmp(c,b,sizeof b), "restore before early exit");
    check(!nt_m5c_resume_view(&prev,c), "restore once");
    prev.camera=c;
    nt_m5c_store_pose(c,&prev.displayed);
    put_float(c,0x114,3);
    check(!nt_m5c_resume_view(&prev,c) && nt_m5c_view_value(c,0x114)==3 && !prev.camera,
          "never restore over an intervening native update");
    nt_m5c_look v = {0};
    check(!nt_m5c_look_input(&v,c,c+1,c+2,1,1),"no exploration signal");
    nt_m5c_walk_view(&v,c+3,c+4,2,1);
    check(nt_m5c_look_input(&v,c,c+1,c+2,1,3),"walk control ready");
    nt_m5c_adjust_look(&v,-20,0);
    check(v.degrees == 2,"sub-step gesture");
    nt_m5c_adjust_look(&v,-20,1);
    check(v.degrees == 0,"vertical inversion and neutral");
    nt_m5c_adjust_look(&v,-999,0);
    check(v.degrees == 7,"upper bound");
    nt_m5c_adjust_look(&v,NAN,0);
    check(v.degrees == 7,"ignore invalid motion");
    nt_m5c_adjust_look(&v,80,0);
    nt_m5c_adjust_look(&v,80,0);
    check(v.degrees == -7,"lower bound");
    nt_m5c_look_input(&v,c,c+1,c+2,2,4);
    check(v.degrees == 0, "focus loss");
    nt_m5c_adjust_look(&v,4,0);
    nt_m5c_look_input(&v,c,c+1,c+5,2,5);
    check(v.degrees == 0, "new preset table");
    nt_m5c_adjust_look(&v,4,0);
    nt_m5c_walk_view(&v,c+3,c+6,6,1);
    check(v.degrees == 0 && !v.camera,"chapter change");
    nt_m5c_adjust_look(&v,4,0);
    check(!nt_m5c_look_input(&v,c,c+1,c+5,2,200000000) && !v.degrees,"inactive");
    nt_m5c_walk_view(&v,c+3,c+6,200000001,0);
    check(!v.chapter && !v.walk_ns,"blocked");
}
static void check_discrete(void) {
    nt_m5c_cam_session s = {0};
    float dx = 0.f, dy = 0.f;
    nt_m5c_cam_rebase(&s, (void *)1, (void *)2, 20.f, 20.f, 2, 1, 100, 1);
    check(nt_m5c_cam_rmb_drag(&s, 20.f, 75.f, 2, 1, 2, &dx, &dy) && dy == 55.f,
          "Y-only movement reaches the same session");
    check(!nt_m5c_cam_yaw_requested(dx), "pure Y does not request the yaw setter");
    check(nt_m5c_cam_vertical_step(&s, dy, 0) == -1 && s.vertical_drag == 15.f,
          "55 consumes one step and retains 15");
    check(nt_m5c_cam_vertical_step(&s, 25.f, 0) == -1 && s.vertical_drag == 0.f,
          "next 25 completes a step from the remainder");
    check(nt_m5c_cam_vertical_step(&s, 95.f, 0) == -1 && s.vertical_drag == 15.f,
          "one stock transition per sample, with no deferred whole steps");
    check(nt_m5c_cam_vertical_step(&s, 0.f, 0) == 0 && s.vertical_drag == 15.f,
          "horizontal or stationary input cannot cause a pending step");
    check(nt_m5c_cam_vertical_step(&s, -20.f, 0) == 0 && s.vertical_drag == -5.f,
          "opposite axis movement first cancels prior remainder");
    check(nt_m5c_cam_vertical_step(&s, 36.f, 1) == 1 && s.vertical_drag == -1.f,
          "the existing inversion applies before the threshold");
    check(nt_m5c_cam_yaw_requested(0.01f) && nt_m5c_cam_yaw_requested(-2.f) &&
          !nt_m5c_cam_yaw_requested(0.009f) && !nt_m5c_cam_yaw_requested(NAN),
          "both horizontal directions retain their threshold and reject invalid input");
    check(nt_m5c_cam_vertical_step(&s, NAN, 0) == 0 && s.vertical_drag == -1.f,
          "invalid Y neither steps nor poisons the remaining drag");
    check(!nt_m5c_cam_rmb_drag(&s, 20.f, 75.f, 0, 1, 3, &dx, &dy) &&
          s.vertical_drag == 0.f, "RMB release clears remainder");
    check(nt_m5c_cam_vertical_step(&s, 35.f, 0) == 0, "pre-block remainder");
    nt_m5c_cam_abort_drag(&s);
    check(!s.valid && s.vertical_drag == 0.f, "temporary action block aborts the same session");
    check(nt_m5c_cam_should_rebase(&s, (void *)1, (void *)2, 120, 1),
          "first allowed frame reanchors");
    nt_m5c_cam_rebase(&s, (void *)1, (void *)2, 20.f, 200.f, 2, 4, 120, 1);
    check(nt_m5c_cam_rmb_drag(&s, 20.f, 206.f, 2, 1, 5, &dx, &dy) && dy == 6.f &&
          nt_m5c_cam_vertical_step(&s, dy, 0) == 0,
          "pause movement and old remainder cannot cause a return step");
}

int main(void) {
    check_fit();
    check_discrete();
    printf("single view and presets: %d checks, %d failures\n",checks,failures);
    int status=failures != 0;
    return run_existing_m5c() || status;
}
