/* Unit tests for nt_xcom_eula.h (patch 46 step 1). Builds a fake html tree in a temp folder; never touches game files.
 * cc -std=c11 -Wall -Wextra -Werror -fsanitize=undefined,address tests/test_xcom_eula.c -o /tmp/t && /tmp/t */
#include <assert.h>
#include <stdarg.h>
#include <stdio.h>

static int g_logs;
#define LOG(...) (++g_logs, fprintf(stderr, "[test] " __VA_ARGS__), fputc('\n', stderr))
#include "../headers/nt_xcom_eula.h"

static void put(const char *path, const char *text) {
    FILE *f = fopen(path, "wb");
    assert(f);
    fputs(text, f);
    fclose(f);
}

static char *slurp(const char *path, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *b = malloc((size_t)n + 1);
    assert(b && fread(b, 1, (size_t)n, f) == (size_t)n);
    b[n] = 0;
    fclose(f);
    if (len) *len = (size_t)n;
    return b;
}

static void mk(const char *path) { assert(!mkdir(path, 0755) || errno == EEXIST); }

static void test_overlay(void) {
    char base[] = "/tmp/nt-xcom-eula-test-XXXXXX";
    assert(mkdtemp(base));
    char p[1024], q[1024];
    snprintf(p, sizeof p, "%s/romfs", base); mk(p);
    snprintf(p, sizeof p, "%s/tmp", base); mk(p);
    snprintf(p, sizeof p, "%s/html", base); mk(p);
    const int pages[] = {0, 2};
    for (int i = 0; i < 2; ++i) {
        snprintf(p, sizeof p, "%s/html/html%d", base, pages[i]); mk(p);
        snprintf(p, sizeof p, "%s/html/html%d/html-document", base, pages[i]); mk(p);
        snprintf(p, sizeof p, "%s/html/html%d/html-document/legalterms.htdocs", base, pages[i]); mk(p);
        snprintf(q, sizeof q, "%s/main.js", p); put(q, "ORIGINAL-JS");
        snprintf(q, sizeof q, "%s/switch-confirm.png", p); put(q, "ORIGINAL-PNG");
        snprintf(q, sizeof q, "%s/termsofservice-INT.html", p); put(q, "<html>terms</html>");
    }
    snprintf(p, sizeof p, "%s/html/html1", base); mk(p);
    snprintf(q, sizeof q, "%s/other.txt", p); put(q, "other");

    snprintf(p, sizeof p, "%s/romfs", base);
    setenv("DM_ROMFS", p, 1);
    unsetenv("DM_HTML");
    unsetenv("NT_XCOM_HTML_SRC");
    snprintf(p, sizeof p, "%s/tmp/", base);
    setenv("TMPDIR", p, 1);

    assert(nt_xcom_eula_overlay(UINT64_C(0x01005A20190A6000)) == 0);   /* not XCOM */
    assert(getenv("DM_HTML") == NULL);

    assert(nt_xcom_eula_overlay(UINT64_C(0x0100D0B00FB74000)) == 1);   /* p0 */
    const char *html = getenv("DM_HTML");
    assert(html && strstr(html, "/tmp/nt-xcom-kbm-html-v1-"));
    char expect_src[1024];
    snprintf(expect_src, sizeof expect_src, "%s/html", base);
    assert(!strcmp(getenv("NT_XCOM_HTML_SRC"), expect_src));
    for (int i = 0; i < 2; ++i) {
        size_t n = 0;
        snprintf(q, sizeof q, "%s/html%d/html-document/legalterms.htdocs/main.js", html, pages[i]);
        char *js = slurp(q, &n);
        assert(js && n == sizeof k_nt_xcom_eula_js - 1 && !memcmp(js, k_nt_xcom_eula_js, n));
        free(js);
        snprintf(q, sizeof q, "%s/html%d/html-document/legalterms.htdocs/switch-confirm.png", html, pages[i]);
        char *png = slurp(q, &n);
        assert(png && n == sizeof k_nt_xcom_blank_png && !memcmp(png, k_nt_xcom_blank_png, n));
        free(png);
        snprintf(q, sizeof q, "%s/html%d/html-document/legalterms.htdocs/termsofservice-INT.html", html, pages[i]);
        char *page = slurp(q, NULL);
        assert(page && !strcmp(page, "<html>terms</html>"));
        free(page);
        /* the originals are untouched */
        snprintf(q, sizeof q, "%s/html/html%d/html-document/legalterms.htdocs/main.js", base, pages[i]);
        char *orig = slurp(q, NULL);
        assert(orig && !strcmp(orig, "ORIGINAL-JS"));
        free(orig);
        snprintf(q, sizeof q, "%s/html/html%d/html-document/legalterms.htdocs/switch-confirm.png", base, pages[i]);
        orig = slurp(q, NULL);
        assert(orig && !strcmp(orig, "ORIGINAL-PNG"));
        free(orig);
    }
    snprintf(q, sizeof q, "%s/html1/other.txt", html);
    char *other = slurp(q, NULL);
    assert(other && !strcmp(other, "other"));
    free(other);
    char first[1024];
    snprintf(first, sizeof first, "%s", html);

    /* a later program of the same run keeps the redirect */
    assert(nt_xcom_eula_overlay(UINT64_C(0x0100D0B00FB74002)) == 0);
    assert(!strcmp(getenv("DM_HTML"), first));

    /* a new run reuses the ready copy */
    unsetenv("DM_HTML");
    unsetenv("NT_XCOM_HTML_SRC");
    assert(nt_xcom_eula_overlay(UINT64_C(0x0100D0B00FB74001)) == 1);
    assert(!strcmp(getenv("DM_HTML"), first));

    /* a root without the legal-terms page: nothing happens */
    unsetenv("NT_XCOM_HTML_SRC");
    snprintf(p, sizeof p, "%s/html/html1", base);
    setenv("DM_HTML", p, 1);
    assert(nt_xcom_eula_overlay(UINT64_C(0x0100D0B00FB74000)) == 0);
    assert(!strcmp(getenv("DM_HTML"), p));

    removefile(base, NULL, REMOVEFILE_RECURSIVE);
}

static void test_assets(void) {
    const char *js = k_nt_xcom_eula_js;
    for (const char *c = js; *c; ++c) assert((unsigned char)*c < 128);
    assert(strstr(js, "BUTTON_CONFIRM_INDEX = 1"));      /* controller A path kept */
    assert(strstr(js, "'Enter'"));
    assert(strstr(js, "addEventListener('click'"));
    assert(strstr(js, "addEventListener('wheel'"));
    assert(!strstr(js, "switch-confirm"));
    assert(k_nt_xcom_blank_png[0] == 0x89 && k_nt_xcom_blank_png[1] == 'P');
    assert(nt_xcom_ui_owner_kind("xcomshellpresentationlayer") == NT_XCOM_UI_OWNER_PRES);
    assert(nt_xcom_ui_owner_kind("xcompresentationlayerbase") == NT_XCOM_UI_OWNER_PRES);
    assert(nt_xcom_ui_owner_kind("uimovie_2d") == NT_XCOM_UI_OWNER_MOVIE);
    assert(nt_xcom_ui_owner_kind("uiscreen") == NT_XCOM_UI_OWNER_NONE);
    assert(nt_xcom_ui_owner_kind(NULL) == NT_XCOM_UI_OWNER_NONE);
}

int main(void) {
    test_assets();
    test_overlay();
    printf("test_xcom_eula: ok\n");
    return 0;
}
