/* Native Tactics M6b: opt-in LAN remote host (stage 5). Never log the 6-digit pairing code. */
#ifndef NT_REMOTE_H
#define NT_REMOTE_H

#include "nt_remote_wire.h"
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#if defined(NT_M6B_UNIT_TEST)
static _Atomic int srVideoActive;
/* Unit-test mock of Remote P2 input + overlay gate (mirrors production edge semantics). */
static int srUT_paired;
static int srUT_blocked;
static uint64_t srUT_buttons;
static int32_t srUT_axes[4];
static uint64_t srUT_ignore;
static int srUT_ignoreAxis[4];
static int srUT_physical_p2; /* g_front_players bit1 stand-in */
static int srUT_remote_registered;
static uint64_t srUT_applied_buttons;
static int32_t srUT_applied_axes[4];
static inline void runtime_remote_overlay_block(int on) {
    on = on ? 1 : 0;
    if (srUT_blocked == on)
        return;
    srUT_blocked = on;
    if (!on) {
        srUT_ignore = srUT_buttons;
        for (int i = 0; i < 4; i++)
            srUT_ignoreAxis[i] = abs(srUT_axes[i]) > 4000;
    }
}
static inline int runtime_remote_p2_snapshot(uint64_t *buttons, int32_t axes[4], uint64_t *epoch) {
    if (epoch)
        *epoch = 0;
    if (!srUT_paired)
        return 0;
    srUT_ignore &= srUT_buttons;
    if (buttons)
        *buttons = srUT_blocked ? 0 : (srUT_buttons & ~srUT_ignore);
    for (int i = 0; i < 4; i++) {
        if (abs(srUT_axes[i]) < 4000)
            srUT_ignoreAxis[i] = 0;
        if (axes)
            axes[i] = (srUT_blocked || srUT_ignoreAxis[i]) ? 0 : srUT_axes[i];
    }
    return 1;
}
static inline int nt_remote_p2_connected(void) {
    return srUT_paired;
}
static inline int dm_pad_p2_physical_ut(void) {
    return srUT_physical_p2;
}
static inline int dm_pad_p2_reported_ut(void) {
    if (srUT_physical_p2)
        return 1;
    return srUT_remote_registered || srUT_paired;
}
/* Same edge + physical/remote rules as front_mac nt_remote_p2_poll (R72: zero HID on overlay). */
static inline void nt_remote_p2_poll_ut(int overlay_open) {
    static int last_block = -1;
    int blocked = overlay_open ? 1 : 0;
    if (blocked != last_block) {
        runtime_remote_overlay_block(blocked);
        last_block = blocked;
    }
    if (blocked) {
        /* R72: drop already-published Remote P2 HID immediately; keep physical P2 intact. */
        if (!dm_pad_p2_physical_ut()) {
            srUT_applied_buttons = 0;
            memset(srUT_applied_axes, 0, sizeof srUT_applied_axes);
        }
        return;
    }
    if (dm_pad_p2_physical_ut()) {
        srUT_remote_registered = 0;
        return;
    }
    uint64_t b = 0;
    int32_t ax[4] = {0, 0, 0, 0};
    if (!runtime_remote_p2_snapshot(&b, ax, NULL)) {
        srUT_remote_registered = 0;
        srUT_applied_buttons = 0;
        memset(srUT_applied_axes, 0, sizeof srUT_applied_axes);
        return;
    }
    srUT_remote_registered = 1;
    srUT_applied_buttons = b;
    memcpy(srUT_applied_axes, ax, sizeof ax);
}
#if defined(__OBJC__)
static inline void nt_remote_submit_texture_active(id tex, id q, id rxEv, uint64_t rxVal, id extEv,
                                                  uint64_t extVal, id snapEv, uint64_t snapVal) {
    (void)tex;
    (void)q;
    (void)rxEv;
    (void)rxVal;
    (void)extEv;
    (void)extVal;
    (void)snapEv;
    (void)snapVal;
}
static inline void nt_remote_submit_texture(id tex) {
    if (!atomic_load(&srVideoActive))
        return;
    nt_remote_submit_texture_active(tex, nil, nil, 0, nil, 0, nil, 0);
}
#endif
#else
extern _Atomic int srVideoActive;
#if defined(__OBJC__)
/* q = host present classic queue (g_q); rx/ext/snap shared events order capture after g_q4 producer work. */
void nt_remote_submit_texture_active(id tex, id q, id rxEv, uint64_t rxVal, id extEv, uint64_t extVal, id snapEv, uint64_t snapVal);
#endif
#endif

#ifndef NT_M6B_UNIT_TEST
#if defined(__OBJC__)

#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <Network/Network.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <VideoToolbox/VideoToolbox.h>

