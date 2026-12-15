# Mario + Rabbids Sparks of Hope (0100317013770000): Native Tactics MIN_Mouse hook.
# Note: Snowdrop's unused 272-byte slot pool cut is now generalized in dm/tools/engine_patches.py (seedds/nxnative@60ea395db).
# The host binds this slot only for the matching title/build, with DM_MARIO_MOUSE enabled.
from nso_asm import ADDI, BL, BLR, LDP_POST, MOVX, NOP, STP_PRE
import os


def sparks_mouse_stub(ctx):
    if os.path.basename(os.environ.get('DM_GAME', '').rstrip('/')).upper() != '0100317013770000':
        return
    site = 0x295a78
    ctx.site(site, '06c6fa97e00314aa21008052e2031f2a96c7fa97')
    if ctx.here() & 7:
        ctx.emit(NOP)
    start = ctx.here()
    ctx.emit(STP_PRE(29, 30, 31, -16))
    ctx.emit(ADDI(29, 31, 0))
    ctx.emit(BL(ctx.here(), 0x147290))  # original guest tick
    slot = start + 12 * 4
    ctx.emit(0x58000010 | ((slot - ctx.here()) // 4 << 5))  # ldr x16, slot
    ctx.emit(0xb4000070)  # cbz x16, restore
    ctx.emit(MOVX(0, 20))  # x20 still holds input; the caller reloads x0..x2 on return
    ctx.emit(BLR(16))
    ctx.emit(LDP_POST(29, 30, 31, 16))
    ctx.emit(0xd65f03c0)  # ret to main+0x295a7c, before the mouse lookup
    ctx.emit(NOP)
    ctx.emit(0x4d4f5553)  # NTSPMOUS marker followed by the unbound host pointer
    ctx.emit(0x4e545350)
    assert ctx.here() == slot
    ctx.emit(0)
    ctx.emit(0)
    ctx.put(site, [BL(site, start)], 'Native Tactics: publish Sparks MIN_Mouse after input tick')


STUBS = {'5b76a43b231e0640521ac66203f7c178': sparks_mouse_stub}

BINDING = [{'what': 'Sparks of Hope pointer input',
  'now': 'build',
  'goal': 'game',
  'purpose': 'runtime',
  'why': 'The input hook depends on this title’s Snowdrop mouse callback.',
  'kept': 'Fixed addresses and expected instructions are specific to the registered main. Other builds need '
          'their own verification.'}]
