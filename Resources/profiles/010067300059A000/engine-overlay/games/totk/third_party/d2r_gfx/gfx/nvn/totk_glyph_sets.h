/* TOTK: button-prompt glyph sets chosen by the last used input device (PC input glyph sets).
   The game has one set of button textures (moria/baked/art/ui/button, Switch). TOTK_GLYPH_SETS names a directory with the
   same textures in several sets (switch / keyboard / playstation), each file the texture's own GPU bytes (same format,
   size, mips and block-linear layout as in the game). A texture the game uploads is recognised by its content (any set's
   bytes); when the wanted set changes the runtime writes that set's bytes into the texture's memory, and the ordinary
   dirty tracking uploads it again, as for any CPU write. Nothing else in the game changes. */
#pragma once
#include <stdint.h>
enum { TOTK_GLYPH_SWITCH, TOTK_GLYPH_KEYBOARD, TOTK_GLYPH_PLAYSTATION, TOTK_GLYPH_SETS_N };
void totk_glyph_upload(void *mem, uint64_t size);   /* nvn_mtl.m pkg_upload_, before the stamp: recognise + bring up to date */
void totk_glyph_frame(void);                        /* once a frame: apply a changed choice */
