#import "OGGateway.h"
#import "OGBypassRelay.h"
#import "OGTelegramSocket.h"
#import "OGTraffic.h"

#import "OGCoreSOCKS.h"
#import "OGCoreSocket.h"
#import "OGOnegramCore.h"

#import <arpa/inet.h>
#import <netinet/in.h>
#import <poll.h>
#import <unistd.h>

static const double OGGatewayConnectTimeout = 15.0;
static const int OGGatewayCheckInterval = 3000;
static const char *const OGGatewayMeasureHosts[] = {"cp.cloudflare.com", "www.gstatic.com", "connectivitycheck.gstatic.com"};
static const NSUInteger OGGatewayMeasureHostCount = sizeof(OGGatewayMeasureHosts) / sizeof(OGGatewayMeasureHosts[0]);
static const NSTimeInterval OGGatewayMeasurePatience = 8.0;
static const int OGGatewayMeasureAnswer = 6;
static const NSTimeInterval OGGatewayTelegramRetry = 60.0;
static const int OGGatewayPeekAttempts = 20;
static const int OGGatewayPeekStep = 500;
static const useconds_t OGGatewayPeekRest = 20000;

@interface OGGateway ()
{
    NSTimeInterval _telegramFailedAt;
}

@end

static BOOL OGGatewayRead(int descriptor, uint8_t *bytes, size_t length)
{
    while (length != 0)
    {
        ssize_t count = recv(descriptor, bytes, length, 0);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

static const NSTimeInterval OGGatewayHalfOpenLimit = 30.0;

static BOOL OGGatewayWrite(int descriptor, const uint8_t *bytes, size_t length)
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

static BOOL OGGatewayCopy(int source, int destination, struct pollfd *item, void (*countBytes)(size_t))
{
    uint8_t bytes[16 * 1024];
    ssize_t count = recv(source, bytes, sizeof(bytes), 0);
    if (count < 0)
        return errno == EINTR || errno == EAGAIN;
    if (count == 0)
    {
        item->fd = -1;
        return shutdown(destination, SHUT_WR) == 0;
    }
    if (!OGGatewayWrite(destination, bytes, (size_t)count))
        return NO;
    countBytes((size_t)count);
    return YES;
}

static void OGGatewayPump(int client, int remote, BOOL (^keepsRunning)(void))
{
    struct pollfd items[2] = {{client, POLLIN, 0}, {remote, POLLIN, 0}};
    NSTimeInterval activeAt = [NSProcessInfo processInfo].systemUptime;
    while (keepsRunning() && (items[0].fd >= 0 || items[1].fd >= 0))
    {
        int ready = poll(items, 2, OGGatewayCheckInterval);
        NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
        if (ready > 0)
            activeAt = now;
        else if ((items[0].fd < 0 || items[1].fd < 0) && now - activeAt >= OGGatewayHalfOpenLimit)
            return;
        if (ready < 0 && errno != EINTR)
            return;
        if (ready <= 0)
            continue;
        if (items[0].revents != 0 && !OGGatewayCopy(client, remote, &items[0], OGTrafficAddOutgoing))
            return;
        if (items[1].revents != 0 && !OGGatewayCopy(remote, client, &items[1], OGTrafficAddIncoming))
            return;
    }
}

static int OGGatewayConnectThroughCore(uint16_t port, const OGCoreSOCKSRequest *request, uint16_t *replyPort)
{
    size_t hostLength = strlen(request->host);
    int descriptor = port == 0 || hostLength > 255 ? -1 : OGCoreSocketConnect("127.0.0.1", port, OGGatewayConnectTimeout, NULL, NULL);
    if (descriptor < 0)
        return -1;
    struct timeval timeout = {60, 0};
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    const uint8_t greeting[] = {5, 1, 0};
    uint8_t choice[2];
    uint8_t message[262] = {5, request->command, 0};
    size_t length = 3;
    struct in_addr ipv4;
    struct in6_addr ipv6;
    if (inet_pton(AF_INET, request->host, &ipv4) == 1)
    {
        message[length++] = 1;
        memcpy(message + length, &ipv4, sizeof(ipv4));
        length += sizeof(ipv4);
    }
    else if (inet_pton(AF_INET6, request->host, &ipv6) == 1)
    {
        message[length++] = 4;
        memcpy(message + length, &ipv6, sizeof(ipv6));
        length += sizeof(ipv6);
    }
    else
    {
        message[length++] = 3;
        message[length++] = (uint8_t)hostLength;
        memcpy(message + length, request->host, hostLength);
        length += hostLength;
    }
    message[length++] = (uint8_t)(request->port >> 8);
    message[length++] = (uint8_t)request->port;
    uint8_t reply[4];
    uint8_t address[258];
    BOOL connected = OGGatewayWrite(descriptor, greeting, sizeof(greeting)) && OGGatewayRead(descriptor, choice, sizeof(choice)) &&
        choice[0] == 5 && choice[1] == 0 && OGGatewayWrite(descriptor, message, length) &&
        OGGatewayRead(descriptor, reply, sizeof(reply)) && reply[0] == 5 && reply[1] == 0;
    if (connected && reply[3] == 1)
    {
        connected = OGGatewayRead(descriptor, address, 6);
        *replyPort = (uint16_t)(address[4] << 8 | address[5]);
    }
    else if (connected && reply[3] == 4)
        connected = OGGatewayRead(descriptor, address, 18);
    else if (connected && reply[3] == 3)
        connected = OGGatewayRead(descriptor, address, 1) && OGGatewayRead(descriptor, address + 1, (size_t)address[0] + 2);
    else
        connected = NO;
    if (!connected)
    {
        close(descriptor);
        return -1;
    }
    return descriptor;
}

@implementation OGGateway

+ (OGGateway *)sharedGateway
{
    static OGGateway *gateway = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        gateway = [[OGGateway alloc] init];
    });
    return gateway;
}