static NSString *nt_remote_ov_title(void) {
    NSString *exe =
        [[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject ?: @""].URLByResolvingSymlinksInPath path];
    NSRange r = [exe rangeOfString:@".app/" options:NSBackwardsSearch];
    if (r.location != NSNotFound) {
        NSString *app = [exe substringToIndex:r.location + 4];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]];
        NSString *n = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
        if ([n isKindOfClass:NSString.class] && n.length)
            return n;
        return app.lastPathComponent.stringByDeletingPathExtension;
    }
    return @"Native Tactics";
}
static uint64_t sr_now(void) {
    return (uint64_t)(NSProcessInfo.processInfo.systemUptime * 1000000.0);
}
uint64_t runtime_remote_now_us(void) {
    return sr_now();
}
static pthread_mutex_t srInputLock = PTHREAD_MUTEX_INITIALIZER;
static uint64_t srInputEpoch;
static uint64_t srButtons;
static int32_t srAxes[4];
static int srPaired, srBlocked;
static uint64_t srIgnore;
static int srIgnoreAxis[4];
void runtime_remote_overlay_block(int on) {
    /* Edge-triggered: re-arming ignore masks on every poll would zero held buttons/axes. */
    on = on ? 1 : 0;
    pthread_mutex_lock(&srInputLock);
    if (srBlocked == on) {
        pthread_mutex_unlock(&srInputLock);
        return;
    }
    srBlocked = on;
    if (!on) {
        srIgnore = srButtons;
        for (int i = 0; i < 4; i++)
            srIgnoreAxis[i] = abs(srAxes[i]) > 4000;
    }
    pthread_mutex_unlock(&srInputLock);
}
int nt_remote_p2_connected(void) {
    pthread_mutex_lock(&srInputLock);
    int c = srPaired;
    pthread_mutex_unlock(&srInputLock);
    return c;
}
int runtime_remote_p2_snapshot(uint64_t *buttons, int32_t axes[4], uint64_t *epoch) {
    pthread_mutex_lock(&srInputLock);
    int c = srPaired;
    if (epoch)
        *epoch = srInputEpoch;
    srIgnore &= srButtons;
    *buttons = srBlocked ? 0 : srButtons & ~srIgnore;
    for (int i = 0; i < 4; i++) {
        if (abs(srAxes[i]) < 4000)
            srIgnoreAxis[i] = 0;
        axes[i] = (srBlocked || srIgnoreAxis[i]) ? 0 : srAxes[i];
    }
    pthread_mutex_unlock(&srInputLock);
    return c;
}
int runtime_remote_p2_read(uint64_t *b, int32_t a[4]) {
    return runtime_remote_p2_snapshot(b, a, NULL);
}
uint64_t runtime_remote_epoch(void) {
    pthread_mutex_lock(&srInputLock);
    uint64_t e = srInputEpoch;
    pthread_mutex_unlock(&srInputLock);
    return e;
}
static void sr_input_reset(int paired) {
    pthread_mutex_lock(&srInputLock);
    srInputEpoch++;
    srPaired = paired;
    srButtons = srIgnore = 0;
    memset(srAxes, 0, sizeof srAxes);
    memset(srIgnoreAxis, 0, sizeof srIgnoreAxis);
    pthread_mutex_unlock(&srInputLock);
}
@interface SRCapture : NSObject
@property CVPixelBufferRef pixel;
@property CVMetalTextureRef cvtexture;
@property id<MTLTexture> texture;
@property uint64_t session;
@end
@implementation SRCapture
- (void)dealloc {
    if (_cvtexture)
        CFRelease(_cvtexture);
    if (_pixel)
        CVPixelBufferRelease(_pixel);
}
@end
@interface NTRemote : NSObject
@property dispatch_queue_t queue;
@property nw_listener_t listener;
@property nw_connection_t peer;
@property dispatch_source_t timer, stopSignal;
@property NSString *code, *guest, *codeFile;
@property NSData *hn, *ownPub, *peerPub, *roundNonce, *peerCommit;
@property NSMutableData *transcript;
@property SecKeyRef ephemeral;
@property unsigned round, phase;
@property NSUInteger pendingControl, encodeOutstanding;
@property NSMutableSet<NSNumber *> *sends;
@property uint64_t sendID, pingToken, pingDeadline, lastInput, lastPeerPing, controlWindow;
@property unsigned controlCount;
- (BOOL)budget:(NSUInteger)n video:(BOOL)video;
- (BOOL)rotateCode;
- (BOOL)hasValidCode;
- (void)beginRound;
@property NSMutableData *incoming;
@property uint16_t port;
@property int failures;
@property BOOL paired, forceKey, locked, guestAudio;
@property uint64_t tx, rx, frames, bytes, inputs, started, lastStats, lastBytes, lastFrames, lastCapture;
@property double rtt, fps, kbps;
@property NSUInteger pendingBytes, maxPendingBytes;
@property VTCompressionSessionRef encoder;
@property VTPixelTransferSessionRef transfer;
@property CVPixelBufferPoolRef encodePool;
@property CVMetalTextureCacheRef cache;
@property SRCapture *capture;
@property NSLock *captureLock;
@property id<MTLRenderPipelineState> rgbaToBgraPSO;
@property id<MTLSamplerState> captureSampler;
@property BOOL captureBusy, configuring;
@property NSUInteger requestedW, requestedH;
@property uint64_t generation;
- (void)start;
- (void)stop;
- (void)drop:(NSString *)reason;
- (void)receive:(nw_connection_t)c;
- (void)message:(NSData *)data;
- (void)send:(NSData *)data;
- (void)secure:(uint8_t)type data:(NSData *)data;
- (void)encode:(CVPixelBufferRef)pixel;
@end
static const char srQueueKey;
static NTRemote *srHost;
static dispatch_once_t srOnce;
_Atomic int srVideoActive = 0;
static _Atomic uint64_t srSession;
static _Atomic uint64_t srAudioEpoch;
static uint8_t srKeys[128];
#define SR_SEND_BUDGET (1024u * 1024u)
#define SR_CONTROL_RESERVE (64u * 1024u)
static BOOL sr_code_random(uint32_t *value) {
    return SecRandomCopyBytes(kSecRandomDefault, sizeof *value, (uint8_t *)value) == errSecSuccess;
}
static NTRemote *sr_host(void) {
    dispatch_once(&srOnce, ^{
        srHost = [NTRemote new];
        srHost.queue = dispatch_queue_create("nativetactics.remote", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(srHost.queue, &srQueueKey, (void *)&srQueueKey, NULL);
        srHost.captureLock = [NSLock new];
    });
    return srHost;
}
static void sr_install_exit(void);
static void sr_encoded(void *ref, void *frame, OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample);
static void sr_encoded(void *ref, void *frame, OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
    (void)flags;
    uint64_t generation = frame ? *(uint64_t *)frame : 0;
    free(frame);
    NTRemote *h = (__bridge NTRemote *)ref;
    if (sample)
        CFRetain(sample);
    dispatch_async(h.queue, ^{
        if (h.generation == generation && h.encodeOutstanding)
            h.encodeOutstanding--;
        if (status || !sample || !CMSampleBufferDataIsReady(sample) || !h.paired || h.generation != generation) {
            if (sample)
                CFRelease(sample);
            return;
        }
        CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sample);
        const uint8_t *sps = NULL, *pps = NULL;
        size_t sn = 0, pn = 0, count = 0;
        int nl = 0;
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, 0, &sps, &sn, &count, &nl);
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, 1, &pps, &pn, &count, &nl);
        CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
        size_t len = CMBlockBufferGetDataLength(block);
        if (!sps || !pps || sn > 65535 || pn > 65535 || len > SR_MAX - 128 - sn - pn || nl != 4) {
            CFRelease(sample);
            return;
        }
        if (![h budget:12 + sn + pn + len + 46 video:YES]) {
            h.forceKey = YES;
            CFRelease(sample);
            return;
        }
        NSMutableData *d = [NSMutableData dataWithLength:12 + sn + pn + len];
        uint8_t *p = d.mutableBytes;
        sr_put64(p, (uint64_t)(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)) * 1000000));
        p[8] = sn >> 8;
        p[9] = sn;
        p[10] = pn >> 8;
        p[11] = pn;
        memcpy(p + 12, sps, sn);
        memcpy(p + 12 + sn, pps, pn);
        CMBlockBufferCopyDataBytes(block, 0, len, p + 12 + sn + pn);
        [h secure:17 data:d];
        if (h.paired)
            h.frames++;
        CFRelease(sample);
    });
}
@implementation NTRemote
- (NSData *)framed:(NSData *)d {
    uint32_t n = htonl((uint32_t)d.length);
    NSMutableData *f = [NSMutableData dataWithBytes:&n length:4];
    [f appendData:d];
    return f;
}
- (void)beginRound {
    if (![self hasValidCode]) {
        [self stop];
        return;
    }
    uint8_t nonce[32], c[34] = { 6, self.round };
    if (SecRandomCopyBytes(kSecRandomDefault, 32, nonce)) {
        [self drop:@"random failed"];
        return;
    }
    self.roundNonce = [NSData dataWithBytes:nonce length:32];
    sr_commit(nonce, self.ownPub.bytes, self.peerPub.bytes, (self.code.intValue >> self.round) & 1, self.round, 1, c + 2);
    NSData *d = [NSData dataWithBytes:c length:34];
    [self.transcript appendData:[self framed:d]];
    self.phase = 1;
    [self send:d];
}
- (BOOL)budget:(NSUInteger)n video:(BOOL)video {
    if (!self.peer)
        return NO;
    if (n > SR_SEND_BUDGET || self.pendingBytes > SR_SEND_BUDGET - n ||
        (video && (n > SR_SEND_BUDGET - SR_CONTROL_RESERVE || self.pendingBytes > SR_SEND_BUDGET - SR_CONTROL_RESERVE - n)) ||
        (!video && (n > SR_CONTROL_RESERVE || self.pendingControl > SR_CONTROL_RESERVE - n))) {
        if (!video)
            [self drop:@"control send budget"];
        return NO;
    }
    return YES;
}
- (void)queueBody:(NSData *)data video:(BOOL)video {
    nw_connection_t c = self.peer;
    if (!c)
        return;
    NSUInteger length = data.length + 4;
    uint64_t generation = self.generation, token = ++self.sendID;
    uint32_t n = htonl((uint32_t)data.length);
    NSMutableData *d = [NSMutableData dataWithBytes:&n length:4];
    [d appendData:data];
    self.pendingBytes += length;
    self.maxPendingBytes = MAX(self.maxPendingBytes, self.pendingBytes);
    if (!video)
        self.pendingControl += length;
    self.bytes += length;
    [self.sends addObject:@(token)];
    dispatch_data_t dd = dispatch_data_create(d.bytes, d.length, self.queue, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    nw_connection_send(c, dd, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t e) {
        if (self.generation != generation || self.peer != c)
            return;
        [self.sends removeObject:@(token)];
        self.pendingBytes -= length;
        if (!video)
            self.pendingControl -= length;
        if (e)
            [self drop:@"send failed"];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), self.queue, ^{
        if (self.generation == generation && self.peer == c && [self.sends containsObject:@(token)])
            [self drop:@"send deadline"];
    });
}
- (void)send:(NSData *)data {
    if ([self budget:data.length + 4 video:NO])
        [self queueBody:data video:NO];
}
- (void)secure:(uint8_t)type data:(NSData *)data {
    if (!self.paired || (type == 22 && !self.guestAudio))
        return;
    BOOL media = (type == 17 || type == 22);
    if (![self budget:data.length + 46 video:media]) {
        if (type == 17)
            self.forceKey = YES;
        return;
    }
    NSMutableData *plain = [NSMutableData dataWithBytes:&type length:1];
    [plain appendData:data];
    NSMutableData *sealed = [NSMutableData dataWithLength:plain.length + 41];
    size_t nn = sr_seal(srKeys, self.tx + 1, plain.bytes, plain.length, sealed.mutableBytes);
    if (!nn) {
        [self drop:@"message cap"];
        return;
    }
    self.tx++;
    [self queueBody:sealed video:media];
}
- (BOOL)hasValidCode {
    if (self.code.length != 6)
        return NO;
    for (NSUInteger i = 0; i < 6; i++) {
        unichar c = [self.code characterAtIndex:i];
        if (c < '0' || c > '9')
            return NO;
    }
    return YES;
}
- (BOOL)rotateCode {
    uint32_t v = 0;
    do {
        if (!sr_code_random(&v)) {
            [self stop];
            return NO;
        }
    } while (v >= 4294000000u);
    self.code = [NSString stringWithFormat:@"%06u", v % 1000000];
    if (self.codeFile) {
        unlink(self.codeFile.fileSystemRepresentation);
        self.codeFile = nil;
    }
    const char *file = getenv("STM_REMOTE_TEST_CODE_FILE");
    if (file && *file) {
        int fd = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
        if (fd >= 0) {
            fchmod(fd, 0600);
            if (write(fd, self.code.UTF8String, 6) == 6)
                self.codeFile = @(file);
            else
                unlink(file);
            close(fd);
        } else
            fprintf(stderr, "[nt-remote] test code file unavailable\n");
    }
    return YES;
}
- (void)drop:(NSString *)reason {
    BOOL hadPeer = self.peer != nil, failed = hadPeer && !self.paired && ![reason isEqualToString:@"stop"];
    if (hadPeer) {
        fprintf(stderr, "[nt-remote] disconnected %s\n", reason.UTF8String);
        nw_connection_cancel(self.peer);
        self.peer = nil;
    }
    self.paired = NO;
    self.guestAudio = NO;
    atomic_store(&srAudioEpoch, 0);
    atomic_store(&srVideoActive, 0);
    self.generation++;
    atomic_fetch_add(&srSession, 1);
    sr_input_reset(0);
    self.incoming = nil;
    self.guest = nil;
    self.tx = self.rx = 0;
    self.pendingBytes = self.pendingControl = self.encodeOutstanding = 0;
    self.sends = nil;
    self.pingToken = 0;
    memset(srKeys, 0, sizeof srKeys);
    if (self.ephemeral) {
        CFRelease(self.ephemeral);
        self.ephemeral = NULL;
    }
    self.ownPub = self.peerPub = self.roundNonce = self.peerCommit = nil;
    self.transcript = nil;
    self.phase = self.round = 0;
    if (self.encoder) {
        VTCompressionSessionInvalidate(self.encoder);
        CFRelease(self.encoder);
        self.encoder = NULL;
    }
    if (self.transfer) {
        CFRelease(self.transfer);
        self.transfer = NULL;
    }
    if (self.encodePool) {
        CVPixelBufferPoolRelease(self.encodePool);
        self.encodePool = NULL;
    }
    if (failed) {
        self.failures++;
        fprintf(stderr, "[nt-remote] pairing rejected\n");
    }
    if (hadPeer && self.listener && ![reason isEqualToString:@"stop"]) {
        if (self.failures >= 3) {
            self.locked = YES;
            fprintf(stderr, "[nt-remote] locked\n");
            [self stop];
        } else
            [self rotateCode];
    }
}
- (void)stop {
    uint16_t p = self.port;
    [self drop:@"stop"];
    if (self.stopSignal) {
        dispatch_source_cancel(self.stopSignal);
        self.stopSignal = nil;
        signal(SIGTERM, SIG_DFL);
    }
    if (self.listener) {
        nw_listener_cancel(self.listener);
        self.listener = nil;
    }
    if (self.timer) {
        dispatch_source_cancel(self.timer);
        self.timer = nil;
    }
    self.code = nil;
    self.hn = nil;
    self.port = 0;
    if (p)
        fprintf(stderr, "[nt-remote] listener closed port=%u\n", p);
    if (self.codeFile) {
        unlink(self.codeFile.fileSystemRepresentation);
        self.codeFile = nil;
    }
}
- (void)start {
    sr_install_exit();
    if (self.listener)
        return;
    [self stop];
    self.locked = NO;
    self.failures = 0;
    if (![self rotateCode])
        return;
    nw_parameters_t params = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_parameters_set_include_peer_to_peer(params, false);
    nw_listener_t listener = nw_listener_create(params);
    if (!listener) {
        self.code = nil;
        return;
    }
    self.listener = listener;
    nw_listener_set_queue(listener, self.queue);
    signal(SIGTERM, SIG_IGN);
    self.stopSignal = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, self.queue);
    dispatch_source_set_event_handler(self.stopSignal, ^{
        [self stop];
        kill(getpid(), SIGTERM);
    });
    dispatch_resume(self.stopSignal);
    NSString *name = [NSString stringWithFormat:@"%@ · %@", NSHost.currentHost.localizedName ?: @"Mac",
                                                nt_remote_ov_title()];
    while ([name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 63 && name.length) {
        NSRange last = [name rangeOfComposedCharacterSequenceAtIndex:name.length - 1];
        name = [name substringToIndex:last.location];
    }
    if (!getenv("STM_REMOTE_NO_BONJOUR") || strcmp(getenv("STM_REMOTE_NO_BONJOUR"), "1"))
        nw_listener_set_advertise_descriptor(listener,
                                           nw_advertise_descriptor_create_bonjour_service(name.UTF8String,
                                                                                          "_nativetactics._tcp", NULL));
    nw_listener_set_state_changed_handler(listener, ^(nw_listener_state_t state, nw_error_t err) {
        (void)err;
        if (self.listener != listener)
            return;
        if (state == nw_listener_state_ready) {
            self.port = nw_listener_get_port(listener);
            fprintf(stderr, "[nt-remote] listening port=%u\n", self.port);
        } else if (state == nw_listener_state_failed)
            [self stop];
    });
    nw_listener_set_new_connection_handler(listener, ^(nw_connection_t c) {
        if (self.listener != listener || ![self hasValidCode]) {
            nw_connection_cancel(c);
            return;
        }
        nw_endpoint_t e = nw_connection_copy_endpoint(c);
        const char *address = nw_endpoint_get_hostname(e);
        if (!address || !sr_lan(address)) {
            fprintf(stderr, "[nt-remote] non-LAN rejected\n");
            nw_connection_cancel(c);
            return;
        }
        if (self.peer) {
            nw_connection_cancel(c);
            fprintf(stderr, "[nt-remote] pairing rejected (occupied)\n");
            return;
        }
        self.peer = c;
        self.generation++;
        self.sends = [NSMutableSet new];
        self.incoming = [NSMutableData data];
        self.tx = self.rx = 0;
        self.phase = 0;
        uint8_t hn[32];
        if (SecRandomCopyBytes(kSecRandomDefault, 32, hn)) {
            [self drop:@"random failed"];
            return;
        }
        self.hn = [NSData dataWithBytes:hn length:32];
        self.ephemeral = sr_ephemeral();
        self.ownPub = self.ephemeral ? sr_public(self.ephemeral) : nil;
        if (self.ownPub.length != 65) {
            [self drop:@"ECDH unavailable"];
            return;
        }
        nw_connection_set_queue(c, self.queue);
        nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t state, nw_error_t error) {
            (void)error;
            if (self.peer != c)
                return;
            if (state == nw_connection_state_ready) {
                uint8_t header[] = { 1, 2 };
                NSMutableData *d = [NSMutableData dataWithBytes:header length:2];
                [d appendData:self.ownPub];
                [d appendData:self.hn];
                self.transcript = [[self framed:d] mutableCopy];
                [self send:d];
                [self receive:c];
            } else if (state == nw_connection_state_failed || state == nw_connection_state_cancelled)
                [self drop:@"connection ended"];
        });
        nw_connection_start(c);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), self.queue, ^{
            if (self.peer == c && !self.paired)
                [self drop:@"pair timeout"];
        });
    });
    nw_listener_start(listener);
    self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.queue);
    dispatch_source_set_timer(self.timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_MSEC * 100);
    dispatch_source_set_event_handler(self.timer, ^{
        if (!self.paired)
            return;
        uint64_t now = sr_now();
        if ((self.pingToken && now >= self.pingDeadline) || now - self.lastInput > 3000000) {
            [self drop:@"heartbeat or input timeout"];
            return;
        }
        if (!self.pingToken) {
            self.pingToken = now;
            self.pingDeadline = now + 3000000;
            uint8_t p[8];
            sr_put64(p, now);
            [self secure:18 data:[NSData dataWithBytes:p length:8]];
        }
        if (now - self.lastStats >= 5000000) {
            double dt = (now - self.lastStats) / 1e6;
            self.fps = (self.frames - self.lastFrames) / dt;
            self.kbps = (self.bytes - self.lastBytes) * 8.0 / dt / 1000;
            fprintf(stderr, "[nt-remote] stats fps=%.1f kbps=%.1f rtt_ms=%.2f frames=%llu inputs=%llu\n", self.fps,
                    self.kbps, self.rtt, (unsigned long long)self.frames, (unsigned long long)self.inputs);
            self.lastStats = now;
            self.lastBytes = self.bytes;
            self.lastFrames = self.frames;
        }
    });
    dispatch_resume(self.timer);
}
- (void)receive:(nw_connection_t)c {
    nw_connection_receive(c, 1, 65536, ^(dispatch_data_t data, nw_content_context_t ctx, bool complete, nw_error_t error) {
        (void)ctx;
        if (self.peer != c)
            return;
        if (data) {
            const void *p = NULL;
            size_t n = 0;
            __attribute__((objc_precise_lifetime)) dispatch_data_t mapped = dispatch_data_create_map(data, &p, &n);
            if (mapped && p && n)
                [self.incoming appendBytes:p length:n];
            (void)mapped;
            while (self.peer == c && self.incoming.length >= 4) {
                uint32_t len = 0;
                memcpy(&len, self.incoming.bytes, 4);
                len = ntohl(len);
                if (!len || len > 4096) {
                    [self drop:@"input size violation"];
                    break;
                }
                if (self.incoming.length < len + 4)
                    break;
                NSData *d = [self.incoming subdataWithRange:NSMakeRange(4, len)];
                [self.incoming replaceBytesInRange:NSMakeRange(0, len + 4) withBytes:NULL length:0];
                [self message:d];
            }
        }
        if (self.peer != c)
            return;
        if (error || complete) {
            [self drop:@"eof"];
            return;
        }
        [self receive:c];
    });
}
- (void)message:(NSData *)data {
    if (![self hasValidCode]) {
        [self stop];
        return;
    }
    const uint8_t *p = data.bytes;
    size_t n = data.length;
    if (!self.paired) {
        if (self.phase == 0 && n >= 99 && n <= 163 && p[0] == 2 && p[1] == 2) {
            self.peerPub = [data subdataWithRange:NSMakeRange(2, 65)];
            NSData *secret = sr_shared(self.ephemeral, self.peerPub);
            if (secret.length != 32) {
                [self drop:@"ECDH rejected"];
                return;
            }
            uint8_t salt[32];
            sr_salt(self.ownPub.bytes, self.peerPub.bytes, self.hn.bytes, p + 67, salt);
            sr_keys(secret.bytes, salt, srKeys);
            CFRelease(self.ephemeral);
            self.ephemeral = NULL;
            [self.transcript appendData:[self framed:data]];
            size_t prefixSize = sr_guest_audio_prefix_size(p + 99, n - 99);
            self.guestAudio = prefixSize != 0;
            self.guest = [[NSString alloc] initWithBytes:p + 99 + prefixSize length:n - 99 - prefixSize encoding:NSUTF8StringEncoding] ?: @"Guest";
            self.guest = [[self.guest componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet]
                componentsJoinedByString:@""];
            self.round = 0;
            [self beginRound];
            return;
        }
        if (self.phase == 1 && n == 34 && p[0] == 7 && p[1] == self.round) {
            self.peerCommit = [data subdataWithRange:NSMakeRange(2, 32)];
            [self.transcript appendData:[self framed:data]];
            uint8_t h[] = { 8, self.round };
            NSMutableData *reveal = [NSMutableData dataWithBytes:h length:2];
            [reveal appendData:self.roundNonce];
            [self.transcript appendData:[self framed:reveal]];
            self.phase = 2;
            [self send:reveal];
            return;
        }
        if (self.phase == 2 && n == 34 && p[0] == 9 && p[1] == self.round) {
            uint8_t expected[32];
            sr_commit(p + 2, self.ownPub.bytes, self.peerPub.bytes, (self.code.intValue >> self.round) & 1, self.round, 0,
                      expected);
            if (!sr_equal(expected, self.peerCommit.bytes, 32)) {
                [self drop:@"passkey commitment rejected"];
                return;
            }
            [self.transcript appendData:[self framed:data]];
            self.round++;
            if (self.round < 20) {
                [self beginRound];
                return;
            }
            uint8_t confirm[33] = { 3 };
            sr_confirm(srKeys, self.transcript.bytes, self.transcript.length, 1, confirm + 1);
            NSData *d = [NSData dataWithBytes:confirm length:33];
            [self.transcript appendData:[self framed:d]];
            self.phase = 3;
            [self send:d];
            return;
        }
        if (self.phase == 3 && n == 33 && p[0] == 10) {
            uint8_t expected[32];
            sr_confirm(srKeys, self.transcript.bytes, self.transcript.length, 0, expected);
            if (!sr_equal(expected, p + 1, 32)) {
                [self drop:@"key confirmation rejected"];
                return;
            }
            [self.transcript appendData:[self framed:data]];
            uint8_t ready[33] = { 11 };
            sr_confirm(srKeys, self.transcript.bytes, self.transcript.length, 1, ready + 1);
            [self send:[NSData dataWithBytes:ready length:33]];
            if (!self.peer)
                return;
            self.paired = YES;
            self.frames = self.bytes = self.inputs = 0;
            self.lastFrames = self.lastBytes = 0;
            self.lastStats = self.started = self.lastInput = sr_now();
            self.controlWindow = self.started;
            self.controlCount = 0;
            self.lastPeerPing = self.pingToken = 0;
            self.forceKey = YES;
            sr_input_reset(1);
            if (self.guestAudio)
                atomic_store(&srAudioEpoch, atomic_load(&srSession) + 1);
            atomic_store(&srVideoActive, 1);
            fprintf(stderr, "[nt-remote] guest paired (P2 only) epoch=%llu\n", (unsigned long long)runtime_remote_epoch());
            self.transcript = nil;
            self.roundNonce = self.peerCommit = nil;
            return;
        }
        [self drop:@"bad handshake"];
        return;
    }
    uint64_t now = sr_now();
    if (now - self.controlWindow >= 1000000) {
        self.controlWindow = now;
        self.controlCount = 0;
    }
    if (++self.controlCount > 100) {
        [self drop:@"control rate exceeded"];
        return;
    }
    uint8_t plain[4096];
    size_t len = sr_open(srKeys + 64, self.rx + 1, p, n, plain);
    if (!len) {
        [self drop:@"authentication or sequence violation"];
        return;
    }
    self.rx++;
    uint8_t type = plain[0];
    p = plain + 1;
    n = len - 1;
    if (type == 16 && n == 16) {
        uint64_t buttons = sr_get64(p);
        if (buttons & ~0x1ffffULL) {
            [self drop:@"button cap"];
            return;
        }
        pthread_mutex_lock(&srInputLock);
        srButtons = buttons;
        for (int i = 0; i < 4; i++) {
            int16_t axis = (int16_t)((p[8 + 2 * i] << 8) | p[9 + 2 * i]);
            srAxes[i] = axis;
        }
        pthread_mutex_unlock(&srInputLock);
        self.inputs++;
        self.lastInput = sr_now();
    } else if (type == 18 && n == 8) {
        if (now - self.lastPeerPing < 100000) {
            [self drop:@"ping rate exceeded"];
            return;
        }
        self.lastPeerPing = now;
        [self secure:21 data:[NSData dataWithBytes:p length:n]];
    } else if (type == 21 && n == 8) {
        uint64_t t = sr_get64(p);
        if (!self.pingToken || t != self.pingToken) {
            [self drop:@"pong token rejected"];
            return;
        }
        self.rtt = (now - t) / 1000.0;
        self.pingToken = 0;
    } else if (type == 19 && n == 0)
        self.forceKey = YES;
    else
        [self drop:@"unknown message or length"];
}
- (void)encode:(CVPixelBufferRef)pixel {
    if (!self.paired || self.encodeOutstanding >= 2)
        return;
    if (!self.encoder) {
        NSDictionary *spec = @{( __bridge NSString *)kVTVideoEncoderSpecification_EnableLowLatencyRateControl : @YES };
        OSStatus e = VTCompressionSessionCreate(NULL, 1280, 720, kCMVideoCodecType_H264, (__bridge CFDictionaryRef)spec, NULL,
                                                NULL, sr_encoded, (__bridge void *)self, &_encoder);
        if (e)
            e = VTCompressionSessionCreate(NULL, 1280, 720, kCMVideoCodecType_H264, NULL, NULL, NULL, sr_encoded,
                                           (__bridge void *)self, &_encoder);
        if (e) {
            fprintf(stderr, "[nt-remote] encoder unavailable status=%d\n", (int)e);
            [self drop:@"encoder unavailable"];
            return;
        }
        VTSessionSetProperty(self.encoder, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
        VTSessionSetProperty(self.encoder, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
        VTSessionSetProperty(self.encoder, kVTCompressionPropertyKey_AverageBitRate, (__bridge CFNumberRef) @8000000);
        VTSessionSetProperty(self.encoder, kVTCompressionPropertyKey_ExpectedFrameRate, (__bridge CFNumberRef) @30);
        VTSessionSetProperty(self.encoder, kVTCompressionPropertyKey_MaxKeyFrameInterval, (__bridge CFNumberRef) @60);
        VTSessionSetProperty(self.encoder, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration,
                            (__bridge CFNumberRef) @2.0);
        VTSessionSetProperty(self.encoder, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Main_AutoLevel);
        VTCompressionSessionPrepareToEncodeFrames(self.encoder);
        NSDictionary *attrs = @{
            (id)kCVPixelBufferWidthKey : @1280,
            (id)kCVPixelBufferHeightKey : @720,
            (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferIOSurfacePropertiesKey : @{}
        };
        CVReturn poolErr = CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &_encodePool);
        OSStatus xferErr = VTPixelTransferSessionCreate(NULL, &_transfer);
        if (poolErr != kCVReturnSuccess || xferErr != noErr || !self.encodePool || !self.transfer) {
            fprintf(stderr, "[nt-remote] transfer/pool unavailable pool=%d xfer=%d\n", (int)poolErr, (int)xferErr);
            if (_transfer) {
                VTPixelTransferSessionInvalidate(_transfer);
                CFRelease(_transfer);
                _transfer = NULL;
            }
            if (_encodePool) {
                CVPixelBufferPoolRelease(_encodePool);
                _encodePool = NULL;
            }
            if (_encoder) {
                VTCompressionSessionInvalidate(_encoder);
                CFRelease(_encoder);
                _encoder = NULL;
            }
            [self drop:@"encoder unavailable"];
            return;
        }
    }
    CVPixelBufferRef scaled = NULL;
    if (!self.encodePool || !self.transfer ||
        CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            NULL, self.encodePool, (__bridge CFDictionaryRef) @{ (id)kCVPixelBufferPoolAllocationThresholdKey : @2 }, &scaled))
        return;
    OSStatus e = VTPixelTransferSessionTransferImage(self.transfer, pixel, scaled);
    if (!e) {
        NSDictionary *props =
            self.forceKey ? @{(__bridge NSString *)kVTEncodeFrameOptionKey_ForceKeyFrame : @YES} : nil;
        self.forceKey = NO;
        uint64_t *generation = malloc(sizeof *generation);
        if (generation) {
            *generation = self.generation;
            self.encodeOutstanding++;
            OSStatus rc = VTCompressionSessionEncodeFrame(self.encoder, scaled, CMTimeMake(sr_now() - self.started, 1000000),
                                                          CMTimeMake(1, 30), (__bridge CFDictionaryRef)props, generation, NULL);
            if (rc) {
                self.encodeOutstanding--;
                free(generation);
            }
        }
    }
    CVPixelBufferRelease(scaled);
}
@end

static void sr_exit(void) {
    if (!srHost)
        return;
    if (dispatch_get_specific(&srQueueKey))
        [srHost stop];
    else
        dispatch_sync(srHost.queue, ^{ [srHost stop]; });
}
static void sr_install_exit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ atexit(sr_exit); });
}

