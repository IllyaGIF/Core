#import "OGDatagramRelay.h"
#import "OGDirectNetwork.h"
#import "OGGateway.h"
#import "OGTraffic.h"

#import "OGCoreSOCKS.h"

#import <arpa/inet.h>
#import <fcntl.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

static const NSUInteger OGDatagramQueueLimit = 32;
static const NSTimeInterval OGDatagramIdleLimit = 90.0;

@interface OGDatagramRelay ()
{
    OGDatagramReceiver _receiver;
    NSCondition *_condition;
    NSMutableArray *_waiting;
    int _descriptor;
    BOOL _ipv6;
    BOOL _stopped;
    BOOL _finished;
    NSTimeInterval _usedAt;
}

@end

@implementation OGDatagramRelay

- (instancetype)initWithReceiver:(OGDatagramReceiver)receiver directly:(BOOL)directly ipv6:(BOOL)ipv6
{
    self = [super init];
    if (self != nil)
    {
        _receiver = [receiver copy];
        _directly = directly;
        _ipv6 = ipv6;
        _condition = [[NSCondition alloc] init];
        _waiting = [NSMutableArray array];
        _descriptor = -1;
        _usedAt = [NSProcessInfo processInfo].systemUptime;
        NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(run) object:nil];
        thread.stackSize = 256 * 1024;
        [thread start];
    }
    return self;
}

- (BOOL)finished
{
    [_condition lock];
    BOOL finished = _finished;
    [_condition unlock];
    return finished;
}

- (void)stop
{
    [_condition lock];
    _stopped = YES;
    [_condition unlock];
}

- (size_t)headerLength
{
    return _ipv6 ? 22 : 10;
}

- (void)sendBytes:(const uint8_t *)bytes length:(size_t)length toAddress:(OGAddress)address port:(uint16_t)port
{
    size_t headerLength = [self headerLength];
    NSMutableData *datagram = [NSMutableData dataWithLength:length + headerLength];
    uint8_t *header = datagram.mutableBytes;
    header[3] = _ipv6 ? 4 : 1;
    memcpy(header + 4, address.bytes + (_ipv6 ? 0 : 12), headerLength - 6);
    header[headerLength - 2] = (uint8_t)(port >> 8);
    header[headerLength - 1] = (uint8_t)port;
    memcpy(header + headerLength, bytes, length);
    [_condition lock];
    _usedAt = [NSProcessInfo processInfo].systemUptime;
    if (_descriptor >= 0)
        [self transmitLocked:datagram];
    else if (_waiting.count < OGDatagramQueueLimit)
        [_waiting addObject:datagram];
    [_condition unlock];
}

- (void)transmitLocked:(NSData *)datagram
{
    const uint8_t *bytes = datagram.bytes;
    size_t headerLength = [self headerLength];
    size_t payload = datagram.length - headerLength;
    BOOL sent;
    if (_directly)
    {
        struct sockaddr_in ipv4;
        struct sockaddr_in6 ipv6;
        memset(&ipv4, 0, sizeof(ipv4));
        memset(&ipv6, 0, sizeof(ipv6));
        ipv4.sin_len = sizeof(ipv4);
        ipv4.sin_family = AF_INET;
        memcpy(&ipv4.sin_addr, bytes + 4, 4);
        memcpy(&ipv4.sin_port, bytes + headerLength - 2, 2);
        ipv6.sin6_len = sizeof(ipv6);
        ipv6.sin6_family = AF_INET6;
        memcpy(&ipv6.sin6_addr, bytes + 4, headerLength - 6);
        memcpy(&ipv6.sin6_port, bytes + headerLength - 2, 2);
        const struct sockaddr *address = _ipv6 ? (const struct sockaddr *)&ipv6 : (const struct sockaddr *)&ipv4;
        sent = sendto(_descriptor, bytes + headerLength, payload, 0, address, address->sa_len) == (ssize_t)payload;
    }
    else
        sent = send(_descriptor, bytes, datagram.length, 0) == (ssize_t)datagram.length;
    if (sent)
        OGTrafficAddOutgoing(payload);
}

- (int)openDescriptorToPort:(uint16_t)port
{
    int descriptor = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int flags = descriptor < 0 ? -1 : fcntl(descriptor, F_GETFL, 0);
    if (flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 && connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0)
        return descriptor;
    if (descriptor >= 0)
        close(descriptor);
    return -1;
}