- (int)openConnectionForRequest:(const OGCoreSOCKSRequest *)request replyPort:(uint16_t *)replyPort
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    if (OGCoreUsesSOCKS(core.mode))
        return OGGatewayConnectThroughCore(core.socksPort, request, replyPort);
    return request->command == OGCoreSOCKSCommandConnect ? OGCoreSocketConnect(request->host, request->port, OGGatewayConnectTimeout, NULL, NULL) : -1;
}

- (int)openConnectionToHost:(NSString *)host port:(uint16_t)port
{
    OGCoreSOCKSRequest request;
    memset(&request, 0, sizeof(request));
    request.command = OGCoreSOCKSCommandConnect;
    request.port = port;
    uint16_t replyPort = 0;
    if (strlcpy(request.host, [host UTF8String], sizeof(request.host)) >= sizeof(request.host))
        return -1;
    return [self openConnectionForRequest:&request replyPort:&replyPort];
}

- (int)openDatagramAssociation:(uint16_t *)port
{
    OGCoreSOCKSRequest request = {.host = "0.0.0.0", .port = 0, .command = OGCoreSOCKSCommandUDPAssociate};
    return [OGOnegramCore sharedCore].datagramProxyPort == 0 ? -1 : [self openConnectionForRequest:&request replyPort:port];
}

- (void)serveRedirectedClient:(int)client host:(NSString *)host port:(uint16_t)port directly:(BOOL)directly
{
    OGCoreSOCKSRequest request;
    memset(&request, 0, sizeof(request));
    request.command = OGCoreSOCKSCommandConnect;
    request.port = port;
    if (strlcpy(request.host, [host UTF8String], sizeof(request.host)) < sizeof(request.host))
        [self relayClient:client request:&request directly:directly];
}

static BOOL OGGatewayClientGreetsSecurely(int client, BOOL (^keepsRunning)(void))
{
    for (int attempt = 0; attempt < OGGatewayPeekAttempts && keepsRunning(); attempt++)
    {
        uint8_t bytes[6];
        struct pollfd item = {client, POLLIN, 0};
        if (poll(&item, 1, OGGatewayPeekStep) <= 0)
            continue;
        ssize_t count = recv(client, bytes, sizeof(bytes), MSG_PEEK);
        if (count == (ssize_t)sizeof(bytes))
            return bytes[0] == 22 && bytes[1] == 3 && bytes[5] == 1;
        if (count == 0 || (count < 0 && errno != EINTR && errno != EAGAIN))
            return NO;
        usleep(OGGatewayPeekRest);
    }
    return NO;
}

- (void)relayClient:(int)client request:(const OGCoreSOCKSRequest *)request directly:(BOOL)directly
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    OGOnegramCoreMode mode = core.mode;
    BOOL (^keepsRunning)(void) = ^BOOL
    {
        return core.mode == mode;
    };
    NSString *host = [NSString stringWithUTF8String:request->host];
    if (!directly && mode == OGOnegramCoreModeBypass)
    {
        if (OGTelegramHostIsDatacenter(host) && [self usesTelegramGateway] && !OGGatewayClientGreetsSecurely(client, keepsRunning))
            [self relayTelegramClient:client host:host port:request->port keepsRunning:keepsRunning];
        else
            [OGBypassRelay serveClient:client host:host port:request->port keepsRunning:keepsRunning];
        return;
    }
    uint16_t replyPort = 0;
    int remote = directly ? OGCoreSocketConnect(request->host, request->port, OGGatewayConnectTimeout, NULL, NULL) : [self openConnectionForRequest:request replyPort:&replyPort];
    if (remote < 0)
        return;
    OGGatewayPump(client, remote, keepsRunning);
    close(remote);
}