static inline void nt_remote_start(void) {
    sr_install_exit();
    NTRemote *h = sr_host();
    dispatch_async(h.queue, ^{ [h start]; });
}
static inline void nt_remote_stop(void) {
    NTRemote *h = sr_host();
    dispatch_async(h.queue, ^{ [h stop]; });
}
static inline int nt_remote_p2_snapshot(uint64_t *buttons, int32_t axes[4], uint64_t *epoch) {
    return runtime_remote_p2_snapshot(buttons, axes, epoch);
}

NTRemote *nt_remote_host(void) {
    return sr_host();
}

void runtime_remote_shutdown(void) {
    sr_exit();
}

id runtime_remote_capture_begin(id<MTLTexture> source) {
    if (!atomic_load(&srVideoActive))
        return nil;
    NTRemote *h = srHost;
    if (!h || ![h.captureLock tryLock])
        return nil;
    uint64_t now = sr_now();
    if (h.captureBusy || now - h.lastCapture < 33333) {
        [h.captureLock unlock];
        return nil;
    }
    SRCapture *c = h.capture;
    if (!c || c.texture.width != source.width || c.texture.height != source.height) {
        if (!h.configuring) {
            h.configuring = YES;
            NSUInteger width = source.width, height = source.height;
            id<MTLDevice> device = source.device;
            dispatch_async(h.queue, ^{
                CVPixelBufferPoolRef pool = NULL;
                NSDictionary *attrs = @{
                    (id)kCVPixelBufferWidthKey : @(width),
                    (id)kCVPixelBufferHeightKey : @(height),
                    (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
                    (id)kCVPixelBufferMetalCompatibilityKey : @YES,
                    (id)kCVPixelBufferIOSurfacePropertiesKey : @{}
                };
                CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &pool);
                SRCapture *next = [SRCapture new];
                CVPixelBufferRef pixel = NULL;
                if (pool) {
                    CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &pixel);
                    CVPixelBufferPoolRelease(pool);
                }
                next.pixel = pixel;
                if (!h.cache) {
                    CVMetalTextureCacheRef cache = NULL;
                    CVMetalTextureCacheCreate(NULL, NULL, device, NULL, &cache);
                    h.cache = cache;
                }
                CVMetalTextureRef ct = NULL;
                if (pixel && h.cache)
                    CVMetalTextureCacheCreateTextureFromImage(NULL, h.cache, pixel, NULL, MTLPixelFormatBGRA8Unorm, width,
                                                              height, 0, &ct);
                next.cvtexture = ct;
                next.texture = ct ? CVMetalTextureGetTexture(ct) : nil;
                [h.captureLock lock];
                h.capture = next.texture ? next : nil;
                h.configuring = NO;
                [h.captureLock unlock];
            });
        }
        [h.captureLock unlock];
        return nil;
    }
    h.captureBusy = YES;
    c.session = atomic_load(&srSession);
    h.lastCapture = now;
    [h.captureLock unlock];
    return c;
}
id<MTLTexture> runtime_remote_capture_texture(id token) {
    return ((SRCapture *)token).texture;
}
void runtime_remote_capture_end(id token, int ok) {
    NTRemote *h = srHost;
    SRCapture *c = token;
    dispatch_async(h.queue, ^{
        if (ok && h.paired && c.session == atomic_load(&srSession))
            [h encode:c.pixel];
        [h.captureLock lock];
        h.captureBusy = NO;
        [h.captureLock unlock];
    });
}

