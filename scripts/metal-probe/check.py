"""Build and reload a tiny pipeline using the engine's actual Mac Metal flags."""
from pathlib import Path
import re, subprocess, sys, tempfile


def version(text):
    if not re.fullmatch(r"[1-9][0-9]{0,2}(?:\.[0-9]{1,3}){0,2}", text):
        raise SystemExit(f"Invalid macOS version {text!r}")
    v = tuple(map(int, text.split(".")))
    return v + (0,) * (3 - len(v))


def preflight(source, compiler_target, sdk, current):
    declared = re.findall(r"^\s*MACOS_MIN\s*:=\s*([^#\s]+)\s*$",
                          "\n".join(line.partition("#")[0].strip() for line in source.splitlines()), re.M)
    if len(declared) != 1:
        raise SystemExit("Expected one MACOS_MIN assignment in dm/mac/min_os.mk")
    target = declared[0]
    required = version(target)
    if required != version(compiler_target):
        raise SystemExit(f"Host MACOS_MIN {target} differs from Metal target {compiler_target}")
    if required[:2] > version(sdk)[:2]:
        raise SystemExit(f"Metal target {target} exceeds selected macOS SDK {sdk}")
    if required > version(current):
        raise SystemExit(f"Cannot validate macOS {target} on this Mac running {current}")
    return target


def check_library(path, target):
    # Raw AIR triples are available on the current toolchain. Never call
    # a library verified if a future container format hides the target.
    found = {v.decode() for v in re.findall(rb"air64(?:_v[0-9]+)?-apple-macosx([0-9]+(?:\.[0-9]+){1,2})", path.read_bytes())}
    if not found or {version(v) for v in found} != {version(target)}:
        raise SystemExit(f"Expected macOS {target} in {path.name}, AIR targets: {sorted(found) or 'unavailable'}")


def main():
    here = Path(__file__).resolve().parent
    engine = Path(sys.argv[1]).resolve()
    sys.path.insert(0, str(engine / 'dm/gfx/tools'))
    import dmsh_chain
    source = (engine / 'dm/mac/min_os.mk').read_text()
    sdk = subprocess.check_output(['xcrun', '-sdk', 'macosx', '--show-sdk-version'], text=True, timeout=15).strip()
    current = subprocess.check_output(['/usr/bin/sw_vers', '-productVersion'], text=True, timeout=10).strip()
    try:
        compiler_target = dmsh_chain.mac_min()
    except (ValueError, IndexError) as error:
        raise SystemExit("Metal compiler cannot read dm/mac/min_os.mk") from error
    target = preflight(source, compiler_target, sdk, current)
    print("engine target", target, "SDK", sdk, "system", current, flush=True)
    with tempfile.TemporaryDirectory() as folder:
        tmp = Path(folder)
        lib = tmp / 'scene.metallib'
        subprocess.run(dmsh_chain.mac_metal() + [here / 'scene.metal', '-o', tmp / 'scene.air'], check=True, timeout=120)
        subprocess.run(['xcrun', '-sdk', 'macosx', 'metallib', tmp / 'scene.air', '-o', lib], check=True, timeout=120)
        check_library(lib, target)
        subprocess.run(['xcrun', 'swiftc', '-target', 'arm64-apple-macos' + target, here / 'main.swift', '-o', tmp / 'check'], check=True, timeout=120)
        subprocess.run([tmp / 'check', lib, tmp / 'scene.archive'], check=True, timeout=120)


if __name__ == '__main__':
    main()
