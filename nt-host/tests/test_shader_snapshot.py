"""Regression test for the macOS shader snapshot layer. No game input or Metal tools."""
import argparse
import ast
import contextlib
import fcntl
import hashlib
import os
import re
import shutil
import signal
import sqlite3
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


def load_engine(engine):
    script = engine / "scripts/build_ipa_from_nsp.py"
    source = script.read_bytes()
    names = {"_nt_cas_seed", "_nt_cas_snapshot", "_nt_mac_build_slot"}
    nodes = [n for n in ast.parse(source).body if isinstance(n, ast.FunctionDef) and n.name in names]
    if len(nodes) != len(names) or b"shader_cache._nt_reap_reader(work, fd)" not in source:
        raise SystemExit("Expected a derived engine with shader snapshot v4 already applied.")
    sys.path.insert(0, str(engine / "dm/gfx/tools"))
    import dmsh_mtlcache
    import shader_cache
    assert Path(shader_cache.__file__).resolve() == (engine / "dm/tools/shader_cache.py").resolve()
    assert hasattr(shader_cache, "_nt_reap_reader"), "Missing shader cache reader recovery"
    if dmsh_mtlcache._clonefile is None:
        raise SystemExit("This test requires macOS and an APFS temporary directory.")
    scope = dict(Path=Path, os=os, re=re, contextlib=contextlib, BuildError=RuntimeError,
                 shader_cache=shader_cache, dmsh_mtlcache=dmsh_mtlcache, say=lambda _: None)
    exec(compile(ast.Module(body=nodes, type_ignores=[]), script.name, "exec"), scope)
    return SimpleNamespace(**scope)