- (BOOL)usesTelegramGateway
{
    @synchronized (self)
    {
        return _telegramFailedAt == 0.0 || [NSProcessInfo processInfo].systemUptime - _telegramFailedAt >= OGGatewayTelegramRetry;
    }
}

- (void)setTelegramGatewayAnswered:(BOOL)answered
{
    @synchronized (self)
    {
        _telegramFailedAt = answered ? 0.0 : [NSProcessInfo processInfo].systemUptime;
    }
}

- (void)forwardGreeting:(const uint8_t *)greeting ofClient:(int)client host:(NSString *)host port:(uint16_t)port keepsRunning:(BOOL (^)(void))keepsRunning
{
    int remote = OGCoreSocketConnect([host UTF8String], port, OGGatewayConnectTimeout, NULL, NULL);
    if (remote < 0)
        return;
    if (OGGatewayWrite(remote, greeting, OGTelegramGreetingLength))
        OGGatewayPump(client, remote, keepsRunning);
    close(remote);
}

- (void)relayTelegramClient:(int)client host:(NSString *)host port:(uint16_t)port keepsRunning:(BOOL (^)(void))keepsRunning
{
    uint8_t greeting[OGTelegramGreetingLength];
    uint8_t original[OGTelegramGreetingLength];
    if (!OGGatewayRead(client, greeting, sizeof(greeting)))
        return;
    memcpy(original, greeting, sizeof(original));
    BOOL media = NO;
    NSInteger datacenter = OGTelegramDatacenterForHost(host, &media);
    if (!OGTelegramGreetingRead(greeting, &datacenter, &media))
    {
        [self forwardGreeting:original ofClient:client host:host port:port keepsRunning:keepsRunning];
        return;
    }
    OGTelegramSocket *socket = OGTelegramSocketOpen(datacenter, media);
    [self setTelegramGatewayAnswered:socket != NULL];
    if (socket == NULL)
    {
        [self forwardGreeting:original ofClient:client host:host port:port keepsRunning:keepsRunning];
        return;
    }
    OGTelegramSocketRelay(socket, client, greeting, keepsRunning);
    OGTelegramSocketClose(socket);
}

static BOOL OGGatewayExchangeMeasure(int descriptor, const char *host, BOOL *empty)
{
    char request[128];
    int size = snprintf(request, sizeof(request), "GET /generate_204 HTTP/1.1\r\nHost: %s\r\n\r\n", host);
    if (size <= 0 || (size_t)size >= sizeof(request) || !OGGatewayWrite(descriptor, (const uint8_t *)request, (size_t)size))
        return NO;
    uint8_t response[2048];
    size_t length = 0;
    while (length < sizeof(response))
    {
        ssize_t count = recv(descriptor, response + length, sizeof(response) - length, 0);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return NO;
        length += (size_t)count;
        if (memmem(response, length, "\r\n\r\n", 4) == NULL)
            continue;
        *empty = length >= 12 && memcmp(response, "HTTP/1.", 7) == 0 && memcmp(response + 8, " 204", 4) == 0;
        return YES;
    }
    return NO;
}

- (NSInteger)measureLatencyOfHost:(const char *)host rough:(NSInteger *)rough
{
    OGCoreSOCKSRequest request;
    memset(&request, 0, sizeof(request));
    strlcpy(request.host, host, sizeof(request.host));
    request.port = 80;
    request.command = OGCoreSOCKSCommandConnect;
    uint16_t replyPort = 0;
    int descriptor = [self openConnectionForRequest:&request replyPort:&replyPort];
    if (descriptor < 0)
        return -1;
    struct timeval timeout = {OGGatewayMeasureAnswer, 0};
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    NSInteger latency = -1;
    BOOL empty = NO;
    NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
    if (OGGatewayExchangeMeasure(descriptor, host, &empty))
    {
        NSTimeInterval answered = [NSProcessInfo processInfo].systemUptime;
        NSInteger first = (NSInteger)((answered - started) * 1000.0);
        *rough = *rough < 0 ? first : MIN(*rough, first);
        if (empty && OGGatewayExchangeMeasure(descriptor, host, &empty))
            latency = (NSInteger)(([NSProcessInfo processInfo].systemUptime - answered) * 1000.0);
    }
    close(descriptor);
    return latency;
}

- (NSInteger)measureLatency
{
    static volatile NSUInteger preferred = 0;
    NSUInteger first = preferred;
    NSInteger rough = -1;
    NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
    for (NSUInteger attempt = 0; attempt < OGGatewayMeasureHostCount; attempt++)
    {
        if (attempt != 0 && [NSProcessInfo processInfo].systemUptime - started >= OGGatewayMeasurePatience)
            break;
        NSUInteger index = (first + attempt) % OGGatewayMeasureHostCount;
        NSInteger latency = [self measureLatencyOfHost:OGGatewayMeasureHosts[index] rough:&rough];
        if (latency < 0)
            continue;
        preferred = index;
        return latency;
    }
    return rough;
}

@end
