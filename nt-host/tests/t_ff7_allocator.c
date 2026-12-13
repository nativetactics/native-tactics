// Compile against both the Intergrade and a different generated host profile.
// No game files or GPU required. One anonymous module, no executable memory.
#include "hle_uemalloc.c"
#include <assert.h>
#include <sys/mman.h>
module_t *g_mod;
int g_nmod;
static int registered;
int dm_guest_as_contains(uintptr_t p) { (void)p; return 0; }
int gate_obs_present(int id) { return id == OBS_UE_MALLOC; }
void gate_obs_set(int id, void (*fn)(uint64_t *, int)) {
    assert(id == OBS_UE_MALLOC && fn == obj_made);
    registered++;
}
static void check(module_t *m, int init) {
    registered = 0;
    g_mod = m;
    g_nmod = 1;
    dm_ue_malloc_install();
    assert(registered == 1);
    assert(g_vtable.slots[3] == (void *)m_Malloc);
    assert(g_vtable.slots[5] == (void *)m_Free);
    assert(g_vtable.slots[18] == (init ? (void *)m_Nothing : NULL));
    if (init) ((void (*)(void *))g_vtable.slots[18])(NULL);
    malloc_destroy_zone(g_zone);
    g_zone = NULL;
}
int main(void) {
    const size_t page = (size_t)getpagesize(), code = 0x2a1dc1c;
    const size_t span = (code / page + 2) * page;
    uint8_t *base = mmap(NULL, span + page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(base != MAP_FAILED && mprotect(base + span, page, PROT_NONE) == 0);
    const int is_ff7 = DM_GAME_PROGRAM_ID == 0x040093D0233B0000ull;
    module_t m = {.base=base, .name="main", .build_id="f9e3a6396ecb7f38d5e9c578dfe038f0",
                  .size=span, .guest_size=span, .text_end=span-page, .ue_malloc_slot=17,
                  .ue_malloc_vt=span-19*sizeof(uintptr_t)};
    uint32_t *insn = (uint32_t *)(base + code);
    uintptr_t *last = (uintptr_t *)(base + span) - 1;
    *insn = 0xd65f03c0u;
    *last = (uintptr_t)insn;
    check(&m, is_ff7);
    assert(!nt_ff7_empty_init(&m, UE4_27));
    m.build_id[0]='0'; check(&m, 0); m.build_id[0]='f';
    *insn = 0; check(&m, 0); *insn = 0xd65f03c0u;
    *last += 4; check(&m, 0); *last -= 4;
    m.text_end=code; check(&m, 0); m.text_end=span-page;
    m.guest_size--; check(&m, 0); m.guest_size++;
    m.size--; check(&m, 0); m.size++;
    check(&m, is_ff7);
    m.ue_malloc_vt += sizeof(uintptr_t); // word 18 in the guard page
    check(&m, 0);
    m.ue_malloc_vt = UINT64_MAX;
    assert(!nt_ff7_empty_init(&m, UE4_24));
    assert(!munmap(base, span+page));
    printf("UE slot 17: %s, 9 install cases, layout and span checks passed\n", DM_GAME_ID);
}
