#pragma once
/*
 * Native Tactics — Stellar Blade (0400341027E14000)
 * 100% legally clean procedural DualSense (PS5) button prompt renderer for NVN.
 *
 * Matches the 178 Switch 2 PF_B8G8R8A8 (BGRA8, 1 mip) button prompt textures by
 * exact (width, height) and FNV-1a-32 hash of their linear mip0 payload, and
 * synthesizes crisp anti-aliased PlayStation / DualSense BGRA8 glyphs on the fly.
 *
 * Zero copyrighted game assets or pixel data are stored or redistributed.
 */
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define NT_SB_PROMPTS_TITLE_ID "0400341027E14000"

typedef enum {
    NT_SB_STYLE_MAIN = 0,       /* SW2                       (80x80)   */
    NT_SB_STYLE_HUD,            /* SW2_hud                   (60x60 / 256x256) */
    NT_SB_STYLE_ACTION_ASSIST,  /* SW2_ActionAssist          (128x128) */
    NT_SB_STYLE_ITEM,           /* SW2_Item                  (256x256) */
    NT_SB_STYLE_RICHTEXT,       /* SW2_RichTextImageDeco     (72x72)   */
    NT_SB_STYLE_RICHTEXT_MINI,  /* SW2_RichTextImageDecoMini (48x48)   */
} NtSbIconStyle;

typedef enum {
    NT_SB_BTN_NONE = 0,
    NT_SB_BTN_FACE_BOTTOM,      /* SW2 B -> DualSense Cross    */
    NT_SB_BTN_FACE_RIGHT,       /* SW2 A -> DualSense Circle   */
    NT_SB_BTN_FACE_LEFT,        /* SW2 Y -> DualSense Square   */
    NT_SB_BTN_FACE_TOP,         /* SW2 X -> DualSense Triangle */
    NT_SB_BTN_L1,               /* LeftShoulder  (L)  */
    NT_SB_BTN_R1,               /* RightShoulder (R)  */
    NT_SB_BTN_L2,               /* LeftTrigger   (ZL) */
    NT_SB_BTN_R2,               /* RightTrigger  (ZR) */
    NT_SB_BTN_L3,               /* LeftThumbstick     */
    NT_SB_BTN_R3,               /* RightThumbstick    */
    NT_SB_BTN_DPAD_UP,
    NT_SB_BTN_DPAD_DOWN,
    NT_SB_BTN_DPAD_LEFT,
    NT_SB_BTN_DPAD_RIGHT,
    NT_SB_BTN_DPAD_2D,
    NT_SB_BTN_DPAD_X,
    NT_SB_BTN_DPAD_Y,
    NT_SB_BTN_SPECIAL_LEFT,     /* Minus -> Touchpad */
    NT_SB_BTN_SPECIAL_RIGHT,    /* Plus  -> Options  */
    NT_SB_BTN_CAPTURE,          /* Capture -> Create */
    NT_SB_BTN_LSTICK_2D,
    NT_SB_BTN_LSTICK_X,
    NT_SB_BTN_LSTICK_Y,
    NT_SB_BTN_LSTICK_UP,
    NT_SB_BTN_LSTICK_DOWN,
    NT_SB_BTN_LSTICK_LEFT,
    NT_SB_BTN_LSTICK_RIGHT,
    NT_SB_BTN_RSTICK_2D,
    NT_SB_BTN_RSTICK_X,
    NT_SB_BTN_RSTICK_Y,
    NT_SB_BTN_RSTICK_UP,
    NT_SB_BTN_RSTICK_DOWN,
    NT_SB_BTN_RSTICK_LEFT,
    NT_SB_BTN_RSTICK_RIGHT,
    NT_SB_BTN_JOYCON_2D,
    NT_SB_BTN_HOLD_A,           /* btn_Ahold -> Circle hold   */
    NT_SB_BTN_HOLD_B,           /* btn_Bhold -> Cross hold    */
    NT_SB_BTN_HOLD_X,           /* btn_Xhold -> Triangle hold */
    NT_SB_BTN_HOLD_Y,           /* btn_Yhold -> Square hold   */
    NT_SB_BTN_HUD_ITEM_DOWN,    /* hud_item_button_Xbox_Down  */
    NT_SB_BTN_HUD_ITEM_UP,      /* hud_item_button_Xbox_Up    */
    NT_SB_BTN_HUD_ITEM_X,       /* hud_item_button_Xbox_x     */
} NtSbIconBtn;

typedef struct {
    uint32_t hash32;
    uint16_t w, h;
    uint8_t  btn;   /* NtSbIconBtn */
    uint8_t  style; /* NtSbIconStyle */
} NtSbIconHash;

