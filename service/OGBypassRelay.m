#import "OGBypassRelay.h"
#import "OGBypassGuide.h"
#import "OGTraffic.h"

#import <arpa/inet.h>
#import <netinet/in.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

enum {
    OGRelayGreetingWait = 500,
    OGRelayWebGreetingWait = 5000,
    OGRelayWebPort = 80,
    OGRelaySecurePort = 443,
    OGRelayGreetingRest = 2000,
    OGRelayPollStep = 2000,
    OGRelayRecordHeader = 5
};

static const double OGRelayConnectLimit = 15.0;
static const int OGRelayOpenLimit = 14000;
static const NSTimeInterval OGRelayStallLimit = 10.0;
static const NSTimeInterval OGRelayVideoStallLimit = 6.0;
static const NSTimeInterval OGRelayVideoAnswerLimit = 8.0;
static const NSTimeInterval OGRelayVideoLeaveLimit = 3.0;
static const uint64_t OGRelayVideoCutLimit = 64 * 1024;
static const ssize_t OGRelayVideoRequestLength = 256;
static const ssize_t OGRelaySourceBroken = -2;

typedef struct {
    uint8_t header[OGRelayRecordHeader];
    size_t headerLength;
    size_t remaining;
    bool followed;
} OGRelayRecords;

BOOL OGBypassAddress(NSString *host, uint16_t port, OGCoreSocketAddress *address)
{
    struct sockaddr_in6 *modern = (struct sockaddr_in6 *)&address->storage;
    struct sockaddr_in *target = (struct sockaddr_in *)&address->storage;
    memset(address, 0, sizeof(*address));
    target->sin_len = sizeof(*target);
    target->sin_family = AF_INET;
    target->sin_port = htons(port);
    address->length = sizeof(*target);
    if (inet_pton(AF_INET, [host UTF8String], &target->sin_addr) == 1)
        return YES;
    memset(address, 0, sizeof(*address));
    modern->sin6_len = sizeof(*modern);
    modern->sin6_family = AF_INET6;
    modern->sin6_port = htons(port);
    address->length = sizeof(*modern);
    return inet_pton(AF_INET6, [host UTF8String], &modern->sin6_addr) == 1;
}

