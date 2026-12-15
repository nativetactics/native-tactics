"""XCOM 2 Collection: War of the Chosen (p2, 0100D0B00FB74002) — native PC mouse & keyboard hooks."""

from nso_asm import ADDI, B, BLR, BR, LDP, LDRX, MOVX, NOP, STP, STRX, SUBI

ret = 0xD65F03C0
zero_position = 0xF900005F  # str xzr, [x2]

# Verified ARM64 stub for EX_JumpIfNot (NTXCRAY0) — preserves x0..x17, x30, nzcv, q0..q31.
_ray_guard_words = (
    0xB9400FE8, 0x34000928, 0x51027E88, 0x34000068, 0x51031688, 0x35000888,
    0xD10A83FF, 0xA90847F0, 0x580008D0, 0xB40007D0, 0xA90007E0, 0xA9010FE2,
    0xA90217E4, 0xA9031FE6, 0xA90427E8, 0xA9052FEA, 0xA90637EC, 0xA9073FEE,
    0xD53B4211, 0xA90947FE, 0xAD0507E0, 0xAD060FE2, 0xAD0717E4, 0xAD081FE6,
    0xAD0927E8, 0xAD0A2FEA, 0xAD0B37EC, 0xAD0C3FEE, 0xAD0D47F0, 0xAD0E4FF2,
    0xAD0F57F4, 0xAD105FF6, 0xAD1167F8, 0xAD126FFA, 0xAD1377FC, 0xAD147FFE,
    0xAA1303E0, 0xB942AFE1, 0x2A1403E2, 0xD63F0200, 0xAD4507E0, 0xAD460FE2,
    0xAD4717E4, 0xAD481FE6, 0xAD4927E8, 0xAD4A2FEA, 0xAD4B37EC, 0xAD4C3FEE,
    0xAD4D47F0, 0xAD4E4FF2, 0xAD4F57F4, 0xAD505FF6, 0xAD5167F8, 0xAD526FFA,
    0xAD5377FC, 0xAD547FFE, 0xA94947FE, 0xD51B4211, 0x2A0003F1, 0xA94007E0,
    0xA9410FE2, 0xA94217E4, 0xA9431FE6, 0xA94427E8, 0xA9452FEA, 0xA94637EC,
    0xA9473FEE, 0x2A1103E8, 0xA94847F0, 0x910A83FF, 0x14000004, 0xA94847F0,
    0x910A83FF, 0xB9400FE8, 0xDEAD7AB5, 0xD503201F, 0x4358544E, 0x30594152,
    0x00000000, 0x00000000,
)

# Verified ARM64 stub for EX_VirtualFunction (NTXCFOC0).
_focus_guard_words = (
    0x580002D0, 0xB4000210, 0xD10183FF, 0xA90007E0, 0xA9017BE2, 0xAD0107E0,
    0xAD020FE2, 0xAA0103E0, 0xAA0203E1, 0xD63F0200, 0x2A0003F1, 0xAD420FE2,
    0xAD4107E0, 0xA9417BE2, 0xA94007E0, 0x910183FF, 0x35000071, 0xF9401428,
    0xDEAD7AB5, 0xD65F03C0, 0x4358544E, 0x30434F46, 0x00000000, 0x00000000,
)


def _emit_viewport_xy(ctx, entry, store, signature):
    ctx.site(entry, signature)
    if ctx.here() % 8:
        ctx.emit(NOP)
    start = ctx.here()
    ctx.emit(0x58000110)  # ldr x16, start + 32
    ctx.emit(0xB4000070)  # cbz x16, start + 16
    ctx.emit(MOVX(0, 2))
    ctx.emit(BR(16))
    ctx.emit(zero_position)
    ctx.emit(ret)
    ctx.emit(int.from_bytes(b"NTXC", "little"))
    ctx.emit(int.from_bytes(b"MXY0", "little"))
    ctx.emit(0)
    ctx.emit(0)
    ctx.put(store, [B(store, start)], "XCOM 2 WotC: viewport mouse position (NTXCMXY0)")


