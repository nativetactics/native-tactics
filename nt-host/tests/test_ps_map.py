"""Compile the actual PlayStation setting with the derived host's input map parser."""
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    host = Path(sys.argv[1]).resolve() / "dm" / "host"
    source = (host / "front_mac.m").read_text()
    start = source.index("static bool nt_gc_ps_confirm;")
    end = source.index("static uint64_t pad_gc_buttons(", start)
    # Isolate preference precedence. No AppKit, game, or device needed.
    program = """
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "input_map.h"
#define NT_RDR_TITLE_ID "rdr"
static bool nt_naruto_is_title(const char *id) { return !strcmp(id, "naruto"); }
""" + source[start:end] + r"""
#define CHECK(title, map, expected) do { \
    nt_gc_configure_confirm(title, map); \
    if (nt_gc_ps_confirm != (expected)) { \
        fprintf(stderr, "Unexpected PS setting at line %d\n", __LINE__); \
        return 1; \
    } \
} while (0)
int main(int argc, char **argv) {
    if (argc > 1) {
        setenv("DM_PAD_LETTERS", "1", 1);
        setenv("DM_PAD_PS_CONFIRM", "1", 1);
        CHECK("default", "GL=A", false);
        return 0;
    }
    setenv("DM_PAD_LETTERS", "0", 1);
    unsetenv("DM_PAD_PS_CONFIRM");
    CHECK("default", NULL, false);
    setenv("DM_PAD_PS_CONFIRM", "1", 1);
    CHECK("default", NULL, true);
    CHECK("default", "", true);
    CHECK("default", "GL=B,GR=A", true);
    CHECK("default", "gl=b,gr=a", true);
    CHECK("default", "X=Y,Y=X", true);
    CHECK("default", "GL=B,GR=A,A=B,B=A", false);
    CHECK("default", "a=a", false);
    CHECK("default", "B=none", false);
    CHECK("default", "GR=A,A=NONE", false);
    CHECK("default", "GL=NONE", true);
    CHECK("default", "GL=bad", false);
    CHECK("default", "GL=B,missing", false);
    CHECK("rdr", "GL=B", false);
    CHECK("010085500130A000", "GR=A", false);
    CHECK("naruto", "GR=A", false);
    setenv("DM_PAD_PS_CONFIRM", "0", 1);
    CHECK("default", "GR=B", false);
    puts("PASS PlayStation confirmation, manual sources and title exceptions");
    return 0;
}
"""
    with tempfile.TemporaryDirectory() as d:
        binary = Path(d) / "ps_map"
        subprocess.run(["cc", "-std=gnu11", "-I", str(host), "-x", "c",
                        "-", "-o", str(binary)], input=program, text=True, check=True)
        subprocess.run([str(binary), "letters"], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    main()
