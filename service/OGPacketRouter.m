#import "OGPacketRouter.h"
#import "OGDatagramRelay.h"
#import "OGFakeNames.h"
#import "OGFlowMeter.h"
#import "OGFlowTable.h"
#import "OGGateway.h"
#import "OGNameRelay.h"
#import "OGPacket.h"
#import "OGRuleBook.h"
#import "OGSecureNames.h"
#import "OGTraffic.h"

#import "../shared/OGTunnelProtocol.h"
#import "AWGTunnel.h"
#import "OGCoreSocket.h"
#import "OGCoreSupport.h"
#import "OGOnegramCore.h"
#import "../shared/OGSiteName.h"

#import <arpa/inet.h>
#import <fcntl.h>
#import <libkern/OSAtomic.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

enum {
    OGRouterBatch = 32,
    OGRouterPacketLimit = 2048,
    OGRouterNamePort = 53,
    OGRouterSecurePort = 443,
    OGRouterFamilies = 2,
    OGRouterHelloWait = 1500,
    OGRouterRelayLimit = 96,
    OGRouterConnectionLimit = 160
};

@interface OGPacketRouter () <AWGRawPacketDelegate>
{
    int _descriptor;
    int _idleDescriptor;
    int _wakePipe[2];
    int _listeners[OGRouterFamilies];
    uint16_t _listenerPorts[OGRouterFamilies];
    OGAddress _localAddresses[OGRouterFamilies];
    OGAddress _peerAddresses[OGRouterFamilies];
    OGFlowTable *_flows;
    OGNameRelay *_names;
    NSMutableDictionary *_relays;
    NSCondition *_condition;
    NSUInteger _connections;
    NSMutableSet *_clients;
    BOOL _running;
}

@end

static volatile int64_t OGRouterPackets __attribute__((aligned(8))) = 0;

static OGAddress OGRouterAddress(const char *text)
{
    OGAddress address;
    if (!OGAddressRead(text, &address))
        memset(&address, 0, sizeof(address));
    return address;
}

static int OGRouterFamily(OGAddress address)
{
    return OGAddressIsIPv4(address) ? 0 : 1;
}

@implementation OGPacketRouter

+ (long long)packetCount
{
    return OSAtomicAdd64(0, &OGRouterPackets);
}

- (instancetype)initWithDescriptor:(int)descriptor managedBySystem:(BOOL)managed
{
    self = [super init];
    if (self != nil)
    {
        _descriptor = descriptor;
        _idleDescriptor = -1;
        _listeners[0] = -1;
        _listeners[1] = -1;
        _wakePipe[0] = -1;
        _wakePipe[1] = -1;
        _localAddresses[0] = OGRouterAddress(managed ? OGTunnelSystemAddress : OGTunnelLocalAddress);
        _peerAddresses[0] = OGRouterAddress(managed ? OGTunnelSystemPeerAddress : OGTunnelPeerAddress);
        _localAddresses[1] = OGRouterAddress(managed ? OGTunnelSystemAddressIPv6 : OGTunnelLocalAddressIPv6);
        _peerAddresses[1] = OGRouterAddress(managed ? OGTunnelSystemPeerAddressIPv6 : OGTunnelPeerAddressIPv6);
        _condition = [[NSCondition alloc] init];
        _relays = [NSMutableDictionary dictionary];
        _clients = [NSMutableSet set];
        _flows = OGFlowTableCreate();
    }
    return self;
}

- (void)dealloc
{
    OGFlowTableDestroy(_flows);
    for (NSUInteger index = 0; index < 2; index++)
    {
        if (_wakePipe[index] >= 0)
            close(_wakePipe[index]);
        if (_listeners[index] >= 0)
            close(_listeners[index]);
    }
    if (_idleDescriptor >= 0)
        close(_idleDescriptor);
    close(_descriptor);
}

