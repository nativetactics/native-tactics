"""Native Tactics host bindings for Kingdom Battle 1.9 on macOS.

The Mac host expects one audio guard and five optional input callbacks.
Use the game's build ID as well as the platform. Keep iOS and upstream
render settings unchanged. The cache key also includes this platform decision.
"""
import os
from nso_asm import ADRP, ADDI, B, BL, BLR, CMPR, LDP, LDRX, MOVX, STP, STRX, SUBI

_build_id = '3b39e0c06b8841f1baf0ea4d54286bfe'

# Upstream observation IDs through 30 are already assigned (see dm/host/dm.h).
_pace_entry = 31
_pace_interval = 32
_is_mac = os.environ.get("DM_PLATFORM") in ("mac", "mac-app")

OBS = {
    _build_id: [
        # ow is f'{struct.unpack_from("<I", IMG, off)[0]:08x}' (LE word), not file-byte hex.
        (0x11084d4, _pace_entry, 'fc1b0fea',
         'Mario M5a pacing: present entry (x0=this, [this+0x14] target rate)'),
        (0x110860c, _pace_interval, '2a1503e1',
         'Mario M5a pacing: before setPresentInterval (w21=interval)'),
    ],
} if _is_mac else {}


def wwise_allocguard(ctx):
    """Symptom guard for main+0xea6818: skip free when block page header +0xffe8 is empty.

    R48: save guest x0–x7,x29,x30 before check_slot; restore before continue or skip/ret.
    Header probe via host nt_mario_wwise_check (vm_read_overwrite). Hit slot defaults to 0.
    """
    site = 0xea67c0
    ctx.site(site, 'f70f1cf8')  # str x23, [sp, #-0x40]!
    start = ctx.here()

    def at(i):
        return start + 4 * i

    def cbz_x(from_i, rt, to_i):
        off = (to_i - from_i) * 4
        return 0xB4000000 | (((off >> 2) & 0x7FFFF) << 5) | rt

    def cbz_w(from_i, rt, to_i):
        off = (to_i - from_i) * 4
        return 0x34000000 | (((off >> 2) & 0x7FFFF) << 5) | rt

    def b_lo_at(from_i, to_i):
        off = (to_i - from_i) * 4
        return 0x54000003 | (((off >> 2) & 0x7FFFF) << 5)

    # 0  cbz x1, skip
    # 1  movz x16,#1,lsl#16
    # 2  cmp x1,x16
    # 3  b.lo skip
    # 4  sub sp,sp,#0x50
    # 5  stp x0,x1,[sp,#0]
    # 6  stp x2,x3,[sp,#0x10]
    # 7  stp x4,x5,[sp,#0x20]
    # 8  stp x6,x7,[sp,#0x30]
    # 9  stp x29,x30,[sp,#0x40]
    # 10-11 adrp/add x16, check_slot
    # 12 ldr x16,[x16]
    # 13 cbz x16, unbound_ok          # no check → treat valid
    # 14 mov x0,x1
    # 15 blr x16
    # 16 mov w17,w0
    # 17 b restore
    # unbound_ok:
    # 18 mov w17,#1
    # restore:
    # 19 ldp x0,x1,[sp,#0]
    # 20 ldp x2,x3,[sp,#0x10]
    # 21 ldp x4,x5,[sp,#0x20]
    # 22 ldp x6,x7,[sp,#0x30]
    # 23 ldp x29,x30,[sp,#0x40]
    # 24 add sp,sp,#0x50
    # 25 cbz w17, skip                # 0 → skip free (regs restored)
    # 26 str x23,[sp,#-0x40]!         # displaced prologue
    # 27 b site+4
    # skip:
    # 28 stp x29,x30,[sp,#-16]!
    # 29-30 adrp/add x16, hit_slot
    # 31 ldr x16,[x16]
    # 32 cbz x16, ret0
    # 33 mov x0,x1
    # 34 mov x1,x30
    # 35 blr x16
    # 36 ldp x29,x30,[sp],#16
    # 37 mov x0,xzr
    # 38 ret
    # ret0:
    # 39 mov x0,xzr
    # 40 ldp x29,x30,[sp],#16
    # 41 ret
    skip_i, unbound_i, restore_i, ret0_i = 28, 18, 19, 39
    n = 42
    words = [0] * n

    words[0] = cbz_x(0, 1, skip_i)
    words[1] = 0xD2A00030                    # movz x16, #1, lsl #16
    words[2] = CMPR(1, 16)
    words[3] = b_lo_at(3, skip_i)
    words[4] = SUBI(31, 31, 0x50)             # sub sp, sp, #0x50
    words[5] = STP(0, 1, 31, 0)
    words[6] = STP(2, 3, 31, 0x10)
    words[7] = STP(4, 5, 31, 0x20)
    words[8] = STP(6, 7, 31, 0x30)
    words[9] = STP(29, 30, 31, 0x40)
    # words[10], [11] = adrp/add check — filled below
    words[12] = 0xF9400210                    # ldr x16, [x16]
    words[13] = cbz_x(13, 16, unbound_i)
    words[14] = MOVX(0, 1)                    # mov x0, x1
    words[15] = BLR(16)
    words[16] = 0x2A0003F1                    # mov w17, w0
    words[17] = B(at(17), at(restore_i))
    # unbound_ok:
    words[18] = 0x52800031                    # mov w17, #1
    # restore:
    words[19] = LDP(0, 1, 31, 0)
    words[20] = LDP(2, 3, 31, 0x10)
    words[21] = LDP(4, 5, 31, 0x20)
    words[22] = LDP(6, 7, 31, 0x30)
    words[23] = LDP(29, 30, 31, 0x40)
    words[24] = ADDI(31, 31, 0x50)
    words[25] = cbz_w(25, 17, skip_i)
    words[26] = 0xF81C0FF7                   # displaced str x23, [sp, #-0x40]!
    words[27] = B(at(27), site + 4)
    # skip:
    words[28] = 0xA9BF7BFD                   # stp x29, x30, [sp, #-16]!
    # words[29], [30] = adrp/add hit — filled below
    words[31] = 0xF9400210                   # ldr x16, [x16]
    words[32] = cbz_x(32, 16, ret0_i)
    words[33] = MOVX(0, 1)
    words[34] = MOVX(1, 30)
    words[35] = BLR(16)
    words[36] = 0xA8C17BFD                   # ldp x29, x30, [sp], #16
    words[37] = 0xAA1F03E0                   # mov x0, xzr
    words[38] = 0xD65F03C0                   # ret
    # ret0:
    words[39] = 0xAA1F03E0
    words[40] = 0xA8C17BFD
    words[41] = 0xD65F03C0

    code_words = list(words)
    while (at(len(code_words)) & 7) != 0:
        code_words.append(0xD503201F)  # nop
    # MAGIC | hit_slot=0 | check_slot=0
    MAGIC = 0x4E543541414C4C4F  # NT5AALLO
    magic_i = len(code_words)
    code_words.append(MAGIC & 0xFFFFFFFF)
    code_words.append((MAGIC >> 32) & 0xFFFFFFFF)
    hit_i = len(code_words)
    code_words.append(0)
    code_words.append(0)
    check_i = len(code_words)
    code_words.append(0)
    code_words.append(0)

    hit_addr = at(hit_i)
    check_addr = at(check_i)
    code_words[10] = ADRP(16, at(10), check_addr)
    code_words[11] = ADDI(16, 16, check_addr & 0xFFF)
    code_words[29] = ADRP(16, at(29), hit_addr)
    code_words[30] = ADDI(16, 16, hit_addr & 0xFFF)

    for w in code_words:
        ctx.emit(w)
    ctx.put(site, [B(site, start)],
            'Mario M5a Wwise allocguard (R48 reg-safe check + slot0)')


