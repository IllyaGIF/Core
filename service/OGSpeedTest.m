#import "OGSpeedTest.h"
#import "OGBypassRelay.h"
#import "OGGateway.h"
#import "OGSecureNames.h"
#import "OGTraffic.h"

#import "OGCoreSocket.h"
#import "OGOnegramCore.h"

#import <SystemConfiguration/SystemConfiguration.h>
#import <netinet/in.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

typedef struct {
    const char *host;
    const char *path;
} OGSpeedSource;

static const OGSpeedSource OGSpeedSources[] = {
    {"speed.cloudflare.com", "/__down?bytes=50000000"},
    {"cachefly.cachefly.net", "/100mb.test"},
    {"ash-speed.hetzner.com", "/100MB.bin"}
};

static const NSUInteger OGSpeedConnectionCount = 4;
static const NSTimeInterval OGSpeedDuration = 4.0;
static const NSTimeInterval OGSpeedWarmUp = 0.4;
static const NSTimeInterval OGSpeedShortest = 0.25;
static const NSTimeInterval OGSpeedAnswerLimit = 9.0;
static const int64_t OGSpeedByteLimit = 4 * 1024 * 1024;
static const int64_t OGSpeedMobileByteLimit = 1024 * 1024;
static const size_t OGSpeedHeaderLimit = 8192;
static const int OGSpeedPollStep = 200;

@interface OGSpeedTest ()
{
    OGSpeedSource _source;
    OGOnegramCoreMode _mode;
    NSString *_address;
    NSCondition *_condition;
    NSUInteger _running;
    NSTimeInterval _firstByteAt;
    NSTimeInterval _warmAt;
    NSTimeInterval _lastByteAt;
    int64_t _byteLimit;
    int64_t _received;
    int64_t _warmReceived;
    BOOL _finished;
}

@end

static OGSpeedTest *OGSpeedCurrent = nil;

static NSObject *OGSpeedCurrentLock(void)
{
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSObject alloc] init]; });
    return lock;
}

static BOOL OGSpeedNetworkIsMobile(void)
{
    struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET};
    SCNetworkReachabilityRef reachability = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&address);
    SCNetworkReachabilityFlags flags = 0;
    BOOL known = reachability != NULL && SCNetworkReachabilityGetFlags(reachability, &flags);
    if (reachability != NULL)
        CFRelease(reachability);
    return known && (flags & kSCNetworkReachabilityFlagsIsWWAN) != 0;
}

static NSMutableDictionary *OGSpeedAddresses(void)
{
    static NSMutableDictionary *addresses = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ addresses = [[NSMutableDictionary alloc] init]; });
    return addresses;
}

static NSString *OGSpeedAddress(NSString *host)
{
    NSMutableDictionary *addresses = OGSpeedAddresses();
    @synchronized (addresses)
    {
        NSString *address = addresses[host] ?: OGSecureNameResolve(host);
        if (address != nil)
            addresses[host] = address;
        return address;
    }
}

static void OGSpeedForgetAddress(NSString *host)
{
    NSMutableDictionary *addresses = OGSpeedAddresses();
    @synchronized (addresses)
    {
        [addresses removeObjectForKey:host];
    }
}

static NSTimeInterval OGSpeedNow(void)
{
    return [NSProcessInfo processInfo].systemUptime;
}

@implementation OGSpeedTest

- (instancetype)initWithSource:(OGSpeedSource)source
{
    self = [super init];
    if (self != nil)
    {
        _source = source;
        _byteLimit = OGSpeedNetworkIsMobile() ? OGSpeedMobileByteLimit : OGSpeedByteLimit;
        _mode = [OGOnegramCore sharedCore].mode;
        _condition = [[NSCondition alloc] init];
    }
    return self;
}

- (int)openConnection
{
    if (_mode == OGOnegramCoreModeBypass)
        return [OGBypassRelay openConnectionToHost:_address port:80 methods:nil];
    return [[OGGateway sharedGateway] openConnectionToHost:_address port:80];
}

- (BOOL)isFinished
{
    [_condition lock];
    BOOL finished = _finished || (_firstByteAt != 0.0 && OGSpeedNow() - _firstByteAt >= OGSpeedDuration);
    [_condition unlock];
    return finished || [OGOnegramCore sharedCore].mode != _mode;
}

- (void)countBytes:(size_t)length
{
    NSTimeInterval now = OGSpeedNow();
    OGTrafficAddIncoming(length);
    [_condition lock];
    if (_firstByteAt == 0.0)
        _firstByteAt = now;
    _received += (int64_t)length;
    _lastByteAt = now;
    if (_warmAt == 0.0 && now - _firstByteAt >= OGSpeedWarmUp)
    {
        _warmAt = now;
        _warmReceived = _received;
    }
    if (_received >= _byteLimit)
        _finished = YES;
    [_condition unlock];
}

