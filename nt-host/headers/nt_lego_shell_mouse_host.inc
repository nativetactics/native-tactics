/* Loaded after the LEGO PDA input bridge. Only the exact stock title and build bind this hook. */
#if TARGET_OS_OSX
#include <strings.h>

static const uint8_t *g_lego_shell_image;
static const void *g_lego_shell_page;
static const char *g_lego_shell_stage;
static bool g_lego_shell_default_shortcuts;
static _Atomic uint64_t g_lego_shell_ready_ns;

bool nt_lego_shell_shortcuts_active(void) {
    const uint64_t ready = atomic_load(&g_lego_shell_ready_ns);
    return ready && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - ready < UINT64_C(250000000);
}

static void nt_lego_shell_log_stage(const char *stage) {
    if (g_lego_shell_stage && !strcmp(g_lego_shell_stage, stage)) return;
    g_lego_shell_stage = stage;
    LOG("LEGO City: Shell pointer state: %s", stage);
}

static void nt_lego_shell_clear_page(void) {
    pthread_mutex_lock(&g_lego_pda_lock);
    if (g_lego_shell_page && g_lego_pda.thumbnail == g_lego_shell_page)
        nt_lego_pda_clear(&g_lego_pda);
    pthread_mutex_unlock(&g_lego_pda_lock);
    g_lego_shell_page = NULL;
}

static bool nt_lego_shell_predicate(const void *object, size_t slot) {
    const void *table = nt_lego_pda_pointer(object, 0);
    bool (*query)(const void *) = (bool (*)(const void *))nt_lego_pda_pointer(table, slot);
    return query && query(object);
}

static void *nt_lego_shell_row(const void *screen, const char *name) {
    // MainMenuScreen::Init stores these GUI2 rows. MainMenuPageData assigns the
    // visible Flash buttons the same names without the MainMenu_ prefix.
    static const struct { const char *name; size_t field; } rows[] = {
        {"NewGame", 0xc0}, {"LoadGame", 0xf0}, {"Options", 0x100}, {"Language", 0x110},
    };
    if (!name) return NULL;
    if (!strncasecmp(name, "MainMenu_", 9)) name += 9;
    for (size_t i = 0; i < sizeof rows / sizeof *rows; ++i) {
        if (strcasecmp(name, rows[i].name)) continue;
        void *row = nt_lego_pda_pointer(screen, rows[i].field);
        if (!row) return NULL;
        uint32_t type;
        memcpy(&type, (const uint8_t *)row + 0xd0, sizeof type);
        // GUI2Object::Active and GetVisibility, then GUI2MenuEntry's own availability check.
        const uint8_t *bytes = row;
        return type == 5 && bytes[0x1b8] && bytes[0x1b9] && nt_lego_shell_predicate(row, 0x208) ? row : NULL;
    }
    return NULL;
}

static void *nt_lego_shell_hit(const void *group, const void *screen, NtLegoPdaSample point) {
    const uint8_t *base = g_lego_shell_image;
    unsigned (*button_count)(const void *) = (unsigned (*)(const void *))(base + 0x241368);
    const void *(*button_at)(const void *, unsigned) = (const void *(*)(const void *, unsigned))(base + 0x2413ec);
    bool (*button_active)(const void *) = (bool (*)(const void *))(base + 0x241c18);
    const void *(*button_scene)(const void *) = (const void *(*)(const void *))(base + 0x241c38);
    const void *(*button_element)(const void *) = (const void *(*)(const void *))(base + 0x241c40);
    const char *(*button_name)(const void *) = (const char *(*)(const void *))(base + 0x241cfc);
    const void *(*scene_system)(const void *) = (const void *(*)(const void *))(base + 0x226aa8);
    int (*scene_screen_index)(const void *) = (int (*)(const void *))(base + 0x223dac);
    const void *(*system_screen)(const void *, int) = (const void *(*)(const void *, int))(base + 0x2243dc);
    bool (*element_visible)(const void *, bool) = (bool (*)(const void *, bool))(base + 0x22cdb0);
    bool (*contains_point)(const void *, const void *, float, float) =
        (bool (*)(const void *, const void *, float, float))(base + 0x223db4);

    const unsigned count = button_count(group);
    if (count > 16) return NULL;
    for (unsigned i = 0; i < count; ++i) {
        const void *button = button_at(group, i);
        if (!button || !button_active(button)) continue;
        void *row = nt_lego_shell_row(screen, button_name(button));
        if (!row) continue;
        const void *element = button_element(button), *scene = button_scene(button);
        if (!element || !scene || !element_visible(element, true)) continue;
        const void *system = scene_system(scene);
        const void *flash_screen = system ? system_screen(system, scene_screen_index(scene)) : NULL;
        if (flash_screen && contains_point(flash_screen, element, point.x, point.y)) return row;
    }
    return NULL;
}