static const NtSbIconHash k_nt_sb_sw2_icons[] = {
    /* --- SW2 (80x80, 39 entries) --- */
    { 0xabe5ec92u,  80,  80, NT_SB_BTN_FACE_BOTTOM,   NT_SB_STYLE_MAIN },
    { 0xe1eadc86u,  80,  80, NT_SB_BTN_FACE_RIGHT,    NT_SB_STYLE_MAIN },
    { 0x434631b5u,  80,  80, NT_SB_BTN_FACE_LEFT,     NT_SB_STYLE_MAIN },
    { 0x24a28983u,  80,  80, NT_SB_BTN_FACE_TOP,      NT_SB_STYLE_MAIN },
    { 0xca6ad719u,  80,  80, NT_SB_BTN_L1,            NT_SB_STYLE_MAIN },
    { 0xc6916674u,  80,  80, NT_SB_BTN_R1,            NT_SB_STYLE_MAIN },
    { 0x77a5f215u,  80,  80, NT_SB_BTN_L2,            NT_SB_STYLE_MAIN },
    { 0xe8ef7bd4u,  80,  80, NT_SB_BTN_R2,            NT_SB_STYLE_MAIN },
    { 0x7ce24f8bu,  80,  80, NT_SB_BTN_L3,            NT_SB_STYLE_MAIN },
    { 0x528a84ccu,  80,  80, NT_SB_BTN_R3,            NT_SB_STYLE_MAIN },
    { 0x5ea40f98u,  80,  80, NT_SB_BTN_DPAD_UP,       NT_SB_STYLE_MAIN },
    { 0x5c429450u,  80,  80, NT_SB_BTN_DPAD_DOWN,     NT_SB_STYLE_MAIN },
    { 0x46d2baddu,  80,  80, NT_SB_BTN_DPAD_LEFT,     NT_SB_STYLE_MAIN },
    { 0xdafb0bbdu,  80,  80, NT_SB_BTN_DPAD_RIGHT,    NT_SB_STYLE_MAIN },
    { 0x28a44282u,  80,  80, NT_SB_BTN_DPAD_2D,       NT_SB_STYLE_MAIN },
    { 0x902e0341u,  80,  80, NT_SB_BTN_DPAD_X,        NT_SB_STYLE_MAIN },
    { 0x59313e41u,  80,  80, NT_SB_BTN_DPAD_Y,        NT_SB_STYLE_MAIN },
    { 0x8ec85e49u,  80,  80, NT_SB_BTN_SPECIAL_LEFT,  NT_SB_STYLE_MAIN },
    { 0xd38f8c9du,  80,  80, NT_SB_BTN_SPECIAL_RIGHT, NT_SB_STYLE_MAIN },
    { 0x5f2e7551u,  80,  80, NT_SB_BTN_CAPTURE,       NT_SB_STYLE_MAIN },
    { 0xfa1831a6u,  80,  80, NT_SB_BTN_LSTICK_2D,     NT_SB_STYLE_MAIN },
    { 0x1a92f4c8u,  80,  80, NT_SB_BTN_LSTICK_X,      NT_SB_STYLE_MAIN },
    { 0xb35f0f07u,  80,  80, NT_SB_BTN_LSTICK_Y,      NT_SB_STYLE_MAIN },
    { 0x3bce55f2u,  80,  80, NT_SB_BTN_LSTICK_UP,     NT_SB_STYLE_MAIN },
    { 0x683bfe83u,  80,  80, NT_SB_BTN_LSTICK_DOWN,   NT_SB_STYLE_MAIN },
    { 0x30d723a1u,  80,  80, NT_SB_BTN_LSTICK_LEFT,   NT_SB_STYLE_MAIN },
    { 0x75965584u,  80,  80, NT_SB_BTN_LSTICK_RIGHT,  NT_SB_STYLE_MAIN },
    { 0xbc31d2a8u,  80,  80, NT_SB_BTN_RSTICK_2D,     NT_SB_STYLE_MAIN },
    { 0x3b07d7c2u,  80,  80, NT_SB_BTN_RSTICK_X,      NT_SB_STYLE_MAIN },
    { 0xa3a3575au,  80,  80, NT_SB_BTN_RSTICK_Y,      NT_SB_STYLE_MAIN },
    { 0xe4847e2au,  80,  80, NT_SB_BTN_RSTICK_UP,     NT_SB_STYLE_MAIN },
    { 0x777fd161u,  80,  80, NT_SB_BTN_RSTICK_DOWN,   NT_SB_STYLE_MAIN },
    { 0x03a4835du,  80,  80, NT_SB_BTN_RSTICK_LEFT,   NT_SB_STYLE_MAIN },
    { 0x649c4e8bu,  80,  80, NT_SB_BTN_RSTICK_RIGHT,  NT_SB_STYLE_MAIN },
    { 0x9c8dac52u,  80,  80, NT_SB_BTN_JOYCON_2D,     NT_SB_STYLE_MAIN },
    { 0xb2ba57b8u,  80,  80, NT_SB_BTN_HOLD_A,        NT_SB_STYLE_MAIN },
    { 0x3412219au,  80,  80, NT_SB_BTN_HOLD_B,        NT_SB_STYLE_MAIN },
    { 0x987ce94fu,  80,  80, NT_SB_BTN_HOLD_X,        NT_SB_STYLE_MAIN },
    { 0x042f1520u,  80,  80, NT_SB_BTN_HOLD_Y,        NT_SB_STYLE_MAIN },

    /* --- SW2_hud (60x60 x17 + 256x256 x3) --- */
    { 0x3468bb1bu,  60,  60, NT_SB_BTN_FACE_BOTTOM,   NT_SB_STYLE_HUD },
    { 0xb16da2dbu,  60,  60, NT_SB_BTN_FACE_RIGHT,    NT_SB_STYLE_HUD },
    { 0x01dadfd6u,  60,  60, NT_SB_BTN_FACE_LEFT,     NT_SB_STYLE_HUD },
    { 0x9515ce72u,  60,  60, NT_SB_BTN_FACE_TOP,      NT_SB_STYLE_HUD },
    { 0xd5d91ec1u,  60,  60, NT_SB_BTN_L1,            NT_SB_STYLE_HUD },
    { 0xbac4099fu,  60,  60, NT_SB_BTN_R1,            NT_SB_STYLE_HUD },
    { 0x710d06f2u,  60,  60, NT_SB_BTN_L2,            NT_SB_STYLE_HUD },
    { 0x0fef647au,  60,  60, NT_SB_BTN_R2,            NT_SB_STYLE_HUD },
    { 0x2ee75f44u,  60,  60, NT_SB_BTN_L3,            NT_SB_STYLE_HUD },
    { 0x44369790u,  60,  60, NT_SB_BTN_R3,            NT_SB_STYLE_HUD },
    { 0xca6c37c4u,  60,  60, NT_SB_BTN_DPAD_UP,       NT_SB_STYLE_HUD },
    { 0xf82460b0u,  60,  60, NT_SB_BTN_DPAD_DOWN,     NT_SB_STYLE_HUD },
    { 0x1844e571u,  60,  60, NT_SB_BTN_DPAD_LEFT,     NT_SB_STYLE_HUD },
    { 0xe6e27d4fu,  60,  60, NT_SB_BTN_DPAD_RIGHT,    NT_SB_STYLE_HUD },
    { 0xc17e6b4bu,  60,  60, NT_SB_BTN_SPECIAL_LEFT,  NT_SB_STYLE_HUD },
    { 0xb8ce1a6eu,  60,  60, NT_SB_BTN_SPECIAL_RIGHT, NT_SB_STYLE_HUD },
    { 0xa107a09du,  60,  60, NT_SB_BTN_JOYCON_2D,     NT_SB_STYLE_HUD },
    { 0x15ebbc6eu, 256, 256, NT_SB_BTN_HUD_ITEM_DOWN, NT_SB_STYLE_HUD },
    { 0x63aa6b4du, 256, 256, NT_SB_BTN_HUD_ITEM_UP,   NT_SB_STYLE_HUD },
    { 0x96953b7eu, 256, 256, NT_SB_BTN_HUD_ITEM_X,    NT_SB_STYLE_HUD },

    /* --- SW2_ActionAssist (128x128, 34 entries) --- */
    { 0x2137f1b9u, 128, 128, NT_SB_BTN_FACE_BOTTOM,   NT_SB_STYLE_ACTION_ASSIST },
    { 0xcc1d8d79u, 128, 128, NT_SB_BTN_FACE_RIGHT,    NT_SB_STYLE_ACTION_ASSIST },
    { 0x4291278bu, 128, 128, NT_SB_BTN_FACE_LEFT,     NT_SB_STYLE_ACTION_ASSIST },
    { 0x4a8d0dd4u, 128, 128, NT_SB_BTN_FACE_TOP,      NT_SB_STYLE_ACTION_ASSIST },
    { 0xf5e5e651u, 128, 128, NT_SB_BTN_L1,            NT_SB_STYLE_ACTION_ASSIST },
    { 0x5b696083u, 128, 128, NT_SB_BTN_R1,            NT_SB_STYLE_ACTION_ASSIST },
    { 0x6d6cc61eu, 128, 128, NT_SB_BTN_L2,            NT_SB_STYLE_ACTION_ASSIST },
    { 0x97fc8806u, 128, 128, NT_SB_BTN_R2,            NT_SB_STYLE_ACTION_ASSIST },
    { 0x9da77df3u, 128, 128, NT_SB_BTN_L3,            NT_SB_STYLE_ACTION_ASSIST },
    { 0x90f11bb7u, 128, 128, NT_SB_BTN_R3,            NT_SB_STYLE_ACTION_ASSIST },
    { 0x0091a002u, 128, 128, NT_SB_BTN_DPAD_UP,       NT_SB_STYLE_ACTION_ASSIST },
    { 0x2d4ad6aau, 128, 128, NT_SB_BTN_DPAD_DOWN,     NT_SB_STYLE_ACTION_ASSIST },
    { 0x5ed63b8du, 128, 128, NT_SB_BTN_DPAD_LEFT,     NT_SB_STYLE_ACTION_ASSIST },
    { 0x8558b455u, 128, 128, NT_SB_BTN_DPAD_RIGHT,    NT_SB_STYLE_ACTION_ASSIST },
    { 0x194f0fcau, 128, 128, NT_SB_BTN_DPAD_2D,       NT_SB_STYLE_ACTION_ASSIST },
    { 0x4eca8a6bu, 128, 128, NT_SB_BTN_DPAD_X,        NT_SB_STYLE_ACTION_ASSIST },
    { 0x44622623u, 128, 128, NT_SB_BTN_DPAD_Y,        NT_SB_STYLE_ACTION_ASSIST },
    { 0x14700bdcu, 128, 128, NT_SB_BTN_SPECIAL_LEFT,  NT_SB_STYLE_ACTION_ASSIST },
    { 0x808828f9u, 128, 128, NT_SB_BTN_SPECIAL_RIGHT, NT_SB_STYLE_ACTION_ASSIST },
    { 0xdbc70ebcu, 128, 128, NT_SB_BTN_LSTICK_2D,     NT_SB_STYLE_ACTION_ASSIST },
    { 0x88bf596au, 128, 128, NT_SB_BTN_LSTICK_X,      NT_SB_STYLE_ACTION_ASSIST },
    { 0xbe3d4be0u, 128, 128, NT_SB_BTN_LSTICK_Y,      NT_SB_STYLE_ACTION_ASSIST },
    { 0x1a2aa690u, 128, 128, NT_SB_BTN_LSTICK_UP,     NT_SB_STYLE_ACTION_ASSIST },
    { 0xe29376acu, 128, 128, NT_SB_BTN_LSTICK_DOWN,   NT_SB_STYLE_ACTION_ASSIST },
    { 0xc6c256d0u, 128, 128, NT_SB_BTN_LSTICK_LEFT,   NT_SB_STYLE_ACTION_ASSIST },
    { 0xc0db03d7u, 128, 128, NT_SB_BTN_LSTICK_RIGHT,  NT_SB_STYLE_ACTION_ASSIST },
    { 0x1d345fd8u, 128, 128, NT_SB_BTN_RSTICK_2D,     NT_SB_STYLE_ACTION_ASSIST },
    { 0xef42831cu, 128, 128, NT_SB_BTN_RSTICK_X,      NT_SB_STYLE_ACTION_ASSIST },
    { 0x3ff182d2u, 128, 128, NT_SB_BTN_RSTICK_Y,      NT_SB_STYLE_ACTION_ASSIST },
    { 0x1d3b57cfu, 128, 128, NT_SB_BTN_RSTICK_UP,     NT_SB_STYLE_ACTION_ASSIST },
    { 0x6b828128u, 128, 128, NT_SB_BTN_RSTICK_DOWN,   NT_SB_STYLE_ACTION_ASSIST },
    { 0x71f00cb8u, 128, 128, NT_SB_BTN_RSTICK_LEFT,   NT_SB_STYLE_ACTION_ASSIST },
    { 0x9cd3528cu, 128, 128, NT_SB_BTN_RSTICK_RIGHT,  NT_SB_STYLE_ACTION_ASSIST },
    { 0x041b8eadu, 128, 128, NT_SB_BTN_JOYCON_2D,     NT_SB_STYLE_ACTION_ASSIST },

    /* --- SW2_Item (256x256, 17 entries) --- */
    { 0xda8a2403u, 256, 256, NT_SB_BTN_FACE_BOTTOM,   NT_SB_STYLE_ITEM },
    { 0xb249020eu, 256, 256, NT_SB_BTN_FACE_RIGHT,    NT_SB_STYLE_ITEM },
    { 0x54a00491u, 256, 256, NT_SB_BTN_FACE_LEFT,     NT_SB_STYLE_ITEM },
    { 0xd40751c1u, 256, 256, NT_SB_BTN_FACE_TOP,      NT_SB_STYLE_ITEM },
    { 0xbd510c6eu, 256, 256, NT_SB_BTN_L1,            NT_SB_STYLE_ITEM },
    { 0xef2dade1u, 256, 256, NT_SB_BTN_R1,            NT_SB_STYLE_ITEM },
    { 0x0dbf670au, 256, 256, NT_SB_BTN_L2,            NT_SB_STYLE_ITEM },
    { 0x3e01bf89u, 256, 256, NT_SB_BTN_R2,            NT_SB_STYLE_ITEM },
    { 0x88ca948bu, 256, 256, NT_SB_BTN_L3,            NT_SB_STYLE_ITEM },
    { 0x18b67e71u, 256, 256, NT_SB_BTN_R3,            NT_SB_STYLE_ITEM },
    { 0xf34d712du, 256, 256, NT_SB_BTN_DPAD_UP,       NT_SB_STYLE_ITEM },
    { 0x6d95ea5eu, 256, 256, NT_SB_BTN_DPAD_DOWN,     NT_SB_STYLE_ITEM },
    { 0x0dcd8fa4u, 256, 256, NT_SB_BTN_DPAD_LEFT,     NT_SB_STYLE_ITEM },
    { 0x8192a7ccu, 256, 256, NT_SB_BTN_DPAD_RIGHT,    NT_SB_STYLE_ITEM },
    { 0xe2cfbf19u, 256, 256, NT_SB_BTN_SPECIAL_LEFT,  NT_SB_STYLE_ITEM },
    { 0x33fe38b3u, 256, 256, NT_SB_BTN_SPECIAL_RIGHT, NT_SB_STYLE_ITEM },
    { 0x0bbcb189u, 256, 256, NT_SB_BTN_JOYCON_2D,     NT_SB_STYLE_ITEM },

    /* --- SW2_RichTextImageDeco (72x72, 34 entries) --- */
    { 0xe7e72e20u,  72,  72, NT_SB_BTN_FACE_BOTTOM,   NT_SB_STYLE_RICHTEXT },
    { 0xa10f2dfcu,  72,  72, NT_SB_BTN_FACE_RIGHT,    NT_SB_STYLE_RICHTEXT },
    { 0x1d48ab3bu,  72,  72, NT_SB_BTN_FACE_LEFT,     NT_SB_STYLE_RICHTEXT },
    { 0x21fd7955u,  72,  72, NT_SB_BTN_FACE_TOP,      NT_SB_STYLE_RICHTEXT },
    { 0xc5b11851u,  72,  72, NT_SB_BTN_L1,            NT_SB_STYLE_RICHTEXT },
    { 0xd2090a26u,  72,  72, NT_SB_BTN_R1,            NT_SB_STYLE_RICHTEXT },
    { 0x787454e3u,  72,  72, NT_SB_BTN_L2,            NT_SB_STYLE_RICHTEXT },
    { 0x658903f3u,  72,  72, NT_SB_BTN_R2,            NT_SB_STYLE_RICHTEXT },
    { 0x3cd2bb1fu,  72,  72, NT_SB_BTN_L3,            NT_SB_STYLE_RICHTEXT },
    { 0x5310b640u,  72,  72, NT_SB_BTN_R3,            NT_SB_STYLE_RICHTEXT },
    { 0x78ee7909u,  72,  72, NT_SB_BTN_DPAD_UP,       NT_SB_STYLE_RICHTEXT },
    { 0xce9a44d9u,  72,  72, NT_SB_BTN_DPAD_DOWN,     NT_SB_STYLE_RICHTEXT },
    { 0xe23d3e8eu,  72,  72, NT_SB_BTN_DPAD_LEFT,     NT_SB_STYLE_RICHTEXT },
    { 0x7cfa7386u,  72,  72, NT_SB_BTN_DPAD_RIGHT,    NT_SB_STYLE_RICHTEXT },
    { 0x08c86c3fu,  72,  72, NT_SB_BTN_DPAD_2D,       NT_SB_STYLE_RICHTEXT },
    { 0x6ddca9f2u,  72,  72, NT_SB_BTN_DPAD_X,        NT_SB_STYLE_RICHTEXT },
    { 0xd673a6f7u,  72,  72, NT_SB_BTN_DPAD_Y,        NT_SB_STYLE_RICHTEXT },
    { 0xf540df13u,  72,  72, NT_SB_BTN_SPECIAL_LEFT,  NT_SB_STYLE_RICHTEXT },
    { 0x326cb173u,  72,  72, NT_SB_BTN_SPECIAL_RIGHT, NT_SB_STYLE_RICHTEXT },
    { 0x1a5f0d47u,  72,  72, NT_SB_BTN_LSTICK_2D,     NT_SB_STYLE_RICHTEXT },
    { 0x7064571du,  72,  72, NT_SB_BTN_LSTICK_X,      NT_SB_STYLE_RICHTEXT },
    { 0x0565d0cfu,  72,  72, NT_SB_BTN_LSTICK_Y,      NT_SB_STYLE_RICHTEXT },
    { 0x90544df0u,  72,  72, NT_SB_BTN_LSTICK_UP,     NT_SB_STYLE_RICHTEXT },
    { 0x6ab81318u,  72,  72, NT_SB_BTN_LSTICK_DOWN,   NT_SB_STYLE_RICHTEXT },
    { 0x85750fb2u,  72,  72, NT_SB_BTN_LSTICK_LEFT,   NT_SB_STYLE_RICHTEXT },
    { 0xf03b046cu,  72,  72, NT_SB_BTN_LSTICK_RIGHT,  NT_SB_STYLE_RICHTEXT },
    { 0x9b8db76du,  72,  72, NT_SB_BTN_RSTICK_2D,     NT_SB_STYLE_RICHTEXT },
    { 0x8e2e9b8au,  72,  72, NT_SB_BTN_RSTICK_X,      NT_SB_STYLE_RICHTEXT },
    { 0x4a321bc2u,  72,  72, NT_SB_BTN_RSTICK_Y,      NT_SB_STYLE_RICHTEXT },
    { 0x0ff6b1dbu,  72,  72, NT_SB_BTN_RSTICK_UP,     NT_SB_STYLE_RICHTEXT },
    { 0xe050631eu,  72,  72, NT_SB_BTN_RSTICK_DOWN,   NT_SB_STYLE_RICHTEXT },
    { 0x01595ef8u,  72,  72, NT_SB_BTN_RSTICK_LEFT,   NT_SB_STYLE_RICHTEXT },
    { 0xcd643debu,  72,  72, NT_SB_BTN_RSTICK_RIGHT,  NT_SB_STYLE_RICHTEXT },
    { 0xfa1123f9u,  72,  72, NT_SB_BTN_JOYCON_2D,     NT_SB_STYLE_RICHTEXT },

    /* --- SW2_RichTextImageDecoMini (48x48, 34 entries) --- */
    { 0xb450c8cfu,  48,  48, NT_SB_BTN_FACE_BOTTOM,   NT_SB_STYLE_RICHTEXT_MINI },
    { 0x2053d66du,  48,  48, NT_SB_BTN_FACE_RIGHT,    NT_SB_STYLE_RICHTEXT_MINI },
    { 0x86e0f270u,  48,  48, NT_SB_BTN_FACE_LEFT,     NT_SB_STYLE_RICHTEXT_MINI },
    { 0xdcf2b700u,  48,  48, NT_SB_BTN_FACE_TOP,      NT_SB_STYLE_RICHTEXT_MINI },
    { 0x7639d32fu,  48,  48, NT_SB_BTN_L1,            NT_SB_STYLE_RICHTEXT_MINI },
    { 0xfcb97435u,  48,  48, NT_SB_BTN_R1,            NT_SB_STYLE_RICHTEXT_MINI },
    { 0x141fe1a3u,  48,  48, NT_SB_BTN_L2,            NT_SB_STYLE_RICHTEXT_MINI },
    { 0x2dc6c95du,  48,  48, NT_SB_BTN_R2,            NT_SB_STYLE_RICHTEXT_MINI },
    { 0xcd5cf3d4u,  48,  48, NT_SB_BTN_L3,            NT_SB_STYLE_RICHTEXT_MINI },
    { 0x4f59578au,  48,  48, NT_SB_BTN_R3,            NT_SB_STYLE_RICHTEXT_MINI },
    { 0x3a264982u,  48,  48, NT_SB_BTN_DPAD_UP,       NT_SB_STYLE_RICHTEXT_MINI },
    { 0x934c5aceu,  48,  48, NT_SB_BTN_DPAD_DOWN,     NT_SB_STYLE_RICHTEXT_MINI },
    { 0x1c13e9feu,  48,  48, NT_SB_BTN_DPAD_LEFT,     NT_SB_STYLE_RICHTEXT_MINI },
    { 0x0af650cfu,  48,  48, NT_SB_BTN_DPAD_RIGHT,    NT_SB_STYLE_RICHTEXT_MINI },
    { 0x11e0b429u,  48,  48, NT_SB_BTN_DPAD_2D,       NT_SB_STYLE_RICHTEXT_MINI },
    { 0x345e8746u,  48,  48, NT_SB_BTN_DPAD_X,        NT_SB_STYLE_RICHTEXT_MINI },
    { 0x4caa5a3cu,  48,  48, NT_SB_BTN_DPAD_Y,        NT_SB_STYLE_RICHTEXT_MINI },
    { 0xc6b7e5a4u,  48,  48, NT_SB_BTN_SPECIAL_LEFT,  NT_SB_STYLE_RICHTEXT_MINI },
    { 0x58aee601u,  48,  48, NT_SB_BTN_SPECIAL_RIGHT, NT_SB_STYLE_RICHTEXT_MINI },
    { 0xbf231e52u,  48,  48, NT_SB_BTN_LSTICK_2D,     NT_SB_STYLE_RICHTEXT_MINI },
    { 0x977f0424u,  48,  48, NT_SB_BTN_LSTICK_X,      NT_SB_STYLE_RICHTEXT_MINI },
    { 0x2b6c268du,  48,  48, NT_SB_BTN_LSTICK_Y,      NT_SB_STYLE_RICHTEXT_MINI },
    { 0xa7830ce0u,  48,  48, NT_SB_BTN_LSTICK_UP,     NT_SB_STYLE_RICHTEXT_MINI },
    { 0x6270429cu,  48,  48, NT_SB_BTN_LSTICK_DOWN,   NT_SB_STYLE_RICHTEXT_MINI },
    { 0x8337b5c2u,  48,  48, NT_SB_BTN_LSTICK_LEFT,   NT_SB_STYLE_RICHTEXT_MINI },
    { 0x80cb0bebu,  48,  48, NT_SB_BTN_LSTICK_RIGHT,  NT_SB_STYLE_RICHTEXT_MINI },
    { 0xf843096bu,  48,  48, NT_SB_BTN_RSTICK_2D,     NT_SB_STYLE_RICHTEXT_MINI },
    { 0xaa9dae28u,  48,  48, NT_SB_BTN_RSTICK_X,      NT_SB_STYLE_RICHTEXT_MINI },
    { 0x6b7f480du,  48,  48, NT_SB_BTN_RSTICK_Y,      NT_SB_STYLE_RICHTEXT_MINI },
    { 0x52ba62a5u,  48,  48, NT_SB_BTN_RSTICK_UP,     NT_SB_STYLE_RICHTEXT_MINI },
    { 0xe839cc09u,  48,  48, NT_SB_BTN_RSTICK_DOWN,   NT_SB_STYLE_RICHTEXT_MINI },
    { 0xe2a084eau,  48,  48, NT_SB_BTN_RSTICK_LEFT,   NT_SB_STYLE_RICHTEXT_MINI },
    { 0x1132415du,  48,  48, NT_SB_BTN_RSTICK_RIGHT,  NT_SB_STYLE_RICHTEXT_MINI },
    { 0xde3c1002u,  48,  48, NT_SB_BTN_JOYCON_2D,     NT_SB_STYLE_RICHTEXT_MINI },
};

