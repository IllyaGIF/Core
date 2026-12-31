#import "OGSystemBridge.h"

#import "OGCoreSupport.h"
#import "../shared/OGServiceChannel.h"
#import "../shared/OGSystemLink.h"
#import "../shared/OGTunnelProtocol.h"

#import <errno.h>
#import <notify.h>
#import <poll.h>
#import <sys/param.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

extern int proc_pidpath(int process, void *buffer, uint32_t size);

static const int OGSystemBridgePollStep = 1000;
static const useconds_t OGSystemBridgeRetryDelay = 2000000;

@interface OGSystemBridge ()
{
    dispatch_queue_t _queue;
    int _token;
    BOOL _connected;
    NSUInteger _loan;
    NSString *_problem;
    int _connection;
    int _loanDescriptor;
    NSUInteger _serial;
    NSUInteger _dismissedSerial;
    BOOL _lent;
}

@end

@implementation OGSystemBridge

+ (OGSystemBridge *)sharedBridge
{
    static OGSystemBridge *bridge = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        bridge = [[OGSystemBridge alloc] init];
    });
    return bridge;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.system", DISPATCH_QUEUE_SERIAL);
        _connection = -1;
        _loanDescriptor = -1;
    }
    return self;
}

- (void)start
{
    uint32_t status = notify_register_dispatch(OGSystemLinkNotification, &_token, _queue, ^(__unused int token) { [self connectAfterAnnouncement:YES]; });
    if (status != NOTIFY_STATUS_OK)
        OGCoreNote(@"[system] announcements are not received: %u", status);
    dispatch_async(_queue, ^{ [self connectAfterAnnouncement:NO]; });
}

- (void)dismiss
{
    @synchronized (self)
    {
        if (_connection < 0 || _dismissedSerial == _serial)
            return;
        const uint8_t byte = 1;
        _dismissedSerial = _serial;
        _lent = NO;
        send(_connection, &byte, sizeof(byte), MSG_DONTWAIT);
    }
    OGCoreNote(@"[system] extension was asked to stop");
}

- (void)modeDidTurnOff
{
    if (_lent)
        [self dismiss];
}

- (BOOL)acceptsPowerFrom:(NSUInteger)serial
{
    @synchronized (self)
    {
        return serial != _dismissedSerial;
    }
}

- (void)tunnelDidArriveFrom:(NSUInteger)serial
{
    if (!self.tunnelWanted())
    {
        [self dismiss];
        return;
    }
    @synchronized (self)
    {
        _lent = serial == _serial && serial != _dismissedSerial;
    }
}

- (void)reportProblem:(NSString *)problem
{
    if ([problem isEqualToString:_problem])
        return;
    _problem = problem;
    OGCoreNote(@"[system] %@", problem);
}

static int OGSystemBridgeConnect(const char *path)
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    if (strlcpy(address.sun_path, path, sizeof(address.sun_path)) >= sizeof(address.sun_path))
    {
        errno = ENAMETOOLONG;
        return -1;
    }
    int enabled = 1;
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor >= 0 && setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) == 0 &&
        connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0)
        return descriptor;
    int code = errno;
    if (descriptor >= 0)
        close(descriptor);
    errno = code;
    return -1;
}

static BOOL OGSystemBridgePeerIsExtension(int descriptor)
{
    pid_t process = 0;
    socklen_t length = sizeof(process);
    char path[4 * MAXPATHLEN];
    struct stat running, installed;
    NSString *expected = [[OGCoreResourceBundle() bundlePath] stringByAppendingPathComponent:@OGSystemLinkProgram];
    return getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &process, &length) == 0 && process > 0 && proc_pidpath(process, path, sizeof(path)) > 0 &&
        stat(path, &running) == 0 && stat([expected fileSystemRepresentation], &installed) == 0 &&
        running.st_dev == installed.st_dev && running.st_ino == installed.st_ino;
}

- (void)connectAfterAnnouncement:(BOOL)announced
{
    if (_connected)
        return;
    NSError *error = nil;
    NSArray *containers = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@OGSystemLinkContainers error:&error];
    NSString *problem = nil;
    for (NSString *container in containers)
    {
        NSString *path = [NSString stringWithFormat:@"%s/%@/tmp/%s", OGSystemLinkContainers, container, OGSystemLinkSocketName];
        struct stat info;
        if (lstat([path fileSystemRepresentation], &info) != 0 || !S_ISSOCK(info.st_mode))
            continue;
        int descriptor = OGSystemBridgeConnect([path fileSystemRepresentation]);
        if (descriptor < 0)
        {
            problem = [NSString stringWithFormat:@"extension does not answer: %s", strerror(errno)];
            continue;
        }
        if (!OGSystemBridgePeerIsExtension(descriptor))
        {
            problem = @"another program answered instead of the extension";
            close(descriptor);
            continue;
        }
        _connected = YES;
        _problem = nil;
        @synchronized (self)
        {
            _connection = descriptor;
            _serial++;
            _lent = NO;
        }
        OGCoreNote(@"[system] extension is connected");
        [NSThread detachNewThreadSelector:@selector(serveConnection:) toTarget:self withObject:@(descriptor)];
        return;
    }
    if (announced)
        [self reportProblem:problem ?: [NSString stringWithFormat:@"extension was not found among %lu containers, error %@", (unsigned long)containers.count, error ?: @"-"]];
}