def mouse_tick_stub(ctx):
    """MIN_Mouse input tick at main+0xfcda70: original BL f7a1a0 once, then optional host publish.

    tick_slot defaults to 0 (transparent). Post-load binds nt_mario_mouse_tick only when
    DM_MARIO_MOUSE=1. R52: f7a1a0 result saved on stack (not caller-saved x17).
    """
    site = 0xfcda70
    ctx.site(site, 'ccb1fe97')  # bl 0xf7a1a0
    start = ctx.here()

    def at(i):
        return start + 4 * i

    def cbz_x(from_i, rt, to_i):
        off = (to_i - from_i) * 4
        return 0xB4000000 | (((off >> 2) & 0x7FFFF) << 5) | rt

    # 0  sub sp,sp,#0x60
    # 1  stp x0,x1,[sp,#0]
    # 2  stp x2,x3,[sp,#0x10]
    # 3  stp x4,x5,[sp,#0x20]
    # 4  stp x6,x7,[sp,#0x30]
    # 5  stp x29,x30,[sp,#0x40]
    # 6  bl 0xf7a1a0
    # 7  str x0,[sp,#0x50]           # save f7a1a0 result on stack (R52)
    # 8-9 adrp/add x16, tick_slot
    # 10 ldr x16,[x16]
    # 11 cbz x16, restore
    # 12 ldr x0,[sp]
    # 13 blr x16
    # restore:
    # 14 ldr x0,[sp,#0x50]
    # 15 ldr x1,[sp,#8]
    # 16-19 ldp x2..x7,x29,x30
    # 20 add sp,#0x60
    # 21 b site+4
    restore_i = 14
    words = [0] * 22
    words[0] = SUBI(31, 31, 0x60)
    words[1] = STP(0, 1, 31, 0)
    words[2] = STP(2, 3, 31, 0x10)
    words[3] = STP(4, 5, 31, 0x20)
    words[4] = STP(6, 7, 31, 0x30)
    words[5] = STP(29, 30, 31, 0x40)
    words[6] = BL(at(6), 0xf7a1a0)
    words[7] = STRX(0, 31, 0x50 // 8)  # str x0, [sp, #0x50]
    # 8,9 filled below
    words[10] = 0xF9400210           # ldr x16, [x16]
    words[11] = cbz_x(11, 16, restore_i)
    words[12] = 0xF94003E0           # ldr x0, [sp]
    words[13] = BLR(16)
    words[14] = LDRX(0, 31, 0x50 // 8)  # ldr x0, [sp, #0x50]
    words[15] = 0xF94007E1           # ldr x1, [sp, #8]
    words[16] = LDP(2, 3, 31, 0x10)
    words[17] = LDP(4, 5, 31, 0x20)
    words[18] = LDP(6, 7, 31, 0x30)
    words[19] = LDP(29, 30, 31, 0x40)
    words[20] = ADDI(31, 31, 0x60)
    words[21] = B(at(21), site + 4)

    code_words = list(words)
    while (at(len(code_words)) & 7) != 0:
        code_words.append(0xD503201F)  # nop
    MAGIC = 0x4E5435424D4F5553  # NT5BMOUS
    code_words.append(MAGIC & 0xFFFFFFFF)
    code_words.append((MAGIC >> 32) & 0xFFFFFFFF)
    tick_i = len(code_words)
    code_words.append(0)
    code_words.append(0)

    tick_addr = at(tick_i)
    code_words[8] = ADRP(16, at(8), tick_addr)
    code_words[9] = ADDI(16, 16, tick_addr & 0xFFF)

    for w in code_words:
        ctx.emit(w)
    ctx.put(site, [B(site, start)],
            'Mario M5b MIN_Mouse tick (orig f7a1a0 once + optional tick_slot)')


def mouse_ui_tick_stub(ctx):
    """Snowdrop UI mouse tick at main+0x9f8d24: host UI tick BEFORE original BL 9f8d90.

    ui_slot defaults to 0 (transparent → bl 9f8d90 only). Marker NT5BUITK.
    Host must run first: 9f8d90 reads input+0x64 at 9f8dc8 and skips hit-test when ==2 (R54).
    """
    site = 0x9f8d24
    ctx.site(site, '1b000094')  # bl 0x9f8d90
    start = ctx.here()

    def at(i):
        return start + 4 * i

    def cbz_x(from_i, rt, to_i):
        off = (to_i - from_i) * 4
        return 0xB4000000 | (((off >> 2) & 0x7FFFF) << 5) | rt

    # 0  sub sp,#0x50
    # 1-5 save x0-x7,x29,x30
    # 6-7 adrp/add x16, ui_slot
    # 8  ldr x16,[x16]
    # 9  cbz x16, orig          # null slot → original only
    # 10 ldr x0,[sp]
    # 11 blr x16                # nt_mario_mouse_ui_tick FIRST
    # orig:
    # 12-15 ldp x0..x7          # restore ALL args for 9f8d90
    # 16 bl 0x9f8d90
    # 17 ldp x29,x30 ; 18 add sp ; 19 b site+4
    orig_i = 12
    words = [0] * 20
    words[0] = SUBI(31, 31, 0x50)
    words[1] = STP(0, 1, 31, 0)
    words[2] = STP(2, 3, 31, 0x10)
    words[3] = STP(4, 5, 31, 0x20)
    words[4] = STP(6, 7, 31, 0x30)
    words[5] = STP(29, 30, 31, 0x40)
    # 6,7 filled below
    words[8] = 0xF9400210  # ldr x16,[x16]
    words[9] = cbz_x(9, 16, orig_i)
    words[10] = 0xF94003E0  # ldr x0,[sp]
    words[11] = BLR(16)
    words[12] = LDP(0, 1, 31, 0)
    words[13] = LDP(2, 3, 31, 0x10)
    words[14] = LDP(4, 5, 31, 0x20)
    words[15] = LDP(6, 7, 31, 0x30)
    words[16] = BL(at(16), 0x9f8d90)
    words[17] = LDP(29, 30, 31, 0x40)
    words[18] = ADDI(31, 31, 0x50)
    words[19] = B(at(19), site + 4)

    code_words = list(words)
    while (at(len(code_words)) & 7) != 0:
        code_words.append(0xD503201F)
    MAGIC = 0x4E5435425549544B  # NT5BUITK
    code_words.append(MAGIC & 0xFFFFFFFF)
    code_words.append((MAGIC >> 32) & 0xFFFFFFFF)
    slot_i = len(code_words)
    code_words.append(0)
    code_words.append(0)
    slot_addr = at(slot_i)
    code_words[6] = ADRP(16, at(6), slot_addr)
    code_words[7] = ADDI(16, 16, slot_addr & 0xFFF)
    for w in code_words:
        ctx.emit(w)
    ctx.put(site, [B(site, start)],
            'Mario M5b UI mouse tick (ui_slot before orig 9f8d90)')


def mouse_widget_inverse_stub(ctx):
    """Widget 2D affine inverse at main+0xc35358: optional host, else transparent BL ed1348.

    inv_slot defaults to 0. Marker NT5BINVR. Prev word c35354=mov x1,x20 asserted.
    """
    site = 0xc35358
    ctx.site(site, 'fc6f0a94')       # bl 0xed1348
    ctx.site(0xc35354, 'e10314aa')    # mov x1, x20 (assert only)
    start = ctx.here()

    def at(i):
        return start + 4 * i

    def cbz_x(from_i, rt, to_i):
        off = (to_i - from_i) * 4
        return 0xB4000000 | (((off >> 2) & 0x7FFFF) << 5) | rt

    # 0  sub sp,#0x50
    # 1-5 save
    # 6-7 adrp/add x16, inv_slot
    # 8  ldr x16,[x16]
    # 9  cbz x16, orig
    # 10 ldr x0,[sp]
    # 11 ldr x1,[sp,#8]
    # 12 blr x16
    # 13 b restore
    # orig:
    # 14 ldr x0,[sp]
    # 15 ldr x1,[sp,#8]
    # 16 bl ed1348
    # restore: ldp… b site+4
    orig_i = 14
    restore_i = 17
    words = [0] * 24
    words[0] = SUBI(31, 31, 0x50)
    words[1] = STP(0, 1, 31, 0)
    words[2] = STP(2, 3, 31, 0x10)
    words[3] = STP(4, 5, 31, 0x20)
    words[4] = STP(6, 7, 31, 0x30)
    words[5] = STP(29, 30, 31, 0x40)
    # 6,7 filled below
    words[8] = 0xF9400210
    words[9] = cbz_x(9, 16, orig_i)
    words[10] = 0xF94003E0
    words[11] = 0xF94007E1
    words[12] = BLR(16)
    words[13] = B(at(13), at(restore_i))
    words[14] = 0xF94003E0
    words[15] = 0xF94007E1
    words[16] = BL(at(16), 0xed1348)
    words[17] = LDP(0, 1, 31, 0)
    words[18] = LDP(2, 3, 31, 0x10)
    words[19] = LDP(4, 5, 31, 0x20)
    words[20] = LDP(6, 7, 31, 0x30)
    words[21] = LDP(29, 30, 31, 0x40)
    words[22] = ADDI(31, 31, 0x50)
    words[23] = B(at(23), site + 4)

    code_words = list(words)
    while (at(len(code_words)) & 7) != 0:
        code_words.append(0xD503201F)
    MAGIC = 0x4E543542494E5652  # NT5BINVR
    code_words.append(MAGIC & 0xFFFFFFFF)
    code_words.append((MAGIC >> 32) & 0xFFFFFFFF)
    slot_i = len(code_words)
    code_words.append(0)
    code_words.append(0)
    slot_addr = at(slot_i)
    code_words[6] = ADRP(16, at(6), slot_addr)
    code_words[7] = ADDI(16, 16, slot_addr & 0xFFF)
    for w in code_words:
        ctx.emit(w)
    ctx.put(site, [B(site, start)],
            'Mario M5b widget 2D inverse (optional inv_slot else BL ed1348)')


def mouse_pc_poll_stub(ctx):
    """PC poll without Switch driver at main+0xf7a26c: cbz x0 → f7a2d0 else replay ldr.

    CBZ only reaches ±1 MB, so branch via a local label then B (±128 MB) to f7a2d0.
    """
    site = 0xf7a26c
    ctx.site(site, '080f40b9')       # ldr w8, [x24, #0xc]
    ctx.site(0xf7a270, '1f050071')    # cmp w8, #1 (assert only)
    ctx.site(0xf7a2d0, '689a80b9')    # assert only
    start = ctx.here()

    def at(i):
        return start + 4 * i

    def cbz_x(from_i, rt, to_i):
        off = (to_i - from_i) * 4
        return 0xB4000000 | (((off >> 2) & 0x7FFFF) << 5) | rt

    # 0  cbz x0, zero_path          # local (±1 MB)
    # 1  ldr w8, [x24, #0xc]        # displaced
    # 2  b f7a270
    # zero_path:
    # 3  b f7a2d0
    zero_i = 3
    words = [
        cbz_x(0, 0, zero_i),
        0xB9400F08,                 # ldr w8, [x24, #0xc]
        B(at(2), 0xf7a270),
        B(at(3), 0xf7a2d0),
    ]
    for w in words:
        ctx.emit(w)
    ctx.put(site, [B(site, start)],
            'Mario M5b PC poll without Switch driver (cbz x0→f7a2d0)')


def tacticam_action_stubs(ctx):
    """Two BL 1aa5b0 sites (R43): 8a8468 / 8a84ac — optional host NT5BTAC1/2."""
    # Transparent host path must restore x0..x3 before BL 1aa5b0; slot=0 → original only.

    def one(site, site_hex, magic, label, prev4, prev8):
        ctx.site(site, site_hex)
        ctx.site(site - 4, prev4)
        ctx.site(site - 8, prev8)
        start = ctx.here()

        def at(i):
            return start + 4 * i

        def cbz_x(from_i, rt, to_i):
            off = (to_i - from_i) * 4
            return 0xB4000000 | (((off >> 2) & 0x7FFFF) << 5) | rt

        # 0  sub sp,#0x50
        # 1-5 save x0-x7,x29,x30
        # 6-7 adrp/add x16, slot
        # 8  ldr x16,[x16]
        # 9  cbz x16, orig
        # 10 ldr x0,[sp]
        # 11 ldr x1,[sp,#8]
        # 12 ldp x2,x3,[sp,#0x10]
        # 13 blr x16
        # 14 b restore
        # orig:
        # 15 ldr x0,[sp]
        # 16 ldr x1,[sp,#8]
        # 17 ldp x2,x3,[sp,#0x10]
        # 18 bl 1aa5b0
        # restore: ldp… b site+4
        orig_i = 15
        restore_i = 19
        words = [0] * 26
        words[0] = SUBI(31, 31, 0x50)
        words[1] = STP(0, 1, 31, 0)
        words[2] = STP(2, 3, 31, 0x10)
        words[3] = STP(4, 5, 31, 0x20)
        words[4] = STP(6, 7, 31, 0x30)
        words[5] = STP(29, 30, 31, 0x40)
        words[8] = 0xF9400210
        words[9] = cbz_x(9, 16, orig_i)
        words[10] = LDP(0, 1, 31, 0)
        words[11] = 0xD503201F  # nop (keeps slot count identical)
        words[12] = LDP(2, 3, 31, 0x10)
        words[13] = BLR(16)
        words[14] = B(at(14), at(restore_i))
        words[15] = LDP(0, 1, 31, 0)
        words[16] = 0xD503201F  # nop
        words[17] = LDP(2, 3, 31, 0x10)
        words[18] = BL(at(18), 0x1aa5b0)
        words[19] = LDP(0, 1, 31, 0)
        words[20] = LDP(2, 3, 31, 0x10)
        words[21] = LDP(4, 5, 31, 0x20)
        words[22] = LDP(6, 7, 31, 0x30)
        words[23] = LDP(29, 30, 31, 0x40)
        words[24] = ADDI(31, 31, 0x50)
        words[25] = B(at(25), site + 4)

        code_words = list(words)
        while (at(len(code_words)) & 7) != 0:
            code_words.append(0xD503201F)
        code_words.append(magic & 0xFFFFFFFF)
        code_words.append((magic >> 32) & 0xFFFFFFFF)
        slot_i = len(code_words)
        code_words.append(0)
        code_words.append(0)
        slot_addr = at(slot_i)
        code_words[6] = ADRP(16, at(6), slot_addr)
        code_words[7] = ADDI(16, 16, slot_addr & 0xFFF)
        for w in code_words:
            ctx.emit(w)
        ctx.put(site, [B(site, start)], label)

    one(0x8a8468, '5208e497', 0x4E54354254414331,  # NT5BTAC1
        'Mario M5b TACTICAM action tick (NT5BTAC1 else BL 1aa5b0)',
        'e00313aa', 'e1230091')
    one(0x8a84ac, '4108e497', 0x4E54354254414332,  # NT5BTAC2
        'Mario M5b TACTICAM action tick (NT5BTAC2 else BL 1aa5b0)',
        '74861891', 'e00313aa')


def mario_stubs(ctx):
    wwise_allocguard(ctx)
    mouse_tick_stub(ctx)
    mouse_pc_poll_stub(ctx)
    mouse_ui_tick_stub(ctx)
    mouse_widget_inverse_stub(ctx)
    tacticam_action_stubs(ctx)


STUBS = {_build_id: mario_stubs} if _is_mac else {}
BINDING = [
    dict(what="Kingdom Battle audio and input callbacks", now="build", goal="game", purpose="runtime",
         why="Pair the guest with the Native Tactics macOS host",
         checked="Main v589824 only, with instruction and host binding checks")
] if _is_mac else [
    dict(what="Kingdom Battle platform selection", now="host", goal="host", purpose="runtime",
         why="Only mac and mac-app enable the audio and input callbacks.")
]