- (ssize_t)receiveFromDescriptor:(int)descriptor bytes:(uint8_t *)bytes capacity:(size_t)capacity deadline:(NSTimeInterval)deadline
{
    while (![self isFinished] && OGSpeedNow() < deadline)
    {
        struct pollfd item = {descriptor, POLLIN, 0};
        int ready = poll(&item, 1, OGSpeedPollStep);
        if (ready < 0 && errno != EINTR)
            return -1;
        if (ready <= 0)
            continue;
        ssize_t count = recv(descriptor, bytes, capacity, 0);
        if (count >= 0 || errno != EINTR)
            return count;
    }
    return -1;
}

- (BOOL)readHeaderFromDescriptor:(int)descriptor
{
    NSMutableData *header = [NSMutableData data];
    NSData *ending = [NSData dataWithBytes:"\r\n\r\n" length:4];
    NSTimeInterval deadline = OGSpeedNow() + OGSpeedAnswerLimit;
    while (header.length < OGSpeedHeaderLimit)
    {
        uint8_t bytes[2048];
        ssize_t count = [self receiveFromDescriptor:descriptor bytes:bytes capacity:sizeof(bytes) deadline:deadline];
        if (count <= 0)
            return NO;
        [header appendBytes:bytes length:(NSUInteger)count];
        NSRange end = [header rangeOfData:ending options:0 range:NSMakeRange(0, header.length)];
        if (end.location == NSNotFound)
            continue;
        if (memcmp(header.bytes, "HTTP/1.1 200", 12) != 0)
            return NO;
        [self countBytes:header.length - NSMaxRange(end)];
        return YES;
    }
    return NO;
}

- (void)download
{
    @autoreleasepool
    {
        int descriptor = [self openConnection];
        NSString *request = [NSString stringWithFormat:@"GET %s HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", _source.path, _source.host];
        const char *text = [request UTF8String];
        if (descriptor >= 0 && OGCoreSocketSend(descriptor, text, strlen(text)) == (ssize_t)strlen(text) && [self readHeaderFromDescriptor:descriptor])
        {
            uint8_t bytes[16 * 1024];
            ssize_t count;
            while ((count = [self receiveFromDescriptor:descriptor bytes:bytes capacity:sizeof(bytes) deadline:OGSpeedNow() + OGSpeedDuration]) > 0)
                [self countBytes:(size_t)count];
        }
        if (descriptor >= 0)
            close(descriptor);
        [_condition lock];
        _running--;
        [_condition signal];
        [_condition unlock];
    }
}

- (double)run
{
    NSString *host = [NSString stringWithUTF8String:_source.host];
    _address = _mode == OGOnegramCoreModeBypass ? OGSpeedAddress(host) : host;
    if (_address == nil)
        return 0.0;
    _running = OGSpeedConnectionCount;
    for (NSUInteger index = 0; index < OGSpeedConnectionCount; index++)
    {
        NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(download) object:nil];
        thread.stackSize = 256 * 1024;
        [thread start];
    }
    [_condition lock];
    while (_running != 0)
        [_condition wait];
    [_condition unlock];
    double average = [self average];
    if (average <= 0.0)
        OGSpeedForgetAddress(host);
    return average;
}

- (double)average
{
    [_condition lock];
    BOOL warm = _warmAt != 0.0 && _lastByteAt - _warmAt >= OGSpeedWarmUp;
    int64_t bytes = warm ? _received - _warmReceived : _received;
    NSTimeInterval duration = _lastByteAt - (warm ? _warmAt : _firstByteAt);
    [_condition unlock];
    return bytes > 0 && duration >= OGSpeedShortest ? (double)bytes / duration : 0.0;
}

+ (void)setCurrent:(OGSpeedTest *)test
{
    @synchronized (OGSpeedCurrentLock())
    {
        OGSpeedCurrent = test;
    }
}

+ (double)currentAverage
{
    OGSpeedTest *test = nil;
    @synchronized (OGSpeedCurrentLock())
    {
        test = OGSpeedCurrent;
    }
    return test == nil ? 0.0 : [test average];
}

+ (double)measureDownload
{
    @synchronized (self)
    {
        static NSUInteger working = 0;
        NSUInteger count = sizeof(OGSpeedSources) / sizeof(OGSpeedSources[0]);
        for (NSUInteger attempt = 0; attempt < count; attempt++)
        {
            NSUInteger index = (working + attempt) % count;
            OGOnegramCore *core = [OGOnegramCore sharedCore];
            if (core.mode == OGOnegramCoreModeNone || core.state != OGOnegramCoreStateConnected)
                return 0.0;
            OGSpeedTest *test = [[OGSpeedTest alloc] initWithSource:OGSpeedSources[index]];
            [self setCurrent:test];
            double speed = [test run];
            [self setCurrent:nil];
            if (speed > 0.0)
            {
                working = index;
                return speed;
            }
        }
    }
    return 0.0;
}

@end
