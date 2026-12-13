"""Run native Metal failure recovery against an already applied host tree."""

import argparse
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
INJECTION = r"""
static unsigned retry_test_calls, retry_test_reject;
static unsigned retry_test_gpu_countdown;
static int retry_test_gpu_fail(void) {
    return retry_test_gpu_countdown && --retry_test_gpu_countdown == 0;
}
static MTLPixelFormat retry_test_format;
static id<MTLTexture> retry_test_alloc(MTLTextureDescriptor *d) {
    if (d.pixelFormat == retry_test_format) {
        retry_test_calls++;
        if (retry_test_reject) {
            retry_test_reject--;
            return nil;
        }
    }
    return [g_dev newTextureWithDescriptor:d];
}
"""


def replace_unique(text, anchor, replacement):
    if text.count(anchor) != 1:
        raise ValueError(f"Expected one test anchor: {anchor}")
    return text.replace(anchor, replacement)


def run(tree, profile_header, metal_header, stock):
    host = tree / "dm" / "host"
    gfx = tree / "dm" / "gfx"
    nvn = gfx / "nvn"
    tests = gfx / "tests"

    source = (nvn / "nvn_mtl.m").read_text()
    prefix, declaration, upload = source.partition("static id<MTLTexture> pkg_upload_(")
    if not declaration:
        raise ValueError("Missing packaged texture upload.")
    allocation = "? reuse : [g_dev newTextureWithDescriptor:d];"
    if allocation not in upload:
        raise ValueError("Missing packaged texture allocation.")
    upload = upload.replace(allocation, "? reuse : retry_test_alloc(d);", 1)
    gpu_encode = "if (nvn_deswz_gpu_encode_m4(g_up_ce, g_up_ct, params, poff,"
    upload = replace_unique(upload, gpu_encode,
                            gpu_encode.replace("if (", "if (retry_test_gpu_fail() || ", 1))

    fixture = replace_unique((tests / "t_partial_upload.m").read_text(),
                             '#include "../nvn/nvn_mtl.m"', '#include "injected.m"')
    fixture = replace_unique(fixture, "int main(void) { @autoreleasepool {",
                             (HERE / "texture_retry.m.in").read_text() + """
int main(int argc, char **argv) { @autoreleasepool {
    if (argc == 1) return run_retry();
""")
    files = [tests / "t_host_stubs.c", host / "crash.c", host / "hle_bigstack.c"]
    files += [nvn / name for name in (
        "hle_nvn.c", "host_msl.m", "nvn_capture.c", "nvn_dirty.c", "nvn_entry.S", "nvn_gpuarchiver.m",
        "nvn_owner.m", "nvn_refl.m", "nvn_thunks.S", "nvn_tex.c")]
    files += [gfx / "tex" / name for name in
              ("nvn_deswizzle.c", "nvn_deswizzle_gpu.m", "nvn_fmt_mtl.c")]
    includes = (tests, nvn, nvn / "include", profile_header.parent, metal_header.parent)
    flags = ["-I" + str(path) for path in includes]
    flags += [arg for framework in
              ("Metal", "MetalFX", "Foundation", "IOKit", "QuartzCore", "ImageIO",
               "CoreGraphics", "UniformTypeIdentifiers") for arg in ("-framework", framework)]
    with tempfile.TemporaryDirectory(prefix="nt-texture-retry-") as directory:
        work = Path(directory)
        (work / "injected.m").write_text(prefix + INJECTION + declaration + upload)
        (work / "probe.m").write_text(fixture)
        compile_env = {"PATH": "/usr/bin:/bin", "HOME": directory, "TMPDIR": directory + "/",
                       "CLANG_MODULE_CACHE_PATH": str(work / "modules")}
        subprocess.run(["xcrun", "clang", "-O1", "-fobjc-arc", "-Wno-deprecated-declarations",
                        "-Wno-unused-function", "probe.m", *files, *flags, "-o", "probe"],
                       cwd=work, env=compile_env, check=True, timeout=120)
        run_env = dict(compile_env, CFFIXED_USER_HOME=directory, DM_GPU_KEEP="0", MTL_DEBUG_LAYER="1")
        subprocess.run([work / "probe"], cwd=work, env=run_env, check=True, timeout=40)
        if stock:
            subprocess.run([work / "probe", "stock"], cwd=work, env=run_env, check=True, timeout=40)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", type=Path, help="Applied Native Tactics host tree")
    parser.add_argument("--profile-header", type=Path, required=True,
                        help="Build-generated game_profile.h metadata")
    parser.add_argument("--metal-header", type=Path,
                        help="Build-generated host_msl_gen.h outside the applied tree")
    parser.add_argument("--stock", action="store_true", help="Also run the unmodified stock cases")
    args = parser.parse_args()
    default_metal = args.tree / "dm/host/gen/msl-macosx/host_msl_gen.h"
    metal = args.metal_header or default_metal
    for header in (args.profile_header, metal):
        if not header.is_file():
            parser.error(f"Generate the host headers before testing. Missing {header}")
    run(args.tree.resolve(), args.profile_header.resolve(), metal.resolve(), args.stock)


if __name__ == "__main__":
    main()
