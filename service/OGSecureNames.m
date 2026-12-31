#import "OGSecureNames.h"
#import "OGBypassRelay.h"
#import "OGDirectNetwork.h"

#import "../shared/OGSiteName.h"
#import "MTOnegramCoreTLSRoots.h"
#import "OGCoreGitHubTLSRoots.h"
#import "OGCoreStream.h"
#import "OGCoreTLS.h"
#import "OGCoreTLSRoots.h"

#import <arpa/inet.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

typedef struct {
    const char *name;
    const char *address;
} OGSecureNameServer;

static const OGSecureNameServer OGSecureNameServers[] = {
    {"dns.google", "8.8.8.8"},
    {"cloudflare-dns.com", "1.1.1.1"},
    {"unfiltered.adguard-dns.com", "94.140.14.140"},
    {"dns.google", "8.8.4.4"},
    {"doh.dns.sb", "185.222.222.222"},
    {"cloudflare-dns.com", "1.0.0.1"},
    {"freedns.controld.com", "76.76.2.0"}
};

static const NSUInteger OGSecureNameMessageLimit = 65535;
static const NSUInteger OGSecureNameHeaderLimit = 8192;
static const int OGSecureNameHandshakeLimit = 6;
static const int OGSecureNamePollStep = 2000;
static const int OGSecureNameAnswerWait = 5000;
static const NSUInteger OGSecureNameResolveLimit = 5;

NSUInteger OGSecureNameServerCount(void)
{
    return sizeof(OGSecureNameServers) / sizeof(OGSecureNameServers[0]);
}

static const OGCoreTLSTrust *OGSecureNameTrust(void)
{
    static OGCoreTLSTrust *trust = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        const char *roots[] = {MTOnegramCoreTLSRoots, OGCoreTLSRoots, OGCoreGitHubTLSRoots};
        trust = OGCoreTLSTrustCreate(roots, sizeof(roots) / sizeof(roots[0]));
    });
    return trust;
}

static BOOL OGSecureNameWrite(int descriptor, const uint8_t *bytes, size_t length)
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

@interface OGSecureNameChannel : NSObject
{
    int _client;
    int _remote;
    OGCoreTLS *_tls;
    NSString *_host;
    NSString *_path;
    NSMutableData *_questions;
    NSMutableData *_answers;
}

@end

@implementation OGSecureNameChannel

- (instancetype)initWithClient:(int)client remote:(int)remote tls:(OGCoreTLS *)tls host:(NSString *)host path:(NSString *)path
{
    self = [super init];
    if (self != nil)
    {
        _client = client;
        _remote = remote;
        _tls = tls;
        _host = [host copy];
        _path = [path copy];
        _questions = [NSMutableData data];
        _answers = [NSMutableData data];
    }
    return self;
}

- (void)dealloc
{
    OGCoreTLSClose(_tls);
    close(_remote);
    close(_client);
}

