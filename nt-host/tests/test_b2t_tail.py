"""Build only a local positive NVN test, leaving the host source tree read-only."""
from pathlib import Path
import argparse
import os
import subprocess
import tempfile

here = Path(__file__).resolve().parent
ap = argparse.ArgumentParser(description=__doc__)
ap.add_argument("tree", type=Path, help="Applied host tree with generated Metal and game headers")
ap.add_argument("--game", default="0100B8E016F76000", help="Game whose host headers are built")
args = ap.parse_args()
host = args.tree.resolve()
game_headers = host / "dm/host/gen" / args.game
if not (game_headers / "game_profile.h").is_file():
    ap.error("Build host_headers for the chosen game first.")
dm = host / "dm"
gfx = dm / "gfx"
nvn = gfx / "nvn"
tests = gfx / "tests"
files = [tests / "t_host_stubs.c", dm / "host/crash.c", dm / "host/hle_bigstack.c"]
files += [nvn / filename for filename in (
    "host_msl.m", "nvn_capture.c", "nvn_dirty.c", "nvn_entry.S", "nvn_gpuarchiver.m",
    "nvn_owner.m", "nvn_refl.m", "nvn_thunks.S", "nvn_tex.c")]
files += [gfx / "tex" / filename for filename in
          ("nvn_deswizzle.c", "nvn_deswizzle_gpu.m", "nvn_fmt_mtl.c")]
flags = ["-I" + str(path) for path in
         (tests, nvn, nvn / "include", game_headers, dm / "host/gen/msl-macosx")]
flags += [arg for framework in
          ("Metal", "MetalFX", "Foundation", "IOKit", "QuartzCore", "ImageIO", "CoreGraphics", "UniformTypeIdentifiers")
          for arg in ("-framework", framework)]
with tempfile.TemporaryDirectory(prefix="nt-b2t-") as directory:
    work = Path(directory)
    # Reuse the upstream device, queue and texture fixture, keeping the stock tests intact.
    source, marker, _ = (tests / "t_b2t_snap.m").read_text().partition("    // 1. Post-submit CPU")
    if not marker:
        raise RuntimeError("The t_b2t_snap fixture changed. Check the setup before running.")
    (work / "probe.m").write_text(source + (here / "b2t-tail-regression.inc").read_text())
    env = {k: v for k, v in os.environ.items() if not k.startswith(("DM_", "NT_", "TEST_"))}
    env.update(TMPDIR=directory + "/", CFFIXED_USER_HOME=directory, CLANG_MODULE_CACHE_PATH=directory + "/modules",
               DM_GPU_KEEP="0", MTL_DEBUG_LAYER="1")
    subprocess.run(["xcrun", "clang", "-O1", "-fobjc-arc", "-Wno-deprecated-declarations", work / "probe.m",
                    *files, *flags, "-o", work / "probe"], cwd=work, env=env, check=True, timeout=100)
    for snap in ("0", "1"):
        subprocess.run([work / "probe"], cwd=work, env=dict(env, DM_NVN_B2T_SNAP=snap),
                       check=True, timeout=40)
