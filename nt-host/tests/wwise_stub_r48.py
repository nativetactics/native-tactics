"""Emit + lightly interpret Mario Wwise allocguard STUB (R48 register save/restore)."""
from __future__ import annotations

import struct
from typing import Any


class StubCtx:
    def __init__(self, base: int = 0x3D66000):
        self.base = base
        self.words: list[int] = []
        self.puts: list[tuple] = []

    def here(self) -> int:
        return self.base + 4 * len(self.words)

    def emit(self, w: int) -> None:
        self.words.append(w & 0xFFFFFFFF)

    def site(self, off: int, orig: str) -> None:
        pass

    def put(self, off: int, words: list[int], why: str) -> None:
        self.puts.append((off, list(words), why))


def emit_stub(wwise_allocguard) -> StubCtx:
    ctx = StubCtx()
    wwise_allocguard(ctx)
    return ctx


def disasm_lines(ctx: StubCtx) -> list[str]:
    from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM

    blob = b"".join(struct.pack("<I", w) for w in ctx.words)
    md = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
    return [f"{i.mnemonic} {i.op_str}" for i in md.disasm(blob, ctx.base)]


def run_stub(ctx: StubCtx, check_ret: int) -> tuple[str, dict[int, int], int]:
    """Return (path, regs, sp). path is 'continue' | 'ret' | error."""
    expect = {
        0: 0xAAAA0000,
        1: 0x20000,
        2: 0x2222,
        3: 0x3333,
        4: 0x4444,
        5: 0x5555,
        6: 0x6666,
        7: 0x7777,
        29: 0xDEAD29,
        30: 0xCA11E8,
    }
    regs: dict[Any, int] = {i: 0 for i in range(32)}
    regs.update(expect)
    regs[23] = 0x2323
    sp = 0x10000
    mem: dict[int, int] = {}
    words = list(ctx.words)
    magic = 0x4E543541414C4C4F
    check_idx = hit_idx = None
    for i in range(len(words) - 1):
        if words[i] == (magic & 0xFFFFFFFF) and words[i + 1] == ((magic >> 32) & 0xFFFFFFFF):
            hit_idx, check_idx = i + 2, i + 4
            break
    if check_idx is None:
        return "no-magic", dict(regs), sp
    CHECK_FN, CONTINUE = 0x7000, 0xEA67C4
    words[check_idx] = CHECK_FN & 0xFFFFFFFF
    words[check_idx + 1] = (CHECK_FN >> 32) & 0xFFFFFFFF
    words[hit_idx] = words[hit_idx + 1] = 0
    code = {ctx.base + 4 * i: words[i] for i in range(len(words))}
    pc = ctx.base
    blr_ret = 0
    for _ in range(250):
        if pc == CHECK_FN:
            regs[0] = check_ret & 0xFFFFFFFF
            for c in (1, 2, 3, 4, 5, 6, 7, 16):
                regs[c] = 0xBAD0000 + c
            pc = blr_ret
            continue
        if (pc & 0xFFFFFFFF) == CONTINUE:
            return "continue", dict(regs), sp
        w = code.get(pc)
        if w is None:
            return f"unmap:{pc:#x}", dict(regs), sp
        if w == 0xD65F03C0:
            return "ret", dict(regs), sp
        if (w & 0xFFFFFC1F) == 0xD63F0000:
            rn = (w >> 5) & 0x1F
            blr_ret = pc + 4
            regs[30] = pc + 4
            pc = regs[rn]
            continue
        if (w & 0xFC000000) == 0x14000000:
            imm = w & 0x3FFFFFF
            if imm & 0x2000000:
                imm -= 0x4000000
            pc = pc + imm * 4
            continue
        if (w & 0xFF000000) in (0xB4000000, 0x34000000):
            rt = w & 0x1F
            imm19 = (w >> 5) & 0x7FFFF
            if imm19 & 0x40000:
                imm19 -= 0x80000
            val = regs[rt] if (w & 0xFF000000) == 0xB4000000 else (regs[rt] & 0xFFFFFFFF)
            pc = pc + (imm19 * 4 if val == 0 else 4)
            continue
        if (w & 0xFF000010) == 0x54000000:
            imm19 = (w >> 5) & 0x7FFFF
            if imm19 & 0x40000:
                imm19 -= 0x80000
            taken = ((w & 0xF) == 3 and regs.get("_cf", 1) == 0)
            pc = pc + (imm19 * 4 if taken else 4)
            continue
        if (w & 0xFF20001F) == 0xEB00001F:
            rn, rm = (w >> 5) & 0x1F, (w >> 16) & 0x1F
            regs["_cf"] = 1 if regs[rn] >= regs[rm] else 0
            pc += 4
            continue
        if w == 0xD2A00030:
            regs[16] = 0x10000
            pc += 4
            continue
        if (w & 0xFF000000) == 0xD1000000:
            rd, rn, imm = w & 0x1F, (w >> 5) & 0x1F, (w >> 10) & 0xFFF
            if rd == 31 and rn == 31:
                sp -= imm
            else:
                regs[rd] = (regs[rn] - imm) & ((1 << 64) - 1)
            pc += 4
            continue
        if (w & 0xFF800000) == 0x91000000:
            rd, rn = w & 0x1F, (w >> 5) & 0x1F
            imm = (w >> 10) & 0xFFF
            if (w >> 22) & 1:
                imm <<= 12
            if rd == 31 and rn == 31:
                sp += imm
            else:
                regs[rd] = (regs[rn] + imm) & ((1 << 64) - 1)
            pc += 4
            continue
        if (w & 0xFFC00000) == 0xA9000000:
            rt, rt2, rn = w & 0x1F, (w >> 10) & 0x1F, (w >> 5) & 0x1F
            imm = (w >> 15) & 0x7F
            if imm & 0x40:
                imm -= 0x80
            off = imm * 8
            base = sp if rn == 31 else regs[rn]
            mem[base + off] = regs[rt]
            mem[base + off + 8] = regs[rt2]
            pc += 4
            continue
        if (w & 0xFFC00000) == 0xA9400000:
            rt, rt2, rn = w & 0x1F, (w >> 10) & 0x1F, (w >> 5) & 0x1F
            imm = (w >> 15) & 0x7F
            if imm & 0x40:
                imm -= 0x80
            off = imm * 8
            base = sp if rn == 31 else regs[rn]
            regs[rt] = mem.get(base + off, 0)
            regs[rt2] = mem.get(base + off + 8, 0)
            pc += 4
            continue
        if (w & 0xFFC00000) == 0xA9800000:
            rt, rt2, rn = w & 0x1F, (w >> 10) & 0x1F, (w >> 5) & 0x1F
            imm = (w >> 15) & 0x7F
            if imm & 0x40:
                imm -= 0x80
            off = imm * 8
            if rn == 31:
                sp += off
                mem[sp] = regs[rt]
                mem[sp + 8] = regs[rt2]
            pc += 4
            continue
        if (w & 0xFFC00000) == 0xA8C00000:
            rt, rt2, rn = w & 0x1F, (w >> 10) & 0x1F, (w >> 5) & 0x1F
            imm = (w >> 15) & 0x7F
            if imm & 0x40:
                imm -= 0x80
            off = imm * 8
            if rn == 31:
                regs[rt] = mem.get(sp, 0)
                regs[rt2] = mem.get(sp + 8, 0)
                sp += off
            pc += 4
            continue
        if (w & 0xFFC00000) == 0xF9400000:
            rt, rn = w & 0x1F, (w >> 5) & 0x1F
            imm = ((w >> 10) & 0xFFF) * 8
            addr = regs[rn] + imm
            if addr >= ctx.base and (addr - ctx.base) % 4 == 0:
                idx = (addr - ctx.base) // 4
                lo = words[idx] if idx < len(words) else 0
                hi = words[idx + 1] if idx + 1 < len(words) else 0
                regs[rt] = lo | (hi << 32)
            else:
                regs[rt] = mem.get(addr, 0)
            pc += 4
            continue
        if (w & 0x9F000000) == 0x90000000:
            rd = w & 0x1F
            immlo, immhi = (w >> 29) & 3, (w >> 5) & 0x7FFFF
            imm = (immhi << 2) | immlo
            if imm & (1 << 20):
                imm -= 1 << 21
            regs[rd] = ((pc >> 12) + imm) << 12
            pc += 4
            continue
        if (w & 0xFFE0FFE0) == 0xAA0003E0:
            regs[w & 0x1F] = regs[(w >> 16) & 0x1F]
            pc += 4
            continue
        if w == 0x2A0003F1:
            regs[17] = regs[0] & 0xFFFFFFFF
            pc += 4
            continue
        if w == 0x52800031:
            regs[17] = 1
            pc += 4
            continue
        if w == 0xAA1F03E0:
            regs[0] = 0
            pc += 4
            continue
        if w == 0xF81C0FF7:
            sp -= 0x40
            mem[sp] = regs[23]
            pc += 4
            continue
        if w == 0xD503201F:
            pc += 4
            continue
        return f"unk:{w:08x}@{pc:#x}", dict(regs), sp
    return "timeout", dict(regs), sp


EXPECT_REGS = {
    0: 0xAAAA0000,
    1: 0x20000,
    2: 0x2222,
    3: 0x3333,
    4: 0x4444,
    5: 0x5555,
    6: 0x6666,
    7: 0x7777,
    29: 0xDEAD29,
    30: 0xCA11E8,
}
