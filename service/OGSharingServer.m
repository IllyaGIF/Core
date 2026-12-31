#import "OGSharingServer.h"
#import "OGFlowMeter.h"
#import "OGGateway.h"
#import "OGRuleBook.h"
#import "OGSafeStart.h"
#import "OGSecureNames.h"
#import "OGTraffic.h"

#import "../shared/OGAddress.h"
#import "../shared/OGNetworkRules.h"
#import "OGCoreSocket.h"
#import "OGOnegramCore.h"

#import <arpa/inet.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <libkern/OSAtomic.h>
#import <net/if.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

NSString *const OGSharingStateDidChangeNotification = @"OGSharingStateDidChangeNotification";

enum {
    OGSharingConnectionLimit = 128,
    OGSharingHeadLimit = 16 * 1024,
    OGSharingStackSize = 256 * 1024,
    OGSharingWait = 15,
    OGSharingPatience = 60,
    OGSharingNameLimit = 64,
    OGSharingIdleWait = 300000
};

static NSString *const OGSharingUser = @"core";

static const NSTimeInterval OGSharingNameLifetime = 300.0;

@interface OGSharingServer ()
{
    dispatch_queue_t _queue;
    int _listener;
    int _wakePipe[2];
    uint16_t _port;
    volatile int32_t _connections;
}

@property (atomic) int failure;

@end

static BOOL OGSharingRead(int client, uint8_t *bytes, size_t length)
{
    while (length != 0)
    {
        ssize_t count = recv(client, bytes, length, 0);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

static BOOL OGSharingWrite(int client, const void *data, size_t length)
{
    const uint8_t *bytes = data;
    while (length != 0)
    {
        ssize_t count = OGCoreSocketSend(client, bytes, length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

static BOOL OGSharingAnswer(int client, NSString *text)
{
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return OGSharingWrite(client, data.bytes, data.length);
}

static BOOL OGSharingEqual(NSString *first, NSString *second)
{
    NSData *left = [first dataUsingEncoding:NSUTF8StringEncoding], *right = [second dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *leftBytes = left.bytes, *rightBytes = right.bytes;
    uint8_t difference = left.length == right.length ? 0 : 1;
    for (NSUInteger index = 0; index < MIN(left.length, right.length); index++)
        difference |= leftBytes[index] ^ rightBytes[index];
    return difference == 0;
}

static NSString *OGSharingDecode(NSString *text)
{
    static const char letters[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    NSMutableData *data = [NSMutableData data];
    uint32_t bits = 0;
    int count = 0;
    for (NSUInteger index = 0; index < text.length; index++)
    {
        unichar character = [text characterAtIndex:index];
        const char *found = character == 0 || character > 127 ? NULL : strchr(letters, (int)character);
        if (found == NULL)
            break;
        bits = bits << 6 | (uint32_t)(found - letters);
        count += 6;
        if (count < 8)
            continue;
        count -= 8;
        uint8_t byte = (uint8_t)(bits >> count);
        [data appendBytes:&byte length:1];
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

@implementation OGSharingServer

+ (OGSharingServer *)sharedServer
{
    static OGSharingServer *server = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        server = [[OGSharingServer alloc] init];
    });
    return server;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.sharing", DISPATCH_QUEUE_SERIAL);
        _listener = -1;
    }
    return self;
}

- (void)start
{
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(update) name:OGSharingDidChangeNotification object:nil];
    [self update];
}

- (void)update
{
    BOOL wanted = [OGNetworkRules sharesConnection] && ![OGSafeStart active];
    uint16_t port = [OGNetworkRules sharingPort];
    dispatch_async(_queue, ^
    {
        if (self->_listener >= 0 && (!wanted || port != self->_port))
            [self close];
        if (wanted && self->_listener < 0)
            [self openPort:port];
        if (!wanted)
            self.failure = 0;
        dispatch_async(dispatch_get_main_queue(), ^{ [[NSNotificationCenter defaultCenter] postNotificationName:OGSharingStateDidChangeNotification object:self]; });
    });
}

- (void)close
{
    const uint8_t signal = 1;
    if (write(_wakePipe[1], &signal, sizeof(signal)) < 0)
        NSLog(@"Sharing was not stopped: %s", strerror(errno));
    close(_wakePipe[1]);
    _listener = -1;
}

- (void)openPort:(uint16_t)port
{
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    int enabled = 1;
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0 || setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &enabled, sizeof(enabled)) != 0 || bind(listener, (struct sockaddr *)&address, sizeof(address)) != 0 ||
        listen(listener, 64) != 0 || pipe(_wakePipe) != 0)
    {
        self.failure = errno;
        NSLog(@"Sharing did not start: %s", strerror(errno));
        if (listener >= 0)
            close(listener);
        return;
    }
    self.failure = 0;
    _listener = listener;
    _port = port;
    [NSThread detachNewThreadSelector:@selector(accept:) toTarget:self withObject:@[@(listener), @(_wakePipe[0])]];
}

- (void)accept:(NSArray *)descriptors
{
    int listener = [descriptors[0] intValue];
    int wake = [descriptors[1] intValue];
    struct pollfd items[2] = {{listener, POLLIN, 0}, {wake, POLLIN, 0}};
    for (;;)
    {
        @autoreleasepool
        {
            int ready = poll(items, 2, -1);
            if ((ready < 0 && errno != EINTR) || (ready > 0 && items[1].revents != 0))
                break;
            if (ready > 0 && items[0].revents != 0)
                [self acceptFrom:listener];
        }
    }
    close(listener);
    close(wake);
}

- (void)acceptFrom:(int)listener
{
    struct sockaddr_in address;
    socklen_t length = sizeof(address);
    int client = accept(listener, (struct sockaddr *)&address, &length);
    if (client < 0)
    {
        usleep(50000);
        return;
    }
    struct timeval wait = {OGSharingWait, 0};
    BOOL local = length == sizeof(address) && OGAddressIsLocal(OGAddressMakeIPv4(ntohl(address.sin_addr.s_addr)));
    if (!local || OSAtomicIncrement32(&_connections) > OGSharingConnectionLimit)
    {
        if (local)
            OSAtomicDecrement32(&_connections);
        close(client);
        return;
    }
    if (OGCoreSocketPrepare(client) < 0 || setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait)) != 0 || setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof(wait)) != 0)
    {
        OSAtomicDecrement32(&_connections);
        close(client);
        return;
    }
    NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(serve:) object:@(client)];
    thread.stackSize = OGSharingStackSize;
    [thread start];
}

