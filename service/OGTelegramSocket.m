#import "OGTelegramSocket.h"
#import "OGTraffic.h"

#import "OGCoreSocket.h"
#import "OGCoreSupport.h"
#import "OGCoreStream.h"
#import "OGCoreTLS.h"
#import "OGCoreTLSRoots.h"
#import "OGBypassRelay.h"
#import "OGWebSocketRelayDomains.h"
#import "MTOnegramCoreTLSRoots.h"
#import "MTOnegramWebSocketRelayDomains.h"

#import <arpa/inet.h>
#import <netinet/in.h>
#import <openssl/evp.h>
#import <openssl/rand.h>
#import <poll.h>
#import <unistd.h>

typedef struct {
    uint8_t *bytes;
    size_t length;
    size_t capacity;
} OGBuffer;

struct OGTelegramSocket {
    int descriptor;
    OGCoreTLS *tls;
    OGBuffer input;
};

typedef struct {
    EVP_CIPHER_CTX *cipher;
    uint32_t protocol;
    OGBuffer sealed;
    OGBuffer plain;
} OGPacketSplitter;

static const uint32_t OGProtocolAbridged = 0xefefefef;
static const uint32_t OGProtocolIntermediate = 0xeeeeeeee;
static const uint32_t OGProtocolPadded = 0xdddddddd;
static const size_t OGBufferLimit = 32 * 1024 * 1024;
static const size_t OGHandshakeLimit = 16 * 1024;
static const int OGModeCheckInterval = 3000;
static const NSUInteger OGTelegramParallelAttempts = 3;
static const NSTimeInterval OGTelegramUpgradeLimit = 8.0;
static const NSTimeInterval OGTelegramAttemptStagger = 0.4;
static NSString *const OGTelegramFrontName = @"sprinthost.ru";
static NSString *const OGTelegramUserAgent = @"Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1";

static BOOL OGBufferReserve(OGBuffer *buffer, size_t extra)
{
    if (extra > OGBufferLimit || buffer->length > OGBufferLimit - extra)
        return NO;
    size_t needed = buffer->length + extra;
    if (needed <= buffer->capacity)
        return YES;
    size_t capacity = MAX(needed, buffer->capacity * 2);
    uint8_t *bytes = realloc(buffer->bytes, capacity);
    if (bytes == NULL)
        return NO;
    buffer->bytes = bytes;
    buffer->capacity = capacity;
    return YES;
}

static BOOL OGBufferAppend(OGBuffer *buffer, const uint8_t *bytes, size_t length)
{
    if (!OGBufferReserve(buffer, length))
        return NO;
    memcpy(buffer->bytes + buffer->length, bytes, length);
    buffer->length += length;
    return YES;
}

static void OGBufferConsume(OGBuffer *buffer, size_t length)
{
    buffer->length -= length;
    memmove(buffer->bytes, buffer->bytes + length, buffer->length);
}

static BOOL OGWriteFully(int descriptor, const uint8_t *bytes, size_t length)
{
    while (length != 0)
    {
        ssize_t written = OGCoreSocketSend(descriptor, bytes, length);
        if (written < 0 && errno == EINTR)
            continue;
        if (written <= 0)
            return NO;
        bytes += written;
        length -= (size_t)written;
    }
    return YES;
}

NSInteger OGTelegramDatacenterForHost(NSString *host, BOOL *media)
{
    static NSDictionary *datacenters = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        datacenters = @{
            @"149.154.175.50": @1, @"149.154.175.51": @1, @"149.154.175.53": @1, @"149.154.175.54": @1, @"149.154.175.211": @1,
            @"149.154.167.40": @2, @"149.154.167.41": @2, @"149.154.167.50": @2, @"149.154.167.51": @2, @"95.161.76.100": @2,
            @"149.154.167.151": @-2, @"149.154.167.222": @-2, @"149.154.167.223": @-2, @"149.154.162.123": @-2,
            @"149.154.175.100": @3, @"149.154.175.101": @3, @"149.154.175.102": @-3,
            @"149.154.167.91": @4, @"149.154.167.92": @4,
            @"149.154.164.250": @-4, @"149.154.165.111": @-4, @"149.154.166.120": @-4, @"149.154.166.121": @-4, @"149.154.167.118": @-4,
            @"91.108.56.100": @5, @"91.108.56.101": @5, @"91.108.56.116": @5, @"91.108.56.126": @5, @"91.108.56.130": @5, @"91.108.56.151": @5, @"91.108.56.190": @5, @"149.154.171.5": @5,
            @"91.108.56.102": @-5, @"91.108.56.128": @-5
        };
    });
    NSInteger datacenter = [datacenters[host] integerValue];
    if (datacenter == 0)
    {
        for (NSInteger candidate = 1; candidate <= 5; candidate++)
        {
            if ([host rangeOfString:[NSString stringWithFormat:@":f00%d:", (int)candidate]].location != NSNotFound)
                datacenter = candidate;
        }
    }
    if (media != NULL)
        *media = datacenter < 0;
    return ABS(datacenter);
}

