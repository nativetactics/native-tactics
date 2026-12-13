/* Native Tactics LAN v2. Shared byte-exact C wire primitives; no game dependencies. */
#ifndef NT_REMOTE_WIRE_H
#define NT_REMOTE_WIRE_H
#include <CommonCrypto/CommonHMAC.h>
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonCryptor.h>
#include <Security/Security.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <arpa/inet.h>
#define SR_MAX (4u*1024u*1024u)
#define SR_VERSION "nativetactics-v2"
/* The same bytes are used in RemoteProtocol.guestNameField. Old hosts already strip controls. */
static inline size_t sr_guest_audio_prefix_size(const uint8_t *name, size_t length) {
    const uint8_t prefix[] = { 0x1e, 0x1f, 0x1b, 0x1e };
    return length >= sizeof(prefix) && memcmp(name, prefix, sizeof(prefix)) == 0 ? sizeof(prefix) : 0;
}
static inline void sr_put64(uint8_t *p,uint64_t n){for(int i=7;i>=0;i--){p[i]=(uint8_t)n;n>>=8;}}
static inline uint64_t sr_get64(const uint8_t *p){uint64_t n=0;for(int i=0;i<8;i++)n=(n<<8)|p[i];return n;}
static inline void sr_mac(const void *key,size_t kn,const void *p,size_t n,uint8_t out[32]){CCHmac(kCCHmacAlgSHA256,key,kn,p,n,out);}
static inline int sr_equal(const uint8_t *a,const uint8_t *b,size_t n){volatile uint8_t d=0;for(size_t i=0;i<n;i++)d|=a[i]^b[i];return d==0;}

#ifdef __OBJC__
/* No persistent keys, keychain queries, imports, or deterministic production key path. */
static inline SecKeyRef sr_ephemeral(void){
 CFErrorRef error=NULL;NSDictionary *attrs=@{(id)kSecAttrKeyType:(id)kSecAttrKeyTypeECSECPrimeRandom,(id)kSecAttrKeySizeInBits:@256,(id)kSecAttrIsPermanent:@NO,(id)kSecPrivateKeyAttrs:@{(id)kSecAttrIsPermanent:@NO}};
 SecKeyRef key=SecKeyCreateRandomKey((__bridge CFDictionaryRef)attrs,&error);if(error)CFRelease(error);return key;
}
static inline NSData *sr_public(SecKeyRef key){SecKeyRef pub=SecKeyCopyPublicKey(key);if(!pub)return nil;CFDataRef d=SecKeyCopyExternalRepresentation(pub,NULL);CFRelease(pub);return CFBridgingRelease(d);}
static inline NSData *sr_shared(SecKeyRef key,NSData *pub){
 if(pub.length!=65||((const uint8_t *)pub.bytes)[0]!=4)return nil;
 NSDictionary *attrs=@{(id)kSecAttrKeyType:(id)kSecAttrKeyTypeECSECPrimeRandom,(id)kSecAttrKeyClass:(id)kSecAttrKeyClassPublic,(id)kSecAttrKeySizeInBits:@256,(id)kSecAttrIsPermanent:@NO};
 SecKeyRef peer=SecKeyCreateWithData((__bridge CFDataRef)pub,(__bridge CFDictionaryRef)attrs,NULL);if(!peer)return nil;
 CFDataRef shared=SecKeyCopyKeyExchangeResult(key,kSecKeyAlgorithmECDHKeyExchangeStandard,peer,(__bridge CFDictionaryRef)@{},NULL);CFRelease(peer);return CFBridgingRelease(shared);
}
 #endif
