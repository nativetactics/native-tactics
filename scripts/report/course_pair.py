"""Run an explicit two-pass benchmark or validate its results offline.

Only capture starts a game. Use a test build, the project game lock and a test save.
Review both pre-window PNGs before confirming the course. No automatic scene guess.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sys
import uuid

GAME = '0400C3F00006E000'
TRACK = 'mario-bros-circuit-50cc'
SHOT_SECOND = 140
SHOT = f'shot_{SHOT_SECOND}s.png'
PHASES = ('first', 'warm')
OVERRIDES = ('DM_FPS_TARGET', 'DM_VARIABLE_STEP', 'DM_FPS_HOLD', 'DM_RENDER_SCALE',
             'DM_PRESENT_UPSCALE', 'DM_UPSCALER', 'DM_PRESENT_HZ', 'DM_PRESENT_LINK')


def route(tree):
    source = tree / 'dm/games' / GAME / 'smoke.tsv'
    settings = dict(line.split('\t', 1) for line in source.read_text().splitlines()
                    if line and not line.startswith('#'))
    start, seconds = map(int, settings['window'].split())
    if ((start, seconds) != (150, 40) or settings.get('reach') != '6000@190'
            or settings.get('keys') != '28:A*12/2,120:A~9.5*8/10'):
        raise ValueError('review changed route before recording')
    return dict(game=GAME, route=TRACK, keys=settings['keys'], reach=settings['reach'],
                **{'from': start, 'secs': seconds})


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def cache_state(root):
    """Fingerprint only private prewarming inputs outside the measurement window."""
    folder = root/'pso'
    if folder.is_symlink() or not folder.is_dir():
        raise ValueError('missing private archive directory')
    result = {}
    for p in [root/'pso_user.tsv', *sorted(folder.iterdir())]:
        if p.is_symlink():
            raise ValueError('unexpected link in private cache')
        if p.suffix not in ('.mtl4a', '.keys', '.tsv'):
            continue
        if p == root/'pso_user.tsv' and not p.exists():
            continue
        if not p.is_file():
            raise ValueError('invalid private cache entry')
        before = p.stat()
        sha = digest(p)
        after = p.stat()
        if not os.path.samestat(before, after) or (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
            raise ValueError('cache changed while hashing')
        result[str(p.relative_to(root))] = dict(bytes=after.st_size, sha256=sha)
    return result


def checkpoint(folder):
    h = hashlib.sha256()
    count = 0
    for p in sorted(folder.rglob('*')):
        if p.is_symlink():
            raise ValueError('use a separate test copy without symbolic links')
        if p.is_file():
            h.update(os.fsencode(p.relative_to(folder)) + b'\0' + bytes.fromhex(digest(p)))
            count += 1
    if not count:
        raise ValueError('missing or empty test checkpoint')
    return h.digest()


def validate_trace(tsv, plan, marker):
    """Check the same guest clock and window as bench.frames, before computing stats."""
    start = plan['from']
    stop = start + plan['secs']
    target, deadline = map(int, plan['reach'].split('@'))
    times, calls, durations = {}, {}, {}
    fields = {'@t_s': times, '@call_ms': calls, '@frame_ms': durations}
    with tsv.open() as f:
        for line in f:
            parts = line.rstrip('\n').split('\t')
            if len(parts) != 3 or parts[1] not in fields:
                continue
            field = fields[parts[1]]
            idx, value = int(parts[0]), float(parts[2])
            if idx in field or not math.isfinite(value) or value < 0:
                raise ValueError('duplicate or invalid frame timing')
            field[idx] = value

    # hle_nvn.c starts emitting timing rows at frame 1. regress.py measures
    # reach in play seconds, excluding the cold start before that frame.
    if 1 not in times or target not in times or times[target] - times[1] > deadline:
        raise ValueError('missed route reach ' + plan['reach'])
    # bench.py requests the shot at 140 s from host start. Reject a stale
    # frame as well as a delayed readback that falls inside the window.
    if marker not in times or not SHOT_SECOND - 1 <= times[marker] < start:
        raise ValueError('missing recent course frame before measurement')

    first = last = None
    previous = 0
    for i, t in times.items():
        if i != previous + 1 or (previous and t < times[previous]):
            raise ValueError('incomplete or disordered guest timeline')
        previous = i
        if start <= t < stop:
            first = first or i
            last = i
    if (first is None or times[first] > start+1 or times[last] < stop-1
            or last+1 not in times):
        raise ValueError('incomplete measurement window')

    # A timestamp belongs between the start of this call and the next.
    # Allow for @t_s (1 ms) and @call_ms (.001 ms) rounding. This also
    # covers slow submits without imposing an arbitrary maximum frame time.
    for i in (1, marker, target, *range(first, last+1)):
        if i not in calls or times[i]*1000 < calls[i] - .501:
            raise ValueError('timestamp before the measured call')
        if i+1 in times and (i+1 not in calls or times[i]*1000 > calls[i+1] + .501):
            raise ValueError('timestamp after the next call')

    # @t_s includes submit work and is rounded to milliseconds. The interval
    # is the difference of consecutive @call_ms, not consecutive @t_s.
    # All three millisecond values are printed with three decimal places.
    for i in range(first, last+1):
        if i-1 not in calls or i not in calls or durations.get(i, 0) <= 0:
            raise ValueError('missing frame interval or call time')
        delta = calls[i] - calls[i-1]
        if delta <= 0 or abs(delta - durations[i]) > .002:
            raise ValueError('frame interval disagrees with host clock')
    return times


def proof(folder, plan):
    image = folder / SHOT
    with image.open('rb') as f:
        if f.read(8) != b'\x89PNG\r\n\x1a\n':
            raise ValueError('missing PNG evidence')
    log = (folder/'log.txt').read_text(errors='replace')
    path = re.escape(str(image.resolve()))
    marks = re.findall(r'NT_BENCH_SHOT frame=(\d+) path=' + path + r'$', log, re.M)
    png_ok = re.findall(r'screenshot \d+x\d+ format \d+ → ' + path + r' ok$', log, re.M)
    if len(marks) != 1 or len(png_ok) != 1 or int(marks[0]) <= 0:
        raise ValueError('need one successful capture tied to the guest frame')
    tsv = folder/'frames.tsv'
    marker = int(marks[0])
    times = validate_trace(tsv, plan, marker)
    # arch_used receives a private archive only on a successful Metal lookup.
    # Hits after the pre-window screenshot cannot establish prior reuse.
    prefix = log.split('NT_BENCH_SHOT frame=', 1)[0]
    hits = sorted(set(re.findall(r'NT_BENCH_CACHE_HIT name=([A-Za-z0-9._-]+\.mtl4a)$', prefix, re.M)))
    return dict(frame=marker, at=times[marker], image_sha256=digest(image), trace_sha256=digest(tsv),
                log_sha256=digest(folder/'log.txt'), private_hits_before_shot=hits)


def capture(bench, plan, args):
    root, save = args.out.resolve(), args.test_save.resolve(strict=True)
    if args.build.name.upper() != GAME+'_BUILD' or not args.build.is_dir():
        raise ValueError('expected a Mario Kart World test build')
    if root == save or save in root.parents:
        raise ValueError('output cannot be inside the test checkpoint')
    host = args.build.resolve()/'tools/dmhost'
    patched = bench.newest(args.build.resolve().glob('patched_v*'))
    if not patched or not patched.is_dir() or not host.is_file():
        raise ValueError('missing benchmark host or patched modules')
    identity = dict(host_sha256=digest(host), modules=patched.name)
    initial = checkpoint(save)
    token = uuid.uuid4().hex  # same source verified locally, no save hashes in output
    with args.lock.open('x') as owned:
        try:
            owned.write(str(os.getpid())+'\n')
            owned.flush()
            root.mkdir(mode=0o700, parents=True, exist_ok=False)
            cache = root/'pso'
            cache.mkdir()
            # bench.run_one creates a new save parent per pass. The engine normally
            # looks up its user prewarm list under that parent, so share a private
            # list as well as a private archive between the two runs.
            user_list = root/'pso_user.tsv'
            bundle = args.build.resolve()/'pso/mac'
            opts = argparse.Namespace(save=save, fps=None, scale=None, no_hud=True, shots=[SHOT_SECOND],
                                      pso_archive=str(cache), env=[
                                          'NT_BENCH_SHOT=1', 'NT_BENCH_CACHE=1', 'DM_SAVE_SYNC=0', 'DM_FRAMEGEN=0',
                                          f'DM_PSO_USER={user_list}', 'DM_PSO_RECORD=',
                                          'DM_PSO_BUNDLE='+(str(bundle) if bundle.is_dir() else 'off')])
            previous = {}
            for phase in PHASES:
                if checkpoint(save) != initial:
                    raise ValueError('test checkpoint changed')
                if digest(host) != identity['host_sha256']:
                    raise ValueError('benchmark host changed')
                dest = root/phase
                before = cache_state(root)
                if before != previous:
                    raise ValueError('private cache changed between starts')
                list_bytes = before.get('pso_user.tsv', {}).get('bytes', 0)
                overrides = {k: os.environ.get(k) for k in OVERRIDES}
                stats = bench.run_one(opts, GAME, args.build, {'host':host, 'patched':patched}, plan, dest, None)
                if digest(host) != identity['host_sha256']:
                    raise ValueError('benchmark host changed')
                if not bench.run_ok(stats) or checkpoint(save) != initial:
                    raise ValueError('host exited early, no frames or changed checkpoint')
                evidence = proof(dest, plan)
                result = dict(plan=plan, build=identity, checkpoint=token, phase=phase, evidence=evidence, cache_at_start=before,
                              prewarm_list_bytes_at_start=list_bytes, overrides=overrides)
                if phase == 'first':
                    previous = cache_state(root)
                    result['cache_at_end'] = previous
                (dest/'course.json').write_text(json.dumps(result, indent=2)+'\n')
        finally:
            if args.lock.exists() and os.path.samestat(os.fstat(owned.fileno()), args.lock.stat()):
                args.lock.unlink()
    print('Review first/'+SHOT+' and warm/'+SHOT+' before comparing. No scene assumed.')


def paired_delta(bench, plan, root, result, receipts):
    """Compare displayed values. A partial CPU/GPU sample is not a full-window delta."""
    settings = receipts[0].get('overrides')
    if (not isinstance(settings, dict) or set(settings) != set(OVERRIDES)
            or settings != receipts[1].get('overrides')):
        raise ValueError('missing or different display overrides')
    if settings['DM_FPS_TARGET'] not in (None, '60'):
        raise ValueError('this course comparison requires the 60 fps profile')
    start, stop = plan['from'], plan['from'] + plan['secs']
    first, second = result
    before, after = result[first], result[second]
    fields = ['fps', 'frame_p50', 'frame_p95', 'frame_p99', 'frame_max']
    for phase, stats, receipt in zip(PHASES, (before, after), receipts):
        path = root/phase/'frames.tsv'
        rows = bench.frame_rows(path, start, stop)
        if digest(path) != receipt['evidence']['trace_sha256'] or len(rows) != stats['frames']:
            raise ValueError('frame capture changed during comparison')
        for ms in (25, 50, 100):
            stats[f'above_{ms}_ms'] = sum(r['@frame_ms'] > ms for r in rows)
        # A thread change makes @cpu_ms unknown (-1). @sub_cpu_ms counts only submit.
        for name in ('cpu', 'sub_cpu', 'gpu'):
            samples = [r[f'@{name}_ms'] for r in rows if r.get(f'@{name}_ms', -1) >= 0]
            if not all(map(math.isfinite, samples)):
                raise ValueError('non-finite timing')
            stats[name+'_samples'] = len(samples)
            if name != 'gpu':  # bench.summary already computed GPU percentiles.
                for p in (50, 95):
                    stats[f'{name}_p{p}'] = round(bench.pct(samples, p), 2) if samples else None
    diff = {k: round(after[k] - before[k], 2) for k in fields}
    for name in ('cpu', 'sub_cpu', 'gpu'):
        complete = all(s[name+'_samples'] == s['frames'] for s in (before, after))
        for p in (50, 95):
            k = f'{name}_p{p}'
            diff[k] = round(after[k] - before[k], 2) if complete else None
    result['comparison'] = dict(window_s=[start, stop], overrides=settings,
                                **{second+'_minus_first': diff})


def compare(bench, plan, root, confirmation, *, repeat_only=False, delta=False):
    if confirmation != TRACK:
        raise ValueError('visually confirm both pre-window frames first')
    result, receipts = {}, []
    for phase in PHASES:
        folder = root/phase
        data = json.loads((folder/'course.json').read_text())
        if data['plan'] != plan or data['phase'] != phase or not re.fullmatch('[a-f0-9]{32}', data['checkpoint']):
            raise ValueError('route, phase or checkpoint mismatch')
        if data['evidence'] != proof(folder, plan):
            raise ValueError('stale or changed recording')
        receipts.append(data)
        metrics = bench.frames(folder/'frames.tsv', plan['from'], plan['from'] + plan['secs'])
        if (not metrics[0] or len(metrics[0]) != metrics[-1]
                or any(not math.isfinite(x) for seq in metrics[:3] for x in seq)):
            raise ValueError('missing or invalid frame measurements')
        result[phase] = bench.summary(*metrics, plan['secs'], 1000/60)
    if receipts[0]['checkpoint'] != receipts[1]['checkpoint']:
        raise ValueError('different checkpoints')
    if receipts[0]['evidence']['trace_sha256'] == receipts[1]['evidence']['trace_sha256']:
        raise ValueError('reused frame capture')
    if not receipts[0].get('build') or receipts[0]['build'] != receipts[1].get('build'):
        raise ValueError('different benchmark host or patched version')
    written = receipts[0].get('cache_at_end')
    if (receipts[0].get('cache_at_start') != {} or not isinstance(written, dict)
            or written != receipts[1].get('cache_at_start')):
        raise ValueError('private cache changed between starts')
    if repeat_only:
        result['repeat'] = result.pop('warm')
    else:
        verified = [name for name in receipts[1]['evidence']['private_hits_before_shot']
                    if written.get('pso/' + name, {}).get('bytes', 0) > 0]
        if not verified or receipts[0]['evidence']['private_hits_before_shot']:
            raise ValueError('no verified private archive reuse before measurement. Use --repeat-only for a repeat run')
        result['warm']['private_archives_used_before_shot'] = len(verified)
    if delta:
        paired_delta(bench, plan, root, result, receipts)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tree', type=Path, required=True, help='trusted derived engine tree')
    commands = parser.add_subparsers(dest='command', required=True)
    record = commands.add_parser('capture')
    for key in ('build','test-save','out','lock'):
        record.add_argument('--'+key, type=Path, required=True)
    read = commands.add_parser('compare')
    read.add_argument('--out', type=Path, required=True)
    read.add_argument('--repeat-only', action='store_true', help='label second run repeat without claiming warm cache')
    read.add_argument('--delta', action='store_true', help='compare frame, CPU and GPU times with matching display overrides')
    read.add_argument('--confirmed-course', choices=[TRACK], required=True)
    args = parser.parse_args()
    plan = route(args.tree)
    sys.path.insert(0, str(args.tree.resolve()/'scripts'))
    import bench
    if args.command == 'capture':
        capture(bench, plan, args)
    else:
        print(json.dumps(compare(bench, plan, args.out, args.confirmed_course,
                                 repeat_only=args.repeat_only, delta=args.delta), indent=2, allow_nan=False))


if __name__ == '__main__':
    main()