/* Strong symbol for nvn_mtl.m present hook (weak stub there when front is absent).
   R72: no private blit queue — use the host present classic queue (g_q) with encodeWaitForEvent
   on the same shared events the g_q4 present path waits on, then a fullscreen RGBA→BGRA
   render (scales any src size into the capture BGRA8 target). waitUntilCompleted before
   capture_end so src cannot return to the reuse pool while still being read. */
static id<MTLRenderPipelineState> nt_remote_rgba_bgra_pso(NTRemote *h, id<MTLDevice> device) {
    if (h.rgbaToBgraPSO && h.rgbaToBgraPSO.device == device)
        return h.rgbaToBgraPSO;
    NSError *err = nil;
    NSString *src = @"#include <metal_stdlib>\n"
                     "using namespace metal;\n"
                     "struct VOut { float4 pos [[position]]; float2 uv; };\n"
                     "vertex VOut nt_v_main(uint vid [[vertex_id]]) {\n"
                     "  float2 p = float2((vid << 1) & 2, vid & 2);\n"
                     "  VOut o; o.pos = float4(p * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);\n"
                     "  o.uv = p; return o;\n"
                     "}\n"
                     "fragment float4 nt_f_main(VOut in [[stage_in]],\n"
                     "    texture2d<float> tex [[texture(0)]], sampler smp [[sampler(0)]]) {\n"
                     "  /* Sample RGBA8 (or any float tex); store into BGRA8Unorm RT → correct bytes. */\n"
                     "  return tex.sample(smp, in.uv);\n"
                     "}\n";
    id<MTLLibrary> lib = [device newLibraryWithSource:src options:nil error:&err];
    if (!lib)
        return nil;
    id<MTLFunction> vf = [lib newFunctionWithName:@"nt_v_main"];
    id<MTLFunction> ff = [lib newFunctionWithName:@"nt_f_main"];
    if (!vf || !ff)
        return nil;
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = vf;
    pd.fragmentFunction = ff;
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!pso)
        return nil;
    if (!h.captureSampler) {
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
        sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
        h.captureSampler = [device newSamplerStateWithDescriptor:sd];
    }
    h.rgbaToBgraPSO = pso;
    return pso;
}