static inline void sr_hash(const void *p,size_t n,uint8_t out[32]){CC_SHA256(p,(CC_LONG)n,out);}
/* Canonical salt input: version || roles HG || PKh || PKg || host nonce || guest nonce. */
static inline void sr_salt(const uint8_t *hp,const uint8_t *gp,const uint8_t *hn,const uint8_t *gn,uint8_t out[32]){
 uint8_t b[sizeof(SR_VERSION)-1+2+130+64];size_t n=sizeof(SR_VERSION)-1;memcpy(b,SR_VERSION,n);memcpy(b+n,"HG",2);n+=2;memcpy(b+n,hp,65);n+=65;memcpy(b+n,gp,65);n+=65;memcpy(b+n,hn,32);n+=32;memcpy(b+n,gn,32);sr_hash(b,sizeof b,out);
}
static inline void sr_commit(const uint8_t nonce[32],const uint8_t *hp,const uint8_t *gp,unsigned bit,unsigned round,int host,uint8_t out[32]){
 uint8_t b[133];memcpy(b,host?hp:gp,65);memcpy(b+65,host?gp:hp,65);b[130]=bit;b[131]=round;b[132]=host?'H':'G';sr_mac(nonce,32,b,sizeof b,out);
}
/* RFC 5869 HKDF-SHA256, one block per distinct directional label. */
static inline void sr_keys(const uint8_t secret[32],const uint8_t salt[32],uint8_t out[128]){
 uint8_t prk[32],b[8];sr_mac(salt,32,secret,32,prk);const char *labels[]={"h2g-enc","h2g-mac","g2h-enc","g2h-mac"};for(int i=0;i<4;i++){memcpy(b,labels[i],7);b[7]=1;sr_mac(prk,32,b,8,out+i*32);}memset(prk,0,32);
}
static inline void sr_confirm(const uint8_t keys[128],const void *p,size_t n,int host,uint8_t out[32]){
 uint8_t b[41];memcpy(b,host?"confirm-H":"confirm-G",9);sr_hash(p,n,b+9);sr_mac(keys+(host?32:96),32,b,sizeof b,out);
}
static inline int sr_ctr(const uint8_t key[32],uint64_t seq,const uint8_t *p,size_t n,uint8_t *out){
 uint8_t iv[16]={0};sr_put64(iv,seq);CCCryptorRef c=NULL;CCCryptorStatus r=CCCryptorCreateWithMode(kCCEncrypt,kCCModeCTR,kCCAlgorithmAES,ccNoPadding,iv,key,32,NULL,0,0,kCCModeOptionCTR_BE,&c);
 if(r!=kCCSuccess)return 0;size_t moved=0;r=CCCryptorUpdate(c,p,n,out,n,&moved);CCCryptorRelease(c);return r==kCCSuccess&&moved==n;
}
/* Sealed body: 05 | seq:u64be | AES256CTR(inner type|payload) | HMAC(header|ciphertext). Outer u32be length excluded. */
static inline size_t sr_seal(const uint8_t *keys,uint64_t seq,const uint8_t *p,size_t n,uint8_t *out){
 if(!seq||!n||n>SR_MAX-41)return 0;out[0]=5;sr_put64(out+1,seq);if(!sr_ctr(keys,seq,p,n,out+9))return 0;sr_mac(keys+32,32,out,n+9,out+n+9);return n+41;
}
static inline size_t sr_open(const uint8_t *keys,uint64_t expected,const uint8_t *p,size_t n,uint8_t *out){
 if(!expected||n<42||n>SR_MAX||p[0]!=5||sr_get64(p+1)!=expected)return 0;uint8_t m[32];sr_mac(keys+32,32,p,n-32,m);if(!sr_equal(m,p+n-32,32))return 0;return sr_ctr(keys,expected,p+9,n-41,out)?n-41:0;
}
static inline int sr_lan(const char *host){
 struct in_addr a;struct in6_addr v;if(inet_pton(AF_INET,host,&a)==1){uint32_t x=ntohl(a.s_addr);return (x>>24)==127||(x>>24)==10||(x>>20)==0xac1||(x>>16)==0xc0a8||(x>>16)==0xa9fe;}
 char clean[128];size_t z=strcspn(host,"%");if(z>=sizeof clean)return 0;memcpy(clean,host,z);clean[z]=0;
 if(inet_pton(AF_INET6,clean,&v)!=1)return 0;if(IN6_IS_ADDR_V4MAPPED(&v)){char s[INET_ADDRSTRLEN];inet_ntop(AF_INET,v.s6_addr+12,s,sizeof s);return sr_lan(s);}return IN6_IS_ADDR_LOOPBACK(&v)||(v.s6_addr[0]==0xfe&&(v.s6_addr[1]&0xc0)==0x80)||v.s6_addr[0]==0xfd;
}
#endif