static int OGSystemBridgeReceiveTunnel(int descriptor)
{
    uint8_t byte;
    struct iovec part = {&byte, sizeof(byte)};
    union {
        struct cmsghdr header;
        char bytes[CMSG_SPACE(sizeof(int))];
    } control;
    struct msghdr envelope;
    memset(&envelope, 0, sizeof(envelope));
    envelope.msg_iov = &part;
    envelope.msg_iovlen = 1;
    envelope.msg_control = control.bytes;
    envelope.msg_controllen = sizeof(control.bytes);
    if (recvmsg(descriptor, &envelope, MSG_WAITALL) != (ssize_t)sizeof(byte))
        return -1;
    struct cmsghdr *header = envelope.msg_controllen == 0 ? NULL : CMSG_FIRSTHDR(&envelope);
    int tunnel = -1;
    if (header != NULL && header->cmsg_level == SOL_SOCKET && header->cmsg_type == SCM_RIGHTS)
        memcpy(&tunnel, CMSG_DATA(header), sizeof(tunnel));
    return tunnel;
}

static BOOL OGSystemBridgeSendTunnel(int descriptor, int tunnel)
{
    uint8_t selector = OGImportSystemTunnel;
    struct iovec part = {&selector, sizeof(selector)};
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
    return send(descriptor, &selector, sizeof(selector), 0) == (ssize_t)sizeof(selector) && sendmsg(descriptor, &envelope, 0) == (ssize_t)sizeof(selector);
}

- (NSUInteger)currentSerial
{
    @synchronized (self)
    {
        return _serial;
    }
}

- (void)serveConnection:(NSNumber *)connection
{
    int descriptor = [connection intValue];
    NSUInteger serial = [self currentSerial];
    BOOL open = YES;
    while (open)
    {
        @autoreleasepool
        {
            NSDictionary *message = OGServiceReceive(descriptor);
            open = message != nil;
            if ([message[OGServiceCommandKey] isEqual:OGServiceCommandTunnel])
            {
                int tunnel = OGSystemBridgeReceiveTunnel(descriptor);
                if (tunnel >= 0)
                {
                    [self lendTunnel:tunnel];
                    dispatch_async(dispatch_get_main_queue(), ^{ [self tunnelDidArriveFrom:serial]; });
                }
                else
                    OGCoreNote(@"[system] tunnel was not received: %s", strerror(errno));
            }
            else if (open)
                dispatch_async(dispatch_get_main_queue(), ^
                {
                    if (![message[OGServiceCommandKey] isEqual:OGServiceCommandPower] || [self acceptsPowerFrom:serial])
                        self.commandReceived(message);
                });
        }
    }
    @synchronized (self)
    {
        _connection = -1;
        _lent = NO;
        close(descriptor);
    }
    [self endLoan];
    dispatch_async(_queue, ^
    {
        self->_connected = NO;
        OGCoreNote(@"[system] extension is gone");
        [self connectAfterAnnouncement:NO];
    });
}

- (NSUInteger)endLoan
{
    @synchronized (self)
    {
        if (_loanDescriptor >= 0)
            shutdown(_loanDescriptor, SHUT_RDWR);
        return ++_loan;
    }
}

- (BOOL)loanContinues:(NSUInteger)loan
{
    @synchronized (self)
    {
        return loan == _loan;
    }
}

- (void)setLoanDescriptor:(int)descriptor forLoan:(NSUInteger)loan
{
    @synchronized (self)
    {
        if (loan == _loan)
            _loanDescriptor = descriptor;
    }
}

- (void)closeLoanDescriptor:(int)descriptor
{
    if (descriptor < 0)
        return;
    @synchronized (self)
    {
        if (_loanDescriptor == descriptor)
            _loanDescriptor = -1;
        close(descriptor);
    }
}

- (void)lendTunnel:(int)tunnel
{
    NSUInteger loan = [self endLoan];
    [NSThread detachNewThreadSelector:@selector(keepLoan:) toTarget:self withObject:@[@(tunnel), @(loan)]];
}

- (void)keepLoan:(NSArray *)details
{
    @autoreleasepool
    {
        int tunnel = [details[0] intValue];
        NSUInteger loan = [details[1] unsignedIntegerValue];
        while ([self loanContinues:loan])
        {
            int descriptor = OGSystemBridgeConnect(OGImportSocketPath);
            BOOL sent = descriptor >= 0 && OGSystemBridgeSendTunnel(descriptor, tunnel);
            OGCoreNote(@"[system] tunnel handed over: %s", sent ? "yes" : strerror(errno));
            [self setLoanDescriptor:descriptor forLoan:loan];
            struct pollfd item = {descriptor, POLLIN, 0};
            while (sent && [self loanContinues:loan])
            {
                uint8_t byte;
                if (poll(&item, 1, OGSystemBridgePollStep) <= 0)
                    continue;
                ssize_t length = recv(descriptor, &byte, sizeof(byte), 0);
                sent = length > 0 || (length < 0 && (errno == EINTR || errno == EAGAIN));
            }
            [self closeLoanDescriptor:descriptor];
            if ([self loanContinues:loan])
                usleep(OGSystemBridgeRetryDelay);
        }
        close(tunnel);
    }
}

@end
