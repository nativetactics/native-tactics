"""Regression test for a stale device PSO entry hiding an indexed bundle.
Run on macOS with Apple GPU and Metal tools. Works on an isolated copy of
the supplied patched nxnative tree. Requires no game or network access.
"""
from pathlib import Path
import argparse
import os
import shutil
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engine", type=Path)
    opt = parser.parse_args()
    base = opt.engine.resolve(strict=True)
    gfx = Path("dm/gfx/tests")
    fixture = gfx / "t_pso_bundle.m"
    marker = "        // Legacy unindexed parts (without .keys)"
    source = (base / fixture).read_text(encoding="utf-8")
    if source.count(marker) != 1:
        raise SystemExit("Expected the three-part t_pso_bundle test. Review the upstream test fixture.")
    extra = Path(__file__).with_name("pso_shadow.inc").read_text(encoding="utf-8")
    with tempfile.TemporaryDirectory(prefix="nt-pso-shadow-") as work:
        root = Path(work).resolve()
        if root == base or base in root.parents:
            raise SystemExit("Choose a temporary directory outside the supplied engine.")
        if any(c not in "/-._+0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ" for c in str(root)):
            raise SystemExit("The upstream Metal fixture requires a simple temporary path. Set TMPDIR to /private/tmp.")
        tree = root / "engine"
        shutil.copytree(base, tree, symlinks=True,
                        ignore=shutil.ignore_patterns(".git", ".build", "__pycache__", "gen", "*.o", "build"))
        if any(p.is_symlink() and (p.resolve() == tree or tree not in p.resolve().parents)
               for p in tree.rglob("*")):
            raise SystemExit("External link found in test tree.")
        (tree / fixture).write_text(source.replace(marker, extra + "\n" + marker), encoding="utf-8")
        env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root) + "/",
                   CLANG_MODULE_CACHE_PATH=str(root / "modules"), PYTHONDONTWRITEBYTECODE="1", MAKEFLAGS="")
        for key in list(env):
            if key.startswith(("DM_", "DMSH_", "NT_PSO_", "NT_SHADER_")):
                del env[key]
        targets = ("GAME=0400BBB020FF0000",)
        def run(folder, *args):
            return subprocess.run(["/usr/bin/make", "-s", *targets, *args], cwd=tree / folder,
                                  text=True, env=env, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=360)
        for folder, args in [("dm/host", ("game_profile",)), (gfx, ("-j", "3", "t_pso_bundle")),
                             (gfx, ("check_t_pso_bundle",))]:
            result = run(folder, *args)
            if result.returncode:
                print(result.stdout[-3400:])
                raise SystemExit(result.returncode)
        log = result.stdout
        for kind in ("render", "compute"):
            for state in (0, 1):
                if f"NT_SHADOW kind={kind} state={state} hit=1 bundle=1 run=0 asks=2" not in log:
                    raise SystemExit(f"Unverified {kind} state {state}. Check the Metal toolchain.")
            if f"NT_SHADOW_PROBE kind={kind} hit=1 device=-1 app=1 compact=0 key3=1" not in log:
                raise SystemExit(f"Missing indexed warm-up fallback for {kind}.")
        if "checks, 0 failed" not in log:
            raise SystemExit("The GPU test did not report success.")
        print("\n".join(line for line in log.splitlines() if line.startswith(("NT_SHADOW", "t_pso_bundle:"))))


if __name__ == "__main__":
    main()
