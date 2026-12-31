#import "OGTunnelController.h"
#import "OGDirectNetwork.h"
#import "OGPacketRouter.h"

#import "../shared/OGNetworkRules.h"
#import "../shared/OGTunnelProtocol.h"
#import "OGCoreSupport.h"
#import "OGOnegramCore.h"

#import <arpa/inet.h>
#import <errno.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>

NSString *const OGTunnelDidChangeNotification = @"OGTunnelDidChangeNotification";

static const NSTimeInterval OGTunnelRetryDelay = 3.0;

@interface OGTunnelController ()
{
    dispatch_queue_t _queue;
    dispatch_queue_t _receiveQueue;
    int _descriptor;
    OGPacketRouter *_router;
    OGTunnelScope _scope;
    BOOL _carriesTraffic;
    BOOL _retryPlanned;
    BOOL _holds;
    BOOL _released;
    NSUInteger _lastInterface;
    NSUInteger _session;
}

@property (atomic, strong) NSError *error;
@property (atomic) NSUInteger interfaceIndex;
@property (atomic, strong) NSArray *resolvers;
@property (atomic, strong) NSString *otherTunnel;
@property (atomic) BOOL managedBySystem;

@end

@implementation OGTunnelController

+ (OGTunnelController *)sharedController
{
    static OGTunnelController *controller = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        controller = [[OGTunnelController alloc] init];
    });
    return controller;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.tunnel", DISPATCH_QUEUE_SERIAL);
        _receiveQueue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.tunnel.receive", DISPATCH_QUEUE_CONCURRENT);
        _descriptor = -1;
    }
    return self;
}

- (void)start
{
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(update) name:OGOnegramCoreDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(update) name:OGProtectionDidChangeNotification object:nil];
    [self update];
}

- (void)update
{
    dispatch_async(_queue, ^{ [self applyState]; });
}

- (void)notify
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        [[NSNotificationCenter defaultCenter] postNotificationName:OGTunnelDidChangeNotification object:self];
    });
}

- (void)reportFailure:(int)code
{
    if (self.error.code != code)
        OGCoreNote(@"[tunnel] failed: %s", strerror(code));
    self.error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
    NSLog(@"Tunnel failed: %s", strerror(code));
    [self notify];
}

- (OGTunnelScope)wantedScope
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    if (core.mode == OGOnegramCoreModeNone)
        _carriesTraffic = NO;
    else if (core.state == OGOnegramCoreStateConnected)
        _carriesTraffic = YES;
    return _carriesTraffic || (core.mode != OGOnegramCoreModeNone && [OGNetworkRules blocksUnprotected]) ? OGTunnelScopeEverything : OGTunnelScopeNone;
}

- (void)applyState
{
    BOOL wanted = [OGOnegramCore sharedCore].mode != OGOnegramCoreModeNone;
    OGTunnelScope scope = [self wantedScope];
    if (!wanted)
    {
        [self close];
        self.error = nil;
        [self releaseHold];
        return;
    }
    BOOL holds = [OGNetworkRules blocksUnprotected];
    if (_descriptor < 0 && ![self open])
    {
        [self planRetry];
        return;
    }
    if ((scope != _scope || holds != _holds) && [self sendScope:scope holds:holds])
    {
        if (scope != _scope)
            OGCoreNote(@"[tunnel] %@", scope == OGTunnelScopeEverything ? @"asked to carry the traffic" : @"asked to leave the traffic");
        _scope = scope;
        _holds = holds;
        _released = NO;
    }
}

- (int)connectToPath:(const char *)path
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, path, sizeof(address.sun_path));
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor >= 0 && connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0)
        return descriptor;
    int code = errno;
    if (descriptor >= 0)
        close(descriptor);
    errno = code;
    return -1;
}

- (void)releaseHold
{
    if (_released)
        return;
    const uint8_t selector = OGImportReleaseHold;
    int descriptor = [self connectToPath:OGImportSocketPath];
    _released = descriptor >= 0 && send(descriptor, &selector, sizeof(selector), 0) == (ssize_t)sizeof(selector);
    if (descriptor >= 0)
        close(descriptor);
    if (!_released)
        [self planRetry];
}

- (void)planRetry
{
    if (_retryPlanned)
        return;
    _retryPlanned = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGTunnelRetryDelay * NSEC_PER_SEC)), _queue, ^
    {
        self->_retryPlanned = NO;
        [self applyState];
    });
}

- (BOOL)sendScope:(OGTunnelScope)scope holds:(BOOL)holds
{
    OGTunnelMessage message;
    memset(&message, 0, sizeof(message));
    message.mark = OGTunnelProtocolMark;
    message.type = OGTunnelMessageConfigure;
    message.scope = scope;
    message.holds = holds ? 1 : 0;
    return send(_descriptor, &message, sizeof(message), 0) == (ssize_t)sizeof(message);
}

static BOOL OGTunnelReceive(int descriptor, OGTunnelMessage *message, int *passed)
{
    union {
        struct cmsghdr header;
        char bytes[CMSG_SPACE(sizeof(int))];
    } control;
    struct iovec part = {message, sizeof(*message)};
    struct msghdr envelope;
    memset(&envelope, 0, sizeof(envelope));
    envelope.msg_iov = &part;
    envelope.msg_iovlen = 1;
    envelope.msg_control = control.bytes;
    envelope.msg_controllen = sizeof(control.bytes);
    ssize_t length;
    do
        length = recvmsg(descriptor, &envelope, MSG_WAITALL);
    while (length < 0 && errno == EINTR);
    if (length != (ssize_t)sizeof(*message) || message->mark != OGTunnelProtocolMark)
        return NO;
    struct cmsghdr *header = envelope.msg_controllen == 0 ? NULL : CMSG_FIRSTHDR(&envelope);
    if (header != NULL && header->cmsg_level == SOL_SOCKET && header->cmsg_type == SCM_RIGHTS)
        memcpy(passed, CMSG_DATA(header), sizeof(*passed));
    return YES;
}

