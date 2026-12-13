"""Run with the derived tree as first argument. No host process, game or real save."""
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import types
import json
import sys
import os

tree_arg = os.environ.get('NT_TEST_ENGINE_TREE')
if __name__ == '__main__' and len(sys.argv) > 1 and not sys.argv[1].startswith('-'):
    tree_arg = sys.argv.pop(1)
if not tree_arg:
    if __name__ == '__main__':
        raise SystemExit('Pass the derived engine tree as the first argument.')
    raise unittest.SkipTest('Set NT_TEST_ENGINE_TREE to a trusted derived engine tree')
tree = Path(tree_arg).resolve()
if not (tree/'scripts/bench.py').is_file():
    raise FileNotFoundError(tree/'scripts/bench.py')
sys.path[:0] = [str(Path(__file__).parent.resolve()), str(tree/'scripts')]
import course_pair as pair
import bench


class CourseRun(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.args = types.SimpleNamespace(build=base/(pair.GAME+'_build'), out=base/'result',
                                          test_save=base/'test', lock=base/'run.lock')
        self.args.test_save.mkdir()
        (self.args.test_save/'fixture').write_bytes(b'test-only')
        (self.args.build/'patched_v0').mkdir(parents=True)
        (self.args.build/'tools').mkdir()
        (self.args.build/'tools/dmhost').write_bytes(b'test host')
        (self.args.build/'extract/v0/RomFS').mkdir(parents=True)
        self.plan = pair.route(tree)
        self.runs = []
        self.alter = None
        self.hit = 'p00001.mtl4a'
        self.late_hit = False

    def fake_host(self, cmd, *, cwd, env, stdout, stderr):
        self.assertTrue(self.args.lock.is_file())
        self.assertEqual(Path(cmd[1]).name, 'patched_v0')
        self.assertEqual(env['NT_BENCH_CACHE'],'1')
        self.assertNotEqual(self.args.test_save,Path(env['DM_SAVE']))
        self.assertEqual((Path(env['DM_SAVE'])/'fixture').read_bytes(),b'test-only')
        self.assertEqual(env['DM_SAVE_SYNC'],'0')
        self.assertEqual(env['DM_KEYS'],self.plan['keys'])
        self.assertEqual(env['NT_BENCH_SHOT'],'1')
        self.assertEqual(env['DM_PSO_ARCHIVE'],str(self.args.out/'pso'))
        self.assertEqual(env['DM_FRAMEGEN'],'0')
        self.assertEqual(env['DM_PSO_RECORD'],'')
        bundle = self.args.build/'pso/mac'
        self.assertEqual(env['DM_PSO_BUNDLE'], str(bundle) if bundle.is_dir() else 'off')
        user_list = Path(env['DM_PSO_USER'])
        self.assertEqual(user_list, self.args.out/'pso_user.tsv')
        if cwd.name == 'first':
            self.assertFalse(user_list.exists())
            user_list.write_bytes(b'fixture\n')
            (self.args.out/'pso/p00001.mtl4a').write_bytes(b'archive')
            (self.args.out/'pso/p00001.keys').write_bytes(b'keys')
        else:
            self.assertTrue(user_list.exists())
        fps = 40 if cwd.name == 'first' else 60
        shot = cwd/pair.SHOT
        shot.write_bytes(b'\x89PNG\r\n\x1a\nfixture')
        lines = [f'screenshot 4x4 format 70 → {shot} ok',
                 f'NT_BENCH_SHOT frame={140*fps} path={shot}']
        frames = [self.row(i, fps) for i in range(1,192*fps)]
        if self.alter: self.alter(lines,frames)
        if cwd.name == 'warm' and self.hit:
            lines.insert(len(lines) if self.late_hit else 0, 'NT_BENCH_CACHE_HIT name='+self.hit)
        stdout.write('\n'.join(lines)+'\n')
        (cwd/'frames.tsv').write_text(''.join(frames))
        self.runs.append(cwd.name)
        return mock.Mock(poll=lambda: None)

    @staticmethod
    def row(i, fps, *, ms=None, delay=0, startup=0):
        # trow writes three decimals. @t_s is sampled after submit, @call_ms before.
        call = i/fps + startup
        return (f'{i}\t@frame_ms\t{1000/fps if ms is None else ms:.3f}\n'
                f'{i}\t@call_ms\t{1000*call:.3f}\n'
                f'{i}\t@t_s\t{call+delay:.3f}\n')

    def capture(self):
        counter = iter(range(0,2000))
        clock = types.SimpleNamespace(monotonic=lambda: next(counter),sleep=lambda _:None)
        with mock.patch.object(bench,'time',clock),mock.patch.object(bench.subprocess,'Popen',self.fake_host):
            pair.capture(bench,self.plan,self.args)

    def compare(self):
        return pair.compare(bench,self.plan,self.args.out,pair.TRACK)

    def delta(self, repeat_only=False):
        return pair.compare(bench,self.plan,self.args.out,pair.TRACK,repeat_only=repeat_only,delta=True)

    def test_delta_window_cpu_gpu(self):
        def annotate(lines, rows):
            fps = 40 if 'frame=5600 ' in lines[1] else 60
            for i in range(150*fps-1,190*fps+1):
                # First included, stop excluded. Exactly 5% of the GPU samples are slow.
                gpu = 90 if i < 150*fps or i >= 190*fps else (20 if i%20 == 0 else 8)
                cpu = (4 if fps==40 else 3) + (2 if i%10 == 0 else 0)
                rows[i-1] += f'{i}\t@cpu_ms\t{cpu}\n{i}\t@sub_cpu_ms\t0.5\n{i}\t@gpu_ms\t{gpu}\n'
        self.alter = annotate
        self.capture()
        r = self.delta()
        self.assertEqual(r['comparison']['window_s'], [150, 190])
        for phase, n in [('first',1600),('warm',2400)]:
            s = r[phase]
            self.assertEqual([s[k+'_samples'] for k in ('cpu','sub_cpu','gpu')], [n]*3)
            self.assertEqual((s['gpu_p50'],s['gpu_p95'],s['gpu_p99'],s['gpu_max']), (8,8,20,20))
            self.assertEqual(s['above_25_ms'],0)
        self.assertEqual((r['first']['cpu_p50'],r['first']['cpu_p95']), (4,6))
        d = r['comparison']['warm_minus_first']
        self.assertEqual((d['fps'],d['frame_p50'],d['frame_p95']), (20,-8.33,-8.33))
        self.assertEqual((d['cpu_p95'],d['sub_cpu_p95'],d['gpu_p95']), (-1,0,0))
        self.assertNotIn('comparison', self.compare())

    def test_delta_missing_optional_metrics(self):
        def annotate(lines, rows):
            if len(rows) > 9200:
                rows[9199] += '9200\t@cpu_ms\t-1\n9200\t@gpu_ms\t16\n'
        self.hit = None
        self.alter = annotate
        self.capture()
        with self.assertRaisesRegex(ValueError, 'archive reuse'): self.delta()
        r = self.delta(repeat_only=True)
        self.assertNotIn('warm',r)
        self.assertEqual((r['repeat']['cpu_samples'],r['repeat']['gpu_samples']), (0,1))
        d = r['comparison']['repeat_minus_first']
        self.assertIsNone(d['gpu_p95'])
        self.assertIsNone(d['sub_cpu_p50'])
        self.assertIsNone(d['cpu_p50'])
        self.assertEqual(d['fps'],20)

    def test_delta_changed_conditions(self):
        self.capture()
        receipt = self.args.out/'warm/course.json'
        data = json.loads(receipt.read_text())
        for key in pair.OVERRIDES:
            with self.subTest(key=key):
                overrides = dict(data['overrides'], **{key:'changed'})
                receipt.write_text(json.dumps(dict(data, overrides=overrides)))
                with self.assertRaisesRegex(ValueError,'overrides'): self.delta()
        for phase in pair.PHASES:
            p = self.args.out/phase/'course.json'
            doc = json.loads(p.read_text())
            del doc['overrides']
            p.write_text(json.dumps(doc))
        with self.assertRaisesRegex(ValueError,'overrides'): self.delta()
        self.assertEqual(set(self.compare()), {'first','warm'})

    def test_delta_changed_target(self):
        with mock.patch.dict(os.environ, {'DM_FPS_TARGET':'30'}):
            self.capture()
        with self.assertRaisesRegex(ValueError,'60 fps'): self.delta()

    def test_delta_slow_frames(self):
        def annotate(lines, rows):
            if len(rows) < 9200:
                return
            durations = (25,25.001,50,50.001,100,100.001)
            lag = 0
            for i in range(9200,len(rows)+1):
                ms = durations[i-9200] if i-9200 < len(durations) else 1000/60
                lag += ms/1000 - 1/60
                rows[i-1] = self.row(i,60,ms=ms,startup=lag)
        self.alter = annotate
        self.capture()
        r = self.delta()
        self.assertEqual([r['warm'][f'above_{n}_ms'] for n in (25,50,100)], [5,3,1])
        self.assertEqual([r['first'][f'above_{n}_ms'] for n in (25,50,100)], [0,0,0])
        self.assertEqual(r['comparison']['warm_minus_first']['frame_max'],75)

    def test_pair(self):
        self.capture()
        self.assertEqual(self.runs,['first','warm'])
        self.assertFalse(self.args.lock.exists())
        for phase in self.runs:
            ctl=(self.args.out/phase/'ctl').read_text()
            self.assertEqual(ctl,f"shot {self.args.out/phase/pair.SHOT}\n")
        with self.assertRaises(ValueError): pair.compare(bench,self.plan,self.args.out,None)
        results = self.compare()
        self.assertEqual([results[p]['frame_max'] for p in self.runs],[25,16.67])
        self.assertEqual([results[p]['frames'] for p in self.runs],[1600,2400])
        with self.assertRaises(FileExistsError): self.capture()

    def test_cache_identity_between_starts(self):
        write = Path.write_text
        for name,contents in [('pso_user.tsv',b'another\n'),('pso/p00001.mtl4a',b'changed'),
                              ('pso/p00001.keys',b'fake')]:
            with self.subTest(name=name):
                self.args.out = self.args.test_save.parent/Path(name).name
                self.runs.clear()
                def change(path,*a,**kw):
                    r = write(path,*a,**kw)
                    if path == self.args.out/'first/course.json':
                        item = self.args.out/name
                        self.assertEqual(item.stat().st_size,len(contents))
                        item.write_bytes(contents)
                    return r
                with mock.patch.object(Path,'write_text',change):
                    with self.assertRaisesRegex(ValueError,'cache changed'):
                        self.capture()
                self.assertEqual(self.runs,['first'])
                self.assertFalse(self.args.lock.exists())

    def test_repeat_without_timely_reuse(self):
        for kind,name,late in [('unused',None,False),('other','p00002.mtl4a',False),
                               ('late','p00001.mtl4a',True)]:
            with self.subTest(kind=kind):
                self.args.out = self.args.test_save.parent/kind
                self.hit,self.late_hit = name,late
                self.capture()
                with self.assertRaisesRegex(ValueError,'archive reuse'):
                    self.compare()
                measured = pair.compare(bench,self.plan,self.args.out,pair.TRACK,repeat_only=True)
                self.assertEqual(set(measured),{'first','repeat'})

    def test_warm_proof_and_receipt(self):
        self.capture()
        self.assertEqual(self.compare()['warm']['private_archives_used_before_shot'],1)
        p=self.args.out/'warm/course.json'
        data=json.loads(p.read_text())
        data['cache_at_start']['pso_user.tsv']['sha256']='0'*64
        p.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError,'cache changed'):
            self.compare()

    def test_reject_modified_cache_log(self):
        self.capture()
        p=self.args.out/'warm/log.txt'
        p.write_text(p.read_text().replace('NT_BENCH_CACHE_HIT','different'))
        with self.assertRaisesRegex(ValueError,'changed recording'):
            self.compare()

    def test_changed_binary(self):
        def change(lines,rows):
            (self.args.build/'tools/dmhost').write_bytes(b'new build')
        self.alter = change
        with self.assertRaisesRegex(ValueError, 'host changed'):
            self.capture()
        self.assertEqual(self.runs,['first'])
        self.assertFalse(self.args.lock.exists())

    def test_pinned_module_version(self):
        def newer(lines,rows):
            (self.args.build/'patched_v2').mkdir(exist_ok=True)
        self.alter = newer
        self.capture()
        warm = self.args.out/'warm/course.json'
        data=json.loads(warm.read_text())
        self.assertEqual(data['build']['modules'],'patched_v0')
        data['build']['modules']='patched_v2'
        warm.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, 'different benchmark host'):
            self.compare()

    def test_busy(self):
        self.args.lock.write_text('other')
        with self.assertRaises(FileExistsError): self.capture()
        self.assertEqual(self.args.lock.read_text(),'other')
        self.assertFalse(self.runs)

    def test_prewarm_is_private_and_shared_across_passes(self):
        inherited = self.args.test_save.parent/'existing.tsv'
        inherited.write_bytes(b'keep')
        (self.args.build/'pso/mac').mkdir(parents=True)
        with mock.patch.dict(os.environ, {'DM_PSO_USER':str(inherited),
                'DM_PSO_RECORD':str(inherited), 'DM_PSO_BUNDLE':'elsewhere',
                'DM_PSO_ARCHIVE':'elsewhere', 'DM_FRAMEGEN':'1'}):
            self.capture()
        self.assertEqual(inherited.read_bytes(),b'keep')
        for phase, size in [('first',0),('warm',8)]:
            receipt = json.loads((self.args.out/phase/'course.json').read_text())
            self.assertEqual(receipt['prewarm_list_bytes_at_start'],size)

    def test_invalid_frame(self):
        for kind in ('no marker','late','failed readback','duplicate','gap','empty','nan'):
            with self.subTest(kind=kind):
                self.args.out = self.args.out.parent/kind
                def alter(lines, rows):
                    if kind=='no marker': lines.pop()
                    if kind=='late': lines[1]=lines[1].replace('frame=5600','frame=6000')
                    if kind=='failed readback': lines[0]=lines[0][:-2]+'failed'
                    if kind=='duplicate': lines.append(lines[1])
                    if kind=='gap': rows.pop(6599)
                    if kind=='empty': rows.clear()
                    if kind=='nan': rows[6599]=rows[6599].replace('@t_s\t165.000','@t_s\tnan')
                self.alter=alter
                with self.assertRaises(ValueError): self.capture()
                self.assertFalse(self.args.lock.exists())

    def test_reject_inconsistent_timings(self):
        for kind in ('stale shot', 'wrong interval', 'forged clock', 'missing call',
                     'duplicate interval', 'early end', 'late reach', 'prefix lost'):
            with self.subTest(kind=kind):
                self.args.out = self.args.out.parent/kind
                def alter(lines, rows):
                    if kind == 'stale shot':
                        lines[1] = lines[1].replace('frame=5600', 'frame=200')
                    if kind == 'wrong interval':
                        rows[6599] = self.row(6600, 40, ms=14)
                    if kind == 'forged clock':
                        rows[6599] = self.row(6600, 40, delay=-.005)
                    if kind == 'missing call':
                        rows[6599] = rows[6599].replace('@call_ms', '@other')
                    if kind == 'duplicate interval':
                        rows[6599] += '6600\t@frame_ms\t25.000\n'
                    if kind == 'early end':
                        del rows[7599:]
                    if kind == 'late reach':
                        # 6000 appears in the exit tail but after the play-time deadline.
                        fps = 31.5
                        rows[:] = [self.row(i, fps) for i in range(1, 6048)]
                        lines[1] = lines[1].replace('frame=5600', 'frame=4410')
                    if kind == 'prefix lost':
                        del rows[:1000]
                self.alter = alter
                with self.assertRaises(ValueError):
                    self.capture()
                self.assertFalse(self.args.lock.exists())
                self.assertFalse((self.args.out/'first/course.json').exists())

    def test_reject_short_intervals_spread_over_forty_seconds(self):
        def alter(lines, rows):
            # Realistic prefix clears reach. Then 40 x 22 ms labelled as 40 s.
            fps = 40 if 'frame=5600 ' in lines[1] else 60
            base = 150*fps
            rows[base-1:] = [self.row(base+i, fps, ms=22, delay=i*(1-1/fps)) for i in range(42)]
        self.alter = alter
        with self.assertRaises(ValueError):
            self.capture()

    def test_startup_is_not_play_time(self):
        def alter(lines, rows):
            fps = 31.625
            rows[:] = [self.row(i, fps, startup=1, delay=(i%2)*.002)
                       for i in range(1, 6040)]
            lines[1] = lines[1].replace('frame=5600', 'frame=4396').replace('frame=8400', 'frame=4396')
        self.alter = alter
        self.capture()
        self.assertTrue((self.args.out/'warm/course.json').exists())
        with self.assertRaisesRegex(ValueError, 'reused frame capture'):
            self.compare()

    def test_changed_route(self):
        src = tree/'dm/games'/pair.GAME/'smoke.tsv'
        for changed in ('', 'reach\t60@190', 'reach\t6000@200'):
            with self.subTest(reach=changed):
                text = src.read_text().replace('reach\t6000@190', changed)
                with mock.patch.object(Path, 'read_text', return_value=text):
                    with self.assertRaises(ValueError):
                        pair.route(tree)

    def test_checkpoint_changed(self):
        def alter(lines,rows):
            (self.args.test_save/'fixture').write_bytes(b'changed')
        self.alter=alter
        with self.assertRaises(ValueError): self.capture()
        self.assertEqual(self.runs,['first'])

    def test_mixed_or_reused(self):
        self.capture()
        warm = self.args.out/'warm'
        doc = warm/'course.json'
        data=json.loads(doc.read_text())
        for key,value in [('checkpoint','0'*32),('phase','first'),('plan',{})]:
            doc.write_text(json.dumps({**data,key:value}))
            with self.assertRaises(ValueError): self.compare()
        doc.write_text(json.dumps(data))
        tsv=warm/'frames.tsv'
        tsv.write_bytes((self.args.out/'first/frames.tsv').read_bytes())
        with self.assertRaises(ValueError): self.compare()
        data['evidence']['trace_sha256']=pair.digest(tsv)
        doc.write_text(json.dumps(data))
        with self.assertRaises(ValueError): self.compare()


if __name__ == '__main__':
    unittest.main(verbosity=2)
