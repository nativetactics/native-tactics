"""LEGO City Undercover EUR 1.0.3: optional input and prompt callbacks."""

from hashlib import sha256
import os
import struct

from nso_asm import ADDI, B, BL, BLR, BR, LDP, LDRX, MOVX, NOP, STP, STRX, SUBI

stock_main_sha = "f5623970f57232a0d1ea083c8fcf93bd3c91ec25cf002df508416d0f50795ecc"
mac_pc_previous_sha = "b8ea406801d240eca422e5490339f8c0d64afdd2cc27a313e3986f232dca60bb"
mac_pc_grid_sha = "9a76cbc66afc9f1c51404281784d17fb3fdcc713399605a3e58919086274a1ad"
mac_pc_map_sha = "7b5dfd96c5fe6c7daec7b8f3c9d979d1d0d41122fd3849307d20ce2ca3dfad76"
mac_pc_scanner_touch_sha = "d4cd8949526c677028b1d91ef6aa6bcf4637bc133d351956e324f3b646924091"
mac_pc_scanner_camera_sha = "58e41c98e20fdbce0c024eeb628cb263ab74866b315037baac4625ef0c2f9754"
mac_pc_scanner_zoom_sha = "17892f2fc0dc02d2c2281e2dc7f84dab735d9ad61950d3dcd333c14c9a717708"
mac_pc_brake_sha = "33c543567e27f94fd1d353d6535c140e39c5691bc769a525b255ed967a30de51"
mac_pc_mission_start_sha = "b368bdac1d5fc49fa1950605bc8034646bed6555f9adcd234ef870f11fbd06aa"
mac_pc_mission_failure_sha = "ddf50892d9b95eedbd05292026b75e9d79556a0fb64a149509cf16985d3452a7"
mac_pc_main_sha = "33a426ec9b4385a5680da444949d50784d73ed9e0118a0dfa872ffaefb55f258"
mac_pc_upgrade_shas = (
    stock_main_sha, mac_pc_previous_sha, mac_pc_grid_sha, mac_pc_map_sha, mac_pc_scanner_touch_sha,
    mac_pc_scanner_camera_sha, mac_pc_scanner_zoom_sha, mac_pc_brake_sha, mac_pc_mission_start_sha,
    mac_pc_mission_failure_sha,
)
mac_pc_settings_digests = (
    mac_pc_main_sha,
    mac_pc_mission_failure_sha,
    mac_pc_mission_start_sha,
    mac_pc_brake_sha,
    mac_pc_scanner_zoom_sha,
    mac_pc_scanner_camera_sha,
    mac_pc_scanner_touch_sha,
    mac_pc_map_sha,
    mac_pc_grid_sha,
    mac_pc_previous_sha,
    "e7faaba88d2889a3701720d8c255f6237aebb82ebdbfdbfb002d57b33824e663",
    "d006e201936e61a6a1830a66852c79a2c7e78ea6b120c4127dfc179a3fa1d190",
)


class MacPcMain:
    """Append fallback stubs to the verified stock rewrite's final code page."""

    def __init__(self, raw):
        self.data = bytearray(raw)
        self.writes = set()

    def site(self, offset, expected):
        baseline = bytes.fromhex(expected)
        if self.data[offset:offset + len(baseline)] != baseline:
            raise ValueError(f"LEGO City: unexpected instructions at {offset:#x}")

    def here(self):
        return len(self.data)

    def emit(self, word):
        self.data.extend(struct.pack("<I", word))

    def put(self, offset, words, label):
        for word in words:
            if offset in self.writes:
                raise ValueError(f"LEGO City: repeated {label} write at {offset:#x}")
            self.writes.add(offset)
            struct.pack_into("<I", self.data, offset, word)
            offset += 4


