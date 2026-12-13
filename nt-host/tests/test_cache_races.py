"""Offline publication races. Usage: python3 -IB test_cache_races.py /path/to/dmsh_build.py"""
import ast
import re
import errno
import json
import os
from pathlib import Path
import signal
import stat
import subprocess as sp
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

src = Path(sys.argv.pop(1)).resolve()
if src.is_dir():
    src = src / 'dm/gfx/tools/dmsh_build.py'


def extract(full=False):
    # Importing dmsh_build.py would start the compiler. Only load these definitions.
    tree = ast.parse(src.read_bytes(), str(src))
    functions = ('_nt_cache_dir', 'atomic_json', 'restore_cache')
    allowed = {'errno', 'json', 'os', 'stat', 'sys', 'tempfile', 'threading', 'time',
               'uuid', 'pathlib', 'random', 'secrets', 'contextlib'}
    body = []
    for node in tree.body:
        if isinstance(node, ast.FunctionDef) and (node.name in functions or node.name.startswith('_nt_cache_')):
            body.append(node)
        if isinstance(node, ast.Import):
            node.names = [name for name in node.names if name.name in allowed]
            if node.names:
                body.append(node)
        if isinstance(node, ast.ImportFrom) and node.module in allowed:
            body.append(node)
    tree.body = body
    ns = {}
    exec(compile(tree, str(src), 'exec'), ns)
    assert all(callable(ns.get(name)) for name in functions)
    return ns if full else ns['atomic_json']


def worker(path, index):
    # These are actual separate processes with their own interpreter state.
    # Only the OS identity as seen during JSON publication is identical.
    publish = extract()
    replace = os.replace

    def rendezvous(a, b, *args, **kwargs):
        print(json.dumps([os.getpid(), threading.get_ident(), str(a), str(b)]), flush=True)
        if sys.stdin.readline().strip() != 'commit':
            raise RuntimeError('writer not released')
        return replace(a, b, *args, **kwargs)

    try:
        # No threads or mocks use the fabricated identity in the parent process.
        with mock.patch.object(os, 'getpid', lambda: 444), \
             mock.patch.object(threading, 'get_ident', lambda: 555), \
             mock.patch.object(os, 'replace', rendezvous):
            publish(path, {'writer': index, 'payload': str(index) * 4096})
    except OSError as exc:
        print(type(exc).__name__, flush=True)
    else:
        print('ok', flush=True)


def watchdog(*_):
    raise AssertionError('publication did not finish in the test window')