- (BOOL)openListenerForFamily:(int)family
{
    struct sockaddr_storage storage;
    struct sockaddr_in *ipv4 = (struct sockaddr_in *)&storage;
    struct sockaddr_in6 *ipv6 = (struct sockaddr_in6 *)&storage;
    memset(&storage, 0, sizeof(storage));
    storage.ss_len = family == 0 ? sizeof(*ipv4) : sizeof(*ipv6);
    storage.ss_family = family == 0 ? AF_INET : AF_INET6;
    if (family == 0)
        memcpy(&ipv4->sin_addr, _localAddresses[0].bytes + 12, 4);
    else
        memcpy(&ipv6->sin6_addr, _localAddresses[1].bytes, OGAddressLength);
    socklen_t length = sizeof(storage);
    int listener = socket(storage.ss_family, SOCK_STREAM, 0);
    if (listener < 0 || bind(listener, (struct sockaddr *)&storage, storage.ss_len) != 0 || listen(listener, 128) != 0 ||
        getsockname(listener, (struct sockaddr *)&storage, &length) != 0)
    {
        int code = errno;
        if (listener >= 0)
            close(listener);
        errno = code;
        return NO;
    }
    _listeners[family] = listener;
    _listenerPorts[family] = ntohs(family == 0 ? ipv4->sin_port : ipv6->sin6_port);
    return YES;
}

- (BOOL)start
{
    _idleDescriptor = open("/dev/null", O_RDWR);
    if (_flows == NULL || _idleDescriptor < 0 || pipe(_wakePipe) != 0 || ![self openListenerForFamily:0])
    {
        int code = errno;
        NSLog(@"Packet router did not start: %s", strerror(code));
        errno = code;
        return NO;
    }
    if (![self openListenerForFamily:1])
        NSLog(@"IPv6 is not carried: %s", strerror(errno));
    _running = YES;
    _names = [[OGNameRelay alloc] init];
    [_names start];
    [OGOnegramCore sharedCore].packetReceiver = self;
    [NSThread detachNewThreadSelector:@selector(acceptConnections) toTarget:self withObject:nil];
    [NSThread detachNewThreadSelector:@selector(readPackets) toTarget:self withObject:nil];
    return YES;
}

- (BOOL)isRunning
{
    [_condition lock];
    BOOL running = _running;
    [_condition unlock];
    return running;
}

- (void)stop
{
    [_condition lock];
    BOOL running = _running;
    _running = NO;
    NSArray *relays = [_relays allValues];
    [_relays removeAllObjects];
    for (NSNumber *client in _clients)
        shutdown([client intValue], SHUT_RDWR);
    [_condition unlock];
    if (!running)
        return;
    [OGOnegramCore sharedCore].packetReceiver = nil;
    [_names stop];
    OGFlowMeterCloseAll();
    for (OGDatagramRelay *relay in relays)
        [relay stop];
    const uint8_t signals[2] = {1, 1};
    if (write(_wakePipe[1], signals, sizeof(signals)) < 0)
        NSLog(@"Packet router was not notified: %s", strerror(errno));
    [self releaseInterface];
}

- (void)releaseInterface
{
    if (dup2(_idleDescriptor, _descriptor) < 0)
        OGCoreNote(@"[tunnel] interface was not released: %s", strerror(errno));
}

- (void)writePacket:(uint8_t *)framed length:(size_t)length
{
    const uint8_t family[OGPacketFamilyLength] = {0, 0, 0, framed[OGPacketFamilyLength] >> 4 == 6 ? AF_INET6 : AF_INET};
    memcpy(framed, family, sizeof(family));
    if (write(_descriptor, framed, length + OGPacketFamilyLength) < 0 && errno != ENOBUFS && errno != EAGAIN && [self isRunning])
        NSLog(@"Packet was not delivered: %s", strerror(errno));
}

- (void)awgDidReceiveRawPacket:(const uint8_t *)bytes length:(size_t)length
{
    uint8_t framed[OGRouterPacketLimit];
    OGPacketInfo info;
    if (length > sizeof(framed) - OGPacketFamilyLength || !OGPacketRead(bytes, length, &info))
        return;
    memcpy(framed + OGPacketFamilyLength, bytes, info.length);
    OGPacketRewrite(framed + OGPacketFamilyLength, &info, info.source, info.sourcePort, _localAddresses[OGRouterFamily(info.source)], info.destinationPort);
    OGTrafficAddIncoming(info.length);
    [self writePacket:framed length:info.length];
    [self countPacket:bytes info:&info];
}

- (void)countPacket:(const uint8_t *)bytes info:(const OGPacketInfo *)info
{
    if (!info->startsPayload || (info->protocol != OGPacketProtocolTCP && info->protocol != OGPacketProtocolUDP))
        return;
    if (info->protocol == OGPacketProtocolUDP && info->sourcePort == OGRouterNamePort && info->length > info->headerLength + 8)
        OGFlowNamesRemember(bytes + info->headerLength + 8, info->length - info->headerLength - 8);
    else
        OGFlowMeterCount(info->protocol, info->destinationPort, info->source, info->sourcePort, OGFlowRouteTunnel, info->length, 0);
}