- (BOOL)open
{
    int descriptor = [self connectToPath:OGTunnelSocketPath];
    if (descriptor < 0)
    {
        [self reportFailure:errno];
        return NO;
    }
    OGTunnelMessage message;
    memset(&message, 0, sizeof(message));
    int tunnel = -1;
    if (!OGTunnelReceive(descriptor, &message, &tunnel) || message.type != OGTunnelMessageInterface || tunnel < 0)
    {
        close(descriptor);
        [self reportFailure:message.type == OGTunnelMessageFailure ? message.failure : EPROTO];
        return NO;
    }
    _descriptor = descriptor;
    _scope = OGTunnelScopeNone;
    _holds = NO;
    _router = [[OGPacketRouter alloc] initWithDescriptor:tunnel managedBySystem:message.managedBySystem != 0];
    if (![_router start])
    {
        int code = errno;
        close(descriptor);
        _descriptor = -1;
        _router = nil;
        [self reportFailure:code];
        return NO;
    }
    OGDirectNetworkRequireInterface(true);
    self.error = nil;
    OGCoreNote(@"[tunnel] opened");
    NSUInteger session = ++_session;
    dispatch_async(_receiveQueue, ^{ [self receiveFromDescriptor:descriptor session:session]; });
    [self notify];
    return YES;
}

- (void)close
{
    if (_descriptor < 0)
        return;
    OGCoreNote(@"[tunnel] closed, %lld packets since the start", [OGPacketRouter packetCount]);
    shutdown(_descriptor, SHUT_RDWR);
    _descriptor = -1;
    _scope = OGTunnelScopeNone;
    [_router stop];
    _router = nil;
    OGDirectNetworkUpdate(0, NULL, 0);
    OGDirectNetworkRequireInterface(false);
    self.interfaceIndex = 0;
    _lastInterface = 0;
    self.resolvers = nil;
    self.otherTunnel = nil;
    self.managedBySystem = NO;
    [self notify];
}

- (void)applyNetwork:(OGTunnelMessage)message
{
    NSMutableArray *resolvers = [NSMutableArray array];
    uint32_t count = MIN(message.resolverCount, (uint32_t)OGTunnelResolverLimit);
    for (uint32_t index = 0; index < count; index++)
        [resolvers addObject:[NSString stringWithUTF8String:inet_ntoa(message.resolvers[index])]];
    OGDirectNetworkUpdate(message.interfaceIndex, message.resolvers, count);
    char other[OGTunnelNameCapacity + 1] = {0};
    memcpy(other, message.otherTunnel, OGTunnelNameCapacity);
    NSString *otherTunnel = other[0] == 0 ? nil : [NSString stringWithUTF8String:other];
    BOOL managedBySystem = message.managedBySystem != 0;
    BOOL roams = managedBySystem && self.managedBySystem && _lastInterface != 0 && message.interfaceIndex != 0 && _lastInterface != message.interfaceIndex;
    if (message.interfaceIndex != 0)
        _lastInterface = message.interfaceIndex;
    if (self.interfaceIndex != message.interfaceIndex || self.managedBySystem != managedBySystem || (self.otherTunnel != otherTunnel && ![self.otherTunnel isEqualToString:otherTunnel]))
        OGCoreNote(@"[tunnel] interface %u, system VPN %d, other VPN %@, traffic %@", message.interfaceIndex, managedBySystem ? 1 : 0, otherTunnel ?: @"-", message.scope == OGTunnelScopeEverything ? @"carried" : @"not carried");
    self.interfaceIndex = message.interfaceIndex;
    self.resolvers = resolvers;
    self.otherTunnel = otherTunnel;
    self.managedBySystem = managedBySystem;
    if (message.scope == OGTunnelScopeEverything && _scope == OGTunnelScopeEverything)
        self.error = nil;
    if (roams)
        [[OGOnegramCore sharedCore] reconnectAfterMove];
    [self notify];
}

- (void)receiveFromDescriptor:(int)descriptor session:(NSUInteger)session
{
    OGTunnelMessage message;
    int passed = -1;
    while (OGTunnelReceive(descriptor, &message, &passed))
    {
        OGTunnelMessage received = message;
        dispatch_async(_queue, ^
        {
            if (session != self->_session || self->_descriptor < 0)
                return;
            if (received.type == OGTunnelMessageNetwork)
                [self applyNetwork:received];
            else if (received.type == OGTunnelMessageFailure)
            {
                self->_scope = OGTunnelScopeNone;
                [self reportFailure:received.failure];
                [self planRetry];
            }
        });
    }
    dispatch_async(_queue, ^
    {
        close(descriptor);
        if (session != self->_session || self->_descriptor != descriptor)
            return;
        [self close];
        [self planRetry];
    });
}

- (NSString *)summary
{
    NSError *error = self.error;
    return [NSString stringWithFormat:@"interface %lu, system VPN %d, other VPN %@, resolvers %@, packets %lld, error %@", (unsigned long)self.interfaceIndex, self.managedBySystem ? 1 : 0, self.otherTunnel ?: @"-", [self.resolvers componentsJoinedByString:@" "] ?: @"-", [OGPacketRouter packetCount], error == nil ? @"-" : [NSString stringWithUTF8String:strerror((int)error.code)]];
}

@end