BOOL OGTelegramHostIsDatacenter(NSString *host)
{
    static NSArray *prefixes = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        prefixes = @[@"149.154.160.", @"149.154.161.", @"149.154.162.", @"149.154.163.", @"149.154.164.", @"149.154.165.", @"149.154.166.", @"149.154.167.",
            @"149.154.168.", @"149.154.169.", @"149.154.170.", @"149.154.171.", @"149.154.172.", @"149.154.173.", @"149.154.174.", @"149.154.175.",
            @"91.108.4.", @"91.108.5.", @"91.108.6.", @"91.108.7.", @"91.108.8.", @"91.108.9.", @"91.108.10.", @"91.108.11.",
            @"91.108.12.", @"91.108.13.", @"91.108.14.", @"91.108.15.", @"91.108.16.", @"91.108.17.", @"91.108.18.", @"91.108.19.",
            @"91.108.20.", @"91.108.21.", @"91.108.22.", @"91.108.23.", @"91.108.56.", @"91.108.57.", @"91.108.58.", @"91.108.59.",
            @"95.161.64.", @"95.161.76.", @"2001:b28:f23d:", @"2001:b28:f23f:", @"2001:67c:4e8:"];
    });
    for (NSString *prefix in prefixes)
    {
        if ([host hasPrefix:prefix])
            return YES;
    }
    return NO;
}

static EVP_CIPHER_CTX *OGCreateGreetingCipher(const uint8_t *greeting)
{
    EVP_CIPHER_CTX *cipher = EVP_CIPHER_CTX_new();
    if (cipher != NULL && EVP_EncryptInit_ex(cipher, EVP_aes_256_ctr(), NULL, greeting + 8, greeting + 40) != 1)
    {
        EVP_CIPHER_CTX_free(cipher);
        cipher = NULL;
    }
    return cipher;
}

static BOOL OGDecryptGreeting(EVP_CIPHER_CTX *cipher, const uint8_t *greeting, uint8_t *plain, uint32_t *protocol)
{
    int length = 0;
    if (EVP_EncryptUpdate(cipher, plain, &length, greeting, OGTelegramGreetingLength) != 1 || length != OGTelegramGreetingLength)
        return NO;
    memcpy(protocol, plain + 56, sizeof(*protocol));
    return *protocol == OGProtocolAbridged || *protocol == OGProtocolIntermediate || *protocol == OGProtocolPadded;
}

BOOL OGTelegramGreetingRead(uint8_t *greeting, NSInteger *datacenter, BOOL *media)
{
    EVP_CIPHER_CTX *cipher = OGCreateGreetingCipher(greeting);
    if (cipher == NULL)
        return NO;
    uint8_t plain[OGTelegramGreetingLength];
    uint32_t protocol = 0;
    BOOL valid = OGDecryptGreeting(cipher, greeting, plain, &protocol);
    EVP_CIPHER_CTX_free(cipher);
    if (!valid)
        return NO;
    int16_t requested = 0;
    memcpy(&requested, plain + 60, sizeof(requested));
    if (*datacenter == 0 && ABS((int)requested) >= 1 && ABS((int)requested) <= 5)
    {
        *datacenter = ABS((int)requested);
        *media = requested < 0;
    }
    if (*datacenter == 0)
        return NO;
    int16_t wanted = (int16_t)(*media ? -*datacenter : *datacenter);
    uint8_t wantedBytes[sizeof(wanted)];
    memcpy(wantedBytes, &wanted, sizeof(wanted));
    for (size_t index = 0; index < sizeof(wanted); index++)
        greeting[60 + index] ^= plain[60 + index] ^ wantedBytes[index];
    return YES;
}