- (void)returnPacket:(uint8_t *)framed info:(const OGPacketInfo *)info
{
    OGFlow flow;
    uint8_t route;
    if (!OGFlowTableFind(_flows, info->destinationPort, &flow, &route) || OGRouterFamily(flow.destination) != OGRouterFamily(info->source))
        return;
    OGPacketRewrite(framed + OGPacketFamilyLength, info, flow.destination, flow.destinationPort, _localAddresses[OGRouterFamily(flow.destination)], flow.sourcePort);
    [self writePacket:framed length:info->length];
}

- (void)redirectPacket:(uint8_t *)framed info:(const OGPacketInfo *)info port:(uint16_t)port
{
    int family = OGRouterFamily(info->destination);
    OGPacketRewrite(framed + OGPacketFamilyLength, info, _peerAddresses[family], port, _localAddresses[family], _listenerPorts[family]);
    [self writePacket:framed length:info->length];
}

- (BOOL)redirectConnection:(uint8_t *)framed info:(const OGPacketInfo *)info throughTunnel:(BOOL)tunnelCarriesPackets
{
    OGFlow flow = {info->destination, info->destinationPort, info->sourcePort};
    uint16_t port = 0;
    if (_listeners[OGRouterFamily(info->destination)] < 0)
    {
        [self refuseDatagram:framed + OGPacketFamilyLength info:info];
        return YES;
    }
    if (info->opensConnection)
    {
        OGFlowRoute route = [[OGRuleBook sharedBook] routeForAddress:info->destination protocol:IPPROTO_TCP localPort:info->sourcePort port:info->destinationPort];
        if (route == OGFlowRouteBlock)
        {
            OGFlowMeterClose(OGFlowMeterOpen(IPPROTO_TCP, info->sourcePort, info->destination, info->destinationPort, OGFlowRouteBlock));
            [self refuseDatagram:framed + OGPacketFamilyLength info:info];
            return YES;
        }
        if (tunnelCarriesPackets && (route == OGFlowRouteTunnel || route == OGFlowRouteTunnelIfUnnamed) && !OGFakeNamesContains(info->destination))
            OGFlowTableRemove(_flows, flow);
        else
            port = OGFlowTableAdd(_flows, flow, route);
    }
    else
    {
        port = OGFlowTablePort(_flows, flow);
        if (port == 0 && !tunnelCarriesPackets)
            port = OGFlowTableAdd(_flows, flow, OGFlowRouteTunnel);
    }
    if (port == 0)
        return NO;
    [self redirectPacket:framed info:info port:port];
    return YES;
}

- (void)deliverDatagramFromAddress:(OGAddress)address port:(uint16_t)port toPort:(uint16_t)localPort bytes:(const uint8_t *)bytes length:(size_t)length
{
    NSMutableData *framed = [NSMutableData dataWithLength:length + 64];
    if (port == OGRouterNamePort)
        OGFlowNamesRemember(bytes, length);
    else
        OGFlowMeterCount(IPPROTO_UDP, localPort, address, port, OGFlowRouteTunnel, length, 0);
    size_t total = OGPacketWriteDatagram((uint8_t *)framed.mutableBytes + OGPacketFamilyLength, framed.length - OGPacketFamilyLength, address, port, _localAddresses[OGRouterFamily(address)], localPort, bytes, length);
    if (total != 0 && [self isRunning])
        [self writePacket:framed.mutableBytes length:total];
}

- (OGDatagramRelay *)relayForPort:(uint16_t)localPort directly:(BOOL)directly ipv6:(BOOL)ipv6
{
    [_condition lock];
    NSNumber *key = @((uint32_t)ipv6 << 17 | (uint32_t)directly << 16 | localPort);
    OGDatagramRelay *relay = _relays[key];
    if (relay == nil || relay.finished)
    {
        for (NSNumber *port in [_relays allKeys])
        {
            if (((OGDatagramRelay *)_relays[port]).finished)
                [_relays removeObjectForKey:port];
        }
        relay = nil;
        if (_running && _relays.count < OGRouterRelayLimit)
        {
            relay = [[OGDatagramRelay alloc] initWithReceiver:^(OGAddress address, uint16_t port, const uint8_t *bytes, size_t length)
            {
                [self deliverDatagramFromAddress:address port:port toPort:localPort bytes:bytes length:length];
            } directly:directly ipv6:ipv6];
            _relays[key] = relay;
        }
    }
    [_condition unlock];
    return relay;
}

