"""python3 -IB test_unity_memory.py TREE [dependency-tree]. Only synthetic data in memory."""
import gc, hashlib, importlib.util, lzma, struct, sys, tracemalloc
from pathlib import Path
src=Path(sys.argv[1]).resolve()
source=src if src.is_file() else src/'dm/gfx/tools/unityfs.py'
deps=Path(sys.argv[2]).resolve() if len(sys.argv)>2 else src
sys.path[:0]=[str(source.parent),str(deps/'dm/tools')]
import unityfs as u
assert Path(u.__file__).resolve()==source
pack=struct.pack

def legacy(d):
    # Previous materializing algorithm. Separate assertions use fixture bytes, not this decoder.
    _,_,cs,us,flags,p=u._bundle_header(d)
    if flags&128: raw=d[-cs:]
    else: raw=d[p:p+cs]; p+=cs
    info=u._decomp(raw,us,flags&63)
    count=struct.unpack_from('>i',info,16)[0]
    blocks=[struct.unpack_from('>IIH',info,20+10*i) for i in range(count)]
    q=20+10*count
    n=struct.unpack_from('>i',info,q)[0]; q+=4
    nodes=[]
    for _ in range(n):
        pos,size,_=struct.unpack_from('>qqI',info,q)
        name,q=u._cstr(info,q+20)
        nodes.append((pos,size,name))
    if flags&512: p=(p+15)&~15
    allbytes=bytearray()
    for size,compressed,kind in blocks:
        allbytes+=u._decomp(d[p:p+compressed],size,kind&63); p+=compressed
    return [(name,bytes(allbytes[pos:pos+n])) for pos,n,name in nodes]

def encode(b,k):
    if k==0:return b
    if k==1:return b'\x5d'+pack('<I',65536)+lzma.compress(b,format=lzma.FORMAT_RAW,
                  filters=[dict(id=lzma.FILTER_LZMA1,dict_size=65536,lc=3,lp=0,pb=2)])
    import lz4.block
    return lz4.block.compress(b,store_size=False)

def make(blocks,nodes,fmt=7,tail=False,pad=False,meta=0):
    desc=bytearray(16)+pack('>i',len(blocks))
    pieces=[]
    for data,kind in blocks:
        b=encode(data,kind); pieces.append(b)
        desc+=pack('>IIH',len(data),len(b),kind)
    desc+=pack('>i',len(nodes))
    for off,n,name in nodes: desc+=pack('>qqI',off,n,0)+name.encode()+b'\0'
    info=encode(bytes(desc),meta)
    start=b'UnityFS\0'+pack('>I',fmt)+b'5.x.x\0test\0'
    head=bytearray(start)+pack('>qIII',0,len(info),len(desc),64|128*tail|512*pad|meta)
    if fmt>=7:head+=bytes(-len(head)%16)
    if not tail:head+=info
    if pad:head+=bytes(-len(head)%16)
    end=info if tail else b''
    struct.pack_into('>q',head,len(start),len(head)+sum(map(len,pieces))+len(end))
    return b''.join([head,*pieces,end])

def serialized(ver,n):
    b=bytearray(n)
    if ver<22:struct.pack_into('>IIII',b,0,12,n,ver,40)
    else:
        struct.pack_into('>I',b,8,ver)
        struct.pack_into('>Iqq',b,20,16,n,48)
    b[16]=ver&1
    return bytes(b)

def small():
    a,b=serialized(17,77),serialized(22,112)
    body=b'abc'+a+b'xyz'+b+bytes(range(120))
    nodes=[(83,112,'high'),(3,77,'low'),(10,166,'overlap'),(40,0,'zero'),(3,77,'low'),
           (len(body),0,'end'),(0,len(body),'all'),(83,111,'short'),(195,120,'хвост')]
    expected=[(k,body[p:p+n]) for p,n,k in nodes]
    only=[('high',b),('low',a),('low',a)]
    points=[0,24,40,40,88,123,195,len(body)]
    kinds=[0,1]
    if importlib.util.find_spec('lz4') is not None:kinds.extend([2,3])
    else:print('LZ4 unavailable, real LZMA enabled')
    count=0
    for fmt in (6,7,8):
        for kind in kinds:
            for tail,pad in [(False,False),(False,True),(True,True)]:
                blocks=[(body[l:r],kind if i in (0,3,4) else 0) for i,(l,r) in enumerate(zip(points,points[1:]))]
                data=make(blocks,nodes,fmt,tail,pad,kind)
                got=list(u.iter_bundle_files(data))
                assert got==legacy(data)==u.bundle_files(data)==expected
                assert all(isinstance(x,bytes) for _,x in got)
                assert list(u.iter_bundle_files(data,serialized_only=True))==only==[x for x in expected if u.is_serialized(x[1])]
                count+=1
    assert list(u.iter_bundle_files(make([],[(0,0,'empty')])))==[('empty',b'')]
    for invalid in [make([(a,0)],[(1,len(a),'outside')]),make([(a,0)],[(0,len(a),'short')])[:-1]]:
        try:list(u.iter_bundle_files(invalid))
        except ValueError:pass
        else:raise AssertionError('missing failure for incomplete data')
    print('PASS',count,'variants: cross-block headers, overlap, empty/duplicate, unsorted, serialized v17/v22; invalid nodes/blocks rejected')

def measured(label,fn,data):
    gc.collect(); tracemalloc.start()
    digest=hashlib.sha256(); n=0
    for name,value in fn(data):
        digest.update(name.encode()); digest.update(value); n+=1
    peak=tracemalloc.get_traced_memory()[1];tracemalloc.stop()
    print(label,'nodes',n,'peak bytes',peak,'sha256',digest.hexdigest()[:16])
    return n,digest.digest(),peak

def memory():
    block=256*1024
    blocks=[(bytes([i])*block,0) for i in range(64)]
    blocks[32]=(serialized(22,block),0)
    data=make(blocks,[(block*i,block,str(i)) for i in range(64)])
    del blocks
    old=measured('previous',legacy,data)
    stream=measured('iterator',u.iter_bundle_files,data)
    filtered=measured('serialized_only',lambda d:u.iter_bundle_files(d,serialized_only=True),data)
    assert old[:2]==stream[:2] and stream[0]==64 and filtered[0]==1
    assert filtered[1]==hashlib.sha256(b'32'+serialized(22,block)).digest()
    assert max(stream[2],filtered[2]) < old[2] // 2, 'whole bundle retained'
if __name__=='__main__':small(); memory()
