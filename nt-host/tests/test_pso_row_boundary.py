"""Verify the derived PSO manifest writers in fresh processes. No Metal device or game."""
from pathlib import Path
import subprocess
import sys
import tempfile

HEADER = r"""
#import <Foundation/Foundation.h>
#include <errno.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
static NSString *g_shmap_path;
"""
MAIN = r"""
int main(int argc, char **argv) { @autoreleasepool {
    if (argc != 4) return 2;
    unsetenv("DM_SAVE");
    setenv("DM_PSO_USER", argv[1], 1);
    setenv("DM_PSO_RECORD", argv[2], 1);
    pso_user_record("%s\n", argv[3]);
    pso_user_record("%s\n", argv[3]);
    pso_record("%s\n", argv[3]);
    if (!g_pso_user || !g_pso_record) return 3;
    return fclose(g_pso_user) || fclose(g_pso_record);
}}
"""

def main(tree):
    source = (tree / "dm/gfx/nvn/nvn_mtl.m").read_text()
    start = source.index("static FILE *nt_pso_open_rows(")
    end = source.index("// A library's name for the pipeline archive", start)
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        exe = root / "writer"
        subprocess.run(["clang", "-O1", "-fobjc-arc", "-x", "objective-c", "-",
                        "-framework", "Foundation", "-lz", "-o", str(exe)], cwd=root,
                       input=HEADER + source[start:end] + MAIN, text=True, check=True)
        user, raw = root / "user.tsv", root / "record.tsv"
        row = b"C\t0000000000000001_b"
        other = b"C\t0000000000000002_b"
        def append(key):
            subprocess.run([exe, user, raw, key.decode()], cwd=root, check=True, timeout=5)

        for prefix in (b"", b"# comment", row, row+b"\n", row+b"\nR\t0123", row+b"\nM\t-\t0123", row+b"\nC"):
            for path in (user, raw):
                path.write_bytes(prefix)
            append(other)
            expected = prefix + (b"\n" if prefix and not prefix.endswith(b"\n") else b"") + other+b"\n"
            assert user.read_bytes() == raw.read_bytes() == expected
            append(other)
            assert user.read_bytes() == expected
            assert raw.read_bytes() == expected + other+b"\n"
        user.write_bytes(row)
        raw.write_bytes(row)
        append(row)
        assert user.read_bytes().splitlines() == [row]
        assert raw.read_bytes().splitlines() == [row, row]
        append(other)
        assert user.read_bytes().splitlines() == [row, other]
        # A diagnostic destination can allow appends without allowing reads.
        raw.write_bytes(row)
        raw.chmod(0o200)
        try:
            append(other)
        finally:
            raw.chmod(0o600)
        assert raw.read_bytes().splitlines() == [row, other]
        subprocess.run([exe, "/dev/null", "/dev/null", "C\tunused"],
                       cwd=root, check=True, timeout=5)
        print("PASS 7 manifest endings, repeated complete key, write-only log, null sink")

if __name__ == "__main__":
    main(Path(sys.argv[1]))