- (void)refuseDatagram:(const uint8_t *)packet info:(const OGPacketInfo *)info
{
    uint8_t answer[256];
    size_t length = OGPacketWriteUnreachable(answer + OGPacketFamilyLength, sizeof(answer) - OGPacketFamilyLength, packet, info);
    if (length != 0)
        [self writePacket:answer length:length];
}

- (BOOL)forwardDatagram:(uint8_t *)framed info:(const OGPacketInfo *)info throughTunnel:(BOOL)tunnelCarriesPackets
{
    if (info->fragmented)
        return !tunnelCarriesPackets;
    const uint8_t *packet = framed + OGPacketFamilyLength;
    const uint8_t *payload = packet + info->headerLength + 8;
    size_t length = info->length - info->headerLength - 8;
    OGAddress address = info->destination;
    BOOL ipv6 = !OGAddressIsIPv4(address);
    uint16_t port = info->destinationPort;
    uint16_t localPort = info->sourcePort;
    OGRuleBook *book = [OGRuleBook sharedBook];
    if (port == OGRouterNamePort)
    {
        NSData *query = [NSData dataWithBytes:payload length:length];
        OGNameAnswer receiver = ^(const uint8_t *bytes, size_t answerLength)
        {
            [self deliverDatagramFromAddress:address port:port toPort:localPort bytes:bytes length:answerLength];
        };
        OGNameDecision decision = [book answerQuery:query invents:!tunnelCarriesPackets && [OGOnegramCore sharedCore].mode != OGOnegramCoreModeBypass receiver:receiver];
        if (decision == OGNameDecisionHandled)
            return YES;
        if (decision == OGNameDecisionPass && tunnelCarriesPackets && book.nameServer == nil)
            return NO;
        [_names resolveQuery:query receiver:^(const uint8_t *bytes, size_t answerLength)
        {
            [book rememberAnswer:bytes length:answerLength query:query];
            receiver(bytes, answerLength);
        }];
        return YES;
    }
    OGFlowRoute route = [book routeForAddress:address protocol:IPPROTO_UDP localPort:localPort port:port];
    BOOL named = route == OGFlowRouteTunnelByName || route == OGFlowRouteDirectByName;
    BOOL directly = route == OGFlowRouteDirect || route == OGFlowRouteDirectByName;
    if (route == OGFlowRouteBlock)
        OGFlowMeterClose(OGFlowMeterOpen(IPPROTO_UDP, localPort, address, port, OGFlowRouteBlock));
    if (route == OGFlowRouteBlock || OGFakeNamesContains(address) || (named && port == OGRouterSecurePort))
    {
        [self refuseDatagram:packet info:info];
        return YES;
    }
    BOOL bypasses = [OGOnegramCore sharedCore].mode == OGOnegramCoreModeBypass;
    if (directly || (!tunnelCarriesPackets && (bypasses ? port != OGRouterSecurePort : [OGOnegramCore sharedCore].datagramProxyPort != 0)))
        OGFlowMeterCount(IPPROTO_UDP, localPort, address, port, directly ? OGFlowRouteDirect : OGFlowRouteTunnel, 0, length);
    if (directly)
        [[self relayForPort:localPort directly:YES ipv6:ipv6] sendBytes:payload length:length toAddress:address port:port];
    else if (tunnelCarriesPackets)
        return NO;
    else if ([OGOnegramCore sharedCore].mode == OGOnegramCoreModeBypass && port != OGRouterSecurePort)
        [[self relayForPort:localPort directly:YES ipv6:ipv6] sendBytes:payload length:length toAddress:address port:port];
    else if ([OGOnegramCore sharedCore].datagramProxyPort != 0)
        [[self relayForPort:localPort directly:NO ipv6:ipv6] sendBytes:payload length:length toAddress:address port:port];
    else
        [self refuseDatagram:packet info:info];
    return YES;
}

- (BOOL)readAddress:(NSString *)text into:(OGAddress *)address
{
    NSString *plain = [text componentsSeparatedByString:@"/"][0];
    return plain.length != 0 && OGAddressRead([plain UTF8String], address);
}