def pack_mac_pc_main(path):
    """Keep the rewriter's offsets and tables identical to the tested Mac module."""
    raw = path.read_bytes()
    digest = sha256(raw).hexdigest()
    if digest == mac_pc_main_sha:
        return True
    if digest not in mac_pc_upgrade_shas:
        return False
    ctx = MacPcMain(raw)
    if digest == stock_main_sha:
        enable_lego_pda(ctx)
        enable_lego_camera_mouse(ctx)
        enable_lego_pc_context(ctx)
        enable_lego_kbm_prompts(ctx, drive_hint=False)
        enable_lego_shell_mouse(ctx)
        enable_lego_drive_hint(ctx)
        enable_lego_altitude(ctx)
        enable_lego_pda_prompts(ctx)
        enable_lego_moving_camera_target(ctx)
    if digest != mac_pc_mission_failure_sha:
        if digest in (stock_main_sha, mac_pc_previous_sha):
            enable_lego_grid_drag(ctx)
        if digest in (stock_main_sha, mac_pc_previous_sha, mac_pc_grid_sha):
            enable_lego_map_pointer(ctx)
        if digest != mac_pc_mission_start_sha:
            if digest not in (mac_pc_scanner_touch_sha, mac_pc_scanner_camera_sha, mac_pc_scanner_zoom_sha, mac_pc_brake_sha):
                enable_lego_scanner_pointer(ctx)
            if digest not in (mac_pc_scanner_camera_sha, mac_pc_scanner_zoom_sha, mac_pc_brake_sha):
                enable_lego_scanner_camera(ctx)
            if digest not in (mac_pc_scanner_zoom_sha, mac_pc_brake_sha):
                enable_lego_scanner_zoom(ctx)
            if digest != mac_pc_brake_sha:
                enable_lego_brake(ctx)
            enable_lego_mission_prompt(ctx)
        enable_lego_mission_failure_prompt(ctx)
    enable_lego_handbrake(ctx)
    if ctx.here() > (len(raw) + 0x3fff) & ~0x3fff or sha256(ctx.data).hexdigest() != mac_pc_main_sha:
        raise ValueError("LEGO City: generated PC callbacks differ from the verified module")
    path.write_bytes(ctx.data)
    return True


def _emit_callback(ctx, site, original, marker, label="PDA"):
    if ctx.here() % 8:
        ctx.emit(NOP)
    start = ctx.here()

    # Tail-branch in both cases so LR still points past the original call.
    # Only x16 (AAPCS64 IP0) is clobbered. Arguments and results are unchanged.
    ctx.emit(0x580000D0)  # ldr x16, literal slot at start + 24
    ctx.emit(0xB4000050)  # cbz x16, fallback at start + 12
    ctx.emit(BR(16))
    ctx.emit(B(start + 12, original))
    ctx.emit(int.from_bytes(marker[:4], "little"))
    ctx.emit(int.from_bytes(marker[4:], "little"))
    ctx.emit(0)
    ctx.emit(0)
    ctx.put(site, [BL(site, start)], f"LEGO City: {label} callback ({marker.decode()})")


def enable_lego_pda(ctx):
    thumbnail_call = 0x2E7B24
    character_shop_call = 0x2BC9C0
    wheel_update_call = 0x2BD7E4
    touch_sample_call = 0x2756F0
    # Check every call and its continuation before emitting any stub.
    ctx.site(thumbnail_call, "4d3afe97604208914a000094")
    ctx.site(character_shop_call, "e359009468a654b908791f12")
    ctx.site(wheel_update_call, "ed2a00946803403948310035")
    ctx.site(touch_sample_call, "af9803940a0040b90180402d")

    # void callback(DRCTouchTrigger *, NUPAD *, float dt)
    _emit_callback(ctx, thumbnail_call, 0x276458, b"NTLGPDA0")
    # void callback(CityPDA_ShopUICharacter *, float dt)
    _emit_callback(ctx, character_shop_call, 0x2D314C, b"NTLGPDSC")
    # const NuInputTouchData *callback(const NuInputDevice *)
    _emit_callback(ctx, touch_sample_call, 0x35B9AC, b"NTLGPDT0")
    # void callback(CityPDA_DisguiseBoothCharacterWheel *, float dt)
    _emit_callback(ctx, wheel_update_call, 0x2C8398, b"NTLGPDFW")


def enable_lego_grid_drag(ctx):
    # CharacterList::Update passes this list's DRCTouchTrigger, owner pad and dt.
    site = 0x2D7994
    ctx.site(site, "b17afe97001da84e60620191")
    _emit_callback(ctx, site, 0x276458, b"NTLGPDDG", label="grid drag")


def enable_lego_map_pointer(ctx):
    # UIMap::Update passes its live UIMapManipulator and dt.
    site = 0x27E194
    ctx.site(site, "4e45009460de40f9001da84e")
    _emit_callback(ctx, site, 0x28F6CC, b"NTLGPDMP", label="map pointer")


def enable_lego_scanner_pointer(ctx):
    # CityPDASystem::ProcessLevelOnly(system, level, dt) precedes player HUD updates.
    site = 0x2B18F8
    ctx.site(site, "8e99ff97801a40bd40ef00d0")
    _emit_callback(ctx, site, 0x297F30, b"NTLGPDTC", label="root PDA touch")


