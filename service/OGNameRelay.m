#import "OGNameRelay.h"
#import "OGGateway.h"
#import "OGRuleBook.h"
#import "OGSecureNames.h"

#import "OGOnegramCore.h"

#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

static const NSTimeInterval OGNameQueryLifetime = 12.0;
static const NSTimeInterval OGNameIdleLimit = 90.0;
static const NSTimeInterval OGNameAnswerLimit = 4.0;
static const NSUInteger OGNamePendingLimit = 256;

@interface OGNameQuery : NSObject
{
@public
    NSMutableData *data;
    uint16_t identifier;
    BOOL sent;
    NSTimeInterval createdAt;
    NSTimeInterval sentAt;
    OGNameReceiver receiver;
}

@end

@implementation OGNameQuery

@end

@interface OGNameRelay ()
{
    NSCondition *_condition;
    NSMutableDictionary *_pending;
    uint16_t _nextIdentifier;
    int _wakePipe[2];
    BOOL _running;
    NSUInteger _serverIndex;
}

@end

@implementation OGNameRelay

- (void)dealloc
{
    if (_condition == nil)
        return;
    close(_wakePipe[0]);
    close(_wakePipe[1]);
}

- (void)start
{
    _condition = [[NSCondition alloc] init];
    _pending = [NSMutableDictionary dictionary];
    if (pipe(_wakePipe) != 0)
    {
        NSLog(@"Name relay is unavailable: %s", strerror(errno));
        _condition = nil;
        return;
    }
    _running = YES;
    [NSThread detachNewThreadSelector:@selector(run) toTarget:self withObject:nil];
}

- (void)wake
{
    const uint8_t signal = 1;
    if (write(_wakePipe[1], &signal, 1) < 0)
        NSLog(@"Name relay was not notified: %s", strerror(errno));
}

- (void)stop
{
    [_condition lock];
    BOOL running = _running;
    _running = NO;
    [_pending removeAllObjects];
    [_condition unlock];
    if (running)
        [self wake];
}

- (void)resolveQuery:(NSData *)query receiver:(OGNameReceiver)receiver
{
    if (query.length < 12 || query.length > UINT16_MAX)
        return;
    OGNameQuery *entry = [[OGNameQuery alloc] init];
    const uint8_t *bytes = query.bytes;
    entry->identifier = (uint16_t)(bytes[0] << 8 | bytes[1]);
    entry->receiver = [receiver copy];
    entry->createdAt = [NSProcessInfo processInfo].systemUptime;
    entry->data = [NSMutableData dataWithLength:2];
    [entry->data appendData:query];
    [_condition lock];
    BOOL accepted = _running && _pending.count < OGNamePendingLimit;
    if (accepted)
    {
        do
            _nextIdentifier++;
        while (_pending[@(_nextIdentifier)] != nil);
        uint8_t *message = entry->data.mutableBytes;
        message[0] = (uint8_t)(query.length >> 8);
        message[1] = (uint8_t)query.length;
        message[2] = (uint8_t)(_nextIdentifier >> 8);
        message[3] = (uint8_t)_nextIdentifier;
        _pending[@(_nextIdentifier)] = entry;
    }
    [_condition unlock];
    if (accepted)
        [self wake];
}

- (NSArray *)takeUnsentAt:(NSTimeInterval)now
{
    NSMutableArray *unsent = [NSMutableArray array];
    [_condition lock];
    for (NSNumber *key in [_pending allKeys])
    {
        OGNameQuery *query = _pending[key];
        if (now - query->createdAt >= OGNameQueryLifetime)
            [_pending removeObjectForKey:key];
        else if (!query->sent)
            [unsent addObject:query];
    }
    [_condition unlock];
    return unsent;
}

- (BOOL)serverIsSilentAt:(NSTimeInterval)now since:(NSTimeInterval)answeredAt
{
    BOOL silent = NO;
    [_condition lock];
    for (OGNameQuery *query in [_pending allValues])
        silent |= query->sent && now - MAX(query->sentAt, answeredAt) >= OGNameAnswerLimit;
    [_condition unlock];
    return silent;
}

- (void)markUnsent
{
    [_condition lock];
    for (OGNameQuery *query in [_pending allValues])
        query->sent = NO;
    [_condition unlock];
}

- (BOOL)sendQueries:(NSArray *)queries toDescriptor:(int)descriptor
{
    for (OGNameQuery *query in queries)
    {
        const uint8_t *bytes = query->data.bytes;
        size_t remaining = query->data.length;
        while (remaining != 0)
        {
            ssize_t count = send(descriptor, bytes, remaining, 0);
            if (count <= 0)
                return NO;
            bytes += count;
            remaining -= (size_t)count;
        }
        query->sentAt = [NSProcessInfo processInfo].systemUptime;
        query->sent = YES;
    }
    return YES;
}

- (void)deliverAnswer:(const uint8_t *)bytes length:(size_t)length
{
    if (length < 12)
        return;
    NSNumber *key = @((uint16_t)(bytes[0] << 8 | bytes[1]));
    [_condition lock];
    OGNameQuery *query = _pending[key];
    [_pending removeObjectForKey:key];
    [_condition unlock];
    if (query == nil)
        return;
    NSMutableData *answer = [NSMutableData dataWithBytes:bytes length:length];
    uint8_t *message = answer.mutableBytes;
    message[0] = (uint8_t)(query->identifier >> 8);
    message[1] = (uint8_t)query->identifier;
    query->receiver(answer.bytes, answer.length);
}

