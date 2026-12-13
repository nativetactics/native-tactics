// Compile on macOS with -I<overlay>/dm/host -O1 -fobjc-arc -Wno-unused-function
// -framework Foundation -framework GameController -framework IOKit. All IOKit calls use fixtures.
#define main nt_unused_apple_fixture
#include "tests/t_pad_apple.m"
#undef main
#include "input_map.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wreturn-type"
#define main nt_unused_hid_fixture
#include "tests/t_pad_hid_mac.m"
#undef main
#pragma clang diagnostic pop

static int checks, errors;
#define NT_CHECK(x) do { ++checks; if (!(x)) { ++errors; fprintf(stderr, "line %d %s\n", __LINE__, #x); } } while (0)

static void twins_start(TestDev *a, TestDev *b) {
    hidpad_found(NULL, 0, NULL, ref(a)); hidpad_found(NULL, 0, NULL, ref(b));
    report(a); report(b);
    g_twins_due = 1; hidpad_models_changed(); g_twins_due = 0;
    NT_CHECK(twins() == 2 && attached == 2);
}

static void twin_motion(TestDev *a, TestDev *b, uint8_t counter) {
    uint8_t r[49] = {0x30, counter, 0, 0x08};
    for (int k = 0; k < 3; k++) put16(r + 15 + k * 12, 4096);
    int baseline = motion_samples;
    push_report(a, r, sizeof r);
    NT_CHECK(motion_samples == baseline + 3 && motion_acc[0] == 1);
    NT_CHECK(find(a)->pro_m == DM_BTN_A);
    r[3] = 0x04;
    for (int k = 0; k < 3; k++) put16(r + 15 + k * 12, -4096);
    push_report(b, r, sizeof r);
    NT_CHECK(motion_samples == baseline + 6 && motion_acc[0] == -1);
    NT_CHECK(find(b)->pro_m == DM_BTN_B && find(a)->pro_m == DM_BTN_A);
    push_report(b, r, sizeof r);
    NT_CHECK(motion_samples == baseline + 6); // same sequence number
    NT_CHECK(hidpad_gc_unread(g_gc.firstObject));
}

static void check_twins(void) {
    g_supports = YES;
    TestGC *gc = controller(@"Pro Controller", 1);
    gc.productCategory = @"Switch Pro Controller";
    TestDev *a = pro(0x110000, 1, @"USB"), *b = pro(0x120000, 2, @"USB");
    twins_start(a, b); twin_motion(a, b, 11);
    hidpad_removed(NULL, 0, NULL, ref(b));
    NT_CHECK(!find(b) && attached == 0 && !hidpad_gc_unread(gc));
    TestDev *next = pro(0x120000, 3, @"USB");
    twins_start(a, next); twin_motion(a, next, 12);
    hidpad_removed(NULL, 0, NULL, ref(a)); hidpad_removed(NULL, 0, NULL, ref(next));
    NT_CHECK(attached == 0 && !g_hidpads && !g_hidpads_gc);
    for (int i = 0; i < nouts; ++i) NT_CHECK(outs[i][1] != 0x40); // no forced IMU enable
    [g_gc removeAllObjects];
}

// PowerA 20d6:a713. Feed the usages of its 8-byte USB report to the real IOHID value callback.
static void send_wired(TestDev *d, const uint8_t r[8]) {
    for (int i = 0; i < 14; i++) push_value(d, d.elements[i], (r[i/8] >> (i%8)) & 1);
    push_value(d, d.elements[14], r[2] & 15);
    for (int i = 0; i < 4; i++) push_value(d, d.elements[15+i], r[3+i]);
}

