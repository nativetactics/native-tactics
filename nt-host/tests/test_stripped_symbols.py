"""Synthetic MOD0. python3 -IB test_stripped_symbols.py TREE [--trial]; no host start."""
import argparse, json, os, struct, subprocess, tempfile
from pathlib import Path
p=argparse.ArgumentParser()
p.add_argument('tree',type=Path)
p.add_argument('--trial',action='store_true')
o=p.parse_args()
here=Path(__file__).resolve().parent
def read(name,filename):
    src=(o.tree/filename).read_text()
    if o.trial:
        manifest=json.loads((here.parent/'patches'/('99zzz_'+name+'.json')).read_text())
        assert filename==manifest['file']
        for c in manifest['replacements']:
            assert src.count(c['old'])==1
            src=src.replace(c['old'],c['new'])
    return src
py=read('nso_symbols','dm/tools/nso_syms.py')
ns={'__name__':'testing'}
exec(compile(py,'nso_syms.py','exec'),ns)
c=read('loader_symbols','dm/host/loader.c')
h=(o.tree/'dm/host/dm.h').read_text()
def part(s,a,b):
    pos=s.index(a)
    return s[pos:s.index(b,pos)]
# Run patched native parser only. Do not execute undefined pointer arithmetic in original.
has_native='static void require_symbol_free_relocations(' in c
native='''#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define die(...) do { fprintf(stderr, __VA_ARGS__); return_failed(); } while(0)
_Noreturn static void return_failed(void) {exit(42);}
'''+part(h,'typedef struct { uint32_t st_name;', '// Run-time state')+'''
typedef struct {
  const char *name; uint8_t *base; const char *strtab; const Elf64_Sym *symtab;
  const Elf64_Dyn *dyn; uint64_t key_page_off,guest_size,init,fini,init_array,init_arraysz;
  unsigned nsym,symh_mask; uint32_t *symh;
  int is_arm32; uint64_t size; const Elf32_Dyn *dyn32; const Elf32_Sym *symtab32;
} module_t;
'''+part(c,'static void build_symhash(module_t *m);','static const Elf64_Sym *module_find_sym(')+part(c,'typedef struct { const Elf64_Rela *tab[2];','static uint32_t loaded_sym32(')+part(c,'static void require_symbol_free_relocations(const module_t *m) {','static void relocate(module_t *m) {')+'''
int main(void) {
  uint64_t file[256]; if (fread(file,1,sizeof file,stdin)!=sizeof file) return 1;
  module_t m={.name="fixture",.base=(uint8_t*)file,.key_page_off=sizeof file};
  parse_dynamic(&m);
  printf("%u %u",m.nsym,!!module_sym_linear(&m,"prova"));
  free(m.symh);
}
'''
def image(*tags,info=0):
    a=bytearray(2048)
    struct.pack_into('<I',a,4,0x40)
    struct.pack_into('<4si',a,0x40,b'MOD0',0x10)
    for i,tag in enumerate(tags): struct.pack_into('<qQ',a,0x50+16*i,*tag)
    struct.pack_into('<QQq',a,0x200,0x600,info,8)
    struct.pack_into('<IBBHQQ',a,0x300+24,1,16,0,1,0x500,8)
    a[0x330:0x337]=b'\0prova\0'
    return bytes(a)
sym=(6,0x300);strings=(5,0x330);regular=((7,0x200),(8,24));plt=((23,0x200),(2,24))
cases=[('standard',image(sym,strings),[('prova',True,1)]),
       ('empty',image(),[]),('strtab only',image(strings),[]),
       ('RELA relative',image(*regular,info=1027),[]),
       ('RELR',image((36,0x200),(35,8)),[]),
       ('import',image(*regular,info=1<<32|1025),None),
       ('jump slot',image(*plt,info=2<<32|1026),None),
       ('missing strings',image(sym),None)]
bad=0
with tempfile.TemporaryDirectory(prefix="nt-test-") as d:
    if has_native:
        subprocess.run(['clang','-x','c','-std=c11','-Wall','-Werror','-','-o','run'],input=native,text=True,
                       cwd=d,env=dict(os.environ,TMPDIR=d+'/',CLANG_MODULE_CACHE_PATH=d+'/modules'),check=True)
    for name,data,expected in cases:
        try: answer=ns['dynsyms'](data)
        except ValueError as e: answer=None if 'DT_' in str(e) else str(e)
        except KeyError as e: answer='KeyError '+str(e)
        pyok=answer==expected
        ok=True
        if has_native:
            r=subprocess.run(['./run'],cwd=d,input=data,capture_output=True,timeout=4)
            ok=((r.returncode==42 and b'DT_' in r.stderr) if expected is None else
                (r.returncode==0 and r.stdout==(b'2 1' if expected else b'0 0')))
        print(name,'python',('PASS' if pyok else answer),'C','SKIP' if not has_native else ('PASS' if ok else 'FAIL'))
        bad+=int(not pyok or not ok)
raise SystemExit(bad)