#define NT_SB_SW2_ICON_COUNT ((size_t)(sizeof(k_nt_sb_sw2_icons) / sizeof(k_nt_sb_sw2_icons[0])))

static inline bool nt_sb_prompts_parse_env(const char *env, const char *game_id) {
    if (!game_id || strcmp(game_id, NT_SB_PROMPTS_TITLE_ID) != 0) return false;
    if (!env || !*env) return true; /* default: DualSense (PS5) enabled */
    if (strcmp(env, "0") == 0 || strcmp(env, "switch") == 0 || strcmp(env, "off") == 0) return false;
    return true;
}

static inline bool nt_sb_prompt_size_ok(uint32_t w, uint32_t h) {
    if (w != h) return false;
    return w == 48u || w == 60u || w == 72u || w == 80u || w == 128u || w == 256u;
}

#define NT_SB_MAIN_BUILD_ID "7dd1a600b0d3d1a623d1f77c44eb8f25"

static inline bool nt_sb_build_id_matches(const char *build_id) {
    return build_id && strcmp(build_id, NT_SB_MAIN_BUILD_ID) == 0;
}

static inline bool nt_sb_rows_in_bounds(size_t buf_len, size_t offset, uint32_t w, uint32_t h, size_t stride) {
    if (!w || !h || offset > buf_len) return false;
    size_t row_bytes = (size_t)w * 4u;
    if (row_bytes / 4u != (size_t)w || stride < row_bytes) return false;
    size_t avail = buf_len - offset;
    if (h > 1u && stride > (SIZE_MAX - row_bytes) / (size_t)(h - 1u)) return false;
    size_t needed = (size_t)(h - 1u) * stride + row_bytes;
    return needed <= avail;
}

