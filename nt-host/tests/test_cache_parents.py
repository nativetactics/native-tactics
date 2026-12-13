"""python3 -IB test_cache_parents.py STAGED_TREE

Exercise the actual JSON writer, SQLite directory helper and cache lock.
Only inject stale lookups of a parent created by a competing client.
"""
import ast
import contextlib
import errno
import fcntl
import json
import os
from pathlib import Path
import sys
import tempfile
import time
from unittest import mock


def extract(path):
    tree = ast.parse(path.read_bytes(), str(path))
    tree.body = [f for f in tree.body if isinstance(f, ast.FunctionDef) and
                 (f.name.startswith('_nt_cache_') or f.name in ('atomic_json', 'bounded'))]
    scope = dict(os=os, time=time, contextlib=contextlib, fcntl=fcntl, Path=Path, json=json)
    exec(compile(tree, str(path), 'exec'), scope)
    return scope


def check(root, module, route, errors, expected):
    parent = root / 'stage'
    folder = parent / 'compiled'
    original = os.mkdir
    attempts = []
    sleeps = []
    winners = []
    def mkdir(path, *args, **kwargs):
        if Path(path) == parent and not winners:
            # The rival wins after our negative lookup. Its directory is real.
            original(path, *args, **kwargs)
            winners.append(path)
        if Path(path) == folder and winners:
            attempts.append(path)
            if len(attempts) <= len(errors):
                error = errors[len(attempts) - 1]
                raise OSError(error, os.strerror(error), str(path))
        return original(path, *args, **kwargs)

    actual = 0
    try:
        with mock.patch.object(os, 'mkdir', mkdir), mock.patch.object(time, 'sleep', sleeps.append):
            if route == 'json':
                module['atomic_json'](str(folder/'meta.json'), {'v':42})
                assert json.loads((folder/'meta.json').read_text()) == {'v':42}
                assert list(folder.iterdir()) == [folder/'meta.json']
            elif route == 'sqlite':
                module['_nt_cache_dir'](str(folder))
                assert folder.is_dir()
            else:
                with module['bounded'](folder/'store.db', 1024):
                    assert (folder/'store.db.lock').is_file()
    except OSError as exc:
        actual = exc.errno
    assert len(winners) == 1
    assert not actual or not folder.exists()
    assert len(attempts) <= 4 and len(sleeps) <= 3 and sum(sleeps) <= .051
    if errors and errors[0] != errno.ENOENT:
        assert len(attempts) == 1 and not sleeps
    if not errors:
        assert len(attempts) == 1 and not sleeps
    if actual != expected:
        print(f'FAIL {route} injected={errors} got={actual} expected={expected} attempts={len(attempts)}')
        return False
    return True


def main(tree):
    build = extract(tree/'dm/gfx/tools/dmsh_build.py')
    db = extract(tree/'dm/tools/shader_cache.py')
    m = errno.ENOENT
    cases = [([],0), ([m],0), ([m]*2,0), ([m]*3,0), ([m]*6,m)]
    for error in (errno.EACCES,errno.EIO,errno.ENOTDIR,errno.EROFS):
        cases.extend([([error],error), ([m,error],error)])
    count = failed = 0
    for route,module in [('json',build), ('sqlite',db), ('lock',db)]:
        for errors,expected in cases:
            count += 1
            with tempfile.TemporaryDirectory(prefix='nt-parent-') as scratch:
                failed += not check(Path(scratch),module,route,errors,expected)
    print(f'nested directory visibility: {count} cases, {failed} failed')
    return int(bool(failed))


if __name__ == '__main__':
    raise SystemExit(main(Path(sys.argv[1]).resolve()))
