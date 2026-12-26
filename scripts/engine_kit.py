#!/usr/bin/env python3
"""Build a self-contained, pinned Native Tactics engine kit. No fetch, keychain or publish."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from datetime import datetime

PROJECT = Path(__file__).resolve().parents[1]
APPROVAL = Path(__file__).with_name("engine_kit_lock.json")
XLATE = Path("dm/gfx/tools/dmsh_xlate_bin/dmsh_xlate")
SCOPE = "org.nativetactics.engine.stable.v1"
MAX_BYTES = 512 * 1024 * 1024
MAX_HISTORY = 128
GIT = "/usr/bin/git"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def layer_recipe(host):
    """Reproduce the stamp identity using only data. Never run files from a staged app."""
    def leaf(relative):
        require(isinstance(relative, str) and relative and Path(relative).as_posix() == relative
                and not Path(relative).is_absolute() and ".." not in Path(relative).parts,
                "invalid payload path")
        path = host / relative
        require(path.resolve() == host.resolve() / relative and path.is_file(), "missing or linked " + relative)
        return path

    def add(kind, path, name=None):
        rel = path.relative_to(host).as_posix()
        lines.append(f"{kind} {name or rel} sha256={sha(leaf(rel))}")

    # Keep in sync with nt-host/apply_nt_host.py write_stamp. A change to that
    # script is itself covered by the payload hash.
    lines = ["layer=nt-host-m6b"]
    patches = sorted((host / "patches").glob("*.json"))
    require(patches, "missing patch layer")
    copied = {"apply_nt_host.py"}
    for path in patches:
        add("patch", path, path.name)
        entry = json.loads(path.read_bytes())
        for item in entry.get("copy_into", []):
            copied.add(item["src"])
    for directory in ("include", "headers"):
        for path in sorted((host / directory).glob("*.h")):
            add("header", path)
            copied.discard(path.relative_to(host).as_posix())
    for rel in sorted(copied):
        add("payload", leaf(rel))
    return hashlib.sha256("\n".join(lines).encode()).hexdigest(), len(patches)


def check_bundled(root, *, host=None, sequence=None, payload=None):
    """Check the launcher floor and reviewed kit before packaging or publishing."""
    source = root / "Sources/NativeTactics/EngineKitStore.swift"
    lock = root / "scripts/engine_kit_lock.json"
    require(not source.is_symlink() and not lock.is_symlink(), "linked engine approval")
    swift = source.read_text(encoding="utf-8")
    floors = re.findall(r"^\s*static let bundledSequence = ([1-9][0-9]{0,11})\s*$", swift, re.M)
    hashes = re.findall(r'^\s*static let bundledLockSHA256 = "([0-9a-f]{64})"\s*$', swift, re.M)
    require(len(floors) == 1 and hashes == [sha(lock)],
            "review bundledSequence and bundledLockSHA256 against engine_kit_lock.json")
    floor = int(floors[0])
    if sequence is not None:
        require(type(sequence) is int and floor <= sequence < 10**12, "engine sequence below launcher floor or invalid")
    approved = json.loads(lock.read_bytes())
    host = host if host is not None else root / "nt-host"
    require(not host.is_symlink() and (host / "UPSTREAM_PIN").read_text().strip() == approved["upstream"],
            "bundled upstream is not approved")
    require(sha(host / "include/dmsh_xlate") == approved["translatorSHA256"], "unexpected translator")
    recipe, count = layer_recipe(host)
    require(recipe == approved["patchRecipe"], "bundled patch recipe differs from approval")
    if payload is not None:
        require(payload.get("sequence") == sequence and payload.get("patchCount") == count and
                all(payload.get(k) == v for k, v in approved.items()), "payload differs from approved kit")
    return floor, count, recipe


def command(args, cwd, **kw):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "PYTHON"))}
    env.update(GIT_OPTIONAL_LOCKS="0", GIT_NO_REPLACE_OBJECTS="1", GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0", PYTHONDONTWRITEBYTECODE="1")
    return subprocess.run(args, cwd=cwd, env=env, check=True, **kw)


def read(cwd, *args):
    return command(args, cwd, stdout=subprocess.PIPE, text=True).stdout.strip()


def git(repo, *args):
    return read(repo, GIT, *args)


def pack_history(upstream, pin, stage):
    # No .git/config, hooks, reflogs, local files or remote references in the kit.
    # Preserve enough prior commits to classify game changes, even for a shallow source.
    opt = "--max-count=" + str(MAX_HISTORY)
    graph = git(upstream, "log", opt, "--format=%H %P", pin).splitlines()
    parents = {row.split()[0]: row.split()[1:] for row in graph}
    end = sorted(h for h, prev in parents.items() if not prev or not set(prev) <= parents.keys())
    require(pin in parents and end, "incomplete history")
    (stage / "history.shallow").write_text("".join(h + "\n" for h in end), encoding="ascii")
    objects = git(upstream, "rev-list", "--objects", "--no-object-names", opt, pin)
    with (stage / "engine.pack").open("xb") as pack:
        command([GIT, "pack-objects", "--stdout", "--threads=2", "--quiet"], upstream,
                input=(objects + "\n").encode("ascii"), stdout=pack)


def restore(stage, checkout, pin):
    checkout.mkdir()
    git(checkout, "init", "--template=", "-q")
    shutil.copyfile(stage / "history.shallow", checkout / ".git/shallow")
    with (stage / "engine.pack").open("rb") as pack:
        command([GIT, "index-pack", "--stdin"], checkout, stdin=pack, stdout=subprocess.DEVNULL)
    git(checkout, "checkout", "--detach", "-q", pin)
    require(git(checkout, "rev-parse", "HEAD") == pin, "unexpected packaged revision")
    git(checkout, "fsck", "--connectivity-only", "--no-dangling", "--no-progress")


def copy_layer(stage):
    paths = ["nt-host/UPSTREAM_PIN", "nt-host/apply_nt_host.py", "nt-host/patches",
             "nt-host/include", "nt-host/headers", "nt-host/games", "nt-host/tests", "LICENSE"]
    require(not git(PROJECT, "status", "--porcelain", "--untracked-files=normal", "--", *paths),
            "commit the reviewed nt-host inputs before packaging")
    names = git(PROJECT, "ls-files", "-z", "--", *paths).rstrip("\0").split("\0")
    for rel in names:
        source = PROJECT / rel
        require(source.is_file() and source.resolve() == source, "unexpected path: " + rel)
        dest = stage / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, dest)
        dest.chmod(0o755 if os.access(source, os.X_OK) else 0o644)


def validate_layer(work, stage, checkout, pin):
    host = stage / "nt-host"
    derived = work / "derived-nxnative"
    py = [sys.executable, "-IB"]
    command(py + [host / "apply_nt_host.py", "--upstream", checkout, "--derived", derived], work,
            stdout=subprocess.DEVNULL)
    stamp = (derived / ".nt-host-stamp").read_bytes().splitlines()
    require(stamp[0] == ("upstream=" + pin).encode(), "unexpected stamp")
    recipe = hashlib.sha256(b"\n".join(stamp[1:])).hexdigest()
    count = sum(line.startswith(b"patch ") for line in stamp)
    require(count and count == len(list((host / "patches").glob("*.json"))), "wrong patch count")
    tools = derived / "dm/gfx/tools"
    chain = read(tools, *py, "dmsh_chain.py")
    header = (derived / "dm/gfx/nvn/dmsh_chain.h").read_text()
    require(re.fullmatch("[a-f0-9]{12}", chain) and
            re.findall(r'^#define\s+DMSH_CHAIN\s+"([a-f0-9]{12})"\s*$', header, re.M) == [chain],
            "translation chain header does not match the derived sources")
    translator = derived / XLATE
    source = read(tools, *py, "dmsh_chain.py", "--xlate-source-sha")
    embedded = read(tools, translator, "--source-sha")
    locked = dict(line.split("\t", 1) for line in (tools / "dmsh_chain.lock").read_text().splitlines()
                  if line and not line.startswith("#"))
    require(source == embedded == locked["xlate_source"], "translator built from different sources")
    require(sha(translator) == sha(host / "include/dmsh_xlate")
            and locked["dmsh_xlate"] == sha(translator)[:16], "translator differs from lock")
    return {"upstream": pin, "patchRecipe": recipe, "translatorSHA256": sha(translator),
            "upstreamTranslatorSHA256": sha(checkout / XLATE), "chain": chain}, count


def write_inventory(work, stage):
    """Bind the final, replayed files as well as the inputs named in the stamp."""
    inventory = {}
    for folder in (stage / "nt-host", work / "derived-nxnative"):
        for path in folder.rglob("*"):
            require(not path.is_symlink(), "unexpected link in engine output")
            if path.is_dir():
                continue
            require(path.is_file(), "unexpected file type in engine output")
            rel = path.relative_to(folder.parent).as_posix()
            inventory[rel] = sha(path)
    dest = stage / "inventory.json"
    dest.write_text(json.dumps(inventory, sort_keys=True, separators=(",", ":")) + "\n", encoding="ascii")
    require(0 < dest.stat().st_size <= 16 * 1024 * 1024, "invalid engine inventory size")
    return sha(dest)


def write_archive(stage, output):
    with zipfile.ZipFile(output, "x") as archive:
        for path in sorted(stage.rglob("*")):
            if path.is_dir():
                continue
            info = zipfile.ZipInfo(path.relative_to(stage).as_posix())
            info.create_system = 3
            mode = 0o755 if os.access(path, os.X_OK) else 0o644
            info.external_attr = (stat.S_IFREG | mode) << 16
            info.compress_type = zipfile.ZIP_STORED if path.name == "engine.pack" else zipfile.ZIP_DEFLATED
            with path.open("rb") as source, archive.open(info, "w") as target:
                shutil.copyfileobj(source, target, 1024 * 1024)
    require(0 < output.stat().st_size <= MAX_BYTES, "engine kit exceeds the download limit")


def preview(args):
    """Local monitor only. No checkout, compilation, signing or code from upstream."""
    repo = args.upstream.expanduser().resolve()
    pin = (PROJECT / "nt-host/UPSTREAM_PIN").read_text().strip()
    require(pin == args.base and re.fullmatch("[a-f0-9]{40}", pin), "project pin changed")
    head = args.revision
    require(re.fullmatch("[a-f0-9]{40}", head) and head != pin, "invalid candidate revision")
    # The monitor may hold an earlier snapshot while main continues to advance.
    # Without a separate observation the original exact-tip rule is unchanged.
    observed = head if args.observed_main is None else args.observed_main
    require(re.fullmatch("[a-f0-9]{40}", observed), "candidate revision changed")
    git(repo, "merge-base", "--is-ancestor", pin, head)
    if head != observed:
        git(repo, "merge-base", "--is-ancestor", head, observed)

    def checked_tip(previous):
        tip = git(repo, "rev-parse", "--verify", "refs/heads/main^{commit}")
        if args.observed_main is None:
            require(tip == head, "candidate revision changed")
            return tip
        if previous != tip:
            git(repo, "merge-base", "--is-ancestor", previous, tip)
        stamp = repo / "nt-sync.json"
        require(stamp.is_file() and not stamp.is_symlink(), "candidate revision changed")
        sync = json.loads(stamp.read_bytes())
        require(isinstance(sync, dict) and isinstance(sync.get("checked"), str), "candidate revision changed")
        age = datetime.now().timestamp() - datetime.fromisoformat(sync["checked"]).timestamp()
        require(sync.get("head") == "refs/heads/main" and sync.get("revision") == tip
                and 0 <= age < 36 * 3600 and not (repo / "nt-check-failed").exists()
                and git(repo, "rev-parse", "--verify", "refs/heads/main^{commit}") == tip,
                "candidate revision changed")
        return tip

    before = checked_tip(observed)
    require(git(repo, "rev-parse", pin + ":" + str(XLATE)) == git(repo, "rev-parse", head + ":" + str(XLATE)),
            "upstream translator changed")
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".prepare-", dir=out.parent) as tmp:
        work = Path(tmp)
        stage = work / "stage"
        stage.mkdir()
        copy_layer(stage)
        (stage / "nt-host/UPSTREAM_PIN").write_text(head + "\n", encoding="ascii")
        pack_history(repo, head, stage)
        archive = work / "candidate.zip"
        write_archive(stage, archive)
        report = {"revision": head, "base": pin, "archiveBytes": archive.stat().st_size,
                  "archiveSHA256": sha(archive), "signed": False}
        after = checked_tip(before)
        if args.observed_main is not None:
            report["observedMain"] = after
        require((PROJECT / "nt-host/UPSTREAM_PIN").read_text().strip() == pin, "candidate inputs changed")
        archive.replace(out)
    print(json.dumps(report, sort_keys=True))


def reuse_history(draft, expected, stage):
    # Never reuse code or patches from an unsigned draft. Re-read all approved
    # patch inputs from this checkout, then verify the restored Git revision.
    require(re.fullmatch("[a-f0-9]{64}", expected or "") and sha(draft) == expected, "draft checksum mismatch")
    with zipfile.ZipFile(draft) as z:
        for name, limit in [("history.shallow", 8192), ("engine.pack", MAX_BYTES)]:
            require(0 < z.getinfo(name).file_size <= limit, "invalid draft history")
            with z.open(name) as source, (stage / name).open("xb") as target:
                shutil.copyfileobj(source, target, 1024 * 1024)


def build(args):
    require(0 < args.sequence < 10**12, "invalid engine sequence")
    check_bundled(PROJECT, sequence=args.sequence)
    require(re.fullmatch(r"[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}", args.minimum), "invalid launcher version")
    require(0 < len(args.notes.strip()) <= 600, "supply a brief change description")
    upstream = args.upstream.expanduser().resolve()
    pin = (PROJECT / "nt-host/UPSTREAM_PIN").read_text().strip()
    require(re.fullmatch("[0-9a-f]{40}", pin), "full upstream pin required")
    require(git(upstream, "rev-parse", "--verify", "HEAD^{commit}") == pin,
            "upstream HEAD differs from nt-host/UPSTREAM_PIN")
    approval = json.loads(APPROVAL.read_text())
    require(pin == approval["upstream"], "pin is not approved for a kit")
    require(hashlib.sha256(command([GIT, "show", pin + ":" + str(XLATE)], upstream,
                                   stdout=subprocess.PIPE).stdout).hexdigest() == approval["upstreamTranslatorSHA256"],
            "the upstream translator changed, review before applying copy_into")
    output = args.out.expanduser().resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    require(not output.exists(), "use an unused output directory")
    with tempfile.TemporaryDirectory(prefix=".kit-", dir=output.parent) as tmp:
        work = Path(tmp)
        stage, checkout, ready = work / "stage", work / "upstream-nxnative", work / "ready"
        stage.mkdir()
        ready.mkdir()
        copy_layer(stage)
        if args.draft is not None:
            reuse_history(args.draft, args.draft_sha256, stage)
        else:
            pack_history(upstream, pin, stage)
        restore(stage, checkout, pin)
        checked, count = validate_layer(work, stage, checkout, pin)
        require(checked == approval, "kit does not match reviewed inputs: " + json.dumps(checked))
        inventory = write_inventory(work, stage)
        archive = ready / f"engine-{args.sequence}.zip"
        write_archive(stage, archive)
        payload = dict(checked, scope=SCOPE, sequence=args.sequence, minimumLauncher=args.minimum,
                       notes=args.notes.strip(), patchCount=count, inventorySHA256=inventory,
                       archiveBytes=archive.stat().st_size, archiveSHA256=sha(archive))
        (ready / "payload.json").write_text(json.dumps(payload, sort_keys=True, indent=2) + "\n", encoding="utf-8")
        ready.rename(output)
    print(json.dumps(payload, sort_keys=True))


def verify_signature(encoded, config):
    """Verify the exact serialized payload with the public key distributed to launchers."""
    matches = re.findall(r"^export NT_SPARKLE_PUBLIC_KEY=['\"]([A-Za-z0-9+/=]+)['\"]$",
                         config.read_text(encoding="utf-8"), flags=re.M)
    require(len(matches) == 1 and len(base64.b64decode(matches[0], validate=True)) == 32,
            "expected one launcher verification key")
    check = Path(__file__).with_name("verify_engine_signature.swift")
    result = subprocess.run(["/usr/bin/xcrun", "swift", str(check)], cwd=PROJECT,
                            input=json.dumps(dict(encoded, publicKey=matches[0])).encode("ascii"),
                            timeout=120)
    require(result.returncode == 0, "could not verify the engine signature with the launcher's public key")


def envelope(args):
    # sign_update -p signs the *bytes*, including the final newline. Never reserialize before signing.
    payload = args.payload.read_bytes()
    item = json.loads(payload)
    archive = args.payload.parent / ("engine-%d.zip" % item["sequence"])
    require(item["scope"] == SCOPE and item["archiveBytes"] == archive.stat().st_size
            and item["archiveSHA256"] == sha(archive), "archive and payload differ")
    signature = args.signature.read_text(encoding="ascii").strip()
    require(len(base64.b64decode(signature, validate=True)) == 64, "invalid Ed25519 signature length")
    encoded = {"payload": base64.b64encode(payload).decode("ascii"), "signature": signature}
    verify_signature(encoded, PROJECT / "scripts/sparkle-release.env")
    check_bundled(PROJECT, sequence=item["sequence"], payload=item)
    with args.out.open("x", encoding="ascii") as output:
        json.dump(encoded, output, sort_keys=True)
        output.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    check = commands.add_parser("check-bundled")
    check.add_argument("--host", type=Path, help="check the staged app's nt-host directory")
    builder = commands.add_parser("build")
    builder.add_argument("--upstream", type=Path, required=True)
    builder.add_argument("--sequence", type=int, required=True)
    builder.add_argument("--minimum", required=True, help="first compatible launcher, e.g. 0.4.34")
    builder.add_argument("--notes", required=True)
    builder.add_argument("--out", type=Path, required=True)
    builder.add_argument("--draft", type=Path, help="reuse Git history from the monitor's candidate")
    builder.add_argument("--draft-sha256", help="expected SHA-256 from the local candidate report")
    draft = commands.add_parser("preview")
    draft.add_argument("--upstream", type=Path, required=True)
    draft.add_argument("--revision", required=True)
    draft.add_argument("--observed-main", help="last observed main, allowing only fresh fast-forwards")
    draft.add_argument("--base", required=True)
    draft.add_argument("--out", type=Path, required=True)
    wrap = commands.add_parser("envelope")
    wrap.add_argument("--payload", type=Path, required=True)
    wrap.add_argument("--signature", type=Path, required=True, help="file containing sign_update -p output")
    wrap.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.action == "check-bundled":
            floor, count, recipe = check_bundled(PROJECT, host=args.host)
            print(f"Reviewed engine {floor}, {count} patches, recipe {recipe}")
        else:
            {"build": build, "envelope": envelope, "preview": preview}[args.action](args)
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, subprocess.SubprocessError) as error:
        parser.exit(1, f"engine kit: {error}\n")


if __name__ == "__main__":
    main()