static OGCoreTLSTrust *OGTelegramTrust(void)
{
    static OGCoreTLSTrust *trust = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        const char *roots[] = {MTOnegramCoreTLSRoots, OGCoreTLSRoots};
        trust = OGCoreTLSTrustCreate(roots, 2);
    });
    return trust;
}

@interface OGTelegramRoute : NSObject

@property (nonatomic, copy, readonly) NSString *domain;
@property (nonatomic, copy, readonly) NSString *target;
@property (nonatomic, copy, readonly) NSString *frontName;
@property (nonatomic, readonly) BOOL secure;

- (instancetype)initWithDomain:(NSString *)domain target:(NSString *)target frontName:(NSString *)frontName secure:(BOOL)secure;
- (NSString *)key;

@end

@implementation OGTelegramRoute

- (instancetype)initWithDomain:(NSString *)domain target:(NSString *)target frontName:(NSString *)frontName secure:(BOOL)secure
{
    self = [super init];
    if (self != nil)
    {
        _domain = [domain copy];
        _target = [target copy];
        _frontName = [frontName copy];
        _secure = secure;
    }
    return self;
}

- (NSString *)key
{
    return [NSString stringWithFormat:@"%@|%@|%@|%d", _domain, _target, _frontName ?: @"", _secure];
}

@end

static NSArray *OGTelegramRelayDomains(void)
{
    NSArray *domains = [[OGWebSocketRelayDomains shared] domains];
    return domains.count != 0 ? domains : [NSArray arrayWithObjects:MTOnegramCfProxyDomains count:(NSUInteger)MTOnegramCfProxyDomainCount];
}

static NSArray *OGTelegramRoutes(NSInteger datacenter, BOOL media)
{
    static NSDictionary *gateways = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        gateways = @{@1: @"149.154.174.100", @2: @"149.154.167.220", @3: @"149.154.174.100", @4: @"149.154.167.220", @5: @"149.154.170.100"};
    });
    NSString *gateway = gateways[@(datacenter)];
    NSString *primary = [NSString stringWithFormat:@"kws%d.web.telegram.org", (int)datacenter];
    NSString *secondary = [NSString stringWithFormat:@"kws%d-1.web.telegram.org", (int)datacenter];
    NSArray *names = media ? @[secondary, primary] : @[primary, secondary];
    NSMutableArray *official = [NSMutableArray array];
    for (NSString *front in @[@"", OGTelegramFrontName])
    {
        for (NSString *name in names)
            [official addObject:[[OGTelegramRoute alloc] initWithDomain:name target:gateway frontName:front.length == 0 ? nil : front secure:YES]];
    }
    NSMutableArray *relayed = [NSMutableArray array];
    NSArray *domains = OGTelegramRelayDomains();
    for (NSUInteger index = 0; index < domains.count; index++)
    {
        NSString *domain = [NSString stringWithFormat:@"kws%d.%@", (int)datacenter, domains[((NSUInteger)datacenter * 3 + index) % domains.count]];
        [relayed addObject:[[OGTelegramRoute alloc] initWithDomain:domain target:domain frontName:nil secure:YES]];
        [relayed addObject:[[OGTelegramRoute alloc] initWithDomain:domain target:domain frontName:nil secure:NO]];
    }
    if (datacenter == 2 || datacenter == 4)
        return [official arrayByAddingObjectsFromArray:relayed];
    NSIndexSet *beginning = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, MIN(relayed.count, (NSUInteger)2))];
    NSMutableArray *routes = [NSMutableArray arrayWithArray:[relayed objectsAtIndexes:beginning]];
    [relayed removeObjectsAtIndexes:beginning];
    [routes addObjectsFromArray:official];
    [routes addObjectsFromArray:relayed];
    return routes;
}

static ssize_t OGTelegramSocketRead(OGTelegramSocket *socket, uint8_t *bytes, size_t capacity)
{
    if (socket->tls != NULL)
        return OGCoreTLSRead(socket->tls, bytes, capacity);
    ssize_t count;
    do
        count = recv(socket->descriptor, bytes, capacity, 0);
    while (count < 0 && errno == EINTR);
    return count;
}