def exercise(root, api):
    db = api.shader_cache
    chain = "a" * 12
    title = "010012341234ABCD"
    cap = "NT_SHADER_CAS_MAX_BYTES"
    payload = b"synthetic library"
    key = "shader/" + hashlib.sha256(b"shader").hexdigest() + "/mac/test_b.metallib"
    metal = "metallib/mac/" + hashlib.sha256(b"MSL").hexdigest() + ".metallib"

    def fixture(version, tid=title):
        nx = root / "nxnative"
        sh = nx / f"{tid}_{version}" / "noprofile/shader"
        cache = sh / "cache"
        cache.mkdir(parents=True)
        return SimpleNamespace(sh=sh, cache=cache, alias=cache / "cas.db", work=sh.parent,
                               source=Path(db.chain_file(cache, chain)), game=SimpleNamespace(title_id=int(tid, 16)),
                               folder=nx / "shader-cas-v1" / tid, env={"NT_SHADER_CAS_V1": tid})

    def publish(t, **extra):
        with api._nt_mac_build_slot(t.work):
            api._nt_cas_snapshot(t.sh, t.game, {**t.env, **extra}, chain, True, None, publish=True)

    @contextlib.contextmanager
    def read(t, **extra):
        with api._nt_mac_build_slot(t.work):
            with api._nt_cas_seed(t.sh, t.game, {**t.env, **extra}, chain, True, None) as ok:
                yield ok

    source, retry, live, legacy = map(fixture, range(1, 5))
    with contextlib.closing(db.for_chain(source.cache, chain)) as store:
        store.put(key, payload)
        store.put(metal, payload)
        store.put("index/local", b"work only")
    size = source.source.stat().st_size
    publish(source, DMSH_PREFILL="0")
    publish(source, **{cap: str(2 * size - 1)})
    assert not source.folder.exists()
    publish(source, **{cap: str(2 * size)})
    snapshots = list(source.folder.glob("cas-*.db"))
    assert len(snapshots) == 1, "Expected APFS clonefile and 32 GiB of free space plus the fixture"
    slot = snapshots[0]
    assert not slot.samefile(source.source) and slot.read_bytes() == source.source.read_bytes()

    # Each title must leave space for the largest temporary reader, even across work folders.
    peer = fixture(1, "010012341234ABCE")
    shutil.copyfile(source.source, peer.source)
    publish(peer, **{cap: str(3 * size - 1)})
    assert not peer.folder.exists()
    publish(peer, **{cap: str(3 * size)})
    assert len(list(peer.folder.glob("cas-*.db"))) == 1
    with patch.object(os, "statvfs", return_value=SimpleNamespace(f_bavail=32 << 30, f_frsize=1)):
        with read(retry) as ok:
            assert not ok and not retry.alias.exists()
    with read(retry, DMSH_PREFILL="1") as ok:
        assert not ok
    legacy.alias.write_bytes(b"existing legacy cache")
    with read(legacy) as ok:
        assert not ok and legacy.alias.read_bytes() == b"existing legacy cache"

    # Kill only this test's forked child, with an actual read-only SQLite handle still open.
    child = os.fork()
    if child == 0:
        try:
            with read(retry) as ok:
                assert ok
                os.environ["_NT_SHADER_CAS_SEED_V1"] = db._nt_seed_local.token
                db._nt_seed_local.token = None  # The worker inherits only its environment.
                reader = db._ReadOnly([retry.alias], lambda _: None)
                assert reader.get(key) == payload and reader.get("index/local") is None
                os.kill(os.getpid(), signal.SIGKILL)
        finally:
            os._exit(97)
    pid, status = os.waitpid(child, 0)
    assert pid == child and os.WIFSIGNALED(status) and os.WTERMSIG(status) == signal.SIGKILL
    assert retry.alias.stat().st_nlink == 2 and str(retry.alias) not in db.generations(retry.cache)
    with api._nt_mac_build_slot(peer.work):
        assert retry.alias.exists()
    with api._nt_mac_build_slot(retry.work):
        assert not retry.alias.exists(), "The owning slot did not recover its stale reader"
        with api._nt_cas_seed(retry.sh, retry.game, retry.env, chain, True, None) as ok:
            assert ok
            with contextlib.closing(db.for_chain(retry.cache, chain)) as store:
                assert store.get(key) == payload and store.get("index/local") is None
    assert not retry.alias.exists() and not list(source.folder.glob(".read-*"))
    with contextlib.closing(db.for_chain(retry.cache, chain)) as store:
        assert store.get(metal) == payload, "Lost the MSL link on a shader hit"

    # An outstanding SQLite reader outlives its controller and must survive another build slot.
    with read(live) as ok:
        assert ok
        reader = db._ReadOnly([live.alias], lambda _: None)
    try:
        with api._nt_mac_build_slot(live.work):
            assert live.alias.exists() and reader.get(key) == payload
    finally:
        reader.close()
    with api._nt_mac_build_slot(live.work):
        assert not live.alias.exists()
    fd = os.open(source.folder.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with read(live) as ok:
            assert not ok
    finally:
        os.close(fd)

    # A decodable SQLite row with the wrong digest cannot enter the new work.
    with contextlib.closing(sqlite3.connect(source.source)) as con:
        con.execute("UPDATE blob SET payload=? WHERE codec=0", (b"tampered",))
        con.commit()
    # Fail between the index and slot renames. The last committed snapshot must survive.
    before, replace, stopped = slot.read_bytes(), os.replace, []

    def interrupt(src, dst):
        if Path(dst) == slot:
            stopped.append(True)
            raise OSError("simulated publication failure")
        replace(src, dst)

    with patch.object(os, "replace", interrupt):
        publish(source)
    assert stopped == [True] and slot.read_bytes() == before
    publish(source)
    errors = []
    with read(live) as ok:
        assert ok
        with contextlib.closing(db.for_chain(live.cache, chain, say=errors.append)) as store:
            assert store.get(key) is None
    assert any("checksum mismatch" in e for e in errors)
    assert not live.alias.exists() and not list(source.folder.glob(".read-*"))
    for version, letter in enumerate(("b", "c"), 5):
        chain = letter * 12
        generation = fixture(version)
        shutil.copyfile(retry.source, generation.source)
        publish(generation)
        assert len(list(source.folder.glob("cas-*.db"))) == 2
    assert all(p.read_bytes() == retry.source.read_bytes() for p in source.folder.glob("cas-*.db"))


def exercise_rotation(root, api):
    """Replace one title's only generation when a second would consume the read reserve."""
    nx = root / "nxnative"
    title, peer = "010012341234AAAA", "010012341234BBBB"
    first, second = "a" * 12, "b" * 12

    def work(tid, version):
        sh = nx / f"{tid}_{version}" / "noprofile/shader"
        (sh / "cache").mkdir(parents=True, exist_ok=True)
        return sh

    def source(tid, chain, count):
        sh = work(tid, "base" if chain == first else "2")
        path = Path(api.shader_cache.chain_file(sh / "cache", chain))
        with contextlib.closing(api.shader_cache.for_chain(sh / "cache", chain)) as store:
            store.put("metallib/mac/test.metallib", hashlib.shake_256(chain.encode()).digest(count))
        return path

    def publish(tid, chain, cap):
        sh = work(tid, "base" if chain == first else "2")
        env = {"NT_SHADER_CAS_V1": tid, "NT_SHADER_CAS_MAX_BYTES": str(cap)}
        with api._nt_mac_build_slot(sh.parent):
            api._nt_cas_snapshot(sh, SimpleNamespace(title_id=int(tid, 16)), env, chain, True, None, publish=True)

    @contextlib.contextmanager
    def read(tid, expected, cap):
        sh = work(tid, "1")
        env = {"NT_SHADER_CAS_V1": tid, "NT_SHADER_CAS_MAX_BYTES": str(cap)}
        alias = sh / "cache/cas.db"
        with api._nt_mac_build_slot(sh.parent):
            with api._nt_cas_seed(sh, SimpleNamespace(title_id=int(tid, 16)), env, second, True, None) as ok:
                assert ok and alias.read_bytes() == expected.read_bytes()
                yield
                assert alias.read_bytes() == expected.read_bytes()
        assert not alias.exists()

    def state(folder):
        return {p.name: (p.stat().st_ino, p.read_bytes()) for p in folder.iterdir()}

    a, b = source(title, first, 32768), source(title, second, 49152)
    other = source(peer, first, 128)
    x, y, z = (p.stat().st_size for p in (a, b, other))
    assert 0 < z < x < y < 2*x
    base = nx / "shader-cas-v1"
    folder = base / title
    slot = folder / "cas-0.db"
    cap = z + 2*y
    publish(peer, first, cap)
    publish(title, first, cap)
    untouched = state(base / peer)
    before = state(folder)
    assert slot.read_bytes() == a.read_bytes()

    publish(title, second, cap - 1)  # one byte short after replacement
    assert state(folder) == before
    with read(title, a, cap):  # old + new + live reader exceeds the staging limit
        publish(title, second, cap)
    with read(peer, other, cap):  # the peer reader also counts against the remaining reserve
        publish(title, second, cap)
    fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        publish(title, second, cap)
    finally:
        os.close(fd)
    assert state(folder) == before

    # Leave temporary files behind like a stopped writer, including after the index switch.
    rename, unlink = os.replace, Path.unlink
    for stop in (0, 1, 2):
        calls = []

        def interrupt(src, dst):
            calls.append(Path(dst))
            if stop == 0:
                raise OSError("stop before index")
            rename(src, dst)
            if len(calls) == stop:
                raise OSError("stop after rename")

        def no_cleanup(path, *args, **kwargs):
            if path.parent == folder and path.name.startswith((".writing-", ".pending-")):
                raise OSError("no finalizer")
            return unlink(path, *args, **kwargs)

        with patch.object(os, "replace", interrupt), patch.object(Path, "unlink", no_cleanup):
            publish(title, second, cap)
        assert len(calls) == max(1, stop), "single-slot rotation was skipped"
        assert calls[0].name.startswith(".index-") and (stop < 2 or calls[1] == slot)
        assert bool(list(folder.glob(".pending-*"))) == (stop < 2)
        with read(title, a if stop < 2 else b, cap):
            pass
        assert not list(folder.glob(".pending-*")) and not list(folder.glob(".writing-*"))
        assert list(folder.glob("cas-*.db")) == [slot]
        assert state(base / peer) == untouched

    before = state(folder)
    publish(title, first, z + x + y - 1)  # one byte short while staging the smaller generation
    assert state(folder) == before
    publish(title, first, z + x + y)
    assert slot.read_bytes() == a.read_bytes() and list(folder.glob("cas-*.db")) == [slot]
    before = state(folder)
    with read(peer, other, cap + z):
        during = state(base / peer)
        publish(title, second, cap + z - 1)  # enough staging space, one byte short of the reserve
        assert state(folder) == before
        publish(title, second, cap + z)  # include the peer's live clone in the budget
        assert slot.read_bytes() == b.read_bytes() and state(base / peer) == during
    publish(title, first, z + x + 2*y)  # exact room for two generations and a reader
    assert slot.read_bytes() == b.read_bytes() and (folder / "cas-1.db").read_bytes() == a.read_bytes()
    assert state(base / peer) == untouched


def block_external(event, args):
    if event.startswith(("subprocess.", "os.exec", "os.spawn", "os.system", "socket.connect")):
        raise RuntimeError(event)


if __name__ == "__main__":
    if not (__debug__ and sys.flags.isolated and sys.dont_write_bytecode):
        raise SystemExit("Use python3 -IB test_shader_snapshot.py --engine <derived-engine>")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, required=True)
    engine = parser.parse_args().engine.resolve(strict=True)
    sys.addaudithook(block_external)
    with tempfile.TemporaryDirectory(suffix=".noindex") as scratch:
        tmp = Path(scratch).resolve()
        os.environ.clear()
        os.environ.update(HOME=str(tmp), TMPDIR=str(tmp), PATH="")
        api = load_engine(engine)
        exercise(tmp, api)
        exercise_rotation(tmp / "rotation", api)
    print("PASS shader snapshots: quota, reserve, prefill, SIGKILL, live reader, MSL reuse, rename, checksum, rotation, single slot")
