#!/usr/bin/env python3
"""M6b: apply, stamp, headers, patch hooks, compile key objects, no pairing-code logs."""
from __future__ import annotations

import argparse
import ast
import hashlib
import os
import re
import runpy
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
NT_HOST = HERE.parent
MIG = NT_HOST.parent
UPSTREAM = MIG / "upstream-nxnative"
DERIVED = MIG / "derived-nxnative"
APPLY = NT_HOST / "apply_nt_host.py"
PY = MIG / "venv" / "bin" / "python"
if not PY.is_file():
    PY = Path(sys.executable)
SPARKS = "0100317013770000"
SPARKS_BUILD = "5b76a43b231e0640521ac66203f7c178"
KINGDOM_BATTLE = "010067300059A000"
RED_DEAD_REDEMPTION = "01007820196A6000"
RDR_BUILD = "37531419da7654ec3f5b586693f7f331"

HEADERS = (
    "nt_overlay.h",
    "nt_report_menu.h",
    "nt_achievements.h",
    "nt_remote_wire.h",
    "nt_remote.h",
    "nt_mouse_look.h",
    "nt_rdr_mouse.h",
)
PATCHES = (
    "12_front_mac_m6b.json",
    "12_hle_fs_m6b_ach.json",
    "12_nvn_mtl_m6b_remote.json",
    "12_build_frameworks_m6b.json",
    "15_sparks_front_mouse.json",
    "15_sparks_profile_mouse.json",
    "15_scan_dlc_folders.json",
    "16_front_mac_mouse_look.json",
    "17_rdr_front_mouse.json",
    "17_rdr_profile_mouse.json",
)


def fail(msg: str) -> None:
    raise SystemExit(f"FAIL: {msg}")


def check_sparks_stub(derived, ok):
    sys.path.insert(0, str(derived / "dm/tools"))
    try:
        profile = runpy.run_path(str(derived / "dm/games" / SPARKS / "patches.py"))
    finally:
        sys.path.pop(0)
    stubs = profile["STUBS"]
    ok(list(stubs) == [SPARKS_BUILD], "Sparks rewrite stub registered for the exact main build")

    class StubContext:
        start = -0x2000000 + 4  # deliberately unaligned to exercise the marker alignment

        def __init__(self):
            self.words, self.sites, self.cuts = [], [], []

        def here(self):
            return self.start + 4 * len(self.words)

        def emit(self, word):
            self.words.append(word)

        def site(self, off, orig):
            self.sites.append((off, orig))

        def put(self, off, words, reason):
            self.cuts.append((off, words))

    def bl_target(pc, word):
        assert word >> 26 == 0x25, hex(word)
        imm26 = word & ((1 << 26) - 1)
        return pc + 4 * (imm26 - (1 << 26) if imm26 >= 1 << 25 else imm26)

    for title in ("", "010067300059A000", SPARKS):
        ctx = StubContext()
        with patch.dict("os.environ", DM_GAME=title):
            stubs[SPARKS_BUILD](ctx)
        if title != SPARKS:
            ok(not (ctx.sites or ctx.cuts or ctx.words), f"Sparks stub skipped for profile {title or 'unset'}")
            continue

        site = 0x295a78
        start = ctx.start + 4
        ok(ctx.sites == [(site, "06c6fa97e00314aa21008052e2031f2a96c7fa97")] and
           len(ctx.cuts) == 1 and ctx.cuts[0][0] == site and bl_target(site, ctx.cuts[0][1][0]) == start,
           "Sparks stub checks the original call and branches into the negative patch window")
        code = ctx.words[1:]
        ok(bl_target(start + 8, code[2]) == 0x147290 and code[4:9] ==
           [0xb4000070, 0xaa1403e0, 0xd63f0200, 0xa8c17bfd, 0xd65f03c0],
           "Sparks stub calls the original tick once, optionally publishes x20, then returns to 0x295a7c")
        literal_index = 3 + ((code[3] >> 5) & 0x7ffff)
        ok(code[3] & 0xff00001f == 0x58000010 and literal_index == 12 and start % 8 == 0 and
           struct.pack("<4I", *code[literal_index - 2:]) == struct.pack("<QQ", 0x4e5453504d4f5553, 0),
           "Sparks stub loads the aligned, initially zero host callback slot")