def _emit_camera_callback(ctx, site, fallback, marker, arguments, replay=None, *,
                          replace_first_argument=False, replace_float_argument=False,
                          scalar_destinations=()):
    if ctx.here() % 8:
        ctx.emit(NOP)
    start = ctx.here()
    sp, slot_register = 31, 16
    frame_bytes, vectors_at = 704, 192
    pairs = [(r, r + 1) for r in range(0, 18, 2)] + [(18, 30)]
    # Replay the scalar instruction once. A disabled callback keeps its exact result.
    inlined = replay is not None
    if inlined and (replace_first_argument or replace_float_argument):
        raise ValueError("a call-site argument replacement cannot replay an instruction")
    code = [replay] if inlined else []
    code.append(SUBI(sp, sp, frame_bytes))
    code.extend(STP(a, b, sp, i * 16) for i, (a, b) in enumerate(pairs))
    slot_load = len(code)
    code += [0, 0]
    code += [0xD53B4209, 0xD53B440A, STP(9, 10, sp, 160)]  # NZCV, FPCR
    code += [0xD53B442B, STRX(11, sp, 176 // 8)]  # FPSR

    def vector_pairs(base):
        for r in range(0, 32, 2):
            yield base | ((vectors_at // 16 + r) << 15) | ((r + 1) << 10) | (sp << 5) | r

    code.extend(vector_pairs(0xAD000000))
    code.extend(arguments)
    code.append(BLR(slot_register))
    if replace_first_argument:
        code.append(STRX(0, sp, 0))  # Restore callback x0 in place of saved x0.
    if not scalar_destinations and (inlined or replace_float_argument):
        scalar_destinations = (0,)
    for source, destination in enumerate(scalar_destinations):
        offset = vectors_at + destination * 16
        code.append(0xBD000000 | ((offset // 4) << 10) | (sp << 5) | source)
    code.extend(vector_pairs(0xAD400000))
    code += [LDRX(11, sp, 176 // 8), 0xD51B442B]
    code += [LDP(9, 10, sp, 160), 0xD51B440A, 0xD51B4209]

    restore = len(code)
    code.extend(LDP(a, b, sp, i * 16) for i, (a, b) in enumerate(pairs))
    code.append(ADDI(sp, sp, frame_bytes))
    code.append(B(start + len(code) * 4, fallback))
    if len(code) % 2:
        code.append(NOP)
    code.extend(int.from_bytes(marker[i:i+4], "little") for i in (0, 4))
    slot = len(code)
    code += [0, 0]
    code[slot_load] = 0x58000000 | ((slot - slot_load) << 5) | slot_register
    code[slot_load + 1] = 0xB4000000 | ((restore - slot_load - 1) << 5) | slot_register
    for word in code:
        ctx.emit(word)
    ctx.put(site, [(B if inlined else BL)(site, start)], f"LEGO City: camera callback ({marker.decode()})")


def enable_lego_input_state(ctx):
    walk, driving = 0x7771C0, 0x1CFF44
    free_camera = 0xCA49C4
    ctx.site(walk - 8, "3ddfff97f403002a01b614949c02002a750000b4")
    ctx.site(free_camera, "e0031f2ac0035fd6")
    ctx.site(driving, "b52c0e94a01dad4ee00313aa")
    _emit_camera_callback(ctx, walk, free_camera, b"NTLGCWAK", (MOVX(0, 19), MOVX(1, 20), MOVX(2, 21)))
    _emit_camera_callback(ctx, driving, 0x55B218, b"NTLGCDRV", (MOVX(0, 20), MOVX(1, 21)))


def enable_lego_camera_mouse(ctx):
    yaw, pitch, target = 0xB64F14, 0xB64FB8, 0x7C3D64
    ctx.site(yaw, "0028231e0820201e80030054")
    ctx.site(pitch, "0028291e0820201ee00e0054")
    ctx.site(target, "41800e94e9234f6dec6b40fd")
    enable_lego_input_state(ctx)
    # x20 = state, w23 = player, x29 = frame, x19 = ChaseCamera, s13/s14 = decoded stick.
    _emit_camera_callback(ctx, yaw, yaw + 4, b"NTLGCYAW",
                          (MOVX(0, 20), MOVX(1, 23), MOVX(2, 29), MOVX(3, 19), 0x1E2041C1, 0x1E2041A2),
                          replay=0x1E232800)  # fadd s0,s0,s3
    _emit_camera_callback(ctx, pitch, pitch + 4, b"NTLGCPIT",
                          (MOVX(0, 20), MOVX(1, 29)), replay=0x1E292800)  # fadd s0,s0,s9
    _emit_camera_callback(ctx, target, 0xB63E68, b"NTLGCTGT", (MOVX(2, 20), MOVX(3, 19)))


def enable_lego_moving_camera_target(ctx):
    # LCGeneric::OnProcessPostDynoEvolve supplies the ApiVehicle directly.
    site = 0x1cc7a4
    ctx.site(site - 8, "2001088be1830091b15d2694f7060091ff0a00f1")
    _emit_camera_callback(ctx, site, 0xB63E68, b"NTLGCVDT", (MOVX(2, 19), MOVX(3, 23)))


def enable_lego_scanner_camera(ctx):
    site = 0x2EE228
    ctx.site(site, "0a08281e2821201ea1000054")
    # x20 = scanner input, x19 = controller, s9/s10 = stock angular step.
    # The callback returns an AAPCS64 homogeneous pair of floats in s0/s1.
    _emit_camera_callback(ctx, site, site + 4, b"NTLGSCAM",
                          (MOVX(0, 20), MOVX(1, 19), 0x1E204120, 0x1E204141),
                          replay=0x1E28080A, scalar_destinations=(9, 10))


def enable_lego_scanner_zoom(ctx):
    site = 0x2EE370
    ctx.site(site, "c4110094e9a3446dea2340fd")
    # x0 = controller, x20 = scanner input, s0/s1 = stock axis and elapsed time.
    _emit_camera_callback(ctx, site, 0x2F2A80, b"NTLGSZOM", (MOVX(1, 20),),
                          scalar_destinations=(0, 1))


def enable_lego_pc_context(ctx):
    # DoInput's ReadPad(WORLDINFO *, int) call. Preserve the full int return.
    poll, start = 0x92D5A8, 0x91CA04
    ctx.site(poll, "4bfdff97880280b9c07a35b8")
    ctx.site(start, "1741009406008012a6c31eb8")
    _emit_callback(ctx, poll, 0x92CAD4, b"NTLGCPKY")
    _emit_callback(ctx, start, 0x92CE60, b"NTLGCSTR")


def enable_lego_brake(ctx):
    site = 0x1CFF68
    ctx.site(site - 8, "801dac4ee00313aaeb2c0e94201da94ee00313aa")
    _emit_camera_callback(ctx, site, 0x55B314, b"NTLGCBRK", (MOVX(0, 20), MOVX(1, 21)),
                          replace_float_argument=True)


def enable_lego_handbrake(ctx):
    site = 0x1CFF74
    ctx.site(site - 8, "201da94ee00313aaf32c0e94401daa4ee00313aada2c0e94")
    _emit_camera_callback(ctx, site, 0x55B340, b"NTLGCHBK", (MOVX(0, 20), MOVX(1, 21)),
                          replace_float_argument=True)


def enable_lego_mission_prompt(ctx):
    # HudState_MissionStart::OnEnter supplies the key, element, style and duration.
    site = 0x27077C
    ctx.site(0x270770, "e2031f32e3031f32e00313aaa07eff97e81340fdfd7b45a9")
    _emit_callback(ctx, site, 0x2501FC, b"NTLGMSAC", label="mission start prompt")


def enable_lego_mission_failure_prompt(ctx):
    site = 0x271CE8
    ctx.site(site - 12, "e2071d32e3031f32e00313aa4579ff97683640f9010140f9")
    _emit_callback(ctx, site, 0x2501FC, b"NTLGMFAC", label="mission failure prompt")


def enable_lego_altitude(ctx):
    site = 0x1CF90C
    ctx.site(site - 8, "0008211ee00313aa572e0e94ea03271e5a0400b4")
    # Leave SetAltitude's controller in x0 and replace only its signed s0 input.
    # The host gets the caller's character and vehicle userdata instead.
    _emit_camera_callback(ctx, site, 0x55B268, b"NTLGCALT", (MOVX(0, 20), MOVX(1, 21)),
                          replace_float_argument=True)


def enable_lego_drive_hint(ctx):
    site = 0xABF470
    ctx.site(site, "cd2eed97")
    # DrawHint_LEGO: ldrh w1,[x20,#0x18]. The stub leaves the caller's
    # stack arguments in place and tail-branches with its original SP and LR.
    _emit_camera_callback(ctx, site, 0x60AFA4, b"NTLGDRHT", (0x79403281,),
                          replace_first_argument=True)


def enable_lego_kbm_prompts(ctx, *, drive_hint=True):
    if drive_hint:
        enable_lego_drive_hint(ctx)
    # TextDecode passes the extracted codeword and its scratch result buffer.
    decode = 0x6088B4
    ctx.site(decode - 8, "e14300913f6b28382dfeff9794010037e8434039")
    # LC_FrontEndPageData::UpdatePromptText writes _PromptSelect and _PromptBack.
    # UIMenuButton also writes the selected-row badge in SetActive and SetSelectable.
    # The host restricts those shared badge writers to GameFramework::IsGameInFrontend.
    shell_writers = (
        (0x247A04, "e10b40f9e00315aa8e8aff976062079179151394", b"NTLGKBSL"),
        (0x247A30, "e10300aae00314aa838aff97e80b40f9e90240f9", b"NTLGKBBK"),
        (0x2418F0, "a1a800d021882791d3a2ff97601a40f9200300b4", b"NTLGKBSA"),
        (0x242098, "a1a800b021882791e9a0ff97601a40f9000300b4", b"NTLGKBSB"),
    )
    for site, expected, _ in shell_writers:
        ctx.site(site - 8, expected)
    _emit_callback(ctx, decode, 0x608168, b"NTLGKBT0", label="prompt")
    for site, _, marker in shell_writers:
        _emit_callback(ctx, site, 0x22A43C, marker, label="Shell prompt")
    # The FMV and world prompts expand the Tag action through the legacy renderer.
    legacy_writers = (
        (0x8F1110, "00a02f91e2031b3284770c9400be00d0", b"NTLGKBSK"),
        (0xB4462C, "091ca04ef52300913d2a039481ab00d0", b"NTLGKBWT"),
    )
    for site, expected, marker in legacy_writers:
        ctx.site(site - 8, expected)
        _emit_callback(ctx, site, 0xC0EF20, marker, label="legacy tag prompt")


def enable_lego_pda_prompts(ctx):
    # Both UI ticks receive a live element owner and the frame delta.
    hub_tick, scanner_tick = 0x2a1ba4, 0x2f0c5c
    ctx.site(hub_tick - 8, "601640f9001da84efbf9ff97680a5039")
    ctx.site(scanner_tick - 8, "001da84ee00314aaa91c0094e00314aa")
    _emit_callback(ctx, hub_tick, 0x2a0390, b"NTLGKBMP", label="map prompt")
    _emit_callback(ctx, scanner_tick, 0x2f7f00, b"NTLGKBSC", label="scanner prompt")


def enable_lego_shell_mouse(ctx):
    # GameFramework::Process passes the live GameFramework* to DoInput.
    # Feed the menu only on this thread, after the stock pad input update.
    tick = 0x6d8018
    ctx.site(tick - 8, "fe59f297e00313aaa100009460de64bd0820201e")
    _emit_callback(ctx, tick, 0x6d829c, b"NTLGMSHL", label="Shell mouse")


def enable_lego_controls(ctx):
    camera = os.environ.get("DM_LEGO_CAMERA_MOUSE") == "1"
    keyboard = os.environ.get("DM_LEGO_PC_KEYS") == "1"
    pda = os.environ.get("DM_LEGO_PDA_TOUCH") == "1"
    if pda:
        enable_lego_pda(ctx)
    if camera:
        enable_lego_camera_mouse(ctx)
        enable_lego_moving_camera_target(ctx)
        enable_lego_scanner_camera(ctx)
        enable_lego_scanner_zoom(ctx)
    elif keyboard:
        enable_lego_input_state(ctx)
    if keyboard:
        enable_lego_pc_context(ctx)
        enable_lego_altitude(ctx)
    if os.environ.get("DM_LEGO_KBM_PROMPTS") == "1":
        enable_lego_kbm_prompts(ctx)
        if keyboard:
            enable_lego_pda_prompts(ctx)
    if os.environ.get("DM_LEGO_SHELL_MOUSE") == "1":
        enable_lego_shell_mouse(ctx)
    if pda:
        enable_lego_grid_drag(ctx)
        enable_lego_map_pointer(ctx)
        enable_lego_scanner_pointer(ctx)


STUBS = {"32c590b06495654696eb5f2bdfadddd0": enable_lego_controls} if any(
    os.environ.get(flag) == "1" for flag in (
        "DM_LEGO_PDA_TOUCH", "DM_LEGO_CAMERA_MOUSE", "DM_LEGO_PC_KEYS", "DM_LEGO_KBM_PROMPTS",
        "DM_LEGO_SHELL_MOUSE",
    )
) else {}

BINDING = [{'what': 'PC, controller and PDA input and prompts',
  'now': 'build',
  'goal': 'game',
  'purpose': 'runtime',
  'why': 'The HUD, menu and gameplay callbacks require the registered executable and known input layout.',
  'kept': 'Fixed addresses and expected instructions are specific to the registered main. Other builds need '
          'their own verification.'}] if STUBS else [
    dict(what='Host opt-in for LEGO input', now='host', goal='host', purpose='runtime',
         why='Without a host input flag the profile emits no title-specific code.'),
]