- (int)openDirectDescriptor
{
    int descriptor = socket(_ipv6 ? AF_INET6 : AF_INET, SOCK_DGRAM, 0);
    int flags = descriptor < 0 ? -1 : fcntl(descriptor, F_GETFL, 0);
    if (flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 && OGDirectNetworkBind(descriptor, _ipv6) == 0)
        return descriptor;
    if (descriptor >= 0)
        close(descriptor);
    return -1;
}

- (void)receiveDirectlyFromDescriptor:(int)descriptor buffer:(NSMutableData *)buffer
{
    for (;;)
    {
        struct sockaddr_in6 source;
        socklen_t sourceLength = sizeof(source);
        ssize_t length = recvfrom(descriptor, buffer.mutableBytes, buffer.length, 0, (struct sockaddr *)&source, &sourceLength);
        if (length < 0)
            return;
        [_condition lock];
        _usedAt = [NSProcessInfo processInfo].systemUptime;
        [_condition unlock];
        OGTrafficAddIncoming((size_t)length);
        const struct sockaddr_in *ipv4 = (const struct sockaddr_in *)&source;
        if (_ipv6)
            _receiver(OGAddressMakeIPv6(source.sin6_addr.s6_addr), ntohs(source.sin6_port), buffer.bytes, (size_t)length);
        else
            _receiver(OGAddressMakeIPv4(ntohl(ipv4->sin_addr.s_addr)), ntohs(ipv4->sin_port), buffer.bytes, (size_t)length);
    }
}

- (BOOL)continuesAt:(NSTimeInterval)now
{
    [_condition lock];
    BOOL continues = !_stopped && now - _usedAt < OGDatagramIdleLimit;
    [_condition unlock];
    return continues;
}

- (void)receiveFromDescriptor:(int)descriptor buffer:(NSMutableData *)buffer
{
    for (;;)
    {
        ssize_t length = recv(descriptor, buffer.mutableBytes, buffer.length, 0);
        OGCoreSOCKSRequest source;
        size_t offset = length <= 0 ? 0 : OGCoreParseSOCKSDatagram(buffer.bytes, (size_t)length, &source);
        OGAddress address;
        if (length <= 0)
            return;
        if (offset == 0 || !OGAddressRead(source.host, &address))
            continue;
        [_condition lock];
        _usedAt = [NSProcessInfo processInfo].systemUptime;
        [_condition unlock];
        OGTrafficAddIncoming((size_t)length - offset);
        _receiver(address, source.port, (const uint8_t *)buffer.bytes + offset, (size_t)length - offset);
    }
}

- (void)run
{
    @autoreleasepool
    {
        uint16_t port = 0;
        int control = _directly ? -1 : [[OGGateway sharedGateway] openDatagramAssociation:&port];
        int descriptor = _directly ? [self openDirectDescriptor] : control < 0 || port == 0 ? -1 : [self openDescriptorToPort:port];
        [_condition lock];
        _descriptor = descriptor;
        for (NSData *datagram in descriptor < 0 ? @[] : _waiting)
            [self transmitLocked:datagram];
        [_waiting removeAllObjects];
        [_condition unlock];
        NSMutableData *buffer = [NSMutableData dataWithLength:65536];
        struct pollfd items[2] = {{descriptor, POLLIN, 0}, {control, POLLIN, 0}};
        while (descriptor >= 0 && [self continuesAt:[NSProcessInfo processInfo].systemUptime])
        {
            @autoreleasepool
            {
                int ready = poll(items, _directly ? 1 : 2, 2000);
                if ((ready < 0 && errno != EINTR) || (ready > 0 && items[1].revents != 0))
                    break;
                if (ready > 0 && items[0].revents != 0 && _directly)
                    [self receiveDirectlyFromDescriptor:descriptor buffer:buffer];
                else if (ready > 0 && items[0].revents != 0)
                    [self receiveFromDescriptor:descriptor buffer:buffer];
            }
        }
        [_condition lock];
        _descriptor = -1;
        _finished = YES;
        [_condition unlock];
        if (descriptor >= 0)
            close(descriptor);
        if (control >= 0)
            close(control);
    }
}

@end