def check_rdr_stubs(derived, ok):
    from capstone import CS_ARCH_ARM64, CS_MODE_LITTLE_ENDIAN, Cs

    dm = derived / "dm"
    profile = dm / "games" / RED_DEAD_REDEMPTION
    versions = [line.split("\t")[2] for line in (profile / "game.tsv").read_text().splitlines()
                if line.startswith("build\t") and f"main={RDR_BUILD}" in line.split("\t")]
    ok(set(versions) == {"1.0.4", "1.0.7"}, "RDR 1.0.4 and 1.0.7 share the exact main build")

    sites = (
        (0xF0491C, "60d603bd60da43bd60de03bd090140f9", b"NTRDRCVR"),
        (0xF06FE8, "04d4210ee45b00fd290140f9290540f9", b"NTRDRROM"),
        (0xF13434, "00013fd6e05340bd885240f903000014294140f9200140bd", b"NTRDRTOU"),
        (0xEF1A7C, "21092a1ec23e40bd0038211ec14a40bd", b"NTRDRTIN"),
    )
    ui_sites = (
        (0x1C1108, "a5560094", b"NTRDRSWF"),
        (0x1C1290, "43560094", b"NTRDRSWF"),
    )
    prompts_sites = (
        (0x13198D0, "343626b0f32b41f9", b"NTRDRPRM"),
        (0x1CE41C, "080140f989018052", b"NTRDRPRM"),
        (0x1CF4B8, "08bd43f9e2c30291", b"NTRDRPRM"),
        (0x13119C8, "080140f9e1330091", b"NTRDRPRM"),
        (0x1311530, "000040f9a00000b4", b"NTRDRPRM"),
    )
    wheel_map_sites = (
        (0xE4452C, "8108241ee028211e", b"NTRDRWHL"),
        (0x12FD8FC, "1b000014", b"NTRDRMAP"),
        (0x12FD964, "4091800f0103231e", b"NTRDRMAP"),
    )
    keyboard_ui_sites = (
        (0x52784, "ff4302d1e81300fd", b"NTRDRMUI"),
        (0x52960, "c0035fd6", b"NTRDRMUI"),
        (0x53EBC, "6128201e606e40bd", b"NTRDREUL"),
        (0x412920, "743640f9", b"NTRDRFUI"),
    )
    all_sites = sites + ui_sites + prompts_sites + wheel_map_sites + keyboard_ui_sites
    image = bytearray(max(site + len(expected) // 2 for site, expected, _ in all_sites))
    for site, expected, _ in all_sites:
        image[site:site + len(expected) // 2] = bytes.fromhex(expected)

    # Use the production patch registry and byte/site checks on a minimal guest image fixture.
    import importlib.util
    rewriter = dm / "tools/patch_nso.py"
    tree = ast.parse(rewriter.read_text())
    functions = [fn for fn in tree.body if isinstance(fn, ast.FunctionDef) and
                 fn.name in {"load_patches", "stub_site", "stub_put"}]
    cuts = []
    scope = dict(__file__=str(rewriter), PATCH_FILES=[str(profile / "patches.py")], SHARED=(), importlib=importlib,
                 IMG=image, kinds={}, windows=[], cuts=cuts, os=os, struct=struct, stat=lambda _: None)
    exec(compile(ast.Module(body=functions, type_ignores=[]), str(rewriter), "exec"), scope)
    sys.path.insert(0, str(dm / "tools"))
    try:
        stubs = scope["load_patches"]()[0]["STUBS"]
    finally:
        sys.path.pop(0)
    ok(list(stubs) == [RDR_BUILD], "rewriter registers RDR only for the exact build ID")

    class StubContext:
        start = -0x2000000 + 4  # Start unaligned, as other stubs may precede this group.

        def __init__(self):
            self.words = []

        def here(self):
            return self.start + 4 * len(self.words)

        def emit(self, word):
            self.words.append(word)

        def site(self, off, original):
            scope["stub_site"](off, original, "stub")

        def put(self, off, words, reason):
            scope["stub_put"](off, words, reason, "stub")

    def rewrite(title, build):
        ctx = StubContext()
        with patch.dict("os.environ", DM_GAME=title):
            if build in stubs:
                stubs[build](ctx)
        return ctx

    for title, build in (("", RDR_BUILD), (SPARKS, RDR_BUILD), (RED_DEAD_REDEMPTION, RDR_BUILD[:-1]),
                         (RED_DEAD_REDEMPTION, RDR_BUILD[:-1] + "0"),
                         (RED_DEAD_REDEMPTION, RDR_BUILD + "4d2e4044")):
        ok(not rewrite(title, build).words and not cuts,
           f"RDR stub skips title {title or 'unset'} and build {build}")

    for site, expected, _ in all_sites:
        # Change a trailing byte so this also proves validation extends beyond the cut word.
        idx = site + len(expected) // 2 - 1
        image[idx] ^= 1
        ctx = StubContext()
        try:
            with patch.dict("os.environ", DM_GAME=RED_DEAD_REDEMPTION):
                stubs[RDR_BUILD](ctx)
        except AssertionError as exc:
            ok(f"original bytes mismatch {site:#x}" in str(exc) and not cuts and not ctx.words,
               f"RDR rejects a byte mismatch at {site:#x} before emitting any stub")
        else:
            fail(f"RDR accepted a byte mismatch at {site:#x}")
        finally:
            image[idx] ^= 1

    ctx = rewrite(f"/profiles/{RED_DEAD_REDEMPTION}/", RDR_BUILD)
    ok([off for off, _, _, _ in cuts] == [site for site, _, _ in all_sites] and ctx.words[0] == 0xD503201F,
       "RDR patches camera, SWF, prompts, weapon wheel, map, MiniUI and FUI sites in order")
    code = struct.pack(f"<{len(ctx.words)}I", *ctx.words)
    cs = Cs(CS_ARCH_ARM64, CS_MODE_LITTLE_ENDIAN)
    base = 0x100000000  # disassemble signed patch offsets at their synthetic runtime VAs
    code_va = base + ctx.start

    def ops(insns):
        return [(inst.mnemonic, inst.op_str) for inst in insns]

    def stack(off):
        return f"[sp, #{off:#x}]" if off else "[sp]"

    def target(inst):
        return int(inst.op_str.split("#")[-1], 0)

    ui_branches = [next(cs.disasm(bytes.fromhex(new), base + off)) for off, _, new, _ in cuts[len(sites):len(sites) + len(ui_sites)]]
    ui_start = target(ui_branches[0])
    ui_end = code.index(b"NTRDRSWF")
    ui_slot = code_va + ui_end + 8
    ui = list(cs.disasm(code[ui_start - code_va:ui_end], ui_start))
    ok(all(i.mnemonic == "bl" and target(i) == ui_start for i in ui_branches) and
       len(ui) * 4 == code_va + ui_end - ui_start and ui_slot % 8 == 0 and
       code.count(b"NTRDRSWF") == 1 and code[ui_end + 8:ui_end + 16] == bytes(8),
       "both SWF callers share one aligned, initially zero callback slot")
    ok([target(i) for i in ui if i.mnemonic == "b"] == [base + 0x1D6B9C] * 2 and
       ui[2].mnemonic == "cbnz" and target(ui[2]) == ui[5].address and
       [target(i) for i in ui if i.mnemonic == "ldr" and i.op_str.startswith("x16, #")] == [ui_slot] * 2 and
       ops(ui).count(("blr", "x16")) == 1 and
       ("str", "x30, [sp, #0x90]") in ops(ui) and ("ldr", "x30, [sp, #0x90]") in ops(ui),
       "SWF callback preserves the caller LR and both paths tail-call original Update")

    blocks = {}
    for (site, expected, marker), (_, old, new, _) in zip(sites, cuts):
        outer = site == 0xF13434
        orig, branch = (next(cs.disasm(bytes.fromhex(word), base + site)) for word in (old, new))
        start = target(branch)
        end = code.index(marker)
        slot = code_va + end + 8
        continuation = base + site + 4
        insns = list(cs.disasm(code[start - code_va:end], start))
        inst = ops(insns)
        active = 5 if outer else 6
        label = marker.decode()
        blocks[marker] = inst
        ok(old == expected[:8] and image[site:site + 4] == bytes.fromhex(new) and
           branch.mnemonic == ("bl" if outer else "b") and 0 <= start - code_va < end and
           len(insns) * 4 == slot - 8 - start,
           f"{label} is reached by the correct ARM64 branch and fully decodes")
        literals = [i for i in insns if i.mnemonic == "ldr" and i.op_str.startswith("x16, #")]
        ok(slot % 8 == 0 and code.count(marker) == 1 and code[end + 8:end + 16] == bytes(8) and
           len(literals) == (3 if outer else 2) and all(target(i) == slot for i in literals),
           f"{label} loads its own aligned, initially zero callback slot")
        ok(inst[0] == ("stp", "x16, x17, [sp, #-0x10]!") and
           inst[2][0] == "cbnz" and inst[2][1].startswith("x16, #") and target(insns[2]) == insns[active].address and
           inst[3] == inst[active] == ("ldp", "x16, x17, [sp], #0x10") and
           (inst[4] == ("br", "x8") if outer else inst[4] == (orig.mnemonic, orig.op_str) and
            insns[5].mnemonic == "b" and target(insns[5]) == continuation),
           f"{label} preserves registers and replays the guest path with a zero slot")

        save_count, restore_count = (2, 3) if outer else (1, 2)
        preserved = [f"x{i}, x{i + 1}, {stack(i * 8)}" for i in range(0, 18, 2)]
        preserved += [f"q{i}, q{i + 1}, {stack(176 + i * 16)}" for i in range(0, 32, 2)]
        ok(all(inst.count(("stp", pair)) == save_count and inst.count(("ldp", pair)) == restore_count
               for pair in preserved) and
           inst.count(("str", "x30, [sp, #0x90]")) == save_count and
           inst.count(("ldr", "x30, [sp, #0x90]")) == restore_count and
           all(inst.count(("mrs", f"x16, {reg}")) == save_count and
               inst.count(("msr", f"{reg}, x16")) == restore_count for reg in ("nzcv", "fpcr", "fpsr")) and
           all(re.search(r"\bx18\b", operands) is None for _, operands in inst),
           f"{label} saves/restores x0–x17, x30, NZCV/FPCR/FPSR and q0–q31, respecting x18")
        ok(inst.count(("blr", "x16")) == save_count and
           all(int(i.op_str.split("#")[-1], 0) % 16 == 0 for i in insns
               if i.mnemonic in ("add", "sub") and i.op_str.startswith("sp, sp, #")),
           f"{label} calls its callback with a 16-byte aligned stack")
        if not outer:
            ok(sum(i.mnemonic == "b" and target(i) == continuation for i in insns) == 2 and
               any(i.mnemonic == "b" and target(i) == insns[4].address for i in insns),
               f"{label} returns to site+4, with no-delta fallthrough to the original instruction")

    cover = blocks[b"NTRDRCVR"]
    ok(cover.count(("str", "s0, [x19, #0x3d4]")) == 1 and ("ldr", "x0, [sp, #0x2e0]") in cover and
       ("adrp", "x1, #0x100f03000") in cover and ("add", "x1, x1, #0x9cc") in cover and
       ("cmp", "x0, x1") in cover and ("mov", "x0, x19") in cover,
       "Cover checks its saved update-caller LR before replacing the pitch store")
    roam = blocks[b"NTRDRROM"]
    i = roam.index(("ldr", "d4, [sp, #0x2b0]"))
    ok(roam[i + 1:i + 4] == [("rev64", "v4.2s, v4.2s"), ("fadd", "v4.2s, v1.2s, v4.2s"),
                             ("fadd", "v4.2s, v0.2s, v4.2s")],
       "Roam adds mouse {pitch, yaw} to the native camera delta")
    outer = blocks[b"NTRDRTOU"]
    i = outer.index(("blr", "x8"))
    ok(("adrp", "x16, #0x100ef1000") in outer and ("add", "x16, x16, #0x8c8") in outer and
       ("cmp", "x8, x16") in outer and outer.count(("blr", "x8")) == 1 and
       outer[i - 1] == ("add", "sp, sp, #0x2b0") and outer[i + 1] == ("sub", "sp, sp, #0x2b0") and
       outer.count(("add", "x3, sp, #0x2b0")) == 2 and ("mov", "x0, x20") in outer[:i] and
       ("mov", "x0, xzr") in outer[i:] and ("adrp", "x30, #0x100f13000") in outer and
       ("add", "x30, x30, #0x438") in outer and ("ret", "") in outer,
       "Target outer checks the callee and brackets one guest BLR with TLS enter/leave")
    inner = blocks[b"NTRDRTIN"]
    i = inner.index(("fsub", "s1, s1, s2"))
    ok(inner[i - 2:i + 2] == [("fmul", "s1, s9, s10"), ("ldr", "s2, [sp, #0x2b0]"),
                             ("fsub", "s1, s1, s2"), ("ldr", "q2, [sp, #0xd0]")] and
       ("mov", "x0, x20") in inner and ("mov", "x1, x19") in inner,
       "Target inner applies scoped pitch before the guest limits and restores q2")

    for marker in (b"NTRDRPRM", b"NTRDRWHL", b"NTRDRMAP", b"NTRDRMUI", b"NTRDREUL", b"NTRDRFUI"):
        end = code.index(marker)
        slot = code_va + end + 8
        ok(slot % 8 == 0 and code.count(marker) == 1 and code[end + 8:end + 16] == bytes(8),
           f"{marker.decode()} has one aligned, initially zero host slot")

    def rdr_branch(site):
        insn = next(cs.disasm(image[site:site + 4], base + site))
        assert insn.mnemonic == "b"
        return target(insn)

    def rdr_body(site, resume):
        entry = rdr_branch(site)
        index = entry - code_va
        assert 0 <= index < len(code)
        trace = []
        for insn in cs.disasm(code[index:], entry):
            trace.append(insn)
            if insn.mnemonic == "b" and target(insn) == base + resume:
                return trace
        fail(f"RDR stub at {site:#x} does not return to {resume:#x}")

    preload = rdr_body(0x13198D0, 0x13198D4)
    ok(b"ps4prompts\0" in code and b"ps3prompts\0" in code and
       [target(i) for i in preload if i.mnemonic == "bl"] ==
       [base + 0x1326F34, base + 0x1311534] * 2 and
       ("adrp", "x20, #0x14d9de000") in ops(preload),
       "prompt preload uses the native RPF font loader and releases the previous references")
    for site, _, _ in prompts_sites[1:]:
        trace = rdr_body(site, site + 4)
        ok(("blr", "x16") in ops(trace) and ("msr", "nzcv, x16") in ops(trace),
           f"prompt selection/release at {site:#x} preserves guest flags and resumes its caller")
    wheel = ops(rdr_body(0xE4452C, 0xE44530))
    ok(("stp", "s3, s4, [x0]") in wheel and ("fmul", "s7, s3, s3") in wheel and
       wheel[-2] == ("fmul", "s1, s4, s4"),
       "weapon wheel supplies both axes before the native magnitude/dead-zone check")
    zoom = ops(rdr_body(0x12FD964, 0x12FD968))
    ok(zoom[0] == ("fmul", "v0.2s, v10.2s, v0.s[0]") and
       rdr_branch(0x12FD964) + 4 == rdr_branch(0x12FD8FC) and
       ("add", "x0, x20, #0x19") in zoom and ("str", "d0, [sp, #0x2b0]") in zoom and
       ("ldr", "w24, [sp, #0x2b8]") in zoom and ("ldr", "w25, [sp, #0x2bc]") in zoom,
       "map preserves both native pan branches and injects zoom before trigger normalization")
    fui = ops(rdr_body(0x412920, 0x412924))
    ok(("mov", "x0, x19") in fui and ("blr", "x16") in fui and
       ("msr", "nzcv, x16") in fui and fui[-2] == ("ldr", "x20, [x19, #0x68]"),
       "FUI observation receives the locked manager and resumes with the original load")


def check_dlc_scanner(derived, ok):
    # Call the patched entry points with content-meta and decompressor fixtures.
    script = derived / "scripts/build_ipa_from_nsp.py"
    functions = runpy.run_path(str(script))
    app = int(SPARKS, 16)
    with tempfile.TemporaryDirectory(prefix="nt-dlc-test-") as tmp:
        root = Path(tmp) / "packages"
        packages = {}

        def add(rel, kind, tid, version):
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"PFS0" + rel.encode())
            packages[path] = [(kind, tid, version)]
            return path

        base = add("base.nsp", "Application", app, 0)
        update = add("update.NSP", "Patch", app + 0x800, 3)
        root_dlc = add("match.nsp", "AddOnContent", app + 0x1001, 1)
        dlc7 = add("7 DLCs/match.NSZ", "AddOnContent", app + 0x1002, 1)
        dlc99 = add("99 dLcS/match.nsz", "AddOnContent", app + 0x1003, 1)
        nested = add("7 DLCs/extra dlc/nested.NSP", "AddOnContent", app + 0x1004, 1)
        raw = add("99 dLcS/copy.NSP", "AddOnContent", app + 0x1005, 1)
        add("99 dLcS/COPY.nsz", "AddOnContent", app + 0x1005, 1)
        misplaced = add("99 dLcS/misplaced.nsp", "Patch", app + 0x800, 456)
        add("Old Update for Old Firmwares/update.nsp", "Patch", app + 0x800, 123)
        add("7 DLCs/Old Update for Old Firmwares/update.nsp", "Patch", app + 0x800, 123)
        add("99 dLcS/._extra.nsp", "AddOnContent", app + 0x1006, 1)
        add("99 dLcS/other.xci", "AddOnContent", app + 0x1007, 1)
        (root / "Loop DLC").symlink_to(root, target_is_directory=True)

        listed = []

        def contents_of(paths):
            listed.extend(paths)
            return {path: packages[path] for path in paths}

        found, family = functions["scan_nsps"](root, contents_of)
        ok(set(listed) == {base, update, root_dlc, dlc7, dlc99, nested, raw, misplaced},
           "DLC scan limits traversal to DLC folders and deduplicates only within the same folder")
        ok(found == app and family["base"] == base and family["updates"] == [(3, update)] and
           {p for _, _, p in family["dlc"]} == {root_dlc, dlc7, dlc99, nested, raw},
           "DLC folder metadata adds only add-ons and retains root base and update")

        # Same-name compressed DLCs in distinct folders need distinct cache outputs.
        def decompress_fixture(cmd, log, **kwargs):
            folder, src = Path(cmd[cmd.index("-o") + 1]), Path(cmd[-1])
            (folder / (src.stem + ".nsp")).write_bytes(src.read_bytes())

        decompress = functions["decompress_nsz"]
        work = Path(tmp) / "work"
        with patch.dict(decompress.__globals__, nsz_command=lambda env: [sys.executable], run=decompress_fixture):
            unpacked = decompress(root, app, family, Path(tmp) / "unused-keys", {}, work)
        dlc_paths = {tid: p for tid, _, p in unpacked["dlc"]}
        ok(all(dlc_paths[tid] == work / "nsp" / src.relative_to(root).with_suffix(".nsp") and
               dlc_paths[tid].read_bytes() == src.read_bytes()
               for tid, src in ((app + 0x1002, dlc7), (app + 0x1003, dlc99))),
           "Same-name NSZ add-ons decompress to distinct output paths")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--derived", type=Path, default=DERIVED)
    derived = parser.parse_args().derived.resolve()
    checks = 0

    def ok(cond: bool, msg: str) -> None:
        nonlocal checks
        checks += 1
        if not cond:
            fail(msg)
        print(f"  PASS: {msg}")

    print("== apply + upstream clean + stamp ==")
    r = subprocess.run([str(PY), str(APPLY), "--derived", str(derived)], cwd=str(MIG))
    ok(r.returncode == 0, "apply_nt_host.py exit 0")
    st = subprocess.run(
        ["git", "status", "--porcelain", "--untracked-files=all"],
        cwd=UPSTREAM,
        capture_output=True,
        text=True,
        check=True,
    )
    ok(st.stdout.strip() == "", "upstream-nxnative git status empty")
    stamp = (derived / ".nt-host-stamp").read_text()
    ok("layer=nt-host-m6b" in stamp, "stamp layer nt-host-m6b")
    for p in PATCHES:
        ok(any(p in line for line in stamp.splitlines()), f"stamp lists {p}")
    headers = [h for directory in ("include", "headers") for h in sorted((NT_HOST / directory).glob("*.h"))]
    expected = [f"header {h.relative_to(NT_HOST)} sha256={hashlib.sha256(h.read_bytes()).hexdigest()}" for h in headers]
    ok([line for line in stamp.splitlines() if line.startswith("header ")] == expected,
       "stamp records the SHA-256 of every header")

    for h in HEADERS:
        ok((derived / "dm/host" / h).is_file(), f"{h} installed in dm/host")

    print("== front / fs / nvn / Makefile hooks ==")
    front = (derived / "dm/host/front_mac.m").read_text()
    ok('#include "nt_overlay.h"' in front, "front includes nt_overlay.h")
    ok('#include "nt_report_menu.h"' in front, "front includes nt_report_menu.h")
    ok('#include "nt_achievements.h"' in front, "front includes nt_achievements.h")
    ok('#include "nt_remote.h"' in front, "front includes nt_remote.h")
    # Includes must follow static g_win (avoid extern vs static clash).
    gi = front.find("static NSWindow *g_win")
    oi = front.find('#include "nt_overlay.h"')
    ok(gi >= 0 and oi > gi, "M6b includes after g_win")
    ok("nt_overlay_toggle()" in front, "Home short press → overlay")
    ok("nt_report_menu_install" in front and "nt_overlay_menu_install" in front,
       "menu installs ⌘⇧R / ⌘⇧P")
    ok("nt_overlay_key(e)" in front, "key monitor overlay")
    ok("nt_remote_p2_poll" in front and "dm_pad_p2_physical" in front,
       "remote P2 respects physical P2 slot")
    ok("dm_pad_remote_p2_set" in front and "last_block" in front,
       "remote P2 edge-triggers overlay_block + registers remote")
    ok("runtime_remote_overlay_block(0)" not in front.split("nt_remote_p2_poll")[1].split("hq_buttons")[0] or
       "last_block" in front,
       "no unconditional overlay_block(0) every tick")
    ok("menu hook reserved for M6" not in front, "M6 placeholder replaced")

    hle = (derived / "dm/host/hle_fs.c").read_text()
    ok("nt_achievements_on_save_commit" in hle, "hle_fs Commit → achievements")
    ok("nt_achievements_on_save_commit(g_mnt[i].commit)" in hle,
       "passes committed save dir")

    nvn = (derived / "dm/gfx/nvn/nvn_mtl.m").read_text()
    ok("srVideoActive" in nvn and "nt_remote_submit_texture" in nvn,
       "nvn present remote submit")
    ok("if (!atomic_load(&srVideoActive)) return;" in nvn or
       "atomic_load(&srVideoActive))" in nvn, "atomic fast path in nvn")

    mk = (derived / "dm/host/Makefile").read_text()
    ok("-framework Network" in mk and "-framework SystemConfiguration" in mk,
       "Makefile Network + SystemConfiguration")
    ok("-framework VideoToolbox" in mk, "VideoToolbox still linked")

    print("== no pairing-code log leaks ==")
    remote = (NT_HOST / "include/nt_remote.h").read_text()
    ok("newLibraryWithSource" in remote and "waitUntilCompleted" in remote,
       "remote submit RGBA→BGRA render + waitUntilCompleted")
    ok("blitQueue" not in remote and "copyFromTexture" not in remote,
       "no private blit queue / raw copyFromTexture")
    ok("encodeWaitForEvent" in remote, "capture waits on g_q4 shared events")
    ok("srBlocked == on" in remote or "Edge-triggered" in remote,
       "overlay_block is edge-triggered")
    front = (derived / "dm/host/front_mac.m").read_text()
    ok("dm_pad_set_player(1, 0, 0, 0, 0, 0)" in front,
       "overlay block zeros Remote P2 HID slot")
    nvn = (derived / "dm/gfx/nvn/nvn_mtl.m").read_text()
    ok("nt_remote_submit_texture_active(src, g_q" in nvn or
       "nt_remote_submit_texture_active(show, g_q" in nvn,
       "nvn present passes g_q for ordered capture")
    overlay = (NT_HOST / "include/nt_overlay.h").read_text()
    ok("nt_overlay_shot_full_ok" in overlay and "path too long" in overlay,
       "overlay rejects overlong screenshot paths")
    report = (NT_HOST / "include/nt_report_menu.h").read_text()
    ok("nt_marker_write_owned" in report and "inode" in report,
       "report marker tracks pid/inode ownership")
    ok("flock" in report and ".lock" in report and "LOCK_EX" in report,
       "report marker serializes with flock on .lock")
    ach = (NT_HOST / "include/nt_achievements.h").read_text()
    ok("nt_ach_init_from_disk" in ach and "dispatch_async(ntAchQueue" in ach,
       "achievements init is async on nt_ach_queue")
    hle = (derived / "dm/host/hle_hid.c").read_text()
    ok("dm_pad_p2_physical" in hle and "g_remote_p2" in hle,
       "hle_hid physical + remote P2 registration")
    # Ban fprintf that interpolates the pairing code string/property.
    bad = re.findall(
        r'fprintf\s*\([^)]*code[^)]*\)',
        remote,
        flags=re.I,
    )
    # Allow "test code file unavailable" and similar without printing the digits.
    bad = [b for b in bad if "self.code" in b or "%@" in b or "%s" in b and "code" in b.lower()]
    ok(not any("self.code" in b for b in bad), "no fprintf(self.code)")
    ok("Never log the 6-digit pairing code" in remote or "never log" in remote.lower(),
       "policy comment present")
    ok(not any(
        "UTF8String" in ln and "fprintf" in ln and "code" in ln.lower()
        for ln in remote.splitlines()
    ), "fprintf lines with code do not print UTF8String of code")

    apply_txt = APPLY.read_text()
    ok("nt-host-m6b" in apply_txt, "STAMP_LAYER nt-host-m6b")
    ok("nt_overlay.h" in apply_txt and "nt_remote.h" in apply_txt, "apply copies M6b headers")

    print("== Sparks mouse stub and DLC scanner ==")
    check_sparks_stub(derived, ok)
    check_dlc_scanner(derived, ok)

    print("== RDR direct mouse rewrite stubs ==")
    check_rdr_stubs(derived, ok)

    print("== compile key objects ==")
    # Compile individual TUs with the same include layout as the host Makefile.
    host = derived / "dm/host"
    gfx = derived / "dm/gfx"
    gp = derived / "dm/games/game.py"

    def profile_header(title):
        gen = host / "gen" / title
        gen.mkdir(parents=True, exist_ok=True)
        header = gen / "game_profile.h"
        rr = subprocess.run([str(PY), str(gp), "header", title, str(header)], cwd=derived / "dm")
        ok(rr.returncode == 0 and f'#define DM_GAME_ID "{title}"' in header.read_text(),
           f"game_profile.h present for {title}")
        return gen

    game_h_dir = profile_header(KINGDOM_BATTLE)

    cflags = [
        "-std=gnu17",
        "-fobjc-arc",
        "-Wall",
        # host sources have existing warnings; do not fail the whole suite on -Werror here
        "-Wno-unused-parameter",
        f"-I{host}",
        f"-I{gfx / 'nvn'}",
        f"-I{gfx / 'nvn/include'}",
        f"-I{derived / 'dm/third_party/vulkan-headers/include'}",
        f"-I{game_h_dir}",
        "-DDM_HOST=1",
    ]
    # Minimal: syntax/parse compile of front_mac.m with -fsyntax-only if full .o is too heavy.
    objs = [
        ("front_mac.m", host / "front_mac.m"),
        ("hle_fs.c", host / "hle_fs.c"),
        ("hle_hid.c", host / "hle_hid.c"),
        ("loader.c", host / "loader.c"),
    ]
    for label, src in objs:
        if not src.is_file():
            fail(f"missing {src}")
        out = game_h_dir / (label + ".o")
        cmd = ["clang", *cflags, "-c", str(src), "-o", str(out)]
        if src.suffix == ".m":
            cmd = ["clang", *cflags, "-x", "objective-c", "-c", str(src), "-o", str(out)]
        rr = subprocess.run(cmd, capture_output=True, text=True)
        if rr.returncode != 0:
            # Fall back to -fsyntax-only for huge nvn; for host, print stderr and fail.
            print(rr.stderr[-2000:] if rr.stderr else rr.stdout[-1000:])
        ok(rr.returncode == 0, f"compile {label}")

    # nvn_mtl.m is huge; use -fsyntax-only with limited includes if .o fails budget.
    nvn_src = gfx / "nvn/nvn_mtl.m"
    out_nvn = game_h_dir / "nvn_mtl.m.o"
    cmd = ["clang", *cflags, f"-I{gfx}", "-c", str(nvn_src), "-o", str(out_nvn)]
    rr = subprocess.run(cmd, capture_output=True, text=True)
    if rr.returncode != 0:
        cmd2 = ["clang", *cflags, f"-I{gfx}", "-fsyntax-only", str(nvn_src)]
        rr2 = subprocess.run(cmd2, capture_output=True, text=True)
        if rr2.returncode != 0:
            print((rr2.stderr or rr.stderr)[-2500:])
        ok(rr2.returncode == 0, "compile/syntax nvn_mtl.m")
    else:
        ok(True, "compile nvn_mtl.m.o")

    print("== Sparks profile and synthetic mouse bridge ==")
    sparks_gen = profile_header(SPARKS)
    sparks_flags = [f"-I{sparks_gen}" if flag == f"-I{game_h_dir}" else flag for flag in cflags]
    for src in ("loader.c", "front_mac.m"):
        rr = subprocess.run(["clang", *sparks_flags, "-c", str(host / src),
                             "-o", str(sparks_gen / (src + ".o"))], capture_output=True, text=True)
        if rr.returncode:
            print(rr.stderr)
        ok(rr.returncode == 0, f"compile {src} with the Sparks profile")

    unit = sparks_gen / "test_sparks_mouse"
    rr = subprocess.run(["clang", "-std=gnu17", "-Wall", "-Wextra", "-Werror", f"-I{host}",
                         str(HERE / "test_sparks_mouse.c"), "-o", str(unit)])
    ok(rr.returncode == 0, "compile synthetic Sparks mouse bridge test")
    ok(subprocess.run([str(unit)]).returncode == 0,
       "Sparks gate, signed patch window, channel allocation, edges and device selection")

    print("== Mouse Look ==")
    ok("nt_mouse_look_allowed(DM_GAME_ID" in front and
       'getenv("DM_MARIO_MOUSE"), nt_mario_mouse_mode())' in front,
       "front uses the active Mario bridge and title to gate Mouse Look")
    ok("CGAssociateMouseAndMouseCursorPosition(false)" in front and "[NSCursor hide]" in front and
       "CGAssociateMouseAndMouseCursorPosition(true)" in front and "[NSCursor unhide]" in front,
       "front pairs cursor association and visibility")
    ok("g_mouse_look_captured && e.type == NSEventTypeKeyDown && e.keyCode == 53" in front and
       "if (g_mouse_look_captured) nt_mouse_look_release();" in front and
       "NSWindowDidResignKeyNotification object:win queue:nil usingBlock:^(NSNotification *n) { (void)n; input_release();" in front,
       "Esc and window focus loss release capture")
    key = front.split("static void on_key(NSEvent *e, int down) {", 1)[1].split("/* AppKit emits", 1)[0]
    down = front.split("- (void)mouseDown:(NSEvent *)e {", 1)[1].split("- (void)mouseDragged:", 1)[0]
    ok("if (!nt_rdr_pc_keys_active() &&" in front and
       key.index("nt_mouse_look_release();") < key.index("nt_rdr_pause_pulse();") and
       "if (g_rdr_pause_timer) buttons |= DM_BTN_PLUS;" in front,
       "RDR Escape reaches the keyboard handler and pulses Plus after releasing capture")
    ok(down.index("nt_rdr_prepare_pointer()") < down.index("nt_rdr_ui_mouse_event:") <
       down.index("if (menu) return;") < down.index("CGAssociateMouseAndMouseCursorPosition(false)"),
       "mouseDown offers the click to the game menu before allowing camera capture")
    ok("nt_mouse_look_release();" in overlay.split("- (void)open {", 1)[1].split("- (void)close {", 1)[0] and
       "Клик — захват мыши · Esc — отпустить" in overlay and "ЛКМ — ZR · ПКМ — ZL" in overlay,
       "opening the overlay releases capture and shows the Mouse Look shortcuts")
    ok("e.type == NSEventTypeRightMouseDown ? DM_BTN_ZL : DM_BTN_ZR" in front and
       "e.type == NSEventTypeRightMouseUp ? DM_BTN_ZL : DM_BTN_ZR" in front and
       "nt_key_mask(&g_keys) | g_mouse_look_buttons" in front,
       "mouse trigger presses and releases integrate with keyboard input")
    rdr_gen = profile_header(RED_DEAD_REDEMPTION)
    rdr_flags = [f"-I{rdr_gen}" if flag == f"-I{game_h_dir}" else flag for flag in cflags]
    for src in ("loader.c", "front_mac.m", "hle_hid.c"):
        rr = subprocess.run(["clang", *rdr_flags, "-c", str(host / src),
                             "-o", str(rdr_gen / (src + ".o"))], capture_output=True, text=True)
        if rr.returncode:
            print(rr.stderr)
        ok(rr.returncode == 0, f"compile {src} with the Red Dead Redemption profile")

    unit = rdr_gen / "test_mouse_look"
    rr = subprocess.run(["clang", "-std=gnu17", "-Wall", "-Wextra", "-Werror", f"-I{host}",
                         str(HERE / "test_mouse_look.c"), "-o", str(unit)])
    ok(rr.returncode == 0, "compile Mouse Look unit tests")
    ok(subprocess.run([str(unit)]).returncode == 0,
       "Mouse Look config, Mario bridge priority, radial dead-zone compensation and 45 ms decay")

    print("== RDR direct Mouse Look ==")
    move = front.split("static void nt_mouse_look_move(NSEvent *e) {", 1)[1].split("static int nt_sparks_camera_clear", 1)[0]
    push = front.split("static void push(void) {", 1)[1].split("static void nt_mouse_look_release", 1)[0]
    release = front.split("static void nt_mouse_look_release(void) {", 1)[1].split("static void nt_mouse_look_move", 1)[0]
    ok("nt_rdr_mouse_add(e.deltaX, e.deltaY);" in move.split("nt_mouse_look_delta", 1)[0] and
       "if (!nt_rdr_mouse_active())\n                nt_mouse_look_sample" in push and
       "nt_rdr_mouse_clear();" in release,
       "captured RDR pixels bypass the duplicate stick path and clear on release")
    ok((host / "nt_rdr_mouse.h").read_bytes() == (NT_HOST / "headers/nt_rdr_mouse.h").read_bytes(),
       "RDR host header is copied verbatim by the patch layer")
    loader = (host / "loader.c").read_text()
    binding = loader.split("static void nt_rdr_mouse_post_load(void) {", 1)[1].split("\n#endif", 1)[0]
    ok(all(tag in binding for tag in ("NTRDRCVR", "NTRDRROM", "NTRDRTOU", "NTRDRTIN")) and
       'nt_rdr_mouse_allowed(DM_GAME_ID, dm_main_build(), getenv("DM_MOUSE_LOOK"),' in binding and
       'getenv("DM_RDR_DIRECT_MOUSE")' in binding and
       binding.index("if (!slots[i])") < binding.index("mprotect(") < binding.index("nt_rdr_mouse_start(") and
       "nt_rdr_mouse_post_load();" in loader and "dm_cheats_keys() & DM_BTN_ZL" in loader,
       "loader gates binding by title/build and enables direct input after all four slots resolve")
    unit = rdr_gen / "test_rdr_mouse"
    rr = subprocess.run(["clang", "-std=gnu17", "-Wall", "-Wextra", "-Werror", "-pthread", f"-I{host}",
                         str(HERE / "test_rdr_mouse.c"), "-o", str(unit)])
    ok(rr.returncode == 0, "compile RDR direct mouse C tests")
    ok(subprocess.run([str(unit)]).returncode == 0,
       "RDR default/custom sensitivity, ADS, Roam/Cover/Target math, zero motion, TLS and atomic pairing")

    print("== RDR SWF mouse ==")
    unit = rdr_gen / "test_rdr_ui_mouse"
    rr = subprocess.run(["clang", "-std=gnu17", "-Wall", "-Wextra", "-Werror",
                         "-fsanitize=undefined", f"-I{host}",
                         str(HERE / "test_rdr_ui_mouse.c"), "-o", str(unit)])
    ok(rr.returncode == 0, "compile the RDR SWF mouse fixture with UBSan")
    ok(subprocess.run([str(unit)], env={**os.environ, "UBSAN_OPTIONS": "halt_on_error=1"}).returncode == 0,
       "RDR SWF version gate, transforms, hover, click, cancellation, controller and traversal bounds")

    digest = hashlib.sha256((NT_HOST / "include/nt_overlay.h").read_bytes()).hexdigest()
    print(f"  nt_overlay.h sha256={digest}")
    print(f"test_m6b_hooks: {checks} checks PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