static bool nt_lego_shell_slot_menu_active(const uint8_t *flow, const uint8_t *screen, int tag) {
    if (tag == 0x1f) { // SaveSlotsScreen::OnGUIEvent owns exactly one of these two menus.
        if (screen != flow + 0x190) return false;
        const void *menu = nt_lego_pda_pointer(screen, 0x68);
        return menu && (menu == nt_lego_pda_pointer(screen, 0x58) ||
                        menu == nt_lego_pda_pointer(screen, 0x60)) &&
               nt_lego_shell_predicate(menu, 0x128);
    }
    if (tag != 0x21 && tag != 0x22) return false;
    const void *children = nt_lego_pda_pointer(flow, 0x7d8);
    const void *generic = nt_lego_pda_pointer(nt_lego_pda_pointer(g_lego_shell_image, 0x20a8888), 0);
    if (nt_lego_camera_word(flow, 0x7e4) < (uint32_t)tag ||
        screen != generic) return false;
    const void *child = nt_lego_pda_pointer(screen, 0xa0);
    const size_t vtable = tag == 0x21 ? 0x1bae690 : 0x1bae6e0;
    // GenericPageHandler forwards only to its current live dialogue and menu.
    return child && child == nt_lego_pda_pointer(children, sizeof(void *) * (size_t)(tag - 1)) &&
           nt_lego_pda_pointer(child, 0) == g_lego_shell_image + vtable &&
           nt_lego_camera_word(screen, 0xa8) <= 1 &&
           nt_lego_shell_predicate(nt_lego_pda_pointer(screen, 0x48), 0x128);
}

