// From a patched tree with N=dm/gfx/nvn, compile this file with
// clang -O2 -Wall -Werror -fobjc-arc -fsanitize=address,undefined -I"$N" -I"$N/include" -framework Metal -framework Foundation test_nvn_clear32.m -o clear32
// Run ./clear32 dm/gfx/msl/clear.metal. The CPU checks run even on hosts without Metal.
#import <Metal/Metal.h>
#include <math.h>
#include <stdio.h>
#include "nvn_obj.h"
#include "nvn_pso_ds.h"

_Static_assert(sizeof(p_clear_color) == 24, "captured NVN clear record payload");
static unsigned checks, failures;
#define CHECK(x) do { ++checks; if (!(x)) { ++failures; fprintf(stderr, "line %d: %s\n", __LINE__, #x); } } while (0)
static const uint32_t bits[] = {
    0, 1, 16777217, (uint32_t)-16777217, INT32_MAX, 0x80000000u, 0x80000001u,
    0x7f800001u, 0xffffff00u, 0xfffffffeu, UINT32_MAX
};

static MTLClearColor load_value(const p_clear_color *c) {
    return MTLClearColorMake(nt_cc_value(c, 0), nt_cc_value(c, 1), nt_cc_value(c, 2), nt_cc_value(c, 3));
}
static void check_cpu(void) {
    for (int kind = 1; kind <= 2; ++kind) {
        const MTLPixelFormat fmt = kind == 1 ? MTLPixelFormatR32Uint : MTLPixelFormatR32Sint;
        CHECK(pso_color_int_kind(fmt) == kind);
        for (size_t i = 0; i < sizeof bits / sizeof *bits; ++i) {
            uint32_t src[] = {bits[i], ~bits[i], 0x80000000u, 0x01000001u};
            uint32_t words[4];
            p_clear_color c;
            nt_cc_record(&c, 3, 15, kind == 1 ? NT_CC_UINT : NT_CC_SINT, src);
            CHECK(c.index == 3 && (c.mask & 15) == 15);
            CHECK(!memcmp(c.rgba, src, sizeof src));
            MTLClearColor color = load_value(&c);
            const double values[] = {color.red, color.green, color.blue, color.alpha};
            for (int j = 0; j < 4; ++j)
                CHECK(values[j] == (kind == 1 ? (double)src[j] : (double)(int32_t)src[j]));
            nt_cc_record(&c, 3, 1, kind == 1 ? NT_CC_UINT : NT_CC_SINT, src);
            nt_cc_words(&c, pso_color_int_kind(fmt), words);
            CHECK((c.mask & 15) == 1 && !memcmp(words, src, sizeof src));
        }
    }
    // Untagged captures, float bit patterns, saturating cross-type conversion, normalized targets.
    p_clear_color c = {0, 15, {-0.f, 1.25f, INFINITY, NAN}};
    uint32_t words[4];
    nt_cc_words(&c, pso_color_int_kind(MTLPixelFormatRGBA8Unorm), words);
    CHECK(!memcmp(c.rgba, words, sizeof words));
    nt_cc_words(&c, 2, words);
    CHECK(!words[0] && words[1] == 1 && words[2] == INT32_MAX && words[3] == 0);
    uint32_t src[] = {0x80000000u, 0xffffffffu, 3, 4};
    nt_cc_record(&c, 0, 15, NT_CC_SINT, src);
    CHECK(nt_cc_value(&c, 0) == INT32_MIN); // The scissored zero fast path must not see -0.f.
    nt_cc_words(&c, 1, words);
    CHECK(!words[0] && !words[1] && words[2] == 3);
    nt_cc_record(&c, 0, 15, NT_CC_UINT, src);
    nt_cc_words(&c, 2, words);
    CHECK(words[0] == INT32_MAX && words[1] == INT32_MAX && words[2] == 3);
    nt_cc_words(&c, 0, words);
    float v[4]; memcpy(v, words, sizeof v);
    CHECK(v[0] == (float)src[0] && v[2] == 3.f);
}

// Exercise the Metal load action and the existing clear.metal fragment outputs on a real device.
// First fill every pixel. A red-only draw then changes just two pixels under the scissor.
static void check_gpu(id<MTLDevice> dev, id<MTLLibrary> lib, int kind) {
    MTLPixelFormat fmt = kind == 1 ? MTLPixelFormatR32Uint : MTLPixelFormatR32Sint;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:4 height:2 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
    id<MTLBuffer> out = [dev newBufferWithLength:512 options:MTLResourceStorageModeShared];
    id<MTLCommandQueue> queue = [dev newCommandQueue];
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"clr_vs"];
    pd.fragmentFunction = [lib newFunctionWithName:kind == 1 ? @"clr_fs_0_uint" : @"clr_fs_0_int"];
    pd.colorAttachments[0].pixelFormat = fmt;
    pd.colorAttachments[0].writeMask = MTLColorWriteMaskRed;
    NSError *err = nil;
    id<MTLRenderPipelineState> ps = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!tex || !out || !queue || !ps) { CHECK(0); NSLog(@"fixture setup failed %@", err); return; }
    for (size_t i = 0; i < sizeof bits / sizeof *bits; ++i) {
        p_clear_color c;
        int tag = kind == 1 ? NT_CC_UINT : NT_CC_SINT;
        uint32_t a[] = {bits[i], 0, 0, 0}, b[] = {bits[(i+1) % (sizeof bits / sizeof *bits)], 0, 0, 0};
        nt_cc_record(&c, 0, 15, tag, a);
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = tex;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = load_value(&c);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
        nt_cc_record(&c, 0, 1, tag, b);
        uint32_t words[4]; nt_cc_words(&c, pso_color_int_kind(fmt), words);
        float z = 0;
        [enc setRenderPipelineState:ps];
        [enc setScissorRect:(MTLScissorRect){1,0,2,1}];
        [enc setVertexBytes:&z length:sizeof z atIndex:0];
        [enc setFragmentBytes:words length:sizeof words atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
            sourceSize:MTLSizeMake(4,2,1) toBuffer:out destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:512];
        [blit endEncoding]; [cb commit]; [cb waitUntilCompleted];
        CHECK(cb.status == MTLCommandBufferStatusCompleted);
        for (int y=0; y<2; ++y) for (int x=0; x<4; ++x)
            CHECK(((uint32_t *)out.contents)[y*64+x] == (y==0 && (x==1 || x==2) ? b[0] : a[0]));
    }
}
int main(int argc, char **argv) {
    @autoreleasepool {
        check_cpu();
        printf("CPU clear values: %u checks, %u failed\n", checks, failures);
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) { puts("SKIP GPU readback: no Metal device"); return failures != 0; }
        if (argc != 2) { fprintf(stderr, "pass dm/gfx/msl/clear.metal\n"); return 2; }
        NSError *err = nil;
        NSString *source = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]
                                                    encoding:NSUTF8StringEncoding error:&err];
        id<MTLLibrary> lib = source ? [dev newLibraryWithSource:source options:nil error:&err] : nil;
        if (!lib) { NSLog(@"clear.metal unavailable %@", err); return 1; }
        check_gpu(dev, lib, 1); check_gpu(dev, lib, 2);
        printf("CPU and GPU combined: %u checks, %u failed\n", checks, failures);
        return failures != 0;
    }
}