/* Disable hardcoded Switch 2 FSBGameOption_ReverseOKCancel (Enable=1 -> Disable=0)
 * in Stellar Blade main (build 7dd1a600b0d3d1a623d1f77c44eb8f25) so UI uses native PS5
 * Confirm=Cross (FaceButton_Bottom) / Back=Circle (FaceButton_Right) + matching prompts,
 * leaving combat buttons (Dodge=Circle, Jump=Cross) completely untouched. */
static inline bool nt_sb_apply_confirm_back_patch(uint8_t *base, size_t size, const char *build_id) {
    /* Self-healing FSBGameOption_ReverseOKCancel patch (PS5 Cross=Confirm / Circle=Back):
     * 1) Force option value = 0 in Apply / GetDefaultValue / Create so 0xeb04d20 prompt swap clears.
     * 2) Flip the 3 UI action remaps in Apply (UI_FaceButton_Bottom, UI_FaceButton_Right, UI_SubtitleJump)
     *    so existing Switch-swapped saves/ActionMappings are actively restored to Bottom(Cross)/Right(Circle)
     *    while leaving combat actions (Dodge/Jump) completely untouched. */
    static const struct { uint64_t off; uint32_t orig; uint32_t repl; } k_sites[9] = {
        { 0x04203e04ull, 0x52800028u, 0x52800008u }, /* Apply: mov w8, #1 -> #0 */
        { 0x04203e7cull, 0xf946f6f9u, 0xf946eaf9u }, /* UI_FaceButton_Bottom: NewKey #0xde8(Right) -> #0xdd0(Bottom) */
        { 0x04203e80ull, 0xf946eb1bu, 0xf946f71bu }, /* UI_FaceButton_Bottom: OldKey #0xdd0(Bottom) -> #0xde8(Right) */
        { 0x04203fb4ull, 0xf946eb19u, 0xf946f719u }, /* UI_FaceButton_Right:  NewKey #0xdd0(Bottom) -> #0xde8(Right) */
        { 0x04203fb8ull, 0xf946f6fbu, 0xf946eafbu }, /* UI_FaceButton_Right:  OldKey #0xde8(Right) -> #0xdd0(Bottom) */
        { 0x042040e0ull, 0xf946f6f4u, 0xf946eaf4u }, /* UI_SubtitleJump:      NewKey #0xde8(Right) -> #0xdd0(Bottom) */
        { 0x042040e4ull, 0xf946eb17u, 0xf946f717u }, /* UI_SubtitleJump:      OldKey #0xdd0(Bottom) -> #0xde8(Right) */
        { 0x042042c0ull, 0x52800020u, 0x52800000u }, /* GetDefaultValue: mov w0, #1 -> #0 */
        { 0x042043a4ull, 0x52800028u, 0x52800008u }, /* Create: mov w8, #1 -> #0 */
    };
    if (!nt_sb_build_id_matches(build_id)) return false;
    if (!base || size < 0x042043a8ull) return false;
    for (size_t i = 0; i < 9; i++) {
        uint32_t cur = 0;
        memcpy(&cur, base + k_sites[i].off, 4);
        if (cur != k_sites[i].orig) return false;
    }
    for (size_t i = 0; i < 9; i++) {
        uint32_t val = k_sites[i].repl;
        memcpy(base + k_sites[i].off, &val, 4);
    }
    return true;
}