- (BOOL)receiveFromDescriptor:(int)descriptor buffer:(NSMutableData *)buffer
{
    uint8_t bytes[4096];
    ssize_t count = recv(descriptor, bytes, sizeof(bytes), 0);
    if (count <= 0)
        return NO;
    [buffer appendBytes:bytes length:(NSUInteger)count];
    const uint8_t *message = buffer.bytes;
    size_t offset = 0;
    while (buffer.length - offset >= 2)
    {
        size_t length = (size_t)(message[offset] << 8 | message[offset + 1]);
        if (buffer.length - offset - 2 < length)
            break;
        [self deliverAnswer:message + offset + 2 length:length];
        offset += length + 2;
    }
    [buffer replaceBytesInRange:NSMakeRange(0, offset) withBytes:NULL length:0];
    return YES;
}

- (int)openOwnServer:(NSString *)server bypassing:(BOOL)bypasses
{
    if (![server hasPrefix:@"https://"])
        return [[OGGateway sharedGateway] openConnectionToHost:server port:53];
    return OGSecureNameOpenAddress([NSURL URLWithString:server], bypasses ? nil : ^int(NSString *address, uint16_t port)
    {
        return [[OGGateway sharedGateway] openConnectionToHost:address port:port];
    });
}

- (int)openConnection
{
    NSString *own = [OGRuleBook sharedBook].nameServer;
    if (own != nil && _serverIndex % 2 == 0)
    {
        int descriptor = [self openOwnServer:own bypassing:[OGOnegramCore sharedCore].mode == OGOnegramCoreModeBypass];
        if (descriptor >= 0)
            return descriptor;
        _serverIndex++;
    }
    NSArray *servers = @[@"1.1.1.1", @"8.8.8.8", @"9.9.9.9"];
    BOOL bypasses = [OGOnegramCore sharedCore].mode == OGOnegramCoreModeBypass;
    NSUInteger secureCount = OGSecureNameServerCount();
    NSUInteger index = _serverIndex % (secureCount + servers.count);
    BOOL secure = bypasses ? index < secureCount : index >= servers.count;
    int descriptor;
    if (secure)
        descriptor = OGSecureNameOpen(bypasses ? index : index - servers.count, bypasses ? nil : ^int(NSString *address, uint16_t port)
        {
            return [[OGGateway sharedGateway] openConnectionToHost:address port:port];
        });
    else
        descriptor = [[OGGateway sharedGateway] openConnectionToHost:servers[bypasses ? index - secureCount : index] port:53];
    if (descriptor < 0)
        _serverIndex++;
    return descriptor;
}

- (BOOL)isRunning
{
    [_condition lock];
    BOOL running = _running;
    [_condition unlock];
    return running;
}

- (void)run
{
    int descriptor = -1;
    NSTimeInterval usedAt = 0.0;
    NSTimeInterval answeredAt = 0.0;
    NSTimeInterval openedAt = 0.0;
    NSMutableData *buffer = [NSMutableData data];
    while ([self isRunning])
    {
        @autoreleasepool
        {
            struct pollfd items[2] = {{_wakePipe[0], POLLIN, 0}, {descriptor, POLLIN, 0}};
            int ready = poll(items, descriptor < 0 ? 1 : 2, 2000);
            NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
            BOOL lost = NO;
            if (ready > 0 && items[0].revents != 0)
            {
                uint8_t signals[64];
                if (read(_wakePipe[0], signals, sizeof(signals)) < 0)
                    NSLog(@"Name relay notification was lost: %s", strerror(errno));
            }
            if (ready > 0 && descriptor >= 0 && items[1].revents != 0)
            {
                lost = ![self receiveFromDescriptor:descriptor buffer:buffer];
                if (!lost)
                    answeredAt = now;
                else if (answeredAt < openedAt)
                    _serverIndex++;
            }
            NSArray *unsent = [self takeUnsentAt:now];
            if (!lost && descriptor >= 0 && [self serverIsSilentAt:now since:answeredAt])
            {
                lost = YES;
                _serverIndex++;
            }
            if (!lost && descriptor >= 0 && unsent.count != 0)
                lost = ![self sendQueries:unsent toDescriptor:descriptor];
            if (unsent.count != 0)
                usedAt = now;
            if (lost || (descriptor >= 0 && now - usedAt > OGNameIdleLimit))
            {
                close(descriptor);
                descriptor = -1;
                [buffer setLength:0];
                [self markUnsent];
                unsent = [self takeUnsentAt:now];
            }
            if (descriptor < 0 && unsent.count != 0)
            {
                descriptor = [self openConnection];
                openedAt = [NSProcessInfo processInfo].systemUptime;
                if (descriptor >= 0 && ![self sendQueries:unsent toDescriptor:descriptor])
                {
                    close(descriptor);
                    descriptor = -1;
                    [self markUnsent];
                }
            }
        }
    }
    if (descriptor >= 0)
        close(descriptor);
}

@end