- (void)routePackets:(uint8_t (*)[OGRouterPacketLimit])packets lengths:(const size_t *)lengths count:(size_t)count
{
    AWGTunnel *tunnel = [[OGOnegramCore sharedCore] packetTunnel];
    OGAddress tunnelAddresses[OGRouterFamilies];
    BOOL reachable[OGRouterFamilies] = {tunnel != nil && [self readAddress:tunnel.localIPv4 ?: @"" into:&tunnelAddresses[0]], tunnel != nil && [self readAddress:tunnel.localIPv6 ?: @"" into:&tunnelAddresses[1]]};
    BOOL tunnelCarriesPackets = [OGOnegramCore sharedCore].mode == OGOnegramCoreModeWARP;
    AWGRawPacket raw[OGRouterBatch];
    size_t rawCount = 0;
    for (size_t index = 0; index < count; index++)
    {
        uint8_t *framed = packets[index];
        uint8_t *packet = framed + OGPacketFamilyLength;
        OGPacketInfo info;
        if (!OGPacketRead(packet, lengths[index] - OGPacketFamilyLength, &info))
            continue;
        BOOL handled = NO;
        if (info.protocol == OGPacketProtocolTCP && info.startsPayload && info.sourcePort == _listenerPorts[OGRouterFamily(info.source)] && OGAddressEqual(info.destination, _peerAddresses[OGRouterFamily(info.source)]))
        {
            [self returnPacket:framed info:&info];
            handled = YES;
        }
        else if (info.protocol == OGPacketProtocolTCP && info.startsPayload)
            handled = [self redirectConnection:framed info:&info throughTunnel:tunnelCarriesPackets];
        else if (info.protocol == OGPacketProtocolUDP && info.startsPayload)
            handled = [self forwardDatagram:framed info:&info throughTunnel:tunnelCarriesPackets];
        int family = OGRouterFamily(info.destination);
        if (!handled && family == 1 && tunnel != nil && !reachable[1])
            [self refuseDatagram:packet info:&info];
        if (handled || !reachable[family])
            continue;
        OGPacketRewrite(packet, &info, tunnelAddresses[family], info.sourcePort, info.destination, info.destinationPort);
        raw[rawCount].bytes = packet;
        raw[rawCount++].length = info.length;
        OGTrafficAddOutgoing(info.length);
        if (info.startsPayload && (info.protocol == OGPacketProtocolTCP || (info.protocol == OGPacketProtocolUDP && info.destinationPort != OGRouterNamePort)))
            OGFlowMeterCount(info.protocol, info.sourcePort, info.destination, info.destinationPort, OGFlowRouteTunnel, 0, info.length);
    }
    if (rawCount != 0)
        [tunnel sendRawIPPackets:raw count:rawCount];
}

- (void)readPackets
{
    uint8_t (*packets)[OGRouterPacketLimit] = malloc(OGRouterBatch * OGRouterPacketLimit);
    size_t lengths[OGRouterBatch];
    struct pollfd items[2] = {{_descriptor, POLLIN, 0}, {_wakePipe[0], POLLIN, 0}};
    while (packets != NULL && [self isRunning])
    {
        @autoreleasepool
        {
            int ready = poll(items, 2, -1);
            if ((ready < 0 && errno != EINTR) || (ready > 0 && items[1].revents != 0))
                break;
            size_t count = 0;
            BOOL ended = NO;
            while (ready > 0 && count < OGRouterBatch)
            {
                ssize_t length = read(_descriptor, packets[count], OGRouterPacketLimit);
                if (length <= 0)
                {
                    ended = length == 0 || (errno != EAGAIN && errno != EINTR);
                    break;
                }
                if (length > OGPacketFamilyLength && (packets[count][3] == AF_INET || packets[count][3] == AF_INET6))
                    lengths[count++] = (size_t)length;
            }
            OSAtomicAdd64((int64_t)count, &OGRouterPackets);
            [self routePackets:packets lengths:lengths count:count];
            if (ended)
                break;
        }
    }
    free(packets);
}

- (NSData *)greetingOfClient:(int)client
{
    NSMutableData *greeting = [NSMutableData dataWithLength:4096];
    struct pollfd item = {client, POLLIN, 0};
    ssize_t length = poll(&item, 1, OGRouterHelloWait) > 0 ? recv(client, greeting.mutableBytes, greeting.length, MSG_PEEK) : 0;
    [greeting setLength:length > 0 ? (NSUInteger)length : 0];
    return greeting;
}