static BOOL OGRelayWrite(int descriptor, const uint8_t *bytes, size_t length)
{
    while (length != 0)
    {
        ssize_t count = OGCoreSocketSend(descriptor, bytes, length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

static void OGRelayFollow(OGRelayRecords *records, const uint8_t *bytes, size_t length)
{
    while (records->followed && length != 0)
    {
        if (records->remaining != 0)
        {
            size_t size = MIN(records->remaining, length);
            records->remaining -= size;
            bytes += size;
            length -= size;
            continue;
        }
        records->header[records->headerLength++] = *bytes++;
        length--;
        if (records->headerLength < OGRelayRecordHeader)
            continue;
        records->headerLength = 0;
        records->remaining = (size_t)records->header[3] << 8 | records->header[4];
        records->followed = records->header[0] >= 20 && records->header[0] <= 23 && records->header[1] == 3;
    }
}

static BOOL OGRelayStoppedHalfway(const OGRelayRecords *records)
{
    return records->followed && (records->remaining != 0 || records->headerLength != 0);
}

static const NSTimeInterval OGRelayHalfOpenLimit = 30.0;

static ssize_t OGRelayCopy(struct pollfd *item, int source, int destination, uint8_t *bytes, size_t capacity)
{
    ssize_t count = recv(source, bytes, capacity, 0);
    if (count < 0)
        return errno == EINTR || errno == EAGAIN ? 0 : OGRelaySourceBroken;
    if (count == 0)
    {
        item->fd = -1;
        return shutdown(destination, SHUT_WR) == 0 ? 0 : -1;
    }
    return OGRelayWrite(destination, bytes, (size_t)count) ? count : -1;
}

static BOOL OGRelayPump(int client, int remote, OGRelayRecords *records, BOOL video, BOOL counted, BOOL (^keepsRunning)(void))
{
    uint8_t bytes[16 * 1024];
    struct pollfd items[2] = {{client, POLLIN, 0}, {remote, POLLIN, 0}};
    NSTimeInterval receivedAt = [NSProcessInfo processInfo].systemUptime;
    NSTimeInterval activeAt = receivedAt;
    NSTimeInterval askedAt = 0.0;
    uint64_t received = 0;
    while (keepsRunning() && (items[0].fd >= 0 || items[1].fd >= 0))
    {
        @autoreleasepool
        {
            int ready = poll(items, 2, OGRelayPollStep);
            if (ready < 0 && errno != EINTR)
                return YES;
            NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
            if (ready > 0)
                activeAt = now;
            else if ((items[0].fd < 0 || items[1].fd < 0) && now - activeAt >= OGRelayHalfOpenLimit)
                return YES;
            if (ready > 0 && items[1].revents != 0)
            {
                ssize_t count = OGRelayCopy(&items[1], remote, client, bytes, sizeof(bytes));
                BOOL broken = count == OGRelaySourceBroken || items[1].fd < 0;
                if (video && broken && (OGRelayStoppedHalfway(records) || (items[0].fd >= 0 && askedAt != 0.0 && received < OGRelayVideoCutLimit && count == OGRelaySourceBroken)))
                    return NO;
                if (count < 0)
                    return YES;
                OGRelayFollow(records, bytes, (size_t)count);
                if (counted)
                    OGTrafficAddIncoming((size_t)count);
                received += (uint64_t)count;
                receivedAt = [NSProcessInfo processInfo].systemUptime;
                askedAt = 0.0;
            }
            else if (OGRelayStoppedHalfway(records) && now - receivedAt >= (video ? OGRelayVideoStallLimit : OGRelayStallLimit))
                return NO;
            else if (video && items[0].fd >= 0 && items[1].fd >= 0 && askedAt != 0.0 && now - askedAt >= OGRelayVideoAnswerLimit && received < OGRelayVideoCutLimit)
                return NO;
            if (ready > 0 && items[0].revents != 0)
            {
                ssize_t count = OGRelayCopy(&items[0], client, remote, bytes, sizeof(bytes));
                if (video && (count < 0 || items[0].fd < 0) && OGRelayStoppedHalfway(records) && now - receivedAt >= OGRelayVideoLeaveLimit)
                    return NO;
                if (count < 0)
                    return YES;
                if (count >= OGRelayVideoRequestLength && askedAt == 0.0)
                    askedAt = now;
                if (counted)
                    OGTrafficAddOutgoing((size_t)count);
            }
        }
    }
    return YES;
}

static size_t OGRelayReadGreeting(int client, int wait, uint8_t *bytes, OGBypassGreeting *greeting)
{
    size_t length = 0;
    memset(greeting, 0, sizeof(*greeting));
    while (length < OGBypassGreetingLimit)
    {
        struct pollfd item = {client, POLLIN, 0};
        if (poll(&item, 1, length == 0 ? wait : OGRelayGreetingRest) <= 0)
            break;
        ssize_t count = recv(client, bytes + length, OGBypassGreetingLimit - length, 0);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            break;
        length += (size_t)count;
        *greeting = OGBypassReadGreeting(bytes, length);
        if (greeting->protocol == OGBypassProtocolUnknown || greeting->complete)
            break;
    }
    return length;
}

static int OGRelayCancelled(void *context)
{
    BOOL (^keepsRunning)(void) = (__bridge BOOL (^)(void))context;
    return !keepsRunning();
}

@implementation OGBypassRelay

+ (void)forwardClient:(int)client host:(NSString *)host port:(uint16_t)port bytes:(const uint8_t *)bytes length:(size_t)length counted:(BOOL)counted keepsRunning:(BOOL (^)(void))keepsRunning
{
    int remote = OGCoreSocketConnect([host UTF8String], port, OGRelayConnectLimit, NULL, NULL);
    if (remote < 0)
        return;
    OGRelayRecords records = {.followed = false};
    if (OGRelayWrite(remote, bytes, length))
        OGRelayPump(client, remote, &records, NO, counted, keepsRunning);
    close(remote);
}

+ (void)serveClient:(int)client host:(NSString *)host port:(uint16_t)port keepsRunning:(BOOL (^)(void))keepsRunning
{
    [self serveClient:client host:host port:port methods:nil counted:YES keepsRunning:keepsRunning];
}

+ (void)serveClient:(int)client host:(NSString *)host port:(uint16_t)port methods:(NSArray *)methods counted:(BOOL)counted keepsRunning:(BOOL (^)(void))keepsRunning
{
    NSMutableData *storage = [NSMutableData dataWithLength:OGBypassGreetingLimit];
    uint8_t *bytes = storage.mutableBytes;
    OGBypassGreeting greeting;
    size_t length = OGRelayReadGreeting(client, port == OGRelaySecurePort || port == OGRelayWebPort ? OGRelayWebGreetingWait : OGRelayGreetingWait, bytes, &greeting);
    OGBypassRequest request;
    memset(&request, 0, sizeof(request));
    if (greeting.nameLength == 0 || !OGBypassAddress(host, port, &request.address))
    {
        [self forwardClient:client host:host port:port bytes:bytes length:length counted:counted keepsRunning:keepsRunning];
        return;
    }
    OGBypassGuide *guide = [OGBypassGuide sharedGuide];
    NSString *name = [NSString stringWithUTF8String:greeting.name];
    size_t count = methods == nil ? [guide copyMethods:request.methods forName:name] : 0;
    for (NSNumber *method in methods)
        request.methods[count++] = (OGBypassMethod)[method integerValue];
    BOOL learns = methods == nil && greeting.repeatable;
    request.methodCount = greeting.repeatable ? count : 1;
    request.hedgeMilliseconds = [guide hedgeMilliseconds];
    request.limitMilliseconds = OGRelayOpenLimit;
    request.cancelled = OGRelayCancelled;
    request.context = (__bridge void *)keepsRunning;
    OGBypassResult result;
    unsigned long network = OGCoreSocketNetworkGeneration();
    if (!OGBypassOpen(&request, bytes, length, &greeting, &result))
    {
        if (result.connected && learns)
            [guide nameDidNotOpen:name];
        return;
    }
    if (!result.refused && learns)
        [guide method:result.method openedName:name];
    if (counted)
    {
        OGTrafficAddOutgoing(length);
        OGTrafficAddIncoming(result.replyLength);
    }
    OGRelayRecords records = {.followed = greeting.protocol == OGBypassProtocolSecure};
    OGRelayFollow(&records, result.reply, result.replyLength);
    if (OGRelayWrite(client, result.reply, result.replyLength) && !OGRelayPump(client, result.descriptor, &records, [OGBypassGuide nameServesVideo:name], counted, keepsRunning) && learns && network == OGCoreSocketNetworkGeneration())
        [guide method:result.method stalledOnName:name];
    close(result.descriptor);
}

+ (int)openConnectionToHost:(NSString *)host port:(uint16_t)port methods:(NSArray *)methods
{
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0)
        return -1;
    if (OGCoreSocketPrepare(pair[0]) < 0 || OGCoreSocketPrepare(pair[1]) < 0)
    {
        close(pair[0]);
        close(pair[1]);
        return -1;
    }
    NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(servePair:) object:@[@(pair[1]), host, @(port), methods ?: [NSNull null]]];
    thread.stackSize = 256 * 1024;
    [thread start];
    return pair[0];
}

+ (void)servePair:(NSArray *)pair
{
    @autoreleasepool
    {
        int client = [pair[0] intValue];
        [self serveClient:client host:pair[1] port:[pair[2] unsignedShortValue] methods:pair[3] == [NSNull null] ? nil : pair[3] counted:NO keepsRunning:^BOOL { return YES; }];
        close(client);
    }
}

@end