static BOOL OGTelegramSocketWrite(OGTelegramSocket *socket, const uint8_t *bytes, size_t length)
{
    return socket->tls != NULL ? OGCoreTLSWrite(socket->tls, bytes, length) != 0 : OGWriteFully(socket->descriptor, bytes, length);
}

static ssize_t OGTelegramSocketFill(OGTelegramSocket *socket)
{
    if (!OGBufferReserve(&socket->input, 16 * 1024))
        return -1;
    ssize_t count = OGTelegramSocketRead(socket, socket->input.bytes + socket->input.length, socket->input.capacity - socket->input.length);
    if (count > 0)
        socket->input.length += (size_t)count;
    return count;
}

static BOOL OGTelegramUpgrade(OGTelegramSocket *socket, NSString *domain, NSString **failure)
{
    uint8_t nonce[16];
    uint8_t key[32];
    if (RAND_bytes(nonce, sizeof(nonce)) != 1)
        return NO;
    int keyLength = EVP_EncodeBlock(key, nonce, sizeof(nonce));
    NSString *keyText = [[NSString alloc] initWithBytes:key length:(NSUInteger)keyLength encoding:NSASCIIStringEncoding];
    NSString *request = [NSString stringWithFormat:@"GET /apiws HTTP/1.1\r\nHost: %@\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %@\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: binary\r\nOrigin: https://web.telegram.org\r\nUser-Agent: %@\r\n\r\n", domain, keyText, OGTelegramUserAgent];
    NSData *data = [request dataUsingEncoding:NSASCIIStringEncoding];
    NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
    *failure = @"request not sent";
    if (!OGTelegramSocketWrite(socket, data.bytes, data.length))
        return NO;
    while ([NSProcessInfo processInfo].systemUptime - started < OGTelegramUpgradeLimit)
    {
        uint8_t *end = socket->input.length < 4 ? NULL : memmem(socket->input.bytes, socket->input.length, "\r\n\r\n", 4);
        if (end != NULL)
        {
            NSString *answer = [[NSString alloc] initWithBytes:socket->input.bytes length:MIN(socket->input.length, (size_t)12) encoding:NSASCIIStringEncoding];
            *failure = [NSString stringWithFormat:@"refused (%@)", answer ?: @"unreadable answer"];
            BOOL accepted = socket->input.length > 12 && memcmp(socket->input.bytes, "HTTP/1.1 101", 12) == 0;
            OGBufferConsume(&socket->input, (size_t)(end - socket->input.bytes) + 4);
            return accepted;
        }
        if (socket->input.length > OGHandshakeLimit)
        {
            *failure = @"answer too long";
            return NO;
        }
        ssize_t count = OGTelegramSocketFill(socket);
        if (count <= 0 && count != OGCoreStreamAgain)
        {
            *failure = [NSString stringWithFormat:@"no answer to the request (%zd, errno %d)", count, errno];
            return NO;
        }
    }
    *failure = @"no answer to the request in time";
    return NO;
}

static void OGSetTimeouts(int descriptor, int seconds)
{
    struct timeval timeout = {seconds, 0};
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
}

@interface OGTelegramRace : NSObject
{
    NSCondition *_condition;
    NSMutableArray *_routes;
    NSUInteger _active;
    OGTelegramSocket *_winner;
    OGTelegramRoute *_winningRoute;
    BOOL _finished;
}

- (instancetype)initWithRoutes:(NSArray *)routes;
- (OGTelegramSocket *)run:(OGTelegramRoute **)route;
- (BOOL)isFinished;

@end

static int OGTelegramRaceFinished(void *context)
{
    return [(__bridge OGTelegramRace *)context isFinished] ? 1 : 0;
}

static void OGTelegramLogRoute(OGTelegramRoute *route, OGTelegramRace *race, NSTimeInterval started, NSString *outcome)
{
    if ([race isFinished])
        return;
    OGCoreLog(@"[websocket] %@ -> %@%@%@: %@ after %.1fs", route.domain, route.target, route.secure ? @":443" : @":80", route.frontName == nil ? @"" : [@" as " stringByAppendingString:route.frontName], outcome, [NSProcessInfo processInfo].systemUptime - started);
}