static bool nt_lego_shell_click(const uint8_t *framework) {
    const uint8_t *base = g_lego_shell_image;
    if (!(framework[0x2ec4] & 1)) {
        nt_lego_shell_log_stage("outside frontend");
        nt_lego_shell_clear_page();
        return false;
    }
    const void *flow = nt_lego_pda_pointer(nt_lego_pda_pointer(base, 0x20b3280), 0);
    int (*page_tag)(const void *) = (int (*)(const void *))(base + 0x6fd3b4);
    void *(*handler)(const void *) = (void *(*)(const void *))(base + 0x6fd4d0);
    const int tag = flow ? page_tag(flow) : -1;
    if (tag < 0 || (uint32_t)tag >= nt_lego_camera_word(flow, 0x7d4) ||
        !nt_lego_pda_pointer(flow, 0x7c8)) {
        nt_lego_shell_log_stage("screen not active");
        nt_lego_shell_clear_page();
        return false;
    }
    void *screen = handler(flow);
    if (tag != 6) {
        nt_lego_shell_log_stage("outside main menu");
        nt_lego_shell_clear_page();
        return g_lego_shell_default_shortcuts && screen && nt_lego_shell_slot_menu_active(flow, screen, tag);
    }
    if (screen != (const uint8_t *)flow + 0x278) {
        nt_lego_shell_log_stage("unexpected screen handler");
        nt_lego_shell_clear_page();
        return false;
    }
    // Load LegoCityHud::m_FrontEnd as the stock HUD does each frame.
    const uint8_t *front = nt_lego_pda_pointer(nt_lego_pda_pointer(base, 0x20a6028), 0);
    if (!front) {
        nt_lego_shell_log_stage("frontend absent");
        nt_lego_shell_clear_page();
        return false;
    }
    const void *(*current_page)(const void *) = (const void *(*)(const void *))(base + 0x240710);
    const void *page = current_page(front + 0x188);
    if (!page || !((const uint8_t *)page)[4]) {
        nt_lego_shell_log_stage(page ? "frontend page inactive" : "frontend page absent");
        nt_lego_shell_clear_page();
        return false;
    }
    // LoadPage dispatches this live hash to MainMenuPageData. Flash provides
    // the visible geometry even when the native GUI2 screen owns the input.
    uint32_t page_hash, main_menu_hash;
    memcpy(&page_hash, page, sizeof page_hash);
    memcpy(&main_menu_hash, base + 0x20d5d0c, sizeof main_menu_hash);
    if (!main_menu_hash || page_hash != main_menu_hash) {
        nt_lego_shell_log_stage("frontend page is not main menu");
        nt_lego_shell_clear_page();
        return false;
    }
    void *(*get_menu)(const void *) = (void *(*)(const void *))(base + 0x702d80);
    void *menu = get_menu(screen);
    const void *group = nt_lego_pda_pointer(page, 0x20);
    const bool menu_active = nt_lego_shell_predicate(menu, 0x128);
    if (!menu_active) {
        nt_lego_shell_log_stage("menu disabled");
        nt_lego_shell_clear_page();
        return false;
    }
    if (!group) {
        nt_lego_shell_log_stage("button group absent");
        nt_lego_shell_clear_page();
        return true;
    }

    nt_lego_shell_log_stage("main menu accepts pointer input");
    g_lego_shell_page = page;
    uint64_t epoch;
    const NtLegoPdaSample sample = nt_lego_pda_take_click(page, false, NULL, &epoch);
    if (!sample.count) return true;
    void *row = nt_lego_shell_hit(group, screen, sample);
    if (!row) {
        LOG("LEGO City: main-menu click missed");
        return true;
    }
    if (atomic_load(&g_lego_pda_cancel_epoch) != epoch) return true;
    void (*select_entry)(void *, void *, bool) = (void (*)(void *, void *, bool))(base + 0x616bd8);
    const void *(*selected)(const void *) = (const void *(*)(const void *))(base + 0x6163f4);
    void (*activate)(void *) = (void (*)(void *))(base + 0x702558);
    select_entry(menu, row, true);
    if (page_tag(flow) == 6 && handler(flow) == screen && current_page(front + 0x188) == page &&
        get_menu(screen) == menu && selected(menu) == row &&
        atomic_load(&g_lego_pda_cancel_epoch) == epoch) {
        nt_lego_shell_clear_page();
        nt_lego_prompts_player_input(0, true);
        LOG("LEGO City: activating the clicked main-menu row");
        activate(screen);
        return false;
    }
    return true;
}

static void nt_lego_shell_update(void *framework) {
    void (*update_game_input)(void *) = (void (*)(void *))(g_lego_shell_image + 0x6d829c);
    update_game_input(framework);
    const bool ready = nt_lego_shell_click(framework);
    if (g_lego_shell_default_shortcuts)
        atomic_store(&g_lego_shell_ready_ns, ready ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0);
}

static void nt_lego_shell_mouse_post_load(void) {
    const char *mode = getenv("DM_LEGO_SHELL_MOUSE");
    if (!mode || strcmp(mode, "1") || !nt_lego_pda_enabled()) return;
    if (strcmp(DM_GAME_ID, NT_LEGO_PS_TITLE) || strcmp(dm_main_build(), NT_LEGO_PS_BUILD)) return;
    for (int i = 0; i < g_nmod; ++i) {
        module_t *module = &g_mod[i];
        if (strcmp(module->name, "main")) continue;
        if (module->text_end < 0x702d90 || module->size < 0x20d5d0c + sizeof(uint32_t)) return;
        g_lego_shell_image = module->base;
        const char *keymap = getenv("DM_KEYMAP");
        g_lego_shell_default_shortcuts = (!keymap || !*keymap) &&
            nt_lego_pc_keys_enabled(DM_GAME_ID, getenv("DM_LEGO_PC_KEYS"));
        const NtRdrHostHook hook = {"NTLGMSHL", (uintptr_t)nt_lego_shell_update};
        uint8_t *slot = NULL;
        LOG("LEGO City: native Shell click %s", nt_rdr_bind(&hook, 1, &slot) ? "enabled" : "not bound");
        return;
    }
}
#else
static void nt_lego_shell_mouse_post_load(void) {}
#endif
