"""python3 -IB test_pipeline_store.py --engine <derived-nxnative>. No game or Metal."""
import contextlib
import os
from pathlib import Path
import tempfile
import types
import unittest
from unittest.mock import patch
import sys
sys.dont_write_bytecode = True
if __name__ != "__main__" and "--engine" not in sys.argv:
    raise unittest.SkipTest("requires the derived engine checkout")
if not (__debug__ and sys.flags.isolated and sys.dont_write_bytecode):
    raise SystemExit("use python3 -IB test_pipeline_store.py --engine <derived-nxnative>")
if len(sys.argv) < 3 or sys.argv[1] != "--engine":
    raise SystemExit("provide --engine <derived-nxnative>")
root = Path(sys.argv[2]).resolve(strict=True)
del sys.argv[1:3]
sys.path[:0] = [str(root/"dm/gfx/tools"), str(root/"dm/tools")]
import pso_offline as m
assert m.__file__ == str(root/"dm/gfx/tools/pso_offline.py")

ARCH = "applegpu_g13s"
A, B, C = ("a"*64, "b"*64, "c"*64)
HEADER = m._NTP_HEADER.size
ENV, CAP = "NT_PSO_CACHE_DIR", "NT_PSO_CACHE_MAX_BYTES"
GIB = 1 << 30