static int OGTelegramConnectSecurely(NSString *target)
{
    OGCoreSocketAddress addresses[OGCoreSocketAddressLimit];
    int count = OGCoreSocketResolve([target UTF8String], 443, 4.0, addresses, OGCoreSocketAddressLimit, NULL);
    for (int index = 0; index < count; index++)
    {
        const struct sockaddr_in *address = (const struct sockaddr_in *)&addresses[index].storage;
        char text[INET_ADDRSTRLEN];
        if (address->sin_family == AF_INET && inet_ntop(AF_INET, &address->sin_addr, text, sizeof(text)) != NULL)
            return [OGBypassRelay openConnectionToHost:[NSString stringWithUTF8String:text] port:443 methods:nil];
    }
    return -1;
}

static OGTelegramSocket *OGTelegramSocketOpenRoute(OGTelegramRoute *route, OGTelegramRace *race)
{
    void *context = (__bridge void *)race;
    NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
    errno = 0;
    int descriptor = route.secure ? OGTelegramConnectSecurely(route.target) : OGCoreSocketConnectCancellable([route.target UTF8String], 80, 6.0, NULL, NULL, OGTelegramRaceFinished, context);
    if (descriptor < 0)
    {
        OGTelegramLogRoute(route, race, started, [NSString stringWithFormat:@"no TCP connection (errno %d)", errno]);
        return NULL;
    }
    OGTelegramSocket *socket = calloc(1, sizeof(*socket));
    if (socket == NULL)
    {
        close(descriptor);
        return NULL;
    }
    socket->descriptor = descriptor;
    OGSetTimeouts(descriptor, 8);
    if (route.secure)
    {
        const char *protocols[] = {"http/1.1"};
        OGCoreTLSOptions options;
        memset(&options, 0, sizeof(options));
        options.serverName = [(route.frontName ?: route.domain) UTF8String];
        options.certificateName = [route.domain UTF8String];
        options.names = protocols;
        options.nameCount = 1;
        options.profile = OGCoreTLSProfileIOS;
        options.trust = OGTelegramTrust();
        options.timeoutSeconds = 8;
        options.cancelled = OGTelegramRaceFinished;
        options.cancelContext = context;
        OGCoreTLSReport report;
        memset(&report, 0, sizeof(report));
        socket->tls = OGCoreTLSConnect(descriptor, &options, &report);
        if (socket->tls == NULL)
        {
            OGTelegramLogRoute(route, race, started, [NSString stringWithFormat:@"TLS failed (status %d, alert %d, verification %ld)", (int)report.status, report.alert, report.verification]);
            OGTelegramSocketClose(socket);
            return NULL;
        }
    }
    NSString *failure = nil;
    if (!OGTelegramUpgrade(socket, route.domain, &failure))
    {
        OGTelegramLogRoute(route, race, started, failure);
        OGTelegramSocketClose(socket);
        return NULL;
    }
    OGTelegramLogRoute(route, race, started, @"connected");
    OGSetTimeouts(descriptor, 60);
    return socket;
}

@implementation OGTelegramRace

- (instancetype)initWithRoutes:(NSArray *)routes
{
    self = [super init];
    if (self != nil)
    {
        _condition = [[NSCondition alloc] init];
        _routes = [routes mutableCopy];
    }
    return self;
}

- (BOOL)isFinished
{
    [_condition lock];
    BOOL finished = _finished;
    [_condition unlock];
    return finished;
}

- (void)attemptRoute:(OGTelegramRoute *)route
{
    @autoreleasepool
    {
        OGTelegramSocket *socket = OGTelegramSocketOpenRoute(route, self);
        [_condition lock];
        _active--;
        BOOL wins = socket != NULL && !_finished;
        if (wins)
        {
            _winner = socket;
            _winningRoute = route;
            _finished = YES;
        }
        [_condition broadcast];
        [_condition unlock];
        if (!wins)
            OGTelegramSocketClose(socket);
    }
}