class Tests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory( prefix='race-')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.folder = self.root / 'cache'
        self.out = self.folder / 'meta.json'
        self.publish = extract()
        previous = signal.signal(signal.SIGALRM, watchdog)
        self.addCleanup(signal.signal, signal.SIGALRM, previous)
        signal.alarm(6)
        self.addCleanup(signal.alarm, 0)

    def visibility(self, error, negatives):
        # The rival already won mkdir. Actual mkdir on this volume raises EEXIST.
        # stat sees negative entries until the simulated lookup cache expires.
        self.folder.mkdir()
        original_stat, original_mkdir = os.stat, os.mkdir
        reads, exists = [], []
        def check(path, *args, **kwargs):
            if path == str(self.folder) or path == self.folder:
                reads.append(time.monotonic())
                self.assertLessEqual(len(reads), 64, 'excessive metadata retries')
                if len(reads) <= negatives:
                    raise OSError(error, os.strerror(error), str(self.folder))
            return original_stat(path, *args, **kwargs)
        def mkdir(path, *args, **kwargs):
            try:
                return original_mkdir(path, *args, **kwargs)
            except FileExistsError:
                exists.append(str(path))
                raise
        def isdir(path):
            # Some Python versions implement isdir in C and bypass Python os.stat.
            try:
                return stat.S_ISDIR(os.stat(path).st_mode)
            except (OSError, ValueError):
                return False
        t0 = time.monotonic()
        err = None
        with mock.patch.object(os, 'stat', check), mock.patch.object(os, 'mkdir', mkdir), \
             mock.patch.object(os.path, 'isdir', isdir):
            try:
                self.publish(str(self.out), {'entry': 7})
            except OSError as exc:
                err = exc.errno
        elapsed = time.monotonic() - t0
        print(f'  stat={errno.errorcode[error]} negative={negatives} reads={len(reads)} '
              f'mkdir_EEXIST={len(exists)} errno={errno.errorcode.get(err, "OK")} ms={elapsed*1000:.2f}', flush=True)
        self.assertIn(str(self.folder), exists)
        self.assertTrue(reads)
        self.assertLess(elapsed, 2, 'watchdog for persistent metadata errors')
        if negatives < 64:
            self.assertIsNone(err, 'abandoned a directory before it became visible')
            self.assertGreater(len(reads), negatives)
            self.assertEqual(json.loads(self.out.read_text()), {'entry': 7})
        else:
            self.assertEqual(list(self.folder.iterdir()), [])
            if error == errno.ENOENT:
                self.assertIn(err, [errno.EEXIST, errno.ENOENT])
            else:
                self.assertEqual(err, error, 'metadata error hidden behind EEXIST')

    def restore(self, raw):
        ns = extract(full=True)
        ns.update(re=re, CHAIN='new-version',
                  cache_outputs=lambda *a, **k: ('blob', {'mac':['meta.json']}),
                  stage_dir=lambda label: str(self.folder),
                  STORE=mock.Mock(get=mock.Mock(return_value=raw)))
        return ns['restore_cache']('shader-key', 'digest')

    def test_restored_bytes(self):
        raw = '{"chain": "old", "word":"чтение", "tail": [1, 2, 3]}'.encode()
        self.assertTrue(self.restore(raw))
        self.assertEqual(self.out.read_bytes(), raw.replace(b'old', b'new-version'))
        self.assertEqual(list(self.folder.iterdir()), [self.out])
        self.assertFalse(self.restore(None))
        self.assertEqual(self.out.read_bytes(), raw.replace(b'old', b'new-version'))

    def test_restored_bytes_replace_error(self):
        self.folder.mkdir()
        self.out.write_bytes(b'old-cache')
        with mock.patch.object(os, 'replace', side_effect=OSError(errno.EIO, 'failed publish')):
            with self.assertRaises(OSError) as exc: self.restore(b'{"chain":"no"}')
        self.assertEqual(exc.exception.errno, errno.EIO)
        self.assertEqual(self.out.read_bytes(), b'old-cache')
        self.assertEqual(list(self.folder.iterdir()), [self.out])

    def test_owned_tmp_only(self):
        self.folder.mkdir()
        other = self.out.with_name(self.out.name + '.tmp-' + '00'*12)
        other.write_bytes(b'other writer')
        with mock.patch.object(os, 'urandom', side_effect=lambda n: bytes(n)):
            with self.assertRaises(FileExistsError): self.publish(str(self.out), {'entry':1})
            with self.assertRaises(FileExistsError): self.restore(b'{"chain":"no"}')
        self.assertFalse(self.out.exists())
        self.assertEqual(other.read_bytes(), b'other writer')

    def test_one_missing(self): self.visibility(errno.ENOENT, 1)
    def test_two_missing(self): self.visibility(errno.ENOENT, 2)
    def test_three_missing(self): self.visibility(errno.ENOENT, 3)
    def test_never_visible(self): self.visibility(errno.ENOENT, 999)
    def test_access_denied(self): self.visibility(errno.EACCES, 999)
    def test_io_error(self): self.visibility(errno.EIO, 999)

    def test_real_file(self):
        self.folder.write_bytes(b'preserve a regular file')
        with self.assertRaises(FileExistsError):
            self.publish(str(self.out), {'entry': 8})
        self.assertEqual(self.folder.read_bytes(), b'preserve a regular file')
        self.assertEqual(list(self.root.iterdir()), [self.folder])

    def test_two_nodes(self):
        self.folder.mkdir()
        self.out.write_bytes(b'{"old":1}')
        ps = []
        try:
            for i in [1, 2]:
                ps.append(sp.Popen([sys.executable, '-IB', __file__, str(src), '--child', str(self.out), str(i)],
                                   stdin=sp.PIPE, stdout=sp.PIPE, text=True))
            self.assertNotEqual(ps[0].pid, ps[1].pid)
            records = [json.loads(p.stdout.readline()) for p in ps]
            self.assertEqual(self.out.read_bytes(), b'{"old":1}')
            self.assertTrue(all(r[:2] == [444, 555] and Path(r[3]) == self.out for r in records))
            tmp = [Path(r[2]) for r in records]
            self.assertTrue(all(a.parent == self.folder and a != self.out for a in tmp))
            # Release the two writers in a known order, after both have closed their files.
            status, snapshots = [], []
            for p in ps:
                line, _ = p.communicate(input='commit\n', timeout=2)
                self.assertEqual(p.returncode, 0)
                status.append(line.strip())
                snapshots.append(json.loads(self.out.read_text()))
            print(f'  actual processes=2 effective pid/tid=444/555 unique={len(set(tmp))} results={status}', flush=True)
            self.assertEqual(len(set(tmp)), 2, 'distinct writers reused a temporary pathname')
            self.assertEqual(status, ['ok', 'ok'])
            self.assertEqual(snapshots, [{'writer': i, 'payload': str(i)*4096} for i in [1,2]])
            self.assertEqual(list(self.folder.iterdir()), [self.out])
        finally:
            for p in ps:
                if p.poll() is None:
                    p.kill()
                p.wait(timeout=2)
                p.stdin.close()
                p.stdout.close()

    def failure(self, write):
        self.folder.mkdir()
        self.out.write_bytes(b'{"old":1}')
        peer = self.folder / 'meta.json.tmp-other'
        peer.write_bytes(b'other writer')
        error = errno.ENOSPC if write else errno.EIO
        def partial(obj, stream, *args, **kwargs):
            stream.write('{"partial":')
            stream.flush()
            raise OSError(error, 'partial write')
        failure = (mock.patch.object(json, 'dump', partial) if write else
                   mock.patch.object(os, 'replace', side_effect=OSError(error, 'replace failed')))
        with failure, self.assertRaises(OSError) as exc:
            self.publish(str(self.out), {'entry': 9})
        self.assertEqual(exc.exception.errno, error)
        self.assertEqual(self.out.read_bytes(), b'{"old":1}')
        self.assertEqual(peer.read_bytes(), b'other writer')
        leftovers = set(self.folder.iterdir()) - {self.out, peer}
        print(f'  {errno.errorcode[error]} previous=ok peer=ok leaked={len(leftovers)}', flush=True)
        self.assertFalse(leftovers, 'failed publication leaked a private file')

    def test_partial_write(self): self.failure(True)
    def test_failed_replace(self): self.failure(False)


if __name__ == '__main__':
    if sys.argv[1:2] == ['--child']:
        worker(sys.argv[2], int(sys.argv[3]))
    else:
        unittest.main(verbosity=2)
