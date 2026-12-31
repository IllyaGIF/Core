#import "OGCoreSupport.h"
#import "AWGHandshake.h"
#import "AWGConfig.h"
#import "AWGCrypto.h"
#import "monocypher.h"
#import "blake2s.h"
#include <sys/time.h>

const NSUInteger kAWGInitiationLength   = 148;
const NSUInteger kAWGResponseLength     = 92;
const NSUInteger kAWGTransportHeaderLen = 16;

static const uint32_t kWGHandshakeInitiation = 1;
static const uint32_t kWGHandshakeResponse   = 2;
static const uint32_t kWGCookieReply         = 3;
static const uint32_t kWGPacketData          = 4;

enum {
    AWGHeaderNonceLength = 12,
    AWGPaddingLimit = 1024,
    AWGCookieReplyLength = 64,
    AWGCookieLength = 16,
    AWGDatagramLimit = 1440,
    AWGHandshakeTrailerWindow = 700
};

static const NSTimeInterval AWGCookieLifetime = 120.0;

static const char kWGConstruction[] = "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s";
static const char kWGIdentifier[]   = "WireGuard v1 zx2c4 Jason@zx2c4.com";
static const char kWGLabelMAC1[]    = "mac1----";
static const char kWGLabelCookie[]  = "cookie--";

static NSError *AWGHandshakeMakeError(NSInteger code, NSString *description) {
    NSDictionary *info = [NSDictionary dictionaryWithObject:(description ? description : @"")
                                                     forKey:NSLocalizedDescriptionKey];
    return [NSError errorWithDomain:@"AWGHandshake" code:code userInfo:info];
}

@interface AWGHandshake () {
    AWGConfig *_config;

    uint8_t _staticPrivate[32];
    uint8_t _staticPublic[32];
    uint8_t _ephemeralPrivate[32];
    uint8_t _ephemeralPublic[32];
    uint8_t _remoteStaticPublic[32];
    uint8_t _presharedKey[32];
    uint8_t _mac1Key[32];
    uint8_t _cookieKey[32];
    uint8_t _sentMAC1[16];
    uint8_t _headerKey[32];
    BOOL _protectsHeaders;
    size_t _largestPayload;

    uint8_t _chainingKey[32];
    uint8_t _handshakeHash[32];

    uint32_t _localIndex;
    uint32_t _remoteIndex;

    BOOL _haveStatic;
    BOOL _havePeer;
}
@end

@implementation AWGHandshake

static inline void store32le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v);       p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