- (OGTelegramSocket *)run:(OGTelegramRoute **)route
{
    [_condition lock];
    while (!_finished && (_routes.count != 0 || _active != 0))
    {
        if (_routes.count == 0 || _active >= OGTelegramParallelAttempts)
        {
            [_condition wait];
            continue;
        }
        OGTelegramRoute *next = _routes[0];
        [_routes removeObjectAtIndex:0];
        _active++;
        NSUInteger active = _active;
        NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(attemptRoute:) object:next];
        thread.stackSize = 256 * 1024;
        [thread start];
        NSDate *stagger = [NSDate dateWithTimeIntervalSinceNow:OGTelegramAttemptStagger];
        while (!_finished && _active == active && [stagger timeIntervalSinceNow] > 0.0)
            [_condition waitUntilDate:stagger];
    }
    _finished = YES;
    OGTelegramSocket *winner = _winner;
    *route = _winningRoute;
    [_condition unlock];
    return winner;
}

@end

OGTelegramSocket *OGTelegramSocketOpen(NSInteger datacenter, BOOL media)
{
    static NSMutableDictionary *workingRoutes = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        workingRoutes = [[NSMutableDictionary alloc] init];
    });
    [[OGWebSocketRelayDomains shared] refreshIfStale];
    NSNumber *key = @(media ? -datacenter : datacenter);
    NSMutableArray *routes = [OGTelegramRoutes(datacenter, media) mutableCopy];
    NSString *remembered = nil;
    @synchronized (workingRoutes)
    {
        remembered = workingRoutes[key];
    }
    NSUInteger known = remembered == nil ? NSNotFound : [[routes valueForKey:@"key"] indexOfObject:remembered];
    if (known != NSNotFound)
    {
        OGTelegramRoute *route = routes[known];
        [routes removeObjectAtIndex:known];
        [routes insertObject:route atIndex:0];
    }
    OGTelegramRoute *route = nil;
    OGTelegramSocket *socket = [[[OGTelegramRace alloc] initWithRoutes:routes] run:&route];
    if (socket != NULL)
    {
        @synchronized (workingRoutes)
        {
            workingRoutes[key] = [route key];
        }
        return socket;
    }
    return NULL;
}

void OGTelegramSocketClose(OGTelegramSocket *socket)
{
    if (socket == NULL)
        return;
    OGCoreTLSClose(socket->tls);
    close(socket->descriptor);
    free(socket->input.bytes);
    free(socket);
}

static BOOL OGSendFrame(OGTelegramSocket *socket, uint8_t opcode, const uint8_t *payload, size_t length)
{
    uint8_t *frame = malloc(length + 14);
    if (frame == NULL)
        return NO;
    size_t offset = 0;
    frame[offset++] = 0x80 | opcode;
    if (length < 126)
        frame[offset++] = 0x80 | (uint8_t)length;
    else if (length <= 0xffff)
    {
        frame[offset++] = 0x80 | 126;
        frame[offset++] = (uint8_t)(length >> 8);
        frame[offset++] = (uint8_t)length;
    }
    else
    {
        frame[offset++] = 0x80 | 127;
        for (int shift = 56; shift >= 0; shift -= 8)
            frame[offset++] = (uint8_t)((uint64_t)length >> shift);
    }
    uint8_t *mask = frame + offset;
    BOOL sent = RAND_bytes(mask, 4) == 1;
    offset += 4;
    for (size_t index = 0; index < length; index++)
        frame[offset + index] = payload[index] ^ mask[index & 3];
    sent = sent && OGTelegramSocketWrite(socket, frame, offset + length);
    free(frame);
    return sent;
}

static BOOL OGDeliverFrames(OGTelegramSocket *socket, int client)
{
    for (;;)
    {
        const uint8_t *bytes = socket->input.bytes;
        size_t available = socket->input.length;
        if (available < 2)
            return YES;
        uint8_t opcode = bytes[0] & 0x0f;
        size_t header = 2;
        uint64_t length = bytes[1] & 0x7f;
        if (bytes[1] & 0x80)
            return NO;
        size_t extended = length == 126 ? 2 : length == 127 ? 8 : 0;
        if (extended != 0)
        {
            if (available < header + extended)
                return YES;
            length = 0;
            for (size_t index = 0; index < extended; index++)
                length = length << 8 | bytes[header + index];
            header += extended;
        }
        if (length > OGBufferLimit)
            return NO;
        if (available - header < length)
            return YES;
        const uint8_t *payload = bytes + header;
        if (opcode == 0x8)
            return NO;
        if (opcode == 0x9 && !OGSendFrame(socket, 0xa, payload, (size_t)length))
            return NO;
        if (opcode <= 0x2 && !OGWriteFully(client, payload, (size_t)length))
            return NO;
        if (opcode <= 0x2)
            OGTrafficAddIncoming((size_t)length);
        OGBufferConsume(&socket->input, header + (size_t)length);
    }
}