void nt_remote_submit_texture_active(id tex, id queue, id rxEv, uint64_t rxVal, id extEv, uint64_t extVal, id snapEv, uint64_t snapVal) {
    id<MTLTexture> src = (id<MTLTexture>)tex;
    id<MTLCommandQueue> q = (id<MTLCommandQueue>)queue;
    if (!src || !q)
        return;
    id token = runtime_remote_capture_begin(src);
    if (!token)
        return;
    id<MTLTexture> dst = runtime_remote_capture_texture(token);
    if (!dst) {
        runtime_remote_capture_end(token, 0);
        return;
    }
    NTRemote *h = srHost;
    id<MTLRenderPipelineState> pso = nt_remote_rgba_bgra_pso(h, src.device);
    id<MTLSamplerState> smp = h.captureSampler;
    if (!pso || !smp) {
        runtime_remote_capture_end(token, 0);
        return;
    }
    id<MTLCommandBuffer> cmd = [q commandBuffer];
    if (!cmd) {
        runtime_remote_capture_end(token, 0);
        return;
    }
    /* GPU-order after the same producer timelines (rx, ext, and DM_PRESENT_SNAP direct copy) the present path waits on. */
    if (rxEv && rxVal)
        [cmd encodeWaitForEvent:(id<MTLSharedEvent>)rxEv value:rxVal];
    if (extEv && extVal)
        [cmd encodeWaitForEvent:(id<MTLSharedEvent>)extEv value:extVal];
    if (snapEv && snapVal)
        [cmd encodeWaitForEvent:(id<MTLSharedEvent>)snapEv value:snapVal];
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dst;
    rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) {
        runtime_remote_capture_end(token, 0);
        return;
    }
    [enc setRenderPipelineState:pso];
    [enc setFragmentTexture:src atIndex:0];
    [enc setFragmentSamplerState:smp atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted]; /* hold src until capture finishes (before swapchain reuse) */
    runtime_remote_capture_end(token, cmd.status == MTLCommandBufferStatusCompleted);
}