static void check_powera(void) {
    TestDev *d = [TestDev new];
    d.vid = 0x20d6; d.pid = 0xa713; d.transport = @"USB";
    d.name = @"NSW wired controller"; d.entry = 101;
    NSMutableArray *els = [NSMutableArray new];
    for (int i = 1; i <= 14; ++i) [els addObject:elem(0, 0, kHIDPage_Button, i)];
    TestElem *hat = elem(0, 0, 1, 0x39); hat.max = 7; [els addObject:hat];
    int usage[] = {0x30, 0x31, 0x32, 0x35};
    for (int i = 0; i < 4; ++i) {
        TestElem *e = elem(0, 0, 1, usage[i]); e.max = 255; e.reportSize = 8; [els addObject:e];
    }
    d.elements = els;
    g_supports = NO;
    hidpad_found(NULL, 0, NULL, ref(d));
    NT_CHECK(attached == 1 && d.valueCallback && d.opened == 1);
    uint8_t raw[8] = {0,0,8,128,128,128,128,0};
    send_wired(d, raw);
    int32_t axes[4];
    pad_hid_sticks(&find(d)->st, axes);
    NT_CHECK(!buttons && !axes[0] && !axes[1] && !axes[2] && !axes[3]);
    const uint64_t expected[] = {DM_BTN_Y, DM_BTN_B, DM_BTN_A, DM_BTN_X, DM_BTN_L, DM_BTN_R, DM_BTN_ZL,
                                  DM_BTN_ZR, DM_BTN_MINUS, DM_BTN_PLUS, DM_BTN_LS, DM_BTN_RS};
    for (int i = 0; i < 12; ++i) {
        raw[0] = (uint8_t)(1u << i); raw[1] = (uint8_t)((1u << i) >> 8);
        send_wired(d, raw);
        NT_CHECK(buttons == expected[i]);
    }
    send_wired(d, (uint8_t[]){0,0,2,255,128,128,255,0});
    pad_hid_sticks(&find(d)->st, axes);
    NT_CHECK(buttons == DM_BTN_RIGHT && axes[0] == DM_STICK_MAX && axes[3] == -DM_STICK_MAX);
    TestGC *gc = controller(d.name, 0);
    hidpad_gc_connected(gc); NT_CHECK(attached == 1);
    gc.extendedGamepad = @1;
    hidpad_gc_connected(gc);
    NT_CHECK(attached == 0 && !d.valueCallback && !hidpad_gc_unread(gc));
    hidpad_removed(NULL, 0, NULL, ref(d));
    hidpad_found(NULL, 0, NULL, ref(d)); // GC already lists this model
    NT_CHECK(!attached && !d.valueCallback);
    hidpad_removed(NULL, 0, NULL, ref(d)); [g_gc removeAllObjects];
    d.transport = @"Bluetooth";
    hidpad_found(NULL, 0, NULL, ref(d));
    NT_CHECK(find(d)->st.layout == PAD_HID_DEFAULT);
    hidpad_removed(NULL, 0, NULL, ref(d));
    d.transport = @"USB"; d.pid = 0xa712;
    hidpad_found(NULL, 0, NULL, ref(d));
    NT_CHECK(find(d)->st.layout == PAD_HID_DEFAULT);
    hidpad_removed(NULL, 0, NULL, ref(d));
}

#undef GCController
static void split_lights(void) {
    TestController *l = [TestController new], *r = [TestController new];
    l.productCategory = @"Nintendo Switch Joy-Con (L)"; r.productCategory = @"Nintendo Switch Joy-Con (R)";
    GCController *left = (GCController *)(id)l, *right = (GCController *)(id)r;
    for (int i = 0; i < 2; ++i) {
        NT_CHECK(dm_pad_lights(left, 0) && dm_pad_lights(right, 1));
        NT_CHECK(l.playerIndex == GCControllerPlayerIndex1 && r.playerIndex == GCControllerPlayerIndex2);
        if (!i) {
            NT_CHECK(!dm_pad_lights(right, -1) && r.playerIndex == GCControllerPlayerIndexUnset);
            NT_CHECK(dm_pad_lights(right, 0) && l.playerIndex == r.playerIndex);
        }
    }
}
static void labels(void) {
    pad_map m; pad_map_default(&m);
    NT_CHECK(!pad_map_apply(&m, DM_BTN_GL | DM_BTN_GR));
    NT_CHECK(pad_map_parse(&m, "GL=B,GR=A") == 0);
    NT_CHECK(pad_map_apply(&m, DM_BTN_GL | DM_BTN_B) == DM_BTN_B);
    NT_CHECK(pad_map_apply(&m, DM_BTN_GR | DM_BTN_A) == DM_BTN_A);
    NT_CHECK(face(@"Switch Pro Controller", 'A') == DM_BTN_A);
    NT_CHECK(face(@"Pro Controller", 'A') == DM_BTN_B);
    NT_CHECK(face(@"HID", 'A') == DM_BTN_B);
    setenv("DM_PAD_LETTERS", "1", 1); dm_pad_letters_reset();
    NT_CHECK(face(@"Switch Pro Controller", 'A') == DM_BTN_A && face(@"HID", 'A') == DM_BTN_A);
    NT_CHECK(pad_map_apply(&m, DM_BTN_GL | DM_BTN_GR) == (DM_BTN_B | DM_BTN_A));
}
int main(void) {
    @autoreleasepool {
        unsetenv("DM_PAD_LETTERS"); unsetenv("DM_HID_MAP"); dm_pad_letters_reset();
        g_gc = [NSMutableArray new];
        check_twins(); check_powera(); labels(); split_lights();
    }
    printf("controller reports: %d checks, %d failed\n", checks, errors);
    return errors != 0;
}
