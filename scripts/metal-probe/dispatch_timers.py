"""Measure replay clocks on a trusted, already built Mac engine tree. No game required."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
FRAMEWORKS = 'Metal MetalFX Foundation IOKit QuartzCore ImageIO CoreGraphics UniformTypeIdentifiers'
NVN = 'hle_nvn.c host_msl.m nvn_capture.c nvn_dirty.c nvn_entry.S nvn_gpuarchiver.m nvn_owner.m nvn_refl.m nvn_thunks.S nvn_tex.c'
TEX = 'nvn_deswizzle.c nvn_deswizzle_gpu.m nvn_fmt_mtl.c'


def compile_probe(dm, game, tmp, env, negative):
    gfx = dm/'gfx'
    tests = gfx/'tests'
    nvn = gfx/'nvn'
    gen = dm/'host/gen'
    for required in (gen/game/'game_profile.h', gen/'msl-macosx/host_msl_gen.h'):
        if not required.is_file():
            raise SystemExit(f'Build the test host first. Missing {required.name}')
    # Reuse fixtures from the matching engine checkout. Compile in private storage.
    tex = (tests/'t_partial_upload.m').read_text()
    cs = (tests/'t_dispatch_pipeline.m').read_text()
    helpers = tex[tex.index('void *front_metal_layer'):tex.index('static void drop(')]
    fn = cs.index('static NvShader *shader(')
    helpers += cs[fn:cs.index('\n}', fn)+2]+'\n'
    (tmp/'helpers.h').write_text(helpers)
    src = (nvn/'nvn_mtl.m').read_text()
    if negative:
        for needle in ('case OP_DISPATCH: if (g_csh_n', 'const p_set_rt *r = a; g_setrt_n++;'):
            if src.count(needle) != 1:
                raise RuntimeError('Unexpected command handler in engine tree')
            s = needle.index(':')+1 if needle.startswith('case ') else 0
            src = src.replace(needle, needle[:s]+' (void)clock_gettime_nsec_np(CLOCK_UPTIME_RAW); '+needle[s:])
    (tmp/'nvn_mtl.m').write_text(src)
    (tmp/'dispatch_timers.m').write_bytes((HERE/'dispatch_timers.m').read_bytes())
    files = [tmp/'dispatch_timers.m', tests/'t_host_stubs.c', dm/'host/crash.c', dm/'host/hle_bigstack.c']
    files += [nvn/f for f in NVN.split()] + [gfx/'tex'/f for f in TEX.split()]
    flags = ['-I'+str(p) for p in (nvn, nvn/'include', gen/game, gen/'msl-macosx')]
    flags += [arg for framework in FRAMEWORKS.split() for arg in ('-framework', framework)]
    subprocess.run(['clang', '-O1', '-fobjc-arc', *files, *flags, '-o', tmp/'probe'],
                   cwd=tmp, env=env, check=True, timeout=180)


def run(dm, game, negative):
    with tempfile.TemporaryDirectory(prefix='nt-clock-') as name:
        tmp = Path(name).resolve()
        env = {k:v for k,v in os.environ.items() if not k.startswith(('DM_', 'NT_', 'TEST_'))}
        env.update(HOME=str(tmp), TMPDIR=str(tmp)+'/', CFFIXED_USER_HOME=str(tmp),
                   CLANG_MODULE_CACHE_PATH=str(tmp/'clang'), MTL_DEBUG_LAYER='1', DM_GPU_KEEP='0')
        compile_probe(dm, game, tmp, env, negative)
        cases = [(cp, enc, False) for cp in (None, '0', '1') for enc in ('0','1')]
        cases += [('0', enc, True) for enc in ('0','1')]
        cases += [('every:2', enc, lookup) for enc in ('0','1') for lookup in (False, True)]
        sampled_failures = []
        runs = [(cp, enc, lookup, skip) for cp, enc, lookup in cases
                for skip in ((False, True) if cp == 'every:2' else (False,))]
        for cp, enc, lookup, skip in (runs[:1] if negative else runs):
            e = dict(env, DM_NVN_ENC_THREAD=enc)
            if skip:
                e['TEST_COLD_SKIP'] = '1'
            if cp is not None:
                e['DM_NVN_CPUPROF'] = cp
            if lookup:
                e['TEST_LOOKUP'] = '1'
            t = subprocess.run([tmp/'probe'], cwd=tmp, env=e, text=True, capture_output=True, timeout=120)
            print(f'profile={cp or "unset"} encoder={enc} archive_lookup={lookup} cold_skip={skip}')
            print(t.stdout.strip(),flush=True)
            if negative:
                if (t.returncode != 1 or 'extra target clock' not in t.stderr
                        or 'unattributed dispatch clock' not in t.stderr):
                    raise RuntimeError('Both deliberately inserted clocks must be detected')
                print('PASS negative control: both extra clocks detected')
                return
            if cp == 'every:2':
                rows = re.findall(rf'^sample frame=(192|193) enc={enc} lookup={int(lookup)} '
                                  r'changes=24 gpu=24 target=(\d+) dispatch=(\d+) profile=(\d+)/(\d+)$',
                                  t.stdout, re.M)
                first = re.search(r'^cp=([01]) enc=\d iteration=0 .* profile=(\d+)/(\d+) pipeline=(\d+) residency=(\d+)$',
                                  t.stdout, re.M)
                if (t.returncode or not first or int(first[1]) != int(not skip)
                        or (skip and first.group(2, 3) != ('0', '0'))
                        or (not skip and int(first[3]) < 48)
                        or int(first[4]) != (6 if lookup else 4) or first[5] != '2'
                        or [r[0] for r in rows] != ['192','193']
                        or min(map(int, rows[0][1:])) < 48 or any(map(int, rows[1][1:]))
                        or not re.search(r'^checks=[1-9][0-9]* failed=0$', t.stdout, re.M)):
                    sampled_failures.append(f'encoder={enc} lookup={lookup}\n{t.stderr[-1000:]}')
                continue
            mode = int(cp or '0')
            if (t.returncode or t.stdout.count(f'cp={mode} enc={enc} iteration=') != 9
                    or not re.search(r'^checks=[1-9][0-9]* failed=0$', t.stdout, re.M)):
                raise RuntimeError(t.stderr[-2400:] or 'incomplete measurements')
        if sampled_failures:
            raise RuntimeError('every:2 timing regression\n'+'\n'.join(sampled_failures))
        print(f'PASS {len(runs)} runs including every:2, cold sampled/skipped, both archive and encoding modes')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tree',type=Path)
    parser.add_argument('--game',default='010085500130A000',type=str.upper)
    parser.add_argument('--negative-control',action='store_true')
    args=parser.parse_args()
    if not re.fullmatch('[0-9A-F]{16}',args.game):
        parser.error('expected a 16-digit title ID')
    run(args.tree.resolve()/'dm', args.game, args.negative_control)