static inline uint32_t nt_sb_fnv1a32_rows(const uint8_t *src, uint32_t w, uint32_t h, size_t stride) {
    uint32_t hash = 2166136261u;
    size_t row_bytes = (size_t)w * 4u;
    for (uint32_t y = 0; y < h; y++) {
        const uint8_t *p = src + (size_t)y * stride;
        for (size_t i = 0; i < row_bytes; i++) {
            hash ^= (uint32_t)p[i];
            hash *= 16777619u;
        }
    }
    return hash;
}

static inline const NtSbIconHash *nt_sb_prompt_lookup(uint32_t hash32, uint32_t w, uint32_t h) {
    for (size_t i = 0; i < NT_SB_SW2_ICON_COUNT; i++) {
        if (k_nt_sb_sw2_icons[i].hash32 == hash32 &&
            k_nt_sb_sw2_icons[i].w == (uint16_t)w &&
            k_nt_sb_sw2_icons[i].h == (uint16_t)h) {
            return &k_nt_sb_sw2_icons[i];
        }
    }
    return NULL;
}

/* ---- Clean anti-aliased SDF renderer (outputs BGRA8 straight-alpha) ---- */

static inline float nt_sb_clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline float nt_sb_smoothstep(float edge0, float edge1, float x) {
    float t = nt_sb_clampf((x - edge0) / (edge1 - edge0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static inline float nt_sb_sd_circle(float x, float y, float cx, float cy, float r) {
    return hypotf(x - cx, y - cy) - r;
}

static inline float nt_sb_sd_roundbox(float x, float y, float cx, float cy, float bx, float by, float r) {
    float dx = fabsf(x - cx) - bx + r;
    float dy = fabsf(y - cy) - by + r;
    float ox = dx > 0.0f ? dx : 0.0f;
    float oy = dy > 0.0f ? dy : 0.0f;
    float inside = dx > dy ? dx : dy;
    return hypotf(ox, oy) + (inside < 0.0f ? inside : 0.0f) - r;
}

static inline float nt_sb_sd_seg(float px, float py, float ax, float ay, float bx, float by) {
    float pax = px - ax, pay = py - ay;
    float bax = bx - ax, bay = by - ay;
    float denom = bax * bax + bay * bay;
    float h = denom > 1e-6f ? nt_sb_clampf((pax * bax + pay * bay) / denom, 0.0f, 1.0f) : 0.0f;
    return hypotf(pax - bax * h, pay - bay * h);
}

static inline float nt_sb_sd_tri_outline(float x, float y, float r) {
    /* Equilateral triangle centered at (0, 0.04*r), pointing up */
    float ax = 0.0f, ay = -r * 0.92f;
    float bx = -r * 0.86f, by = r * 0.62f;
    float cx =  r * 0.86f, cy = r * 0.62f;
    float d1 = nt_sb_sd_seg(x, y, ax, ay, bx, by);
    float d2 = nt_sb_sd_seg(x, y, bx, by, cx, cy);
    float d3 = nt_sb_sd_seg(x, y, cx, cy, ax, ay);
    float m = d1 < d2 ? d1 : d2;
    return m < d3 ? m : d3;
}

static inline float nt_sb_sd_char(char ch, float x, float y, float cx, float cy, float s) {
    /* Clean vector strokes for L, R, 1, 2, 3 in normalized coordinates [-1..1] */
    float lx = (x - cx) / s;
    float ly = (y - cy) / s;
    float d = 1e6f;
    switch (ch) {
        case 'L':
            d = fminf(nt_sb_sd_seg(lx, ly, -0.55f, -0.85f, -0.55f, 0.85f),
                      nt_sb_sd_seg(lx, ly, -0.55f,  0.85f,  0.55f, 0.85f));
            break;
        case 'R':
            d = nt_sb_sd_seg(lx, ly, -0.55f, -0.85f, -0.55f, 0.85f);
            d = fminf(d, nt_sb_sd_seg(lx, ly, -0.55f, -0.85f, 0.25f, -0.85f));
            d = fminf(d, nt_sb_sd_seg(lx, ly, -0.55f,  0.00f, 0.25f,  0.00f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.25f, -0.85f, 0.55f, -0.55f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.55f, -0.55f, 0.55f, -0.30f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.55f, -0.30f, 0.25f,  0.00f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.05f,  0.00f, 0.60f,  0.85f));
            break;
        case '1':
            d = fminf(nt_sb_sd_seg(lx, ly,  0.05f, -0.85f,  0.05f,  0.85f),
                      nt_sb_sd_seg(lx, ly, -0.35f, -0.45f,  0.05f, -0.85f));
            d = fminf(d, nt_sb_sd_seg(lx, ly, -0.40f,  0.85f,  0.45f,  0.85f));
            break;
        case '2':
            d = nt_sb_sd_seg(lx, ly, -0.50f, -0.55f, -0.15f, -0.85f);
            d = fminf(d, nt_sb_sd_seg(lx, ly, -0.15f, -0.85f,  0.25f, -0.85f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.25f, -0.85f,  0.52f, -0.52f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.52f, -0.52f,  0.52f, -0.22f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.52f, -0.22f, -0.52f,  0.85f));
            d = fminf(d, nt_sb_sd_seg(lx, ly, -0.52f,  0.85f,  0.55f,  0.85f));
            break;
        case '3':
            d = nt_sb_sd_seg(lx, ly, -0.45f, -0.85f,  0.30f, -0.85f);
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.30f, -0.85f,  0.52f, -0.55f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.52f, -0.55f,  0.52f, -0.22f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.52f, -0.22f,  0.15f, -0.02f));
            d = fminf(d, nt_sb_sd_seg(lx, ly, -0.15f, -0.02f,  0.20f, -0.02f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.20f, -0.02f,  0.55f,  0.25f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.55f,  0.25f,  0.55f,  0.58f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.55f,  0.58f,  0.28f,  0.85f));
            d = fminf(d, nt_sb_sd_seg(lx, ly,  0.28f,  0.85f, -0.48f,  0.85f));
            break;
        default: break;
    }
    return d * s;
}

static inline void nt_sb_over_bgra(float *br, float *bg, float *bb, float *ba,
                                   float r, float g, float b, float a) {
    if (a <= 0.0f) return;
    float out_a = a + (*ba) * (1.0f - a);
    if (out_a > 1e-6f) {
        *br = (r * a + (*br) * (*ba) * (1.0f - a)) / out_a;
        *bg = (g * a + (*bg) * (*ba) * (1.0f - a)) / out_a;
        *bb = (b * a + (*bb) * (*ba) * (1.0f - a)) / out_a;
    }
    *ba = out_a;
}

static inline float nt_sb_sd_arrow(float x, float y, float cx, float cy, float dx, float dy, float sz) {
    /* Chevron pointing along (dx, dy) */
    float px = x - cx, py = y - cy;
    float tx = px * dx + py * dy;
    float ty = -px * dy + py * dx;
    float d1 = nt_sb_sd_seg(tx, ty, sz, 0.0f, -sz * 0.4f, -sz * 0.85f);
    float d2 = nt_sb_sd_seg(tx, ty, sz, 0.0f, -sz * 0.4f,  sz * 0.85f);
    return fminf(d1, d2);
}

static inline void nt_sb_render_dualsense_bgra(uint8_t *dst, uint32_t w, uint32_t h,
                                               NtSbIconBtn btn, NtSbIconStyle style) {
    /* Normalize coordinates to [-1, 1] with slight padding for ActionAssist / Item */
    float scale = (style == NT_SB_STYLE_ITEM) ? 0.84f :
                  (style == NT_SB_STYLE_ACTION_ASSIST) ? 0.88f : 0.92f;
    float aa = 2.2f / (float)w;

    for (uint32_t py = 0; py < h; py++) {
        float ny = (((float)py + 0.5f) / (float)h * 2.0f - 1.0f) / scale;
        uint8_t *row = dst + (size_t)py * (size_t)w * 4u;
        for (uint32_t px = 0; px < w; px++) {
            float nx = (((float)px + 0.5f) / (float)w * 2.0f - 1.0f) / scale;
            float cr = 0.0f, cg = 0.0f, cb = 0.0f, ca = 0.0f;

            /* ---- Face buttons & Hold variants ---- */
            if (btn == NT_SB_BTN_FACE_BOTTOM || btn == NT_SB_BTN_FACE_RIGHT ||
                btn == NT_SB_BTN_FACE_LEFT   || btn == NT_SB_BTN_FACE_TOP   ||
                btn == NT_SB_BTN_HOLD_A      || btn == NT_SB_BTN_HOLD_B     ||
                btn == NT_SB_BTN_HOLD_X      || btn == NT_SB_BTN_HOLD_Y     ||
                btn == NT_SB_BTN_HUD_ITEM_X) {
                bool is_hold = (btn == NT_SB_BTN_HOLD_A || btn == NT_SB_BTN_HOLD_B ||
                                btn == NT_SB_BTN_HOLD_X || btn == NT_SB_BTN_HOLD_Y);
                float bg_r = is_hold ? 0.72f : 0.82f;
                float d_bg = nt_sb_sd_circle(nx, ny, 0.0f, 0.0f, bg_r);
                float a_bg = 1.0f - nt_sb_smoothstep(-aa, aa, d_bg);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.09f, 0.10f, 0.13f, a_bg * 0.92f);

                /* Subtle rim */
                float d_rim = fabsf(d_bg) - 0.045f;
                float a_rim = 1.0f - nt_sb_smoothstep(-aa, aa, d_rim);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.88f, 0.91f, 0.96f, a_rim * 0.85f);

                if (is_hold) {
                    float d_hr = fabsf(nt_sb_sd_circle(nx, ny, 0.0f, 0.0f, 0.89f)) - 0.045f;
                    float a_hr = 1.0f - nt_sb_smoothstep(-aa, aa, d_hr);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.98f, 0.84f, 0.35f, a_hr * 0.95f);
                }

                float sym_s = is_hold ? 0.36f : 0.42f;
                float stroke = is_hold ? 0.068f : 0.075f;
                float d_sym = 1e6f;
                float sr = 1.0f, sg = 1.0f, sb = 1.0f;

                if (btn == NT_SB_BTN_FACE_BOTTOM || btn == NT_SB_BTN_HOLD_B) {
                    /* Cross (Ice Blue) */
                    float d1 = nt_sb_sd_seg(nx, ny, -sym_s * 0.82f, -sym_s * 0.82f, sym_s * 0.82f, sym_s * 0.82f);
                    float d2 = nt_sb_sd_seg(nx, ny, -sym_s * 0.82f,  sym_s * 0.82f, sym_s * 0.82f, -sym_s * 0.82f);
                    d_sym = fminf(d1, d2) - stroke;
                    sr = 0.48f; sg = 0.72f; sb = 1.00f;
                } else if (btn == NT_SB_BTN_FACE_RIGHT || btn == NT_SB_BTN_HOLD_A) {
                    /* Circle (Coral Red) */
                    d_sym = fabsf(nt_sb_sd_circle(nx, ny, 0.0f, 0.0f, sym_s * 0.88f)) - stroke;
                    sr = 1.00f; sg = 0.42f; sb = 0.42f;
                } else if (btn == NT_SB_BTN_FACE_LEFT || btn == NT_SB_BTN_HOLD_Y || btn == NT_SB_BTN_HUD_ITEM_X) {
                    /* Square (Pink) */
                    float d_sq = nt_sb_sd_roundbox(nx, ny, 0.0f, 0.0f, sym_s * 0.78f, sym_s * 0.78f, 0.04f);
                    d_sym = fabsf(d_sq) - stroke;
                    sr = 0.90f; sg = 0.50f; sb = 0.85f;
                } else {
                    /* Triangle (Mint Green) */
                    d_sym = nt_sb_sd_tri_outline(nx, ny, sym_s * 1.02f) - stroke;
                    sr = 0.37f; sg = 0.92f; sb = 0.83f;
                }
                float a_sym = 1.0f - nt_sb_smoothstep(-aa, aa, d_sym);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, sr, sg, sb, a_sym);
            }
            /* ---- Shoulders L1 / R1 & Triggers L2 / R2 ---- */
            else if (btn == NT_SB_BTN_L1 || btn == NT_SB_BTN_R1 ||
                     btn == NT_SB_BTN_L2 || btn == NT_SB_BTN_R2) {
                bool is_trig = (btn == NT_SB_BTN_L2 || btn == NT_SB_BTN_R2);
                bool is_left = (btn == NT_SB_BTN_L1 || btn == NT_SB_BTN_L2);
                float bx = is_trig ? 0.78f : 0.86f;
                float by = is_trig ? 0.68f : 0.52f;
                float rr = is_trig ? 0.28f : 0.26f;
                float d_bg = nt_sb_sd_roundbox(nx, ny, 0.0f, 0.0f, bx, by, rr);
                float a_bg = 1.0f - nt_sb_smoothstep(-aa, aa, d_bg);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.11f, 0.12f, 0.15f, a_bg * 0.92f);

                float d_rim = fabsf(d_bg) - 0.045f;
                float a_rim = 1.0f - nt_sb_smoothstep(-aa, aa, d_rim);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.90f, 0.92f, 0.97f, a_rim * 0.90f);

                char c1 = is_left ? 'L' : 'R';
                char c2 = is_trig ? '2' : '1';
                float d_txt = fminf(nt_sb_sd_char(c1, nx, ny, -0.26f, 0.02f, 0.32f),
                                    nt_sb_sd_char(c2, nx, ny,  0.28f, 0.02f, 0.32f)) - 0.062f;
                float a_txt = 1.0f - nt_sb_smoothstep(-aa, aa, d_txt);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.96f, 0.97f, 1.00f, a_txt);
            }
            /* ---- D-Pad ---- */
            else if ((btn >= NT_SB_BTN_DPAD_UP && btn <= NT_SB_BTN_DPAD_Y) ||
                     btn == NT_SB_BTN_HUD_ITEM_UP || btn == NT_SB_BTN_HUD_ITEM_DOWN) {
                bool hi_u = (btn == NT_SB_BTN_DPAD_UP || btn == NT_SB_BTN_DPAD_2D || btn == NT_SB_BTN_DPAD_Y || btn == NT_SB_BTN_HUD_ITEM_UP);
                bool hi_d = (btn == NT_SB_BTN_DPAD_DOWN || btn == NT_SB_BTN_DPAD_2D || btn == NT_SB_BTN_DPAD_Y || btn == NT_SB_BTN_HUD_ITEM_DOWN);
                bool hi_l = (btn == NT_SB_BTN_DPAD_LEFT || btn == NT_SB_BTN_DPAD_2D || btn == NT_SB_BTN_DPAD_X);
                bool hi_r = (btn == NT_SB_BTN_DPAD_RIGHT || btn == NT_SB_BTN_DPAD_2D || btn == NT_SB_BTN_DPAD_X);

                float arm_w = 0.24f, arm_l = 0.34f, off = 0.44f, rad = 0.08f;
                float du = nt_sb_sd_roundbox(nx, ny,  0.0f, -off, arm_w, arm_l, rad);
                float dd = nt_sb_sd_roundbox(nx, ny,  0.0f,  off, arm_w, arm_l, rad);
                float dl = nt_sb_sd_roundbox(nx, ny, -off,  0.0f, arm_l, arm_w, rad);
                float dr = nt_sb_sd_roundbox(nx, ny,  off,  0.0f, arm_l, arm_w, rad);
                float dc = nt_sb_sd_circle(nx, ny, 0.0f, 0.0f, 0.14f);

                float d_all[4] = { du, dd, dl, dr };
                bool  hi[4]    = { hi_u, hi_d, hi_l, hi_r };
                for (int i = 0; i < 4; i++) {
                    float af = 1.0f - nt_sb_smoothstep(-aa, aa, d_all[i]);
                    if (hi[i]) {
                        nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.96f, 0.97f, 1.00f, af * 0.96f);
                    } else {
                        nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.16f, 0.18f, 0.22f, af * 0.85f);
                        float ar = 1.0f - nt_sb_smoothstep(-aa, aa, fabsf(d_all[i]) - 0.035f);
                        nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.65f, 0.68f, 0.74f, ar * 0.70f);
                    }
                }
                float ac = 1.0f - nt_sb_smoothstep(-aa, aa, dc);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.12f, 0.13f, 0.16f, ac * 0.90f);
            }
            /* ---- Thumbsticks (L3/R3 & directional) ---- */
            else if (btn == NT_SB_BTN_L3 || btn == NT_SB_BTN_R3 ||
                     (btn >= NT_SB_BTN_LSTICK_2D && btn <= NT_SB_BTN_RSTICK_RIGHT) ||
                     btn == NT_SB_BTN_JOYCON_2D) {
                bool is_left = (btn == NT_SB_BTN_L3 || btn == NT_SB_BTN_JOYCON_2D ||
                                (btn >= NT_SB_BTN_LSTICK_2D && btn <= NT_SB_BTN_LSTICK_RIGHT));
                bool is_click = (btn == NT_SB_BTN_L3 || btn == NT_SB_BTN_R3);
                float r_outer = is_click ? 0.76f : 0.56f;
                float d_bg = nt_sb_sd_circle(nx, ny, 0.0f, 0.0f, r_outer);
                float a_bg = 1.0f - nt_sb_smoothstep(-aa, aa, d_bg);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.11f, 0.12f, 0.15f, a_bg * 0.92f);

                float d_rim = fabsf(d_bg) - 0.045f;
                float a_rim = 1.0f - nt_sb_smoothstep(-aa, aa, d_rim);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.90f, 0.92f, 0.97f, a_rim * 0.90f);

                float d_in = fabsf(nt_sb_sd_circle(nx, ny, 0.0f, 0.0f, r_outer * 0.78f)) - 0.025f;
                float a_in = 1.0f - nt_sb_smoothstep(-aa, aa, d_in);
                nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.55f, 0.60f, 0.68f, a_in * 0.65f);

                char c1 = is_left ? 'L' : 'R';
                if (is_click) {
                    float d_t = fminf(nt_sb_sd_char(c1, nx, ny, -0.22f, 0.02f, 0.30f),
                                      nt_sb_sd_char('3', nx, ny,  0.24f, 0.02f, 0.30f)) - 0.058f;
                    float a_t = 1.0f - nt_sb_smoothstep(-aa, aa, d_t);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.96f, 0.97f, 1.00f, a_t);
                } else {
                    float d_t = nt_sb_sd_char(c1, nx, ny, 0.02f, 0.02f, 0.27f) - 0.055f;
                    float a_t = 1.0f - nt_sb_smoothstep(-aa, aa, d_t);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.96f, 0.97f, 1.00f, a_t);

                    bool au = (btn == NT_SB_BTN_LSTICK_UP || btn == NT_SB_BTN_RSTICK_UP || btn == NT_SB_BTN_LSTICK_Y || btn == NT_SB_BTN_RSTICK_Y || btn == NT_SB_BTN_LSTICK_2D || btn == NT_SB_BTN_RSTICK_2D || btn == NT_SB_BTN_JOYCON_2D);
                    bool ad = (btn == NT_SB_BTN_LSTICK_DOWN || btn == NT_SB_BTN_RSTICK_DOWN || btn == NT_SB_BTN_LSTICK_Y || btn == NT_SB_BTN_RSTICK_Y || btn == NT_SB_BTN_LSTICK_2D || btn == NT_SB_BTN_RSTICK_2D || btn == NT_SB_BTN_JOYCON_2D);
                    bool al = (btn == NT_SB_BTN_LSTICK_LEFT || btn == NT_SB_BTN_RSTICK_LEFT || btn == NT_SB_BTN_LSTICK_X || btn == NT_SB_BTN_RSTICK_X || btn == NT_SB_BTN_LSTICK_2D || btn == NT_SB_BTN_RSTICK_2D || btn == NT_SB_BTN_JOYCON_2D);
                    bool ar = (btn == NT_SB_BTN_LSTICK_RIGHT || btn == NT_SB_BTN_RSTICK_RIGHT || btn == NT_SB_BTN_LSTICK_X || btn == NT_SB_BTN_RSTICK_X || btn == NT_SB_BTN_LSTICK_2D || btn == NT_SB_BTN_RSTICK_2D || btn == NT_SB_BTN_JOYCON_2D);
                    float d_arr = 1e6f;
                    if (au) d_arr = fminf(d_arr, nt_sb_sd_arrow(nx, ny,  0.0f, -0.78f,  0.0f, -1.0f, 0.14f));
                    if (ad) d_arr = fminf(d_arr, nt_sb_sd_arrow(nx, ny,  0.0f,  0.78f,  0.0f,  1.0f, 0.14f));
                    if (al) d_arr = fminf(d_arr, nt_sb_sd_arrow(nx, ny, -0.78f,  0.0f, -1.0f,  0.0f, 0.14f));
                    if (ar) d_arr = fminf(d_arr, nt_sb_sd_arrow(nx, ny,  0.78f,  0.0f,  1.0f,  0.0f, 0.14f));
                    float a_arr = 1.0f - nt_sb_smoothstep(-aa, aa, d_arr - 0.048f);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.96f, 0.97f, 1.00f, a_arr);
                }
            }
            /* ---- Special: Touchpad / Options / Create ---- */
            else {
                if (btn == NT_SB_BTN_SPECIAL_LEFT) {
                    /* DualSense Touchpad */
                    float d_bg = nt_sb_sd_roundbox(nx, ny, 0.0f, 0.0f, 0.84f, 0.52f, 0.14f);
                    float a_bg = 1.0f - nt_sb_smoothstep(-aa, aa, d_bg);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.11f, 0.12f, 0.15f, a_bg * 0.92f);
                    float a_rim = 1.0f - nt_sb_smoothstep(-aa, aa, fabsf(d_bg) - 0.05f);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.92f, 0.94f, 0.98f, a_rim * 0.92f);
                    float d_in = nt_sb_sd_roundbox(nx, ny, 0.0f, 0.0f, 0.62f, 0.30f, 0.06f);
                    float a_in = 1.0f - nt_sb_smoothstep(-aa, aa, fabsf(d_in) - 0.025f);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.68f, 0.72f, 0.80f, a_in * 0.65f);
                } else if (btn == NT_SB_BTN_SPECIAL_RIGHT) {
                    /* DualSense Options (three horizontal bars inside vertical pill) */
                    float d_bg = nt_sb_sd_roundbox(nx, ny, 0.0f, 0.0f, 0.44f, 0.72f, 0.36f);
                    float a_bg = 1.0f - nt_sb_smoothstep(-aa, aa, d_bg);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.11f, 0.12f, 0.15f, a_bg * 0.92f);
                    float a_rim = 1.0f - nt_sb_smoothstep(-aa, aa, fabsf(d_bg) - 0.045f);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.92f, 0.94f, 0.98f, a_rim * 0.92f);
                    float d_b = fminf(nt_sb_sd_seg(nx, ny, -0.20f, -0.24f, 0.20f, -0.24f),
                                      fminf(nt_sb_sd_seg(nx, ny, -0.20f,  0.00f, 0.20f,  0.00f),
                                            nt_sb_sd_seg(nx, ny, -0.20f,  0.24f, 0.20f,  0.24f))) - 0.055f;
                    float a_b = 1.0f - nt_sb_smoothstep(-aa, aa, d_b);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.96f, 0.97f, 1.00f, a_b);
                } else {
                    /* DualSense Create (three radiating rays) */
                    float d_bg = nt_sb_sd_roundbox(nx, ny, 0.0f, 0.0f, 0.44f, 0.72f, 0.36f);
                    float a_bg = 1.0f - nt_sb_smoothstep(-aa, aa, d_bg);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.11f, 0.12f, 0.15f, a_bg * 0.92f);
                    float a_rim = 1.0f - nt_sb_smoothstep(-aa, aa, fabsf(d_bg) - 0.045f);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.92f, 0.94f, 0.98f, a_rim * 0.92f);
                    float d_r = fminf(nt_sb_sd_seg(nx, ny,  0.00f,  0.15f,  0.00f, -0.35f),
                                      fminf(nt_sb_sd_seg(nx, ny, -0.10f,  0.18f, -0.24f, -0.22f),
                                            nt_sb_sd_seg(nx, ny,  0.10f,  0.18f,  0.24f, -0.22f))) - 0.048f;
                    float a_r = 1.0f - nt_sb_smoothstep(-aa, aa, d_r);
                    nt_sb_over_bgra(&cr, &cg, &cb, &ca, 0.96f, 0.97f, 1.00f, a_r);
                }
            }

            /* Write BGRA8 */
            row[px * 4u + 0u] = (uint8_t)nt_sb_clampf(cb * 255.0f + 0.5f, 0.0f, 255.0f);
            row[px * 4u + 1u] = (uint8_t)nt_sb_clampf(cg * 255.0f + 0.5f, 0.0f, 255.0f);
            row[px * 4u + 2u] = (uint8_t)nt_sb_clampf(cr * 255.0f + 0.5f, 0.0f, 255.0f);
            row[px * 4u + 3u] = (uint8_t)nt_sb_clampf(ca * 255.0f + 0.5f, 0.0f, 255.0f);
        }
    }
}