/* Real-time safe stereo PCM audio streaming (message type 22: sr:u32be | ch:u8 | flags:u8 | s16le).
 * Batches 20 ms (960 stereo frames = 3840 bytes) and never blocks CoreAudio's RT render thread. */
static pthread_mutex_t srAudioLock = PTHREAD_MUTEX_INITIALIZER;
static int16_t srAudioStaging[960 * 2];
static uint32_t srAudioFrames = 0;
static uint32_t srAudioRate = 48000;
static uint64_t srAudioStagingEpoch;

static inline int16_t sr_clamp_i16(int32_t v) {
    if (v > 32767) return 32767;
    if (v < -32768) return -32768;
    return (int16_t)v;
}

void nt_remote_submit_audio(const int16_t *pcm, uint32_t frames, int channels, uint32_t sample_rate) {
    uint64_t epoch = atomic_load_explicit(&srAudioEpoch, memory_order_relaxed);
    if (!epoch || !pcm || !frames || channels <= 0)
        return;
    if (sample_rate < 8000 || sample_rate > 96000)
        sample_rate = 48000;
    if (pthread_mutex_trylock(&srAudioLock) != 0)
        return; /* never block CoreAudio RT thread */
    if (srAudioRate != sample_rate || srAudioStagingEpoch != epoch) {
        srAudioFrames = 0;
        srAudioRate = sample_rate;
        srAudioStagingEpoch = epoch;
    }
    uint32_t i = 0;
    while (i < frames) {
        uint32_t space = 960u - srAudioFrames;
        uint32_t take = (frames - i < space) ? (frames - i) : space;
        int16_t *dst = srAudioStaging + srAudioFrames * 2;
        if (channels == 2) {
            memcpy(dst, pcm + i * 2, (size_t)take * 2 * sizeof(int16_t));
        } else if (channels == 1) {
            for (uint32_t k = 0; k < take; k++) {
                int16_t s = pcm[i + k];
                dst[k * 2] = s;
                dst[k * 2 + 1] = s;
            }
        } else if (channels >= 6) {
            /* 5.1 (FL, FR, FC, LFE, BL, BR) -> stereo fold */
            for (uint32_t k = 0; k < take; k++) {
                const int16_t *f = pcm + (size_t)(i + k) * (size_t)channels;
                int32_t l = (int32_t)f[0] + ((int32_t)f[2] * 707) / 1000 + ((int32_t)f[4] * 707) / 1000;
                int32_t r = (int32_t)f[1] + ((int32_t)f[2] * 707) / 1000 + ((int32_t)f[5] * 707) / 1000;
                dst[k * 2] = sr_clamp_i16(l);
                dst[k * 2 + 1] = sr_clamp_i16(r);
            }
        } else {
            for (uint32_t k = 0; k < take; k++) {
                const int16_t *f = pcm + (size_t)(i + k) * (size_t)channels;
                dst[k * 2] = f[0];
                dst[k * 2 + 1] = f[1];
            }
        }
        srAudioFrames += take;
        i += take;
        if (srAudioFrames >= 960u) {
            uint8_t pkt[6 + 960 * 4];
            pkt[0] = (uint8_t)(sample_rate >> 24);
            pkt[1] = (uint8_t)(sample_rate >> 16);
            pkt[2] = (uint8_t)(sample_rate >> 8);
            pkt[3] = (uint8_t)(sample_rate);
            pkt[4] = 2; /* stereo */
            pkt[5] = 0; /* flags */
            memcpy(pkt + 6, srAudioStaging, 960 * 4);
            srAudioFrames = 0;
            NSData *payload = [NSData dataWithBytes:pkt length:sizeof(pkt)];
            NTRemote *h = sr_host();
            dispatch_async(h.queue, ^{
                if (epoch == atomic_load(&srAudioEpoch))
                    [h secure:22 data:payload];
            });
        }
    }
    pthread_mutex_unlock(&srAudioLock);
}

#endif /* __OBJC__ */
#endif /* !NT_M6B_UNIT_TEST */

#if defined(NT_M6B_UNIT_TEST)
static inline int nt_remote_p2_snapshot(uint64_t *buttons, int32_t axes[4], uint64_t *epoch) {
    return runtime_remote_p2_snapshot(buttons, axes, epoch);
}
static inline void nt_remote_start(void) {}
static inline void nt_remote_stop(void) {}
static inline void nt_remote_submit_audio(const int16_t *pcm, uint32_t frames, int channels, uint32_t sample_rate) {
    (void)pcm; (void)frames; (void)channels; (void)sample_rate;
}
#endif

#endif /* NT_REMOTE_H */
