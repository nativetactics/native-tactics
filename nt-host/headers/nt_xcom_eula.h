/* Native Tactics — XCOM 2 Collection: keyboard / mouse legal-terms page (patch 46, step 1).
 * Included by nt_xcom_mouse_host.inc (macOS) and tests/test_xcom_eula.c. Needs a LOG(fmt, ...) macro. */
#ifndef NT_XCOM_EULA_H
#define NT_XCOM_EULA_H

#include <errno.h>
#include <fcntl.h>
#include <removefile.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/clonefile.h>
#include <sys/stat.h>
#include <unistd.h>

#include "nt_xcom_eula_assets.h"
#include "nt_xcom_mouse.h"

/* Patch 46, step 1: the legal-terms page (html0 = Collection, html2 = War of the Chosen) only knows
 * the controller A button and shows the Switch A picture. Without touching the game files, the html
 * folder is cloned (APFS clonefile: instant, shares the data) into a per-user temp folder, the page's
 * main.js and switch-confirm.png are replaced there (keyboard / mouse / controller confirm, CSS key-cap
 * prompt, no third-party assets) and DM_HTML points the web applet at the copy.
 * WORKAROUND (marked per the engine's AGENTS.md): the cause is the game's own page script, which reads
 * only gamepad button 1 and shows a Switch picture; it lives in the game's RomFS and is not ours to fix
 * in place. The page is shown by the launcher, program 0 (dm/games/0100D0B00FB74000/README.md), where the
 * keyboard reaches it through the pad state (J = A, Return = +). The clone shares the original blocks
 * (no extra disk space) and lives in the per-user TMPDIR, not in the repository or the home folder. */
static int nt_xcom_html_write(const char *dir, const char *name, const void *data, size_t len) {
    char path[1400];
    if (snprintf(path, sizeof path, "%s/%s", dir, name) >= (int)sizeof path) return 0;
    unlink(path);  /* drop the clone's link to the original blocks first */
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return 0;
    const char *p = data;
    size_t left = len;
    while (left) {
        ssize_t n = write(fd, p, left);
        if (n <= 0) { close(fd); return 0; }
        p += n; left -= (size_t)n;
    }
    return close(fd) == 0;
}

static int nt_xcom_eula_overlay(uint64_t program_id) {
    if ((program_id & ~UINT64_C(0xF)) != UINT64_C(0x0100D0B00FB74000)) return 0;
    if (getenv("NT_XCOM_HTML_SRC")) return 0;  /* already redirected (an earlier program of this run) */
    const char *e = getenv("DM_HTML"), *rom = getenv("DM_ROMFS"), *r = getenv("DM_ROOT");
    char root[1024];
    if (e) snprintf(root, sizeof root, "%s", e);
    else if (rom) {
        int k = (int)strlen(rom); while (k > 1 && rom[k - 1] == '/') k--;
        while (k > 0 && rom[k - 1] != '/') k--;
        if (k > 1) snprintf(root, sizeof root, "%.*shtml", k, rom); else snprintf(root, sizeof root, "%shtml", k ? "/" : "");
    } else snprintf(root, sizeof root, "%s%s/html", r ?: getenv("HOME") ?: "", r ? "" : "/dm-work");
    int pages = 0;
    uint64_t sig = UINT64_C(0xcbf29ce484222325);
    for (const char *c = root; *c; ++c) sig = (sig ^ (unsigned char)*c) * UINT64_C(0x100000001b3);
    for (int k = 0; k < 16; ++k) {
        char d[1200]; struct stat st;
        snprintf(d, sizeof d, "%s/html%d/html-document/legalterms.htdocs/main.js", root, k);
        if (stat(d, &st) || !S_ISREG(st.st_mode)) continue;
        ++pages;
        sig = (sig ^ (uint64_t)st.st_ino) * UINT64_C(0x100000001b3);
        sig = (sig ^ (uint64_t)st.st_mtime) * UINT64_C(0x100000001b3);
        sig = (sig ^ (uint64_t)st.st_size) * UINT64_C(0x100000001b3);
    }
    if (!pages) return 0;
    const char *tmp = getenv("TMPDIR");
    char dst[1100], work[1200], marker[1300];
    snprintf(dst, sizeof dst, "%s%snt-xcom-kbm-html-v%d-%016llx", tmp && *tmp ? tmp : "/tmp",
             tmp && *tmp && tmp[strlen(tmp) - 1] == '/' ? "" : "/", NT_XCOM_EULA_OVERLAY_VERSION,
             (unsigned long long)sig);
    snprintf(marker, sizeof marker, "%s/.nt-xcom-kbm-ready", dst);
    struct stat st;
    if (stat(marker, &st)) {
        snprintf(work, sizeof work, "%s.tmp-%d", dst, (int)getpid());
        removefile(work, NULL, REMOVEFILE_RECURSIVE);
        if (clonefile(root, work, CLONE_NOFOLLOW) != 0) {
            LOG("xcom eula: html clone failed (errno %d); the legal-terms page stays controller-only", errno);
            return 0;
        }
        int patched = 0;
        for (int k = 0; k < 16; ++k) {
            char d[1300];
            snprintf(d, sizeof d, "%s/html%d/html-document/legalterms.htdocs", work, k);
            if (stat(d, &st) || !S_ISDIR(st.st_mode)) continue;
            if (nt_xcom_html_write(d, "main.js", k_nt_xcom_eula_js, sizeof k_nt_xcom_eula_js - 1) &&
                nt_xcom_html_write(d, "switch-confirm.png", k_nt_xcom_blank_png, sizeof k_nt_xcom_blank_png))
                ++patched;
        }
        if (patched != pages || !nt_xcom_html_write(work, ".nt-xcom-kbm-ready", "1\n", 2)) {
            removefile(work, NULL, REMOVEFILE_RECURSIVE);
            LOG("xcom eula: overlay write failed (%d/%d pages); the legal-terms page stays controller-only", patched, pages);
            return 0;
        }
        if (rename(work, dst) != 0) {
            removefile(work, NULL, REMOVEFILE_RECURSIVE);  /* another program won the race */
            if (stat(marker, &st)) {
                LOG("xcom eula: overlay rename failed (errno %d)", errno);
                return 0;
            }
        }
    }
    setenv("NT_XCOM_HTML_SRC", root, 1);
    setenv("DM_HTML", dst, 1);
    LOG("xcom eula: legal-terms page set for keyboard / mouse (%d page set(s), overlay v%d)", pages,
        NT_XCOM_EULA_OVERLAY_VERSION);
    return 1;
}

#endif /* NT_XCOM_EULA_H */