static size_t OGPacketLength(const OGPacketSplitter *splitter)
{
    const uint8_t *plain = splitter->plain.bytes;
    size_t available = splitter->plain.length;
    if (splitter->protocol == OGProtocolAbridged)
    {
        if (available < 1)
            return 0;
        size_t words = plain[0] & 0x7f;
        if (words != 0x7f)
            return 1 + words * 4;
        if (available < 4)
            return 0;
        return 4 + ((size_t)plain[1] | (size_t)plain[2] << 8 | (size_t)plain[3] << 16) * 4;
    }
    if (available < 4)
        return 0;
    return 4 + (((size_t)plain[0] | (size_t)plain[1] << 8 | (size_t)plain[2] << 16 | (size_t)plain[3] << 24) & 0x7fffffff);
}

static BOOL OGForwardPackets(OGPacketSplitter *splitter, OGTelegramSocket *socket, const uint8_t *bytes, size_t length)
{
    if (!OGBufferAppend(&splitter->sealed, bytes, length) || !OGBufferReserve(&splitter->plain, length))
        return NO;
    int decrypted = 0;
    if (EVP_EncryptUpdate(splitter->cipher, splitter->plain.bytes + splitter->plain.length, &decrypted, bytes, (int)length) != 1)
        return NO;
    splitter->plain.length += (size_t)decrypted;
    size_t packet;
    while ((packet = OGPacketLength(splitter)) != 0)
    {
        if (packet > OGBufferLimit)
            return NO;
        if (packet > splitter->plain.length)
            return YES;
        if (!OGSendFrame(socket, 0x2, splitter->sealed.bytes, packet))
            return NO;
        OGTrafficAddOutgoing(packet);
        OGBufferConsume(&splitter->sealed, packet);
        OGBufferConsume(&splitter->plain, packet);
    }
    return YES;
}

static BOOL OGRelayOnce(OGTelegramSocket *socket, int client, OGPacketSplitter *splitter)
{
    struct pollfd items[2] = {{client, POLLIN, 0}, {socket->descriptor, POLLIN, 0}};
    BOOL pending = socket->tls != NULL && OGCoreTLSPending(socket->tls) != 0;
    int ready = poll(items, 2, pending ? 0 : OGModeCheckInterval);
    if (ready < 0)
        return errno == EINTR;
    if (items[0].revents != 0)
    {
        uint8_t bytes[16 * 1024];
        ssize_t count = recv(client, bytes, sizeof(bytes), 0);
        if (count == 0 || (count < 0 && errno != EINTR && errno != EAGAIN))
            return NO;
        if (count > 0 && !OGForwardPackets(splitter, socket, bytes, (size_t)count))
            return NO;
    }
    if (pending || items[1].revents != 0)
    {
        ssize_t count = OGTelegramSocketFill(socket);
        if (count <= 0 && count != OGCoreStreamAgain)
            return NO;
        if (!OGDeliverFrames(socket, client))
            return NO;
    }
    return YES;
}

void OGTelegramSocketRelay(OGTelegramSocket *socket, int client, const uint8_t *greeting, BOOL (^keepsRunning)(void))
{
    OGPacketSplitter splitter;
    memset(&splitter, 0, sizeof(splitter));
    splitter.cipher = OGCreateGreetingCipher(greeting);
    uint8_t plain[OGTelegramGreetingLength];
    if (splitter.cipher != NULL && OGDecryptGreeting(splitter.cipher, greeting, plain, &splitter.protocol) &&
        OGSendFrame(socket, 0x2, greeting, OGTelegramGreetingLength) && OGDeliverFrames(socket, client))
    {
        while (keepsRunning() && OGRelayOnce(socket, client, &splitter))
            continue;
    }
    EVP_CIPHER_CTX_free(splitter.cipher);
    free(splitter.sealed.bytes);
    free(splitter.plain.bytes);
}