class Storage(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(suffix=".noindex")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.outer = self.root / "shared"
        self.folder = self.outer / "nt-pso-v1"
        self.work = self.root / "local"
        self.work.mkdir()
        self.src, self.bad = self.root/"input.mtl4a", self.root/"errors"
        self.dst, self.failed = self.work/"out.mtl4a", self.work/"omitted"
        self.payload = b"TEST"+b"x"*4092
        self.n = len(self.payload)
        self.src.write_bytes(self.payload)
        self.bad.write_bytes(b"")
        self.env = patch.dict(os.environ, {ENV: str(self.outer)}, clear=True)
        self.env.start()
        self.addCleanup(self.env.stop)
        self.macho = patch.object(m, "macho_offsets_ok", create=True,
                                  side_effect=lambda p: p.read_bytes()[:4] == b"TEST")
        self.macho.start()
        self.addCleanup(self.macho.stop)

    def put(self, key=A, kind="base", arch=ARCH):
        return m.ext_pso_put(kind, arch, key, self.src, self.bad)

    def get(self, key=A, kind="base", arch=ARCH):
        return m.ext_pso_get(kind, arch, key, self.dst, self.failed)

    def clean(self):
        return m.ext_pso_clean(self.outer)

    def entries(self):
        return sorted(self.folder.glob("*.pso"))

    def total(self):
        return sum(p.stat().st_size for p in self.folder.iterdir())

    def quiet(self):
        self.assertFalse(any(x.name.startswith((".empty-", ".stage-")) for x in self.folder.iterdir()))
        self.assertTrue(set(self.work.iterdir()) <= {self.dst, self.failed})

    def test_published_multipart_requires_its_exact_indexes(self):
        parts = [self.work/f"part{i}.mtl4a" for i in range(2)]
        for p in parts:
            p.write_bytes(self.payload)
            p.with_suffix(".keys").write_bytes(p.name.encode())
        self.assertEqual(m._ntp_published_files(parts[:1]), parts[:1])
        with patch.object(m, "bundle_keys3", create=True):
            marker = self.work/"key.gpu"
            files = m._ntp_published_files(parts)
            self.assertEqual(files, parts + [p.with_suffix(".keys") for p in parts])
            m._ntp_record(marker, A, files, self.bad)
            self.assertTrue(m._ntp_accept(marker, A, files, self.bad))
            stamp = files[-1].stat()
            files[-1].write_bytes(files[-2].read_bytes())
            os.utime(files[-1], ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            self.assertFalse(m._ntp_accept(marker, A, files, self.bad))
            files[-1].unlink()
            self.assertFalse(m._ntp_accept(marker, A, files, self.bad))

    def test_repair_keys_excludes_omitted_pipelines(self):
        base, omitted = ("v", "vert", "f", "frag"), ("w", "vert", "f", "frag")
        cs, bad = ("c", "main"), ("d", "main")
        with patch.object(m, "bundle_keys3", create=True, return_value=[35, 29]) as keys, \
                patch.object(m, "write_keys3", create=True) as write:
            m._ntp_repair_single(self.src, self.work, [base, omitted], [cs, bad], ([omitted], [bad]), {}, {}, {})
            keys.assert_called_once_with(self.work, [base], [cs], {}, {}, {})
            write.assert_called_once_with(self.src.with_suffix(".keys"), [35, 29])

    def test_complete_hit_publishes_all_bases_and_computes(self):
        # Exercise the actual single-archive branch. On older engines it has no index.
        out = self.work/"out"
        src = self.work/"b-123456789abc"
        src.mkdir()
        a = types.SimpleNamespace(gpu=ARCH, pairs=["pair"], depth="zero", os_min="26.0",
                                  script_only=False, no_compute=False, shader_map=None, manifest=None,
                                  platform="macos", batch_size=0, part_pipelines=0)
        bases, computes = [("vs", "v", "fs", "f")], [("cs", "c")]
        def restored(kind, arch, key, part, failed):
            part.write_bytes(self.payload)
            failed.write_bytes(b"")
            return True
        def abort(*args, **kwargs):
            raise AssertionError("an external hit must not compile")
        indexed = hasattr(m, "bundle_keys3")
        with contextlib.ExitStack() as stack:
            for name, value in {
                "pair_text": b"v f\n", "read_pairs_files": [("v","f")], "plan": (bases,[],{}),
                "read_computes": ["cs"], "plan_compute": (computes,{}), "run_key": None,
                "tool_version": "test", "script": {}, "library_digest": B, "stamp": "stamp",
                "archive_key": A, "update_prewarm": None, "_ntp_address": A,
            }.items():
                stack.enter_context(patch.object(m, name, return_value=value))
            stack.enter_context(patch.object(m, "compile_isolating", side_effect=abort))
            stack.enter_context(patch.object(m, "ext_pso_get", side_effect=restored))
            if indexed:
                stack.enter_context(patch.object(m, "_lib_tag_cache", return_value={}))
                keyfn = stack.enter_context(patch.object(m, "bundle_keys3", return_value=[35,29]))
            stack.enter_context(contextlib.redirect_stdout(None))
            self.assertEqual(m.build(a, src, out, self.work, None), 0)
            self.assertEqual((out/(ARCH+".mtl4a")).read_bytes(), self.payload)
            if indexed:
                self.assertEqual(keyfn.call_args.args[1:3], (bases,computes))
                self.assertTrue((out/(ARCH+".keys")).read_bytes().startswith(b"DMPSOIX3"))

    def test_roundtrip(self):
        self.bad.unlink()
        self.assertFalse(self.put(kind="prewarm"))
        self.assertTrue(self.put())
        self.failed.write_bytes(b"old")
        self.assertFalse(self.get(kind="prewarm"))
        self.assertFalse(self.get(arch="another"))
        self.assertTrue(self.get())
        self.assertEqual(self.dst.read_bytes(), self.payload)
        self.assertFalse(self.failed.exists())
        self.bad.write_bytes(b"")
        self.assertTrue(self.put(kind="prewarm"))
        self.assertTrue(self.get(kind="prewarm"))
        self.assertEqual(self.failed.read_bytes(), b"")
        self.assertEqual(self.total(), 2*(HEADER+self.n))
        self.bad.write_bytes(b"failed")
        self.assertFalse(self.put())
        self.assertFalse(self.put(kind="prewarm"))
        self.assertEqual(self.clean(), 2)
        self.assertEqual(self.total(), 0)
        self.assertEqual(self.clean(), 0)
        self.quiet()

    def test_defaults(self):
        self.assertEqual(m._ntp_config("base", ARCH, A)[1], 8*GIB)
        for key in ("", A.upper(), A+"0", A[:-1], "../"+A):
            self.assertFalse(self.put(key))
        self.assertFalse(self.put(kind="hints"))
        self.assertFalse(self.put(arch="../gpu"))
        for cap in ("", "0", "012", "abc", "-1", str(16*GIB+1), "9"*6000):
            os.environ[CAP] = cap
            self.assertFalse(self.put())
        os.environ[CAP] = str(16*GIB)
        del os.environ[ENV]
        self.assertFalse(self.put())
        os.environ[ENV] = "relative"
        self.assertFalse(self.put())
        self.assertFalse(self.outer.exists())
        os.environ[ENV] = str(self.outer)
        self.assertTrue(self.put())

    def test_payload_same_size_mtime_and_bad_shape(self):
        self.assertTrue(self.put())
        obj, = self.entries()
        stamp = obj.stat()
        raw = obj.read_bytes()
        obj.write_bytes(raw[:-1]+b"0")
        os.utime(obj, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        self.dst.write_bytes(b"OLD")
        self.failed.write_bytes(b"PREVIOUS")
        self.assertFalse(self.get())
        self.assertEqual(self.dst.read_bytes(), b"OLD")
        self.assertEqual(self.failed.read_bytes(), b"PREVIOUS")
        obj.write_bytes(raw[:-2])
        self.assertFalse(self.get())
        self.assertTrue(self.put())
        self.assertTrue(self.get())
        self.src.write_bytes(b"not an archive")
        self.assertFalse(self.put(B))
        with patch.object(m, "macho_offsets_ok", return_value=False):
            self.assertFalse(self.get())
        self.quiet()

    def test_damaged_oldest_entry_is_retained_and_charged(self):
        os.environ[CAP] = str(3*self.n+2*HEADER)
        self.assertTrue(self.put(A))
        self.assertTrue(self.put(B))
        broken = next(p for p in self.entries() if A in p.name)
        with broken.open("r+b") as f:
            f.write(b"BAD!")
        os.utime(broken,ns=(1,1))
        preserved = broken.read_bytes()
        self.assertFalse(self.put(A))
        self.assertTrue(self.get(B))
        self.assertTrue(self.put(C))
        self.assertTrue(self.get(C))
        self.assertFalse(self.get(B))
        self.assertEqual(self.total(), 2*(self.n+HEADER))
        self.assertEqual(broken.read_bytes(), preserved)
        self.assertEqual(self.clean(), 1)
        self.assertEqual(broken.read_bytes(), preserved)

    def test_peak_and_fifo(self):
        n = self.n
        cap = 3*n+2*HEADER
        os.environ[CAP] = str(2*n+HEADER-1)
        self.assertFalse(self.put())
        os.environ[CAP] = str(2*n+HEADER)
        self.assertTrue(self.put())
        os.environ[CAP] = str(2*n+HEADER-1)
        self.assertFalse(self.get())
        os.environ[CAP] = str(cap)
        self.assertTrue(self.put(B))
        old = min(self.entries(), key=lambda p:p.name)
        os.utime(old, ns=(1,1))
        peaks = []
        replace = os.replace
        def monitor(src, dst):
            peaks.append(self.total())
            self.assertLessEqual(peaks[-1], cap)
            return replace(src, dst)
        with patch.object(m.os, "replace", monitor):
            self.assertTrue(self.get())
            self.assertTrue(self.put(C))
            self.assertFalse(self.get())
            self.assertTrue(self.get(C))
        self.assertEqual(max(peaks), cap)
        self.assertEqual(self.total(),2*(n+HEADER))
        os.environ[CAP] = str(cap-1)
        self.assertTrue(self.put(A))
        self.assertEqual(len(self.entries()),1)
        self.quiet()

    def test_free_reserve(self):
        def space(amount):
            return patch.object(m.os,"statvfs",return_value=types.SimpleNamespace(f_bavail=32*GIB+amount,f_frsize=1))
        with space(self.n+HEADER-1):
            self.assertFalse(self.put())
        with space(self.n+HEADER):
            self.assertTrue(self.put())
        with space(self.n-1):
            self.assertFalse(self.get())
        with space(self.n):
            self.assertTrue(self.get())
        self.quiet()

    def test_full_or_unavailable(self):
        self.assertTrue(self.put())
        old, = self.entries()
        initial = old.read_bytes()
        self.src.write_bytes(self.payload+b"updated")
        for what, err in (("fsync", OSError(28, "full")), ("replace", PermissionError())):
            with patch.object(m.os, what, side_effect=err):
                self.assertFalse(self.put())
                self.assertFalse(self.get())
            self.assertEqual(old.read_bytes(),initial)
            self.quiet()
        with patch.object(m, "_ntp_remove", side_effect=PermissionError()):
            os.environ[CAP] = str(2*(self.n+7)+HEADER)
            self.assertFalse(self.put(C))
            self.assertEqual(self.clean(),0)
        self.assertEqual(old.read_bytes(),initial)
        self.src.unlink()
        self.assertFalse(self.put())

    def test_change_during_copy_and_missing_ledger(self):
        self.assertTrue(self.put())
        obj, = self.entries()
        committed = obj.read_bytes()
        copy = m._ntp_copy
        self.src.write_bytes(self.payload + b"second version")
        for cause in ("changed source", "failed list"):
            self.bad.write_bytes(b"")
            def change(*args):
                result = copy(*args)
                if cause == "changed source":
                    self.src.write_bytes(self.payload + b"third version")
                else:
                    self.bad.write_bytes(b"first error")
                return result
            with patch.object(m, "_ntp_copy", change):
                self.assertFalse(self.put())
            self.assertEqual(obj.read_bytes(), committed)
            self.quiet()

    def test_foreign_file_same_name_and_inode_guard(self):
        self.assertTrue(self.put())
        self.outer.joinpath("outside").write_bytes(b"keep")
        obj, = self.entries()
        other = self.root/"other"
        other.write_bytes(obj.read_bytes())
        os.replace(other, obj)
        self.assertFalse(self.get())
        self.assertFalse(self.put())
        self.assertEqual(self.clean(),0)
        self.assertTrue(obj.is_file())
        foreign = self.folder/"unexpected"
        foreign.write_bytes(b"owned elsewhere")
        self.assertFalse(self.put(B))
        self.assertEqual(self.clean(),0)
        self.assertEqual(foreign.read_bytes(), b"owned elsewhere")
        self.assertEqual(self.outer.joinpath("outside").read_bytes(), b"keep")

    def test_linked_parent_never_creates_entries_or_cleans_destination(self):
        real = self.root / "other"
        real.mkdir()
        self.outer.symlink_to(real, target_is_directory=True)
        self.assertFalse(self.put())
        self.assertFalse(self.get())
        self.assertEqual(self.clean(), 0)
        self.assertEqual(list(real.iterdir()), [])
        self.outer.unlink()
        self.assertTrue(self.put())
        self.outer.rename(real / "existing")
        self.outer.symlink_to(real / "existing", target_is_directory=True)
        before = {p.name: p.read_bytes() for p in self.folder.iterdir()}
        self.assertFalse(self.get())
        self.assertFalse(self.put(B))
        self.assertEqual(self.clean(), 0)
        self.assertEqual({p.name: p.read_bytes() for p in self.folder.iterdir()}, before)

    def test_linked_ancestor_never_creates_cache(self):
        real = self.root / "other"
        real.mkdir()
        self.outer.symlink_to(real, target_is_directory=True)
        with patch.dict(os.environ, {ENV: str(self.outer / "pipeline-cache")}):
            self.assertFalse(self.put())
        self.assertEqual(list(real.iterdir()), [])

    def test_link_refusal(self):
        self.assertTrue(self.put())
        obj, = self.entries()
        symlink = self.root/"linked"
        os.link(obj,symlink)
        self.assertFalse(self.get())
        self.assertEqual(self.clean(),0)
        symlink.unlink()
        self.dst.symlink_to(self.src)
        self.assertFalse(self.get())
        self.assertTrue(self.dst.is_symlink())
        self.assertEqual(self.src.read_bytes(),self.payload)
        self.assertEqual(self.clean(),1)
        obj.symlink_to(self.src)
        self.assertFalse(self.put())
        self.assertEqual(self.clean(),0)
        self.assertTrue(obj.is_symlink())

    def child_exit(self, work, expected):
        pid = os.fork()
        if pid == 0:
            try: work()
            finally: os._exit(99)
        _, status = os.waitpid(pid,0)
        self.assertEqual(os.waitstatus_to_exitcode(status),expected)

    def test_writer_get_put_clean_exclusion(self):
        self.assertTrue(self.put())
        self.assertTrue(self.get())
        ino = self.folder.stat().st_ino
        def attempt():
            if self.put(B) or self.get() or self.clean():
                os._exit(70)
            os._exit(0)
        real = os.replace
        def hold(src, dst):
            self.child_exit(attempt,0)
            return real(src,dst)
        with patch.object(m, "_NTP_WAIT", 0), patch.object(m.os, "replace", hold):
            self.assertTrue(self.put(B))
        self.assertTrue(self.get())
        self.assertEqual(self.clean(),2)
        self.assertEqual(self.folder.stat().st_ino,ino)
        self.assertTrue(self.put(C))
        self.quiet()

    def test_two_process_readers_and_budget_gate(self):
        import select
        self.assertTrue(self.put(kind="prewarm"))
        cap = HEADER+3*self.n
        other = self.root/"reader2"
        other.mkdir()
        def concurrent():
            return m.ext_pso_get("prewarm", ARCH, A, other/"copy.mtl4a", other/"failed")
        os.environ[CAP] = str(cap)
        ready, inform = os.pipe()
        resume, signal = os.pipe()
        pid = os.fork()
        if pid == 0:
            os.close(ready)
            os.close(signal)
            try:
                real = m._ntp_copy
                def pause(*args):
                    os.write(inform, b"r")
                    if not select.select([resume], [], [], 4)[0] or os.read(resume,1) != b"x":
                        os._exit(73)
                    return real(*args)
                m._ntp_copy = pause
                if self.get(kind="prewarm"): os._exit(0)
            finally:
                os._exit(74)
        os.close(inform)
        os.close(resume)
        try:
            self.assertTrue(select.select([ready], [], [], 3)[0])
            self.assertEqual(os.read(ready,1),b"r")
            self.assertEqual(self.total(),HEADER+2*self.n)
            self.assertEqual(self.clean(), 0)
            os.environ[CAP] = str(cap-1)
            self.assertFalse(concurrent())
            os.environ[CAP] = str(cap)
            peak = []
            real = m._ntp_copy
            def measure(*args):
                peak.append(self.total())
                return real(*args)
            with patch.object(m, "_ntp_copy", measure):
                self.assertTrue(concurrent())
            self.assertEqual(peak, [cap])
        finally:
            os.close(ready)
            with contextlib.suppress(BrokenPipeError):
                os.write(signal,b"x")
            os.close(signal)
            _, status = os.waitpid(pid,0)
        self.assertEqual(os.waitstatus_to_exitcode(status),0)
        self.assertEqual(self.dst.read_bytes(), self.payload)
        self.assertEqual((other/"copy.mtl4a").read_bytes(), self.payload)
        self.quiet()

    def test_zz_two_thread_cold_publishers(self):
        from concurrent.futures import ThreadPoolExecutor
        from threading import Event
        inside, contending = Event(), Event()
        real, lock = m._ntp_copy, m.fcntl.flock
        def first_copy(*args):
            inside.set()
            self.assertTrue(contending.wait(timeout=2))
            return real(*args)
        def watch_lock(*args):
            try:
                return lock(*args)
            except BlockingIOError:
                contending.set()
                raise
        with patch.object(m, "_ntp_copy", first_copy), patch.object(m.fcntl, "flock", watch_lock):
            with ThreadPoolExecutor(max_workers=2) as pool:
                first = pool.submit(self.put, A)
                self.assertTrue(inside.wait(timeout=2))
                second = pool.submit(self.put, B)
                self.assertTrue(first.result(timeout=5))
                self.assertTrue(second.result(timeout=5))
        self.assertTrue(self.get(A))
        self.assertTrue(self.get(B))
        self.quiet()

    def test_stop_before_and_after_atomic_publication(self):
        self.assertTrue(self.put())
        older = self.payload
        updated = older+b"NEW"
        self.src.write_bytes(updated)
        for phase in ("write","before","after"):
            def interrupt():
                move = os.replace
                def break_copy(f,out,n):
                    out.write(f.read(40)); out.flush()
                    os._exit(71)
                def switch(src,dst):
                    if phase=="after": move(src,dst)
                    os._exit(71)
                if phase=="write":
                    m._ntp_copy = break_copy
                else:
                    m.os.replace = switch
                self.put()
            self.child_exit(interrupt,71)
            self.assertTrue(self.get())
            self.assertEqual(self.dst.read_bytes(),updated if phase=="after" else older)
            self.quiet()

    def test_interrupted_first_store(self):
        for phase in ("first stage","reservation"):
            def interrupt():
                if phase=="first stage":
                    m.os.ftruncate = lambda *a: os._exit(75)
                else:
                    m.os.fchmod = lambda *a: os._exit(75)
                self.put()
            self.child_exit(interrupt,75)
            self.assertTrue(self.put())
            self.assertTrue(self.get())
            self.quiet()
            self.assertEqual(self.clean(), 1)

    def test_stop_while_reading_and_after_sidecar(self):
        self.assertTrue(self.put(kind="prewarm"))
        self.dst.write_bytes(b"previous")
        for phase in ("reading","after_sidecar"):
            def interrupt():
                real=os.replace
                def drop(f,out,n):
                    out.write(f.read(41)); out.flush()
                    os._exit(72)
                def stop(src,dst):
                    real(src,dst)
                    if dst==self.failed: os._exit(72)
                if phase=="reading": m._ntp_copy=drop
                else: m.os.replace=stop
                self.get(kind="prewarm")
            self.child_exit(interrupt,72)
            self.assertEqual(self.dst.read_bytes(),b"previous")
            self.assertTrue(set(self.work.iterdir()) <= {self.dst,self.failed})
        self.assertTrue(self.get(kind="prewarm"))
        self.assertEqual(self.dst.read_bytes(),self.payload)
        self.assertEqual(self.failed.read_bytes(),b"")
        self.quiet()


    def test_in_place_growth_and_peer_link(self):
        os.environ[CAP] = str(2 * HEADER + 3 * self.n)
        self.assertTrue(self.put() and self.put(B) and self.get())
        peer = next(p for p in self.entries() if B in p.name)
        length = peer.stat().st_size
        with peer.open("ab") as f:
            f.write(b"x")
        self.assertFalse(self.get())
        with peer.open("r+b") as f:
            f.truncate(length)
        self.assertTrue(self.get())
        alias = self.root / "other-link"
        os.link(peer, alias)
        self.assertFalse(self.get())
        alias.unlink()
        self.assertTrue(self.get())
        peer.unlink()
        peer.symlink_to(self.src)
        self.assertFalse(self.get())
        self.assertTrue(peer.is_symlink())

    def test_owner_hint_is_not_authority(self):
        self.assertTrue(self.put() and self.get())
        marker, = self.folder.glob(".owner-*")
        alt = self.folder / (".owner-" + ("1" if marker.name.endswith("0") else "0") * 32)
        alt.touch()
        self.assertFalse(self.get())
        self.assertFalse(self.put(B))
        self.assertEqual(self.clean(), 0)
        alt.unlink()
        marker.rename(alt)
        self.assertFalse(self.get())
        marker.touch()
        alt.unlink()
        self.assertTrue(self.get())
        marker.write_bytes(b"bad")
        self.assertFalse(self.get())
        self.assertEqual(marker.read_bytes(), b"bad")

    def test_recover_on_absent_probe(self):
        self.assertTrue(self.put(kind="prewarm"))
        for empty in (False, True):
            def interrupt():
                if empty:
                    m.os.fchmod = lambda *a: os._exit(79)
                else:
                    m._ntp_copy = lambda *a: os._exit(79)
                self.get(kind="prewarm")
            self.child_exit(interrupt, 79)
            self.assertTrue(list(self.folder.glob(".empty-*" if empty else ".stage-*")))
            self.assertFalse(self.get(B))
            self.quiet()
            self.assertTrue(self.get(kind="prewarm"))

    def test_admission_sees_new_reservation(self):
        self.assertTrue(self.put())
        marker, = self.folder.glob(".owner-*")
        os.environ[CAP] = str(HEADER + 2 * self.n)
        native = m._ntp_wait
        with m.contextlib.ExitStack() as held:
            def reserve(fd, mode, *args, **kwargs):
                if mode == m.fcntl.LOCK_EX:
                    held.enter_context(m._ntp_stage(self.folder, marker.name[7:], 1))
                native(fd, mode, *args, **kwargs)
            with patch.object(m, "_ntp_wait", reserve):
                self.assertFalse(self.get())
            self.assertTrue(list(self.folder.glob(".stage-*")))
        self.quiet()
        self.assertTrue(self.get())

if __name__ == "__main__":
    unittest.main()
