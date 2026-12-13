// Isolated no-window NVN regression. The runner intercepts only known incompatible
// calls immediately at Metal creation sites in the unpatched negative control.
#include "probe96.m"
void *front_metal_layer(void) { return NULL; }
module_t *module_of(const void *p) { (void)p; return NULL; }
module_t *g_mod; int g_nmod;
void svc_thread_dump(void) {}
uint64_t now_ns(void) { return bp_now(); }
static int failed, checks;
#define CHECK(x) do { checks++; if (!(x)) { failed++; fprintf(stderr,"FAIL line %d %s\n",__LINE__,#x); } } while(0)
static void run(int tid, int from, int to, int bad, int pfv) {
    tex_t tx={.magic=MAGIC('T','E','X',0),.serial=88000+tid};
    tx.d=(nvn_texdesc){.target=NVN_TEXTURE_TARGET_2D,.format=from,.width=4,.height=4,.depth=1,.levels=1,.samples=1};
    view_t v={.set_format=1,.format=to};
    MTLTextureDescriptor *d=tex_desc(&tx,1);
    d.storageMode=MTLStorageModeShared;
    d.usage=MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | (pfv ? MTLTextureUsagePixelFormatView : 0);
    id<MTLTexture> base=[g_dev newTextureWithDescriptor:d];
    CHECK(base!=nil);
    if(!base)return;
    serial_put(tx.serial,base);
    uint32_t target=0;
    CHECK(nvn_fmt_to_mtl(to,&target,NULL) && target);
    CHECK(!!(base.usage&MTLTextureUsagePixelFormatView)==pfv);
    const MTLPixelFormat want=(MTLPixelFormat)target;
    mtl_sub_begin();
    MTLPixelFormat predicted=rt_view_fmt_predict(&tx,base,&v,1);
    CHECK(predicted==(bad && !(NEGATIVE && pfv) ? base.pixelFormat : want));
    MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    attach(rp.colorAttachments[0],&tx,&v,1,1);
    CHECK(rp.colorAttachments[0].texture.pixelFormat==(bad?base.pixelFormat:want));
    mtl_reg_tex(tid,&tx,&v);
    os_unfair_lock_lock(&g_rmu); id<MTLTexture> read=tex_by_id(tid); os_unfair_lock_unlock(&g_rmu);
    CHECK(bad?(NEGATIVE ? read!=nil : read==nil):read.pixelFormat==want);
    p_clear_tex c={.tex=&tx,.has_view=1,.view=v,.r={0,0,0,4,4,1},.mask=15,.is_uint=1,.c.u={1,2,3,4}};
    if(bad || to==NVN_FORMAT_RGBA8UI) clear_tex(&c);
    CHECK(mtl_wait(mtl_sub_commit(),5000000000ull));
    CHECK(!mtl_last_commit_error());
    mtl_reg_tex(tid,NULL,NULL);
}
int main(void){ @autoreleasepool {
    mtl_init();
    run(401,NVN_FORMAT_RGBA16UI,NVN_FORMAT_RGBA8,1,1);
    run(402,NVN_FORMAT_RGBA8,NVN_FORMAT_RGBA16UI,1,1);
    run(403,NVN_FORMAT_RGBA16UI,NVN_FORMAT_RGBA8,1,0);
    run(404,NVN_FORMAT_RGBA8,NVN_FORMAT_RGBA8UI,0,1);
    run(405,NVN_FORMAT_RGBA8,NVN_FORMAT_RGBA8_SRGB,0,0);
#if NEGATIVE
    CHECK(caught[0]==2 && caught[1]==3 && caught[2]==3);
    printf("invalid requests intercepted before Metal RT=%d sampled=%d clear=%d\n",caught[0],caught[1],caught[2]);
#else
    CHECK(!nt_view_size_mismatch(MTLPixelFormatDepth32Float_Stencil8,MTLPixelFormatX32_Stencil8));
    CHECK(!nt_view_size_mismatch(MTLPixelFormatBC1_RGBA,MTLPixelFormatRGBA16Uint));
    CHECK(!nt_view_size_mismatch(MTLPixelFormatRGBA8Unorm,MTLPixelFormatRGBA8Unorm_sRGB));
#endif
    printf("t_view96 negative=%d %d checks, %d failed\n",NEGATIVE,checks,failed);
    return failed!=0;
} }
