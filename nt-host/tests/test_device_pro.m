// Build with -I<overlay>/dm/host -O1 -fobjc-arc -Wno-unused-function
// -framework Foundation -framework GameController -framework IOKit.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wreturn-type"
#define main nt_unused_pro_fixture
#include "tests/t_motion_pro_mac.m"
#undef main
#pragma clang diagnostic pop

int main(void) {
    @autoreleasepool {
        unsetenv("DM_STICK_DEADZONE_L"); unsetenv("DM_STICK_DEADZONE_R"); stick_deadzone_env_reset();
        TestPro *d = [TestPro new];
        g_pro_gc_sticks = mock_gc_sticks; g_pro_stick_changed = on_stick_changed;
        g_pro_sticks = 1; g_pro_gyro = 0;
        players(1, 2); found(d);
        report(d); report(d);
        int32_t axes[4] = {0, 0, 12500, -7000};
        mock_gc_nz[0] = nt_pro_native_live(0, .01f, 0);
        mock_gc_nz[1] = nt_pro_native_live(1, .40f, -.25f);
        for (int i = 0; i < 10; ++i) report_sticks(d, 4091, 2048, 4091, 2048);
        assert(!dm_pro_sticks(2, mock_gc_nz, axes)); // sustained deflection required
        report_sticks(d, 4091, 2048, 4091, 2048);
        assert(dm_pro_sticks(2, mock_gc_nz, axes) == 1 && axes[0] == DM_STICK_MAX);
        assert(axes[2] == 12500 && axes[3] == -7000);
        report(d);
        assert(dm_pro_sticks(2, mock_gc_nz, axes) == 1 && !axes[0] && !axes[1]);
        axes[0] = 27000;
        mock_gc_nz[0] = nt_pro_native_live(0, .85f, 0);
        assert(dm_pro_sticks(2, mock_gc_nz, axes) == 0 && axes[0] == 27000);
        setenv("DM_STICK_DEADZONE_L", "0", 1); stick_deadzone_env_reset();
        assert(nt_pro_native_live(0, .01f, 0)); // respect an explicit zero dead zone
        removed(d); assert(!g_pro_devices);
        puts("Pro scaled axis, sustained fallback, neutral, healthy axis, recovery: PASS");
    }
}