static inline uint32_t load32le(const uint8_t *p) {
    return ((uint32_t)p[0])       | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static inline void store64le(uint8_t *p, uint64_t v) {
    int i;
    for (i = 0; i < 8; i++) p[i] = (uint8_t)(v >> (8 * i));
}

static inline uint64_t load64le(const uint8_t *p) {
    uint64_t v = 0;
    int i;
    for (i = 7; i >= 0; i--) v = (v << 8) | p[i];
    return v;
}

static void randomBytes(uint8_t *buf, size_t len) {
    size_t i;
    for (i = 0; i < len; i++) buf[i] = (uint8_t)OGCoreRandomUniform(256);
}

static void wg_hash2(uint8_t out[32], const void *a, size_t alen, const void *b, size_t blen) {
    blake2s_state S;
    blake2s_init(&S, 32);
    if (alen) blake2s_update(&S, a, alen);
    if (blen) blake2s_update(&S, b, blen);
    blake2s_final(&S, out);
}

static void wg_mac(uint8_t out[16], const uint8_t key[32], const void *in, size_t inlen) {
    blake2s(out, 16, key, 32, in, inlen);
}

static void wg_kdf(uint8_t *out1, uint8_t *out2, uint8_t *out3,
                   const uint8_t key[32], const void *input, size_t inputLen) {
    uint8_t prk[32];
    uint8_t t1[32], t2[32];
    uint8_t buf[33];

    blake2s_hmac(prk, key, 32, input, inputLen);

    buf[0] = 0x01;
    blake2s_hmac(t1, prk, 32, buf, 1);
    if (out1) memcpy(out1, t1, 32);

    if (out2 || out3) {
        memcpy(buf, t1, 32);
        buf[32] = 0x02;
        blake2s_hmac(t2, prk, 32, buf, 33);
        if (out2) memcpy(out2, t2, 32);
    }
    if (out3) {
        memcpy(buf, t2, 32);
        buf[32] = 0x03;
        blake2s_hmac(out3, prk, 32, buf, 33);
    }

    crypto_wipe(prk, sizeof(prk));
    crypto_wipe(t1, sizeof(t1));
    crypto_wipe(t2, sizeof(t2));
    crypto_wipe(buf, sizeof(buf));
}

static void aead_encrypt(uint8_t *out, const uint8_t key[32], const uint8_t nonce12[12],
                         const uint8_t *plain, size_t plainLen,
                         const uint8_t *ad, size_t adLen) {
    crypto_aead_ctx ctx;
    crypto_aead_init_ietf(&ctx, key, nonce12);
    crypto_aead_write(&ctx, out, out + plainLen, ad, adLen, plain, plainLen);
    crypto_wipe(&ctx, sizeof(ctx));
}

static int aead_decrypt(uint8_t *out, const uint8_t key[32], const uint8_t nonce12[12],
                        const uint8_t *cipher, size_t plainLen,
                        const uint8_t *ad, size_t adLen) {
    crypto_aead_ctx ctx;
    int rc;
    crypto_aead_init_ietf(&ctx, key, nonce12);
    rc = crypto_aead_read(&ctx, out, cipher + plainLen, ad, adLen, cipher, plainLen);
    crypto_wipe(&ctx, sizeof(ctx));
    return rc;
}

- (instancetype)initWithConfig:(AWGConfig *)config {
    self = [super init];
    if (self) {
        _config = [config retain];
        [self reset];

        NSData *priv = [AWGCrypto base64Decode:config.privateKey];
        if (priv.length == 32) {
            memcpy(_staticPrivate, priv.bytes, 32);
            crypto_x25519_public_key(_staticPublic, _staticPrivate);
            _haveStatic = YES;
        }

        NSData *peerPub = [AWGCrypto base64Decode:config.peerPublicKey];
        if (peerPub.length == 32) {
            memcpy(_remoteStaticPublic, peerPub.bytes, 32);
            _havePeer = YES;

            wg_hash2(_mac1Key, kWGLabelMAC1, sizeof(kWGLabelMAC1) - 1, _remoteStaticPublic, 32);
            wg_hash2(_cookieKey, kWGLabelCookie, sizeof(kWGLabelCookie) - 1, _remoteStaticPublic, 32);
        }

        NSData *headerKey = config.headerProtectionKey.length ? [AWGCrypto base64Decode:config.headerProtectionKey] : nil;
        if (headerKey.length == 32) {
            memcpy(_headerKey, headerKey.bytes, 32);
            _protectsHeaders = YES;
        }

        memset(_presharedKey, 0, 32);
        if (config.presharedKey.length > 0) {
            NSData *psk = [AWGCrypto base64Decode:config.presharedKey];
            if (psk.length == 32) memcpy(_presharedKey, psk.bytes, 32);
        }
    }
    return self;
}

- (void)reset {
    _state = AWGHandshakeStateIdle;
    _localIndex = arc4random();
    _remoteIndex = 0;
    [_sendingKey release];
    _sendingKey = nil;
    [_receivingKey release];
    _receivingKey = nil;
    crypto_wipe(_chainingKey, sizeof(_chainingKey));
    crypto_wipe(_handshakeHash, sizeof(_handshakeHash));
    crypto_wipe(_ephemeralPrivate, sizeof(_ephemeralPrivate));
}

- (void)dealloc {
    crypto_wipe(_staticPrivate, sizeof(_staticPrivate));
    crypto_wipe(_ephemeralPrivate, sizeof(_ephemeralPrivate));
    crypto_wipe(_presharedKey, sizeof(_presharedKey));
    crypto_wipe(_headerKey, sizeof(_headerKey));
    crypto_wipe(_chainingKey, sizeof(_chainingKey));
    [_config release];
    [_sendingKey release];
    [_receivingKey release];
    [super dealloc];
}

static uint32_t AWGPick(NSUInteger first, NSUInteger limit) {
    if (limit <= first) return (uint32_t)first;
    uint64_t span = (uint64_t)limit - first + 1;
    return (uint32_t)(first + (span > UINT32_MAX ? arc4random() : OGCoreRandomUniform((uint32_t)span)));
}

- (NSUInteger)headerForType:(uint32_t)standardType limit:(NSUInteger *)limit {
    NSUInteger value = 0;
    switch (standardType) {
        case kWGHandshakeInitiation: value = _config.h1; *limit = _config.h1Limit; break;
        case kWGHandshakeResponse:   value = _config.h2; *limit = _config.h2Limit; break;
        case kWGCookieReply:         value = _config.h3; *limit = _config.h3Limit; break;
        default:                     value = _config.h4; *limit = _config.h4Limit; break;
    }
    if (!value && !*limit) value = standardType;
    if (*limit < value) *limit = value;
    return value;
}

- (void)writeHeader:(uint8_t *)dst forType:(uint32_t)standardType {
    NSUInteger limit = 0;
    NSUInteger first = [self headerForType:standardType limit:&limit];
    store32le(dst, AWGPick(first, limit));
}

- (void)protectBytes:(uint8_t *)bytes length:(size_t)length nonce:(const uint8_t *)nonce {
    if (_protectsHeaders) crypto_chacha20_ietf(bytes, bytes, length, _headerKey, nonce, 0);
}

- (BOOL)readBytes:(uint8_t *)out length:(size_t)length fromPacket:(const uint8_t *)packet padding:(NSUInteger)padding {
    if (_protectsHeaders && padding < AWGHeaderNonceLength) return NO;
    memcpy(out, packet + padding, length);
    [self protectBytes:out length:length nonce:packet];
    return YES;
}

- (void)applyReservedBytes:(uint8_t *)header {
    if (![_config hasReservedBytes]) return;
    uint8_t reserved[3];
    [_config copyReservedBytes:reserved];
    memcpy(header + 1, reserved, 3);
}

- (BOOL)header:(const uint8_t *)bytes matchesType:(uint32_t)standardType {
    NSUInteger limit = 0;
    NSUInteger first = [self headerForType:standardType limit:&limit];
    uint32_t actual = load32le(bytes);
    if (actual >= first && actual <= limit) return YES;
    return [_config hasReservedBytes] && first < 256 && (actual & 0xFFu) == first;
}

- (BOOL)length:(size_t)length fitsMessage:(size_t)message padding:(NSUInteger)padding {
    if (padding > AWGPaddingLimit) return NO;
    return _config.randomTrailers ? length >= padding + message : length == padding + message;
}

- (BOOL)acceptsResponseLength:(size_t)length {
    return [self length:length fitsMessage:kAWGResponseLength padding:_config.s2];
}

- (BOOL)acceptCookieReply:(const uint8_t *)packet length:(size_t)length {
    uint8_t message[AWGCookieReplyLength];
    if (_state != AWGHandshakeStateInitSent || ![self length:length fitsMessage:sizeof(message) padding:_config.s3] ||
        ![self readBytes:message length:sizeof(message) fromPacket:packet padding:_config.s3] ||
        ![self header:message matchesType:kWGCookieReply] || load32le(message + 4) != _localIndex) return NO;
    uint8_t cookie[AWGCookieLength];
    if (crypto_aead_unlock(cookie, message + 48, _cookieKey, message + 8, _sentMAC1, sizeof(_sentMAC1), message + 32, sizeof(cookie)) != 0) return NO;
    _config.cookie = [NSData dataWithBytes:cookie length:sizeof(cookie)];
    _config.cookieReceivedAt = [NSDate timeIntervalSinceReferenceDate];
    crypto_wipe(cookie, sizeof(cookie));
    return YES;
}

static NSData *decodeSignatureValue(NSString *raw) {
    if (raw.length == 0) return nil;
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return nil;

    NSMutableData *out = [NSMutableData data];
    NSScanner *scanner = [NSScanner scannerWithString:s];
    [scanner setCharactersToBeSkipped:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL sawToken = NO;

    while (![scanner isAtEnd]) {
        NSUInteger restart = (NSUInteger)[scanner scanLocation];
        if (![scanner scanString:@"<" intoString:NULL]) break;

        NSString *body = nil;
        if (![scanner scanUpToString:@">" intoString:&body] || ![scanner scanString:@">" intoString:NULL]) {
            [scanner setScanLocation:(NSInteger)restart];
            break;
        }
        sawToken = YES;
        body = [body stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];

        if ([[body lowercaseString] hasPrefix:@"b"]) {
            NSString *hex = [[body substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([[hex lowercaseString] hasPrefix:@"0x"]) hex = [hex substringFromIndex:2];
            NSUInteger i;
            for (i = 0; i + 1 < hex.length; i += 2) {
                unsigned int byte = 0;
                NSScanner *hs = [NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(i, 2)]];
                if (![hs scanHexInt:&byte]) break;
                uint8_t b = (uint8_t)byte;
                [out appendBytes:&b length:1];
            }
        } else if ([[body lowercaseString] hasPrefix:@"rd"] || [[body lowercaseString] hasPrefix:@"rc"]) {
            static const char digits[] = "0123456789";
            static const char letters[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
            BOOL numeric = [[body lowercaseString] hasPrefix:@"rd"];
            NSInteger n = [[body substringFromIndex:2] integerValue];
            for (NSInteger index = 0; n <= 1024 && index < n; index++) {
                char character = numeric ? digits[OGCoreRandomUniform(sizeof(digits) - 1)] : letters[OGCoreRandomUniform(sizeof(letters) - 1)];
                [out appendBytes:&character length:1];
            }
        } else if ([[body lowercaseString] hasPrefix:@"r"]) {
            NSInteger n = [[body substringFromIndex:1] integerValue];
            if (n > 0 && n <= 1024) {
                uint8_t buf[1024];
                randomBytes(buf, (size_t)n);
                [out appendBytes:buf length:(NSUInteger)n];
            }
        } else if ([[body lowercaseString] hasPrefix:@"t"]) {
            struct timeval tv;
            gettimeofday(&tv, NULL);
            uint8_t ts[4];
            store32le(ts, (uint32_t)tv.tv_sec);
            [out appendBytes:ts length:4];
        } else if ([[body lowercaseString] hasPrefix:@"c"]) {
            uint8_t ctr[4];
            store32le(ctr, 1);
            [out appendBytes:ctr length:4];
        }
    }

    if (sawToken) return out.length > 0 ? out : nil;

    NSCharacterSet *nonHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    if (s.length % 2 == 0 && [s rangeOfCharacterFromSet:nonHex].location == NSNotFound) {
        NSUInteger i;
        for (i = 0; i + 1 < s.length; i += 2) {
            unsigned int byte = 0;
            NSScanner *hs = [NSScanner scannerWithString:[s substringWithRange:NSMakeRange(i, 2)]];
            if (![hs scanHexInt:&byte]) break;
            uint8_t b = (uint8_t)byte;
            [out appendBytes:&b length:1];
        }
        return out.length > 0 ? out : nil;
    }
    return [s dataUsingEncoding:NSUTF8StringEncoding];
}

- (NSArray *)signatureDatagrams {
    NSMutableArray *packets = [NSMutableArray array];
    NSArray *sigs = [NSArray arrayWithObjects:_config.i1 ?: @"", _config.i2 ?: @"", _config.i3 ?: @"",
                     _config.i4 ?: @"", _config.i5 ?: @"", nil];
    for (NSString *s in sigs) {
        NSData *blob = decodeSignatureValue(s);
        if (blob.length > 0) [packets addObject:blob];
    }
    return packets;
}

- (NSArray *)junkDatagrams {
    NSUInteger count = _config.junkCount;
    NSUInteger minLen = _config.junkMin;
    NSUInteger maxLen = _config.junkMax;
    if (count == 0) return [NSArray array];
    if (maxLen < minLen) maxLen = minLen;
    if (maxLen == 0) return [NSArray array];
    if (count > 32) count = 32;
    if (maxLen > 1400) maxLen = 1400;
    if (minLen > maxLen) minLen = maxLen;

    NSMutableArray *packets = [NSMutableArray arrayWithCapacity:count];
    NSUInteger i;
    for (i = 0; i < count; i++) {
        NSUInteger len = minLen;
        if (maxLen > minLen) len += (NSUInteger)OGCoreRandomUniform((uint32_t)(maxLen - minLen + 1));
        if (len == 0) continue;
        NSMutableData *d = [NSMutableData dataWithLength:len];
        randomBytes(d.mutableBytes, len);
        [packets addObject:d];
    }
    return packets;
}

- (NSArray *)buildInitiationDatagrams {
    if (!_haveStatic || !_havePeer) return nil;
    if (_state == AWGHandshakeStateEstablished) return nil;

    uint8_t initiation[148];
    memset(initiation, 0, sizeof(initiation));

    wg_hash2(_chainingKey, kWGConstruction, sizeof(kWGConstruction) - 1, NULL, 0);
    wg_hash2(_handshakeHash, _chainingKey, 32, kWGIdentifier, sizeof(kWGIdentifier) - 1);
    wg_hash2(_handshakeHash, _handshakeHash, 32, _remoteStaticPublic, 32);

    randomBytes(_ephemeralPrivate, 32);
    _ephemeralPrivate[0]  &= 248;
    _ephemeralPrivate[31] &= 127;
    _ephemeralPrivate[31] |= 64;
    crypto_x25519_public_key(_ephemeralPublic, _ephemeralPrivate);

    wg_kdf(_chainingKey, NULL, NULL, _chainingKey, _ephemeralPublic, 32);
    wg_hash2(_handshakeHash, _handshakeHash, 32, _ephemeralPublic, 32);

    uint8_t shared[32], key[32], nonce[12];
    memset(nonce, 0, sizeof(nonce));
    crypto_x25519(shared, _ephemeralPrivate, _remoteStaticPublic);
    uint8_t zero[32] = {0};
    if (crypto_verify32(shared, zero) == 0) { crypto_wipe(shared, sizeof(shared)); return nil; }
    wg_kdf(_chainingKey, key, NULL, _chainingKey, shared, 32);

    uint8_t encryptedStatic[48];
    aead_encrypt(encryptedStatic, key, nonce, _staticPublic, 32, _handshakeHash, 32);
    wg_hash2(_handshakeHash, _handshakeHash, 32, encryptedStatic, 48);

    crypto_x25519(shared, _staticPrivate, _remoteStaticPublic);
    wg_kdf(_chainingKey, key, NULL, _chainingKey, shared, 32);

    struct timeval tv;
    gettimeofday(&tv, NULL);
    uint64_t secs = (uint64_t)tv.tv_sec + 0x400000000000000aULL;
    uint32_t nanos = (uint32_t)tv.tv_usec * 1000;
    uint8_t timestamp[12];
    int i;
    for (i = 0; i < 8; i++) timestamp[i] = (uint8_t)(secs >> (56 - 8 * i));
    for (i = 0; i < 4; i++) timestamp[8 + i] = (uint8_t)(nanos >> (24 - 8 * i));

    uint8_t encryptedTimestamp[28];
    aead_encrypt(encryptedTimestamp, key, nonce, timestamp, 12, _handshakeHash, 32);
    wg_hash2(_handshakeHash, _handshakeHash, 32, encryptedTimestamp, 28);

    [self writeHeader:initiation forType:kWGHandshakeInitiation];
    store32le(initiation + 4, _localIndex);
    memcpy(initiation + 8, _ephemeralPublic, 32);
    memcpy(initiation + 40, encryptedStatic, 48);
    memcpy(initiation + 88, encryptedTimestamp, 28);

    uint8_t mac1[16];
    wg_mac(mac1, _mac1Key, initiation, 116);
    memcpy(initiation + 116, mac1, 16);
    memcpy(_sentMAC1, mac1, sizeof(_sentMAC1));
    memset(initiation + 132, 0, 16);
    NSTimeInterval cookieAge = [NSDate timeIntervalSinceReferenceDate] - _config.cookieReceivedAt;
    if (_config.cookie.length == AWGCookieLength && cookieAge >= 0 && cookieAge < AWGCookieLifetime) {
        blake2s_state context;
        blake2s_init_key(&context, 16, _config.cookie.bytes, AWGCookieLength);
        blake2s_update(&context, initiation, 132);
        blake2s_final(&context, initiation + 132);
    }

    [self applyReservedBytes:initiation];

    crypto_wipe(shared, sizeof(shared));
    crypto_wipe(key, sizeof(key));

    NSUInteger padding = _config.s1 <= AWGPaddingLimit ? _config.s1 : 0;
    if (_protectsHeaders && padding < AWGHeaderNonceLength) return nil;
    size_t occupied = padding + sizeof(initiation);
    size_t trailer = _config.randomTrailers && occupied < AWGHandshakeTrailerWindow ? OGCoreRandomUniform((uint32_t)(AWGHandshakeTrailerWindow - occupied)) : 0;
    NSMutableData *initDatagram = [NSMutableData dataWithLength:occupied + trailer];
    uint8_t *datagram = initDatagram.mutableBytes;
    arc4random_buf(datagram, padding);
    memcpy(datagram + padding, initiation, sizeof(initiation));
    [self protectBytes:datagram + padding length:sizeof(initiation) nonce:datagram];
    arc4random_buf(datagram + occupied, trailer);

    NSMutableArray *datagrams = [NSMutableArray array];
    [datagrams addObjectsFromArray:[self signatureDatagrams]];
    [datagrams addObjectsFromArray:[self junkDatagrams]];
    [datagrams addObject:initDatagram];

    _state = AWGHandshakeStateInitSent;
    return datagrams;
}

- (BOOL)processResponse:(NSData *)packet error:(NSError **)error {
    if (_state != AWGHandshakeStateInitSent) {
        if (error) *error = AWGHandshakeMakeError(-1, @"Not in InitSent state");
        return NO;
    }

    uint8_t bytes[92];
    if (![self acceptsResponseLength:packet.length] || ![self readBytes:bytes length:sizeof(bytes) fromPacket:packet.bytes padding:_config.s2]) {
        if (error) *error = AWGHandshakeMakeError(-2, @"Response too short");
        return NO;
    }

    if (![self header:bytes matchesType:kWGHandshakeResponse]) {
        if (error) *error = AWGHandshakeMakeError(-3, @"Not a handshake response");
        return NO;
    }

    uint32_t theirSender = load32le(bytes + 4);
    uint32_t theirReceiver = load32le(bytes + 8);
    if (theirReceiver != _localIndex) {
        if (error) *error = AWGHandshakeMakeError(-5, @"Response for another session");
        return NO;
    }

    uint8_t macKey[32], expectedMAC[16], authenticatedBytes[60];
    wg_hash2(macKey, kWGLabelMAC1, sizeof(kWGLabelMAC1) - 1, _staticPublic, 32);
    memcpy(authenticatedBytes, bytes, sizeof(authenticatedBytes));
    if ([_config hasReservedBytes]) [self writeHeader:authenticatedBytes forType:kWGHandshakeResponse];
    wg_mac(expectedMAC, macKey, authenticatedBytes, sizeof(authenticatedBytes));
    crypto_wipe(macKey, sizeof(macKey));
    if (crypto_verify16(expectedMAC, bytes + 60) != 0) {
        if (error) *error = AWGHandshakeMakeError(-6, @"Invalid response MAC");
        return NO;
    }

    uint8_t remoteEphemeral[32];
    memcpy(remoteEphemeral, bytes + 12, 32);
    const uint8_t *encryptedNothing = bytes + 44;

    uint8_t ck[32], h[32];
    memcpy(ck, _chainingKey, 32);
    memcpy(h, _handshakeHash, 32);

    wg_kdf(ck, NULL, NULL, ck, remoteEphemeral, 32);
    wg_hash2(h, h, 32, remoteEphemeral, 32);

    uint8_t shared[32];
    crypto_x25519(shared, _ephemeralPrivate, remoteEphemeral);
    uint8_t zero[32] = {0};
    if (crypto_verify32(shared, zero) == 0) {
        crypto_wipe(shared, sizeof(shared));
        crypto_wipe(ck, sizeof(ck));
        if (error) *error = AWGHandshakeMakeError(-7, @"Invalid response key agreement");
        return NO;
    }
    wg_kdf(ck, NULL, NULL, ck, shared, 32);
    crypto_x25519(shared, _staticPrivate, remoteEphemeral);
    wg_kdf(ck, NULL, NULL, ck, shared, 32);

    uint8_t tau[32], key[32];
    wg_kdf(ck, tau, key, ck, _presharedKey, 32);
    wg_hash2(h, h, 32, tau, 32);

    uint8_t nonce[12];
    uint8_t emptyPlain[1];
    memset(nonce, 0, sizeof(nonce));
    if (aead_decrypt(emptyPlain, key, nonce, encryptedNothing, 0, h, 32) != 0) {
        crypto_wipe(ck, sizeof(ck));
        crypto_wipe(key, sizeof(key));
        crypto_wipe(shared, sizeof(shared));
        if (error) *error = AWGHandshakeMakeError(-4, @"Handshake decryption failed");
        return NO;
    }
    wg_hash2(h, h, 32, encryptedNothing, 16);

    uint8_t sendKey[32], recvKey[32];
    wg_kdf(sendKey, recvKey, NULL, ck, NULL, 0);

    [_sendingKey release];
    _sendingKey = [[NSData alloc] initWithBytes:sendKey length:32];
    [_receivingKey release];
    _receivingKey = [[NSData alloc] initWithBytes:recvKey length:32];
    _remoteIndex = theirSender;
    memcpy(_chainingKey, ck, 32);
    memcpy(_handshakeHash, h, 32);
    _state = AWGHandshakeStateEstablished;

    crypto_wipe(ck, sizeof(ck));
    crypto_wipe(key, sizeof(key));
    crypto_wipe(tau, sizeof(tau));
    crypto_wipe(shared, sizeof(shared));
    crypto_wipe(sendKey, sizeof(sendKey));
    crypto_wipe(recvKey, sizeof(recvKey));
    crypto_wipe(_ephemeralPrivate, sizeof(_ephemeralPrivate));
    return YES;
}

- (BOOL)isEstablished {
    return _state == AWGHandshakeStateEstablished;
}

+ (void)transportNonce:(uint8_t *)out12 forCounter:(uint64_t)counter {
    memset(out12, 0, 4);
    store64le(out12 + 4, counter);
}

- (size_t)transportOverhead {
    return MIN(_config.s4, (NSUInteger)AWGPaddingLimit) + kAWGTransportHeaderLen;
}

- (size_t)writeTransportHeader:(uint8_t *)outHeader counter:(uint64_t)counter {
    size_t padding = [self transportOverhead] - kAWGTransportHeaderLen;
    uint8_t *header = outHeader + padding;
    arc4random_buf(outHeader, padding);
    memset(header, 0, kAWGTransportHeaderLen);
    [self writeHeader:header forType:kWGPacketData];
    store32le(header + 4, _remoteIndex);
    store64le(header + 8, counter);
    [self applyReservedBytes:header];
    if (padding >= AWGHeaderNonceLength) [self protectBytes:header length:kAWGTransportHeaderLen nonce:outHeader];
    return padding + kAWGTransportHeaderLen;
}

- (size_t)contentPaddingForLength:(size_t)length {
    if (length == 0) return 0;
    size_t occupied = [self transportOverhead] + length + 16;
    size_t space = occupied < AWGDatagramLimit ? AWGDatagramLimit - occupied : 0;
    if (_config.contentPaddingMaximum) return MIN(space, (size_t)AWGPick(_config.contentPaddingMinimum, _config.contentPaddingMaximum));
    if (!_config.randomTrailers) return 0;
    if (length > _largestPayload) _largestPayload = length;
    size_t window = _largestPayload - length;
    return window ? MIN(space, (size_t)OGCoreRandomUniform((uint32_t)window + 1)) : 0;
}

- (NSUInteger)transportPayloadOffsetForBytes:(const uint8_t *)bytes length:(size_t)length counter:(uint64_t *)outCounter {
    size_t overhead = [self transportOverhead];
    uint8_t header[16];
    if (length < overhead + 16 || ![self readBytes:header length:sizeof(header) fromPacket:bytes padding:overhead - sizeof(header)] ||
        ![self header:header matchesType:kWGPacketData] || load32le(header + 4) != _localIndex) return NSNotFound;
    if (outCounter) *outCounter = load64le(header + 8);
    return overhead;
}

@end