- (void)serve:(NSNumber *)descriptor
{
    @autoreleasepool
    {
        int client = [descriptor intValue];
        uint8_t first = 0;
        if (recv(client, &first, 1, MSG_PEEK) == 1)
        {
            if (first == 5)
                [self serveSOCKS:client];
            else
                [self serveHTTP:client];
        }
        close(client);
        OSAtomicDecrement32(&_connections);
    }
}

- (BOOL)allowsUser:(NSString *)user password:(NSString *)password
{
    NSString *expected = [OGNetworkRules sharingPassword];
    return expected.length == 0 || (user != nil && password != nil && OGSharingEqual(user, OGSharingUser) && OGSharingEqual(password, expected));
}

- (BOOL)canOpenHost:(NSString *)host
{
    OGAddress address;
    const char *text = [host UTF8String];
    if (text == NULL || text[0] == 0 || strlen(text) >= OGSiteNameCapacity || [[host lowercaseString] isEqualToString:@"localhost"])
        return NO;
    if (!OGAddressRead(text, &address))
    {
        NSString *ending = [[[host lowercaseString] componentsSeparatedByString:@"."] lastObject];
        return ending.length != 0 && ![ending hasPrefix:@"0x"] && [ending rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound;
    }
    static const uint8_t none[OGAddressLength - 1] = {0};
    BOOL own = OGAddressIsIPv4(address) ? OGAddressIPv4(address) >> 24 == 127 || OGAddressIPv4(address) >> 24 == 0 : memcmp(address.bytes, none, sizeof(none)) == 0;
    return !own && !OGAddressIsLocal(address);
}

- (BOOL)connected
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    return core.mode != OGOnegramCoreModeNone && core.state == OGOnegramCoreStateConnected;
}

- (NSString *)addressOfName:(NSString *)name
{
    static NSMutableDictionary *known = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ known = [[NSMutableDictionary alloc] init]; });
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    @synchronized (known)
    {
        NSArray *entry = known[name];
        if (entry != nil && now - [entry[1] doubleValue] < OGSharingNameLifetime)
            return entry[0];
    }
    NSString *address = OGSecureNameResolve(name);
    @synchronized (known)
    {
        if (known.count >= OGSharingNameLimit)
            [known removeAllObjects];
        if (address != nil)
            known[name] = @[address, @(now)];
    }
    return address;
}