- (BOOL)sendQuestions
{
    uint8_t bytes[4096];
    ssize_t count = recv(_client, bytes, sizeof(bytes), 0);
    if (count < 0 && errno == EINTR)
        return YES;
    if (count <= 0)
        return NO;
    [_questions appendBytes:bytes length:(NSUInteger)count];
    for (;;)
    {
        const uint8_t *waiting = _questions.bytes;
        size_t length = _questions.length < 2 ? 0 : (size_t)(waiting[0] << 8 | waiting[1]);
        if (_questions.length < 2 || _questions.length - 2 < length)
            return YES;
        NSString *header = [NSString stringWithFormat:@"POST %@ HTTP/1.1\r\nHost: %@\r\nContent-Type: application/dns-message\r\nAccept: application/dns-message\r\nContent-Length: %lu\r\n\r\n", _path, _host, (unsigned long)length];
        NSMutableData *request = [[header dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
        [request appendBytes:waiting + 2 length:length];
        [_questions replaceBytesInRange:NSMakeRange(0, length + 2) withBytes:NULL length:0];
        if (!OGCoreTLSWrite(_tls, request.bytes, request.length))
            return NO;
    }
}

- (NSInteger)answerLengthInHeader:(NSString *)header
{
    NSArray *lines = [header componentsSeparatedByString:@"\r\n"];
    if (![lines[0] hasPrefix:@"HTTP/1.1 200"])
        return -1;
    for (NSString *line in lines)
    {
        if ([[line lowercaseString] hasPrefix:@"content-length:"])
            return [[line substringFromIndex:15] integerValue];
    }
    return -1;
}

- (BOOL)deliverAnswers
{
    NSData *ending = [NSData dataWithBytes:"\r\n\r\n" length:4];
    for (;;)
    {
        NSRange end = [_answers rangeOfData:ending options:0 range:NSMakeRange(0, _answers.length)];
        if (end.location == NSNotFound)
            return _answers.length < OGSecureNameHeaderLimit;
        NSString *header = [[NSString alloc] initWithData:[_answers subdataWithRange:NSMakeRange(0, end.location)] encoding:NSISOLatin1StringEncoding];
        NSInteger length = [self answerLengthInHeader:header];
        if (length <= 0 || (NSUInteger)length > OGSecureNameMessageLimit)
            return NO;
        NSUInteger start = NSMaxRange(end);
        if (_answers.length - start < (NSUInteger)length)
            return YES;
        NSMutableData *message = [NSMutableData dataWithBytes:(uint8_t[]){(uint8_t)(length >> 8), (uint8_t)length} length:2];
        [message appendData:[_answers subdataWithRange:NSMakeRange(start, (NSUInteger)length)]];
        [_answers replaceBytesInRange:NSMakeRange(0, start + (NSUInteger)length) withBytes:NULL length:0];
        if (!OGSecureNameWrite(_client, message.bytes, message.length))
            return NO;
    }
}

- (BOOL)receiveAnswers
{
    uint8_t bytes[8192];
    ssize_t count = OGCoreTLSRead(_tls, bytes, sizeof(bytes));
    if (count == OGCoreStreamAgain)
        return YES;
    if (count <= 0)
        return NO;
    [_answers appendBytes:bytes length:(NSUInteger)count];
    return [self deliverAnswers];
}

- (void)run
{
    BOOL works = YES;
    while (works)
    {
        @autoreleasepool
        {
            BOOL pending = OGCoreTLSPending(_tls) != 0;
            struct pollfd items[2] = {{_client, POLLIN, 0}, {_remote, POLLIN, 0}};
            int ready = poll(items, 2, pending ? 0 : OGSecureNamePollStep);
            if (ready < 0 && errno != EINTR)
                works = NO;
            if (works && ready > 0 && items[0].revents != 0)
                works = [self sendQuestions];
            if (works && (pending || (ready > 0 && items[1].revents != 0)))
                works = [self receiveAnswers];
        }
    }
}

@end

static int OGSecureNameConnect(NSString *address, uint16_t port)
{
    return [OGBypassRelay openConnectionToHost:address port:port methods:nil];
}

static int OGSecureNameStart(int remote, NSString *host, NSString *path)
{
    static const char *const protocols[] = {"http/1.1"};
    if (remote < 0)
        return -1;
    OGCoreTLSOptions options;
    OGCoreTLSReport report;
    memset(&options, 0, sizeof(options));
    memset(&report, 0, sizeof(report));
    options.serverName = [host UTF8String];
    options.names = protocols;
    options.nameCount = 1;
    options.profile = OGCoreTLSProfileIOS;
    options.trust = OGSecureNameTrust();
    options.timeoutSeconds = OGSecureNameHandshakeLimit;
    OGCoreTLS *tls = OGCoreTLSConnect(remote, &options, &report);
    int pair[2];
    if (tls == NULL || !report.verified || socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0)
    {
        OGCoreTLSClose(tls);
        close(remote);
        return -1;
    }
    OGCoreSocketPrepare(pair[0]);
    OGCoreSocketPrepare(pair[1]);
    OGSecureNameChannel *channel = [[OGSecureNameChannel alloc] initWithClient:pair[1] remote:remote tls:tls host:host path:path];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:channel withObject:nil];
    return pair[0];
}

int OGSecureNameOpen(NSUInteger index, OGSecureNameConnection connection)
{
    OGSecureNameServer server = OGSecureNameServers[index % OGSecureNameServerCount()];
    NSString *address = [NSString stringWithUTF8String:server.address];
    int remote = connection == nil ? OGSecureNameConnect(address, 443) : connection(address, 443);
    return OGSecureNameStart(remote, [NSString stringWithUTF8String:server.name], @"/dns-query");
}

int OGSecureNameOpenAddress(NSURL *address, OGSecureNameConnection connection)
{
    NSString *host = address.host;
    uint16_t port = address.port == nil ? 443 : (uint16_t)[address.port integerValue];
    NSString *target = host;
    if (connection == nil)
    {
        OGCoreSocketAddress resolved;
        OGAddress literal;
        char text[OGAddressTextCapacity];
        if (!OGAddressRead([host UTF8String], &literal))
        {
            if (OGDirectNetworkResolve([host UTF8String], &resolved, 1) != 1)
                return -1;
            literal = OGAddressMakeIPv4(ntohl(((const struct sockaddr_in *)&resolved.storage)->sin_addr.s_addr));
        }
        OGAddressWrite(literal, text);
        target = [NSString stringWithUTF8String:text];
    }
    NSString *path = address.path.length == 0 ? @"/dns-query" : address.path;
    if (address.query.length != 0)
        path = [path stringByAppendingFormat:@"?%@", address.query];
    return OGSecureNameStart(connection == nil ? OGSecureNameConnect(target, port) : connection(target, port), host, path);
}

static BOOL OGSecureNameRead(int descriptor, uint8_t *bytes, size_t length)
{
    while (length != 0)
    {
        struct pollfd item = {descriptor, POLLIN, 0};
        ssize_t count = poll(&item, 1, OGSecureNameAnswerWait) > 0 ? recv(descriptor, bytes, length, 0) : 0;
        if (count <= 0)
            return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

NSString *OGSecureNameResolve(NSString *name)
{
    NSMutableData *query = [NSMutableData dataWithBytes:(uint8_t[]){0, 0, 0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0} length:14];
    for (NSString *label in [name componentsSeparatedByString:@"."])
    {
        uint8_t size = (uint8_t)label.length;
        [query appendBytes:&size length:1];
        [query appendData:[label dataUsingEncoding:NSASCIIStringEncoding]];
    }
    [query appendBytes:(uint8_t[]){0, 0, 1, 0, 1} length:5];
    ((uint8_t *)query.mutableBytes)[1] = (uint8_t)(query.length - 2);
    for (NSUInteger index = 0; index < MIN(OGSecureNameServerCount(), OGSecureNameResolveLimit); index++)
    {
        int descriptor = OGSecureNameOpen(index, nil);
        uint8_t size[2];
        NSMutableData *answer = nil;
        if (descriptor >= 0 && OGSecureNameWrite(descriptor, query.bytes, query.length) && OGSecureNameRead(descriptor, size, sizeof(size)))
        {
            answer = [NSMutableData dataWithLength:(NSUInteger)(size[0] << 8 | size[1])];
            if (!OGSecureNameRead(descriptor, answer.mutableBytes, answer.length))
                answer = nil;
        }
        if (descriptor >= 0)
            close(descriptor);
        OGAddress address;
        if (answer != nil && OGSiteAddressesFromAnswer(answer.bytes, answer.length, &address, 1) == 1)
            {
            char text[OGAddressTextCapacity];
            OGAddressWrite(address, text);
            return [NSString stringWithUTF8String:text];
        }
    }
    return nil;
}
