"""python3 -B test_transfer_layout.py PATH_TO_PATCHED_NXNATIVE_TREE

Only temporary synthetic profiles. The --games tests replace every CFPreferences
operation before compiling the test binary. The ordinary binary only sees JSON.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

here = Path(__file__).resolve().parent
host = Path(sys.argv.pop(1)).resolve()/'dm/host'
MOCK = r'''
#import <Foundation/Foundation.h>
static BOOL failSync;
static NSString *pathFor(CFStringRef app) {
    NSString *name = (__bridge NSString *)app;
    return [name stringByAppendingPathExtension:@"fixture"];
}
static NSMutableDictionary *domain(CFStringRef app) {
    NSData *data = [NSData dataWithContentsOfFile:pathFor(app)];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL] : [NSMutableDictionary dictionary];
}
static CFDictionaryRef fixtureCopy(CFArrayRef keys, CFStringRef app) {
    NSMutableDictionary *maps = [NSMutableDictionary dictionary], *all = domain(app);
    for (NSString *key in (__bridge NSArray *)keys) if (all[key]) maps[key] = all[key];
    return (CFDictionaryRef)CFBridgingRetain(maps);
}
static CFPropertyListRef fixtureEffective(CFStringRef key, CFStringRef app) {
    return CFBridgingRetain(domain(app)[(__bridge NSString *)key]);
}
static void fixtureSet(CFDictionaryRef set, CFArrayRef remove, CFStringRef app) {
    NSMutableDictionary *all = domain(app);
    [all removeObjectsForKeys:(__bridge NSArray *)remove];
    [all addEntriesFromDictionary:(__bridge NSDictionary *)set];
    NSData *data = [NSJSONSerialization dataWithJSONObject:all options:0 error:NULL];
    if (![data writeToFile:pathFor(app) atomically:YES]) abort();
    static int writes;
    if (getenv("FAIL_FIRST") && !writes++) failSync = YES;
}
static BOOL fixtureSync(void) {
    BOOL ok = !failSync;
    failSync = NO;
    return ok;
}
#define CFPreferencesAppSynchronize(app) fixtureSync()
#define CFPreferencesCopyMultiple(keys,app,u,h) fixtureCopy(keys,app)
#define CFPreferencesCopyAppValue(key,app) fixtureEffective(key,app)
#define CFPreferencesAppValueIsForced(k,a) (!!getenv("FORCED"))
#define CFPreferencesSetMultiple(set,remove,app,u,h) fixtureSet(set,remove,app)
#include "transfer_layout.m"
'''
A, B = 'org.nxnative.010000000000001a', 'org.nxnative.010000000000002b'
K, P = 'launcher.DM_KEYMAP', 'launcher.DM_PAD_MAP'
maps = {K:'A=0,B=1', P:'A=B,B=A'}

class Transfer(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.tmp.name)
        cls.env = dict(os.environ, HOME=cls.tmp.name, TMPDIR=cls.tmp.name)
        (cls.root/'mock.m').write_text(MOCK)
        for src, name in [(here/'transfer_layout.m','tool'), (cls.root/'mock.m','fake')]:
            subprocess.run(['clang','-fobjc-arc','-Wall','-Werror','-framework','Foundation',
                            '-I', host,'-I',here,src,'-o',cls.root/name],env=cls.env,cwd=cls.root,check=True)
        symbols = subprocess.check_output(['nm','-u',cls.root/'fake'],cwd=cls.root,env=cls.env,text=True)
        if 'CFPreferences' in symbols: raise AssertionError('Mock still imports real preferences!')

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=self.root)
        self.addCleanup(tmp.cleanup)
        self.d = Path(tmp.name)
        self.a, self.b = [self.d/(name+'.fixture') for name in (A,B)]
        self.write(self.a, {**maps,'account.user':'1','launcher.DM_LEGO_KEYMAP_P2':'A=2','launcher.DM_EXTRA':'ignore'})

    def write(self, path, value):
        path.write_text(json.dumps(value))

    def cmd(self, *args, rc=0, **env):
        self.assertIn(args[0], ('--games','--profiles'))
        exe = self.root/('fake' if args[0]=='--games' else 'tool')
        p = subprocess.run([exe,*args], cwd=self.d,env={**self.env,**env},capture_output=True,text=True,timeout=10)
        self.assertEqual(p.returncode,rc,p.stderr+p.stdout)
        return p.stdout+p.stderr

    def test_preview_and_clean_domain(self):
        old = self.a.read_bytes()
        self.assertIn('Preview',self.cmd('--games',A,B))
        self.assertFalse(self.b.exists())
        self.cmd('--games',A,B,'--apply')
        self.assertEqual(json.loads(self.b.read_text()),maps)
        self.assertEqual(self.a.read_bytes(),old)
        self.assertIn('identical',self.cmd('--games',A,B,'--apply'))

    def test_conflict_requires_both_flags(self):
        before = {P:'Y=X','account.user':'2'}
        self.write(self.b,before)
        self.cmd('--games',A,B,'--apply',rc=1)
        self.cmd('--games',A,B,'--replace',rc=1)
        self.assertEqual(json.loads(self.b.read_text()),before)
        self.cmd('--games',A,B,'--apply','--replace')
        self.assertEqual(json.loads(self.b.read_text()),{**before,**maps})

    def test_invalid_is_all_or_nothing(self):
        for key,bad in [(P,'B=bogus'),(P,'A=X,B=bogus'),(K,'A=0,B=999'),(K,'A=54'),
                        (K,'A=0\0,invalid'),(K,123),(P,''),(K,'A=0,'*256+'A=0')]:
            with self.subTest(key=key,bad=bad):
                self.write(self.a,{**maps,key:bad})
                self.cmd('--games',A,B,'--apply','--replace',rc=1)
                self.assertFalse(self.b.exists())

    def test_selection_and_refusals(self):
        self.cmd('--games',A,B,'--apply','--keyboard')
        self.assertEqual(json.loads(self.b.read_text()),{K:maps[K]})
        self.cmd('--games',A,B,'--apply','--pad',FORCED='1',rc=1)
        self.cmd('--games',A,A,'--apply',rc=1)
        self.cmd('--games','org.invalid',B,'--apply',rc=1)
        self.write(self.a,{K:maps[K]})
        self.cmd('--games',A,B,'--apply','--pad',rc=1)
        self.assertEqual(json.loads(self.b.read_text()),{K:maps[K]})

    def test_rollback_after_failed_sync(self):
        before = {K:'A=1','account.user':'3'}
        self.write(self.b,before)
        text=self.cmd('--games',A,B,'--apply','--replace',FAIL_FIRST='1',rc=1)
        self.assertIn('restored',text)
        self.assertEqual(json.loads(self.b.read_text()),before)

    def test_profile_restore_and_conflict(self):
        src = dict(engine='nxnative',name='A',title_id=A[-16:],system={'game_env':{'DM_KEYMAP':'A=0','DM_PAD_MAP':'A=B','DM_USER':'1'}})
        dst = dict(engine='nxnative',name='Другая игра',title_id=B[-16:],schema=1,other=[True,2])
        self.write(self.a,src); self.write(self.b,dst)
        self.cmd('--profiles',self.a,self.b,'--apply')
        self.assertEqual(json.loads(self.b.read_text()),{**dst,'system':{'game_env':{'DM_KEYMAP':'A=0','DM_PAD_MAP':'A=B'}}})
        before=self.b.read_bytes()
        src['system']['game_env']['DM_KEYMAP']='A=1'
        self.write(self.a,src)
        self.cmd('--profiles',self.a,self.b,'--apply',rc=1)
        self.assertEqual(self.b.read_bytes(),before)
        self.cmd('--profiles',self.a,self.b,'--apply','--replace','--keyboard')
        self.assertEqual(json.loads(self.b.read_text())['system']['game_env'],{'DM_KEYMAP':'A=1','DM_PAD_MAP':'A=B'})
        before=self.b.read_bytes()
        src['system']['game_env']['DM_PAD_MAP']='A=bogus'
        self.write(self.a,src)
        self.cmd('--profiles',self.a,self.b,'--apply','--replace',rc=1)
        self.assertEqual(self.b.read_bytes(),before)
        link=self.d/'target.json';link.symlink_to(self.b)
        self.cmd('--profiles',self.a,link,'--apply','--replace','--keyboard',rc=1)
        self.assertEqual(self.b.read_bytes(),before)

if __name__ == '__main__': unittest.main(verbosity=2)