- (void)relay:(int)client host:(NSString *)host port:(uint16_t)port route:(OGFlowRoute)route
{
    OGAddress address;
    if (!OGAddressRead([host UTF8String], &address))
        memset(&address, 0, sizeof(address));
    struct timeval none = {0, 0};
    struct timeval patience = {OGSharingPatience, 0};
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &none, sizeof(none));
    setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &patience, sizeof(patience));
    uint32_t meter = OGFlowMeterOpenShared([host UTF8String], address, port, route);
    OGTrafficAttach(meter);
    if (route != OGFlowRouteDirect && [OGOnegramCore sharedCore].mode == OGOnegramCoreModeBypass && !OGAddressRead([host UTF8String], &address))
        host = [self addressOfName:host] ?: host;
    [[OGGateway sharedGateway] serveRedirectedClient:client host:host port:port directly:route == OGFlowRouteDirect];
    OGTrafficAttach(0);
    OGFlowMeterClose(meter);
}

- (BOOL)readString:(NSString **)text fromSOCKS:(int)client
{
    uint8_t length = 0;
    uint8_t bytes[256];
    if (!OGSharingRead(client, &length, 1) || !OGSharingRead(client, bytes, length))
        return NO;
    *text = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
    return *text != nil;
}

- (BOOL)greetSOCKS:(int)client
{
    uint8_t head[2];
    uint8_t methods[256];
    if (!OGSharingRead(client, head, sizeof(head)) || !OGSharingRead(client, methods, head[1]))
        return NO;
    BOOL open = [OGNetworkRules sharingPassword].length == 0;
    uint8_t method = memchr(methods, open ? 0 : 2, head[1]) != NULL ? (open ? 0 : 2) : 0xff;
    const uint8_t choice[2] = {5, method};
    if (!OGSharingWrite(client, choice, sizeof(choice)) || method == 0xff)
        return NO;
    if (open)
        return YES;
    uint8_t version = 0;
    NSString *user = nil, *password = nil;
    if (!OGSharingRead(client, &version, 1) || version != 1 || ![self readString:&user fromSOCKS:client] || ![self readString:&password fromSOCKS:client])
        return NO;
    BOOL allowed = [self allowsUser:user password:password];
    const uint8_t answer[2] = {1, allowed ? 0 : 1};
    return OGSharingWrite(client, answer, sizeof(answer)) && allowed;
}

- (NSString *)hostFromSOCKS:(int)client kind:(uint8_t)kind
{
    uint8_t bytes[OGAddressLength];
    char text[OGAddressTextCapacity];
    NSString *name = nil;
    if (kind == 3)
        return [self readString:&name fromSOCKS:client] ? name : nil;
    if ((kind != 1 && kind != 4) || !OGSharingRead(client, bytes, kind == 1 ? 4 : OGAddressLength))
        return nil;
    OGAddressWrite(kind == 1 ? OGAddressMakeIPv4((uint32_t)bytes[0] << 24 | (uint32_t)bytes[1] << 16 | (uint32_t)bytes[2] << 8 | bytes[3]) : OGAddressMakeIPv6(bytes), text);
    return [NSString stringWithUTF8String:text];
}

- (void)serveSOCKS:(int)client
{
    uint8_t head[4];
    uint8_t port[2];
    if (![self greetSOCKS:client] || !OGSharingRead(client, head, sizeof(head)) || head[0] != 5)
        return;
    NSString *host = [self hostFromSOCKS:client kind:head[3]];
    if (host == nil || !OGSharingRead(client, port, sizeof(port)))
        return;
    uint16_t number = (uint16_t)(port[0] << 8 | port[1]);
    OGFlowRoute route = [[OGRuleBook sharedBook] routeForHost:host port:number];
    uint8_t code = head[1] != 1 ? 7 : ![self canOpenHost:host] || route == OGFlowRouteBlock ? 2 : ![self connected] ? 3 : 0;
    const uint8_t answer[10] = {5, code, 0, 1, 0, 0, 0, 0, 0, 0};
    if (OGSharingWrite(client, answer, sizeof(answer)) && code == 0)
        [self relay:client host:host port:number route:route];
}

- (NSData *)headOfClient:(int)client
{
    NSMutableData *head = [NSMutableData data];
    uint8_t byte;
    while (head.length < OGSharingHeadLimit)
    {
        uint8_t bytes[2048];
        ssize_t seen = recv(client, bytes, sizeof(bytes), MSG_PEEK);
        if (seen < 0 && errno == EINTR)
            continue;
        if (seen <= 0)
            return nil;
        for (ssize_t index = 0; index < seen; index++)
        {
            byte = bytes[index];
            [head appendBytes:&byte length:1];
            const uint8_t *end = (const uint8_t *)head.bytes + head.length;
            if (byte == '\n' && head.length >= 4 && memcmp(end - 4, "\r\n\r\n", 4) == 0)
                return OGSharingRead(client, bytes, (size_t)index + 1) ? head : nil;
        }
        if (!OGSharingRead(client, bytes, (size_t)seen))
            return nil;
    }
    return nil;
}

