#import "OGPacketTunnelProvider.h"

#import "../shared/OGServiceChannel.h"
#import "../shared/OGSystemLink.h"
#import "../shared/OGTunnelProtocol.h"

#import <errno.h>
#import <net/if.h>
#import <notify.h>
#import <poll.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

enum {
    OGProviderControlProtocol = 2,
    OGProviderNameOption = 2,
    OGProviderDescriptorLimit = 1024,
    OGProviderPollStep = 1000,
    OGProviderSendTimeout = 5,
    OGProviderMessageLimit = 64
};

static const NSTimeInterval OGProviderServiceLimit = 12.0;
static const NSTimeInterval OGProviderFarewellDelay = 3.0;

@interface OGPacketTunnelProvider ()
{
    int _listener;
    int _connection;
    int _tunnel;
    BOOL _stopped;
    BOOL _lent;
    BOOL _startedByApp;
    NSMutableArray *_messages;
}

@end

@implementation OGPacketTunnelProvider

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _listener = -1;
        _connection = -1;
        _tunnel = -1;
        _messages = [NSMutableArray array];
    }
    return self;
}

- (NEPacketTunnelNetworkSettings *)settings
{
    NEPacketTunnelNetworkSettings *settings = [[NEPacketTunnelNetworkSettings alloc] initWithTunnelRemoteAddress:@"127.0.0.1"];
    NEIPv4Settings *ipv4 = [[NEIPv4Settings alloc] initWithAddresses:@[@OGTunnelSystemAddress] subnetMasks:@[@"255.255.255.255"]];
    ipv4.includedRoutes = @[[NEIPv4Route defaultRoute]];
    NEIPv6Settings *ipv6 = [[NEIPv6Settings alloc] initWithAddresses:@[@OGTunnelSystemAddressIPv6] networkPrefixLengths:@[@128]];
    ipv6.includedRoutes = @[[NEIPv6Route defaultRoute]];
    NEDNSSettings *names = [[NEDNSSettings alloc] initWithServers:@[@"1.1.1.1", @"1.0.0.1"]];
    names.matchDomains = @[@""];
    settings.IPv4Settings = ipv4;
    settings.IPv6Settings = ipv6;
    settings.DNSSettings = names;
    settings.MTU = @(OGTunnelMTU);
    return settings;
}

static BOOL OGProviderIsTunnel(int descriptor)
{
    char name[IFNAMSIZ];
    socklen_t length = sizeof(name);
    return getsockopt(descriptor, OGProviderControlProtocol, OGProviderNameOption, name, &length) == 0 && strncmp(name, "utun", 4) == 0;
}

- (int)findTunnel
{
    for (int descriptor = 0; descriptor < OGProviderDescriptorLimit; descriptor++)
    {
        if (OGProviderIsTunnel(descriptor))
            return descriptor;
    }
    return -1;
}

static BOOL OGProviderSendTunnel(int descriptor, int tunnel)
{
    uint8_t byte = 1;
    struct iovec part = {&byte, sizeof(byte)};
    union {
        struct cmsghdr header;
        char bytes[CMSG_SPACE(sizeof(int))];
    } control;
    struct msghdr envelope;
    memset(&envelope, 0, sizeof(envelope));
    memset(&control, 0, sizeof(control));
    envelope.msg_iov = &part;
    envelope.msg_iovlen = 1;
    envelope.msg_control = control.bytes;
    envelope.msg_controllen = sizeof(control.bytes);
    struct cmsghdr *header = CMSG_FIRSTHDR(&envelope);
    header->cmsg_level = SOL_SOCKET;
    header->cmsg_type = SCM_RIGHTS;
    header->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(header), &tunnel, sizeof(tunnel));
    return sendmsg(descriptor, &envelope, 0) == (ssize_t)sizeof(byte);
}

- (NSString *)socketPath
{
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@OGSystemLinkSocketName];
}

- (BOOL)openListener
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    if (strlcpy(address.sun_path, [[self socketPath] fileSystemRepresentation], sizeof(address.sun_path)) >= sizeof(address.sun_path))
    {
        errno = ENAMETOOLONG;
        return NO;
    }
    unlink(address.sun_path);
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor >= 0 && bind(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0 && chmod(address.sun_path, 0600) == 0 && listen(descriptor, 2) == 0)
    {
        _listener = descriptor;
        return YES;
    }
    int code = errno;
    if (descriptor >= 0)
        close(descriptor);
    errno = code;
    return NO;
}

- (BOOL)isStopped
{
    @synchronized (self)
    {
        return _stopped;
    }
}

- (void)deliverMessagesLocked
{
    while (_connection >= 0 && _messages.count != 0 && OGServiceSend(_connection, _messages[0]))
        [_messages removeObjectAtIndex:0];
}