def _emit_dispatch(ctx, entry, signature, marker, can_override=False):
    ctx.site(entry, signature)
    if ctx.here() % 8:
        ctx.emit(NOP)
    start = ctx.here()
    stack_size = 208
    trace = [SUBI(31, 31, stack_size)]
    for pair in range(4):
        trace.append(STP(pair * 2, pair * 2 + 1, 31, pair * 16))
    for pair in range(4):
        trace.append(0xAD000000 | ((4 + pair * 2) << 15) | ((pair * 2 + 1) << 10)
                     | (31 << 5) | (pair * 2))
    trace.extend((STRX(30, 31, 24), BLR(16)))
    if can_override:
        trace.append(MOVX(16, 0))
    trace.append(LDRX(30, 31, 24))
    for pair in range(4):
        trace.append(0xAD400000 | ((4 + pair * 2) << 15) | ((pair * 2 + 1) << 10)
                     | (31 << 5) | (pair * 2))
    for pair in range(4):
        trace.append(LDP(pair * 2, pair * 2 + 1, 31, pair * 16))
    trace.append(ADDI(31, 31, stack_size))
    if can_override:
        trace.extend((0x34000050, ret))  # cbz w16, fallback; ret

    fallback = start + (2 + len(trace)) * 4
    m_addr = (fallback + 8 + 7) & ~7
    slot = m_addr + 8
    ctx.emit(0x58000000 | (((slot - start) // 4) << 5) | 16)
    ctx.emit(0xB4000000 | (((fallback - start - 4) // 4) << 5) | 16)
    for insn in trace:
        ctx.emit(insn)
    ctx.emit(int.from_bytes(bytes.fromhex(signature[:8]), "little"))
    ctx.emit(B(fallback + 4, entry + 4))
    if ctx.here() < m_addr:
        ctx.emit(NOP)
    ctx.emit(int.from_bytes(marker[:4], "little"))
    ctx.emit(int.from_bytes(marker[4:], "little"))
    ctx.emit(0)
    ctx.emit(0)
    ctx.put(entry, [B(entry, start)], f"XCOM 2 WotC: native mouse hook ({marker.decode()})")


def _emit_vm_guard(ctx, site, signature, words, desc):
    ctx.site(site, signature)
    if ctx.here() % 8:
        ctx.emit(NOP)
    start = ctx.here()
    for w in words:
        if w == 0xDEAD7AB5:
            ctx.emit(B(ctx.here(), site + 4))
        else:
            ctx.emit(w)
    ctx.put(site, [B(site, start)], desc)


def enable_xcom_mouse_p2(ctx):
    _emit_viewport_xy(
        ctx, 0x6CA0E0, 0x6CA0FC,
        "281440f908050091281400f9283040f9090140b929791e12090100b95f0000f9c0035fd6",
    )
    _emit_dispatch(
        ctx, 0x7EB9F0,
        "ff0302d1e81300fdfc1700f9fb6b03a9f96304a9f75b05a9f55306a9f37b07a9",
        b"NTXCKEYT",
    )
    _emit_dispatch(
        ctx, 0x7EBBE0,
        "ff0302d1e923026dfb6b03a9f96304a9f75b05a9f55306a9f37b07a908a041b9",
        b"NTXCAXMD",
    )
    _emit_dispatch(
        ctx, 0x7EC180,
        "ef3bb66ded33016deb2b026de923036dfc6f04a9fa6705a9f85f06a9f65707a9",
        b"NTXCVPTH",
    )
    _emit_dispatch(
        ctx, 0x10D5850,
        "ff0301d1f55302a9f37b03a9f30301aa38000094400300b4",
        b"NTXCABXY",
        can_override=True,
    )
    _emit_vm_guard(
        ctx, 0x229540,
        "e80f40b9a8000035680e40f9084140f9",
        _ray_guard_words,
        "XCOM 2 WotC: tactical ray & follow-cursor camera guard (NTXCRAY0)",
    )
    _emit_vm_guard(
        ctx, 0x228240,
        "281440f9038540f8281400f97dfbff17",
        _focus_guard_words,
        "XCOM 2 WotC: focus-loss LMB release guard (NTXCFOC0)",
    )


STUBS = {
    "2aa620f5acda97547bac99de9bfb8f03": enable_xcom_mouse_p2,
}

BINDING = [{'what': 'Tactical viewport coordinates and input dispatch',
  'now': 'build',
  'goal': 'game',
  'purpose': 'runtime',
  'why': 'Each program has its own UE3 viewport and tactical input call sites.',
  'kept': 'Fixed addresses and expected instructions are specific to the registered main. Other builds need '
          'their own verification.'}]