- (NSString *)valueOfHeader:(NSString *)name inLines:(NSArray *)lines
{
    NSString *prefix = [[name lowercaseString] stringByAppendingString:@":"];
    for (NSString *line in lines)
    {
        if ([[line lowercaseString] hasPrefix:prefix])
            return [[line substringFromIndex:prefix.length] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    }
    return nil;
}

- (BOOL)linesAreAllowed:(NSArray *)lines
{
    NSString *value = [self valueOfHeader:@"Proxy-Authorization" inLines:lines];
    NSString *pair = [[value lowercaseString] hasPrefix:@"basic "] ? OGSharingDecode([[value substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) : nil;
    NSRange colon = pair == nil ? NSMakeRange(NSNotFound, 0) : [pair rangeOfString:@":"];
    return [self allowsUser:colon.location == NSNotFound ? nil : [pair substringToIndex:colon.location] password:colon.location == NSNotFound ? nil : [pair substringFromIndex:NSMaxRange(colon)]];
}

static BOOL OGSharingSplitTarget(NSString *target, NSInteger usual, NSString **host, NSInteger *port)
{
    NSRange colon = [target rangeOfString:@":" options:NSBackwardsSearch];
    NSRange bracket = [target rangeOfString:@"]" options:NSBackwardsSearch];
    BOOL numbered = colon.location != NSNotFound && (bracket.location == NSNotFound || colon.location > bracket.location);
    *host = [numbered ? [target substringToIndex:colon.location] : target stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]];
    *port = numbered ? [[target substringFromIndex:NSMaxRange(colon)] integerValue] : usual;
    return (*host).length != 0 && *port > 0 && *port <= UINT16_MAX;
}

- (void)serveHTTP:(int)client
{
    NSData *head = [self headOfClient:client];
    NSString *text = head == nil ? nil : [[NSString alloc] initWithData:head encoding:NSISOLatin1StringEncoding];
    NSArray *lines = [text componentsSeparatedByString:@"\r\n"];
    NSArray *request = [lines.count == 0 ? @"" : lines[0] componentsSeparatedByString:@" "];
    if (request.count != 3)
        return;
    NSString *method = request[0], *target = request[1];
    if ([method isEqualToString:@"GET"] && [target hasPrefix:@"/core.pac"])
    {
        [self sendConfiguration:client host:[self valueOfHeader:@"Host" inLines:lines]];
        return;
    }
    if (![self linesAreAllowed:lines])
    {
        OGSharingAnswer(client, @"HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"Core\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    }
    BOOL connects = [method isEqualToString:@"CONNECT"];
    NSString *path = @"/", *host = nil;
    NSInteger port = 0;
    if (!connects)
    {
        if (![[target lowercaseString] hasPrefix:@"http://"])
        {
            OGSharingAnswer(client, @"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return;
        }
        target = [target substringFromIndex:7];
        NSRange slash = [target rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?"]];
        if (slash.location != NSNotFound)
        {
            path = [target substringFromIndex:slash.location];
            path = [path hasPrefix:@"/"] ? path : [@"/" stringByAppendingString:path];
            target = [target substringToIndex:slash.location];
        }
        NSRange user = [target rangeOfString:@"@" options:NSBackwardsSearch];
        target = user.location == NSNotFound ? target : [target substringFromIndex:NSMaxRange(user)];
    }
    BOOL valid = OGSharingSplitTarget(target, connects ? 443 : 80, &host, &port) && [self canOpenHost:host];
    OGFlowRoute route = valid ? [[OGRuleBook sharedBook] routeForHost:host port:(uint16_t)port] : OGFlowRouteBlock;
    if (route == OGFlowRouteBlock || ![self connected])
    {
        OGSharingAnswer(client, route == OGFlowRouteBlock ? @"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" : @"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    }
    if (!connects)
        [self forwardRequest:[self requestWithMethod:method path:path lines:lines] ofClient:client host:host port:(uint16_t)port route:route];
    else if (OGSharingAnswer(client, @"HTTP/1.1 200 Connection established\r\n\r\n"))
        [self relay:client host:host port:(uint16_t)port route:route];
}

- (void)sendConfiguration:(int)client host:(NSString *)host
{
    NSString *address = nil;
    NSInteger port = 0;
    if (!OGSharingSplitTarget(host ?: @"", _port, &address, &port) || [address rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789."] invertedSet]].location != NSNotFound)
        return;
    NSString *body = [NSString stringWithFormat:@"function FindProxyForURL(url, host) {\n    if (isPlainHostName(host) || shExpMatch(host, \"*.local\") || isInNet(host, \"192.168.0.0\", \"255.255.0.0\") || isInNet(host, \"10.0.0.0\", \"255.0.0.0\"))\n        return \"DIRECT\";\n    return \"PROXY %@:%ld\";\n}\n", address, (long)_port];
    OGSharingAnswer(client, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\nContent-Type: application/x-ns-proxy-autoconfig\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n%@", (unsigned long)body.length, body]);
}

- (NSData *)requestWithMethod:(NSString *)method path:(NSString *)path lines:(NSArray *)lines
{
    NSMutableString *request = [NSMutableString stringWithFormat:@"%@ %@ HTTP/1.1\r\n", method, path];
    for (NSUInteger index = 1; index < lines.count; index++)
    {
        NSString *line = lines[index], *lower = [line lowercaseString];
        if (line.length != 0 && ![lower hasPrefix:@"proxy-"] && ![lower hasPrefix:@"connection:"] && ![lower hasPrefix:@"keep-alive:"])
            [request appendFormat:@"%@\r\n", line];
    }
    [request appendString:@"Connection: close\r\n\r\n"];
    return [request dataUsingEncoding:NSISOLatin1StringEncoding];
}

- (void)forwardRequest:(NSData *)request ofClient:(int)client host:(NSString *)host port:(uint16_t)port route:(OGFlowRoute)route
{
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0)
        return;
    if (OGCoreSocketPrepare(pair[0]) < 0 || OGCoreSocketPrepare(pair[1]) < 0)
    {
        close(pair[0]);
        close(pair[1]);
        return;
    }
    NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(relayPair:) object:@[@(pair[1]), host, @(port), @(route)]];
    thread.stackSize = OGSharingStackSize;
    [thread start];
    if (OGSharingWrite(pair[0], request.bytes, request.length))
        [self pumpClient:client remote:pair[0]];
    close(pair[0]);
}

- (void)relayPair:(NSArray *)pair
{
    @autoreleasepool
    {
        int client = [pair[0] intValue];
        [self relay:client host:pair[1] port:[pair[2] unsignedShortValue] route:(OGFlowRoute)[pair[3] unsignedCharValue]];
        close(client);
    }
}

- (void)pumpClient:(int)client remote:(int)remote
{
    uint8_t bytes[16 * 1024];
    struct pollfd items[2] = {{client, POLLIN, 0}, {remote, POLLIN, 0}};
    while (items[1].fd >= 0)
    {
        int ready = poll(items, 2, OGSharingIdleWait);
        if (ready == 0 || (ready < 0 && errno != EINTR))
            return;
        for (int index = 0; ready > 0 && index < 2; index++)
        {
            if (items[index].fd < 0 || items[index].revents == 0)
                continue;
            int destination = index == 0 ? remote : client;
            ssize_t count = recv(items[index].fd, bytes, sizeof(bytes), 0);
            if (count < 0 && (errno == EINTR || errno == EAGAIN))
                continue;
            if (count < 0 || (count > 0 && !OGSharingWrite(destination, bytes, (size_t)count)))
                return;
            if (count == 0)
            {
                shutdown(destination, SHUT_WR);
                items[index].fd = -1;
            }
        }
    }
}

- (NSArray *)addresses
{
    NSMutableArray *addresses = [NSMutableArray array];
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0)
        return addresses;
    for (const struct ifaddrs *item = list; item != NULL; item = item->ifa_next)
    {
        if (item->ifa_addr == NULL || item->ifa_addr->sa_family != AF_INET || (item->ifa_flags & IFF_UP) == 0)
            continue;
        if (strncmp(item->ifa_name, "en", 2) != 0 && strncmp(item->ifa_name, "bridge", 6) != 0 && strncmp(item->ifa_name, "ap", 2) != 0)
            continue;
        struct in_addr address = ((const struct sockaddr_in *)item->ifa_addr)->sin_addr;
        char text[INET_ADDRSTRLEN];
        if (ntohl(address.s_addr) >> 16 != 0xa9fe && inet_ntop(AF_INET, &address, text, sizeof(text)) != NULL)
            [addresses addObject:[NSString stringWithUTF8String:text]];
    }
    freeifaddrs(list);
    return addresses;
}

@end