- (void)serveConnection:(NSArray *)connection
{
    @autoreleasepool
    {
        int client = [connection[0] intValue];
        NSString *host = connection[1];
        uint16_t port = [connection[2] unsignedShortValue];
        OGFlowRoute route = (OGFlowRoute)[connection[3] unsignedCharValue];
        OGRuleBook *book = [OGRuleBook sharedBook];
        OGAddress address = OGRouterAddress([host UTF8String]);
        char name[OGSiteNameCapacity];
        BOOL known = YES;
        BOOL named = NO;
        uint32_t meter = OGFlowMeterOpen(IPPROTO_TCP, [connection[4] unsignedShortValue], address, port, route);
        OGTrafficAttach(meter);
        if (OGFakeNamesContains(address))
        {
            known = OGFakeNamesFind(address, name, sizeof(name));
            named = known;
            host = known ? [NSString stringWithUTF8String:name] : nil;
            if (known && [OGOnegramCore sharedCore].mode == OGOnegramCoreModeBypass)
            {
                host = OGSecureNameResolve(host);
                known = host != nil;
            }
            if (known && route != OGFlowRouteDirect && route != OGFlowRouteTunnel)
                route = [book routeForName:[NSString stringWithUTF8String:name] route:route];
        }
        else if (route == OGFlowRouteTunnelByName || route == OGFlowRouteDirectByName || route == OGFlowRouteTunnelIfUnnamed)
        {
            NSData *greeting = [self greetingOfClient:client];
            route = [book routeForGreeting:greeting route:route];
            named = OGSiteNameFromHello(greeting.bytes, greeting.length, name, sizeof(name)) || OGSiteNameFromRequest(greeting.bytes, greeting.length, name, sizeof(name));
        }
        OGFlowMeterDescribe(meter, named ? name : NULL, route);
        if (known && route != OGFlowRouteBlock)
            [[OGGateway sharedGateway] serveRedirectedClient:client host:host port:port directly:route == OGFlowRouteDirect];
        else
        {
            struct linger reset = {1, 0};
            setsockopt(client, SOL_SOCKET, SO_LINGER, &reset, sizeof(reset));
        }
        [_condition lock];
        [_clients removeObject:@(client)];
        close(client);
        [_condition unlock];
        OGTrafficAttach(0);
        OGFlowMeterClose(meter);
        [_condition lock];
        _connections--;
        [_condition signal];
        [_condition unlock];
    }
}

- (void)acceptConnectionOfFamily:(int)family
{
    struct sockaddr_storage storage;
    const struct sockaddr_in *ipv4 = (const struct sockaddr_in *)&storage;
    const struct sockaddr_in6 *ipv6 = (const struct sockaddr_in6 *)&storage;
    socklen_t length = sizeof(storage);
    int client = accept(_listeners[family], (struct sockaddr *)&storage, &length);
    if (client < 0)
        return;
    OGAddress peer = family == 0 ? OGAddressMakeIPv4(ntohl(ipv4->sin_addr.s_addr)) : OGAddressMakeIPv6(ipv6->sin6_addr.s6_addr);
    uint16_t peerPort = ntohs(family == 0 ? ipv4->sin_port : ipv6->sin6_port);
    OGFlow flow;
    uint8_t route = OGFlowRouteTunnel;
    struct timeval timeout = {60, 0};
    if (!OGAddressEqual(peer, _peerAddresses[family]) || !OGFlowTableFind(_flows, peerPort, &flow, &route) || OGCoreSocketPrepare(client) < 0 ||
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) != 0)
    {
        close(client);
        return;
    }
    [_condition lock];
    while (_running && _connections >= OGRouterConnectionLimit)
        [_condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
    _connections++;
    [_clients addObject:@(client)];
    if (!_running)
        shutdown(client, SHUT_RDWR);
    [_condition unlock];
    char host[OGAddressTextCapacity];
    OGAddressWrite(flow.destination, host);
    NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(serveConnection:) object:@[@(client), [NSString stringWithUTF8String:host], @(flow.destinationPort), @(route), @(flow.sourcePort)]];
    thread.stackSize = 256 * 1024;
    [thread start];
}

- (void)acceptConnections
{
    struct pollfd items[3] = {{_wakePipe[0], POLLIN, 0}, {_listeners[0], POLLIN, 0}, {_listeners[1], POLLIN, 0}};
    while ([self isRunning])
    {
        @autoreleasepool
        {
            int ready = poll(items, 3, -1);
            if ((ready < 0 && errno != EINTR) || (ready > 0 && items[0].revents != 0))
                break;
            for (int family = 0; ready > 0 && family < OGRouterFamilies; family++)
            {
                if (items[family + 1].revents != 0)
                    [self acceptConnectionOfFamily:family];
            }
        }
    }
}

@end