- (void)deliverTunnelLocked
{
    if (_connection >= 0 && _tunnel >= 0 && _messages.count == 0)
        _lent = OGServiceSend(_connection, @{OGServiceCommandKey: OGServiceCommandTunnel}) && OGProviderSendTunnel(_connection, _tunnel);
}

- (void)sendCommand:(NSString *)command argument:(id)argument
{
    @synchronized (self)
    {
        if (_messages.count >= OGProviderMessageLimit)
            [_messages removeObjectAtIndex:0];
        [_messages addObject:@{OGServiceCommandKey: command, OGServiceArgumentKey: argument}];
        [self deliverMessagesLocked];
    }
}

- (void)note:(NSString *)text
{
    [self sendCommand:OGServiceCommandNote argument:text];
}

- (void)holdConnection:(int)descriptor
{
    struct pollfd item = {descriptor, POLLIN, 0};
    while (![self isStopped])
    {
        if (poll(&item, 1, OGProviderPollStep) <= 0)
            continue;
        uint8_t byte;
        ssize_t length = recv(descriptor, &byte, sizeof(byte), 0);
        if (length > 0)
        {
            [self stopWithError:nil];
            return;
        }
        if (length == 0 || (errno != EINTR && errno != EAGAIN))
            return;
    }
}

- (BOOL)retire
{
    @synchronized (self)
    {
        if (_stopped)
            return NO;
        _stopped = YES;
    }
    unlink([[self socketPath] fileSystemRepresentation]);
    return YES;
}

- (void)leaveService
{
    @synchronized (self)
    {
        _stopped = YES;
    }
}

- (void)stopWithError:(NSError *)error
{
    if ([self retire])
        [self cancelTunnelWithError:error];
}

- (void)acceptConnections
{
    struct pollfd item = {_listener, POLLIN, 0};
    while (![self isStopped])
    {
        @autoreleasepool
        {
            notify_post(OGSystemLinkNotification);
            int descriptor = poll(&item, 1, OGProviderPollStep) > 0 ? accept(_listener, NULL, NULL) : -1;
            if (descriptor < 0)
                continue;
            int enabled = 1;
            struct timeval timeout = {OGProviderSendTimeout, 0};
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
            @synchronized (self)
            {
                _connection = descriptor;
                [self deliverMessagesLocked];
                [self deliverTunnelLocked];
            }
            [self holdConnection:descriptor];
            @synchronized (self)
            {
                _connection = -1;
                close(descriptor);
            }
        }
    }
    close(_listener);
}

- (NSError *)openTunnel
{
    int tunnel = [self findTunnel];
    [self note:[NSString stringWithFormat:@"tunnel descriptor: %d", tunnel]];
    if (tunnel < 0)
        return [NSError errorWithDomain:NSPOSIXErrorDomain code:ENXIO userInfo:nil];
    if (!_startedByApp)
        [self sendCommand:OGServiceCommandPower argument:@YES];
    @synchronized (self)
    {
        _tunnel = tunnel;
        [self deliverTunnelLocked];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGProviderServiceLimit * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ [self checkService]; });
    return nil;
}

- (void)checkService
{
    @synchronized (self)
    {
        if (_lent)
            return;
    }
    [self stopWithError:[NSError errorWithDomain:NSPOSIXErrorDomain code:ECONNREFUSED userInfo:nil]];
}

- (void (^)(NSError *))handlerForStart:(void (^)(NSError *error))completionHandler
{
    return ^(NSError *error)
    {
        [self note:[NSString stringWithFormat:@"network settings: %@", error == nil ? @"accepted" : error]];
        NSError *failure = error ?: [self openTunnel];
        if (failure != nil)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGProviderFarewellDelay * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ [self leaveService]; });
        completionHandler(failure);
    };
}

- (void)startTunnelWithOptions:(NSDictionary *)options completionHandler:(void (^)(NSError *error))completionHandler
{
    _startedByApp = options[@OGSystemLinkStartedByApp] != nil;
    if (![self openListener])
    {
        completionHandler([NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]);
        return;
    }
    [self note:@"extension started"];
    [NSThread detachNewThreadSelector:@selector(acceptConnections) toTarget:self withObject:nil];
    [self setTunnelNetworkSettings:[self settings] completionHandler:[self handlerForStart:completionHandler]];
}

- (void)stopTunnelWithReason:(NEProviderStopReason)reason completionHandler:(void (^)(void))completionHandler
{
    [self note:[NSString stringWithFormat:@"extension stopped, reason %ld", (long)reason]];
    if (reason == NEProviderStopReasonUserInitiated || reason == NEProviderStopReasonConfigurationDisabled || reason == NEProviderStopReasonSuperceded)
        [self sendCommand:OGServiceCommandPower argument:@NO];
    [self retire];
    @synchronized (self)
    {
        if (_connection >= 0)
            shutdown(_connection, SHUT_WR);
    }
    completionHandler();
}

@end
