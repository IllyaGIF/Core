#import "OGCommandLine.h"

#import "../shared/OGServiceChannel.h"
#import "OGOnegramCore.h"

#import <stdio.h>
#import <sys/socket.h>
#import <unistd.h>

static const NSUInteger OGCommandStatusLimit = 40;
static const char *const OGCommandModes[] = {"off", "bypass", "warp", "vless", "tor"};
static const char *const OGCommandStates[] = {"off", "connecting", "connected", "failed"};

static NSInteger OGCommandMode(const char *command)
{
    for (NSInteger mode = OGOnegramCoreModeBypass; mode <= OGOnegramCoreModeTor; mode++)
        if (strcmp(command, OGCommandModes[mode]) == 0)
            return mode;
    return OGOnegramCoreModeNone;
}

BOOL OGCommandLineAccepts(const char *command)
{
    static const char *const commands[] = {"on", "off", "toggle", "reconnect", "status", "help"};
    for (size_t index = 0; index < sizeof(commands) / sizeof(commands[0]); index++)
        if (strcmp(command, commands[index]) == 0)
            return YES;
    return OGCommandMode(command) != OGOnegramCoreModeNone;
}

static NSDictionary *OGCommandNextStatus(int descriptor)
{
    for (;;)
    {
        NSDictionary *message = OGServiceReceive(descriptor);
        NSDictionary *status = message[OGServiceStatusKey];
        if (message == nil || [status isKindOfClass:[NSDictionary class]])
            return status;
    }
}

static int OGCommandConnect(void)
{
    struct sockaddr_un address;
    struct timeval wait = {10, 0};
    int descriptor = OGServiceAddress(&address) ? socket(AF_UNIX, SOCK_STREAM, 0) : -1;
    if (descriptor < 0 || (setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait)) == 0 && connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0))
        return descriptor;
    int failure = errno;
    close(descriptor);
    errno = failure;
    return -1;
}

NSDictionary *OGCommandLineStatus(void)
{
    int descriptor = OGCommandConnect();
    if (descriptor < 0)
        return nil;
    NSDictionary *status = OGCommandNextStatus(descriptor);
    close(descriptor);
    return status;
}

static int OGCommandPrint(NSDictionary *status)
{
    NSInteger mode = [status[OGStatusMode] integerValue], state = [status[OGStatusState] integerValue];
    if (status == nil || mode < 0 || mode > OGOnegramCoreModeTor || state < 0 || state > OGOnegramCoreStateFailed)
        return 1;
    NSString *error = state == OGOnegramCoreStateFailed ? status[OGStatusErrorText] : nil;
    printf(mode == OGOnegramCoreModeNone ? "off\n" : "%s %s%s%s\n", OGCommandModes[mode], OGCommandStates[state], error == nil ? "" : ": ", error == nil ? "" : [error UTF8String]);
    return state == OGOnegramCoreStateFailed ? 2 : 0;
}

static NSDictionary *OGCommandMessage(const char *command, NSDictionary *status)
{
    BOOL enabled = [status[OGStatusMode] integerValue] != OGOnegramCoreModeNone;
    if (strcmp(command, "reconnect") == 0)
        return @{OGServiceCommandKey: OGServiceCommandReconnect};
    if (OGCommandMode(command) != OGOnegramCoreModeNone)
        return @{OGServiceCommandKey: OGServiceCommandMode, OGServiceArgumentKey: @(OGCommandMode(command))};
    BOOL wanted = strcmp(command, "on") == 0 || (strcmp(command, "toggle") == 0 && !enabled);
    return @{OGServiceCommandKey: OGServiceCommandPower, OGServiceArgumentKey: @(wanted)};
}

int OGCommandLineRun(const char *command)
{
    if (strcmp(command, "help") == 0)
    {
        printf("onegram-core on | off | toggle | reconnect | status | bypass | warp | vless | tor\n");
        return 0;
    }
    int descriptor = OGCommandConnect();
    if (descriptor < 0)
    {
        fprintf(stderr, "service is not running: %s\n", strerror(errno));
        return 1;
    }
    NSDictionary *status = OGCommandNextStatus(descriptor);
    if (status != nil && strcmp(command, "status") != 0)
    {
        BOOL sent = OGServiceSend(descriptor, OGCommandMessage(command, status));
        status = sent ? OGCommandNextStatus(descriptor) : nil;
        for (NSUInteger count = 0; status != nil && count < OGCommandStatusLimit && (count < 2 || [status[OGStatusState] integerValue] == OGOnegramCoreStateConnecting); count++)
            status = OGCommandNextStatus(descriptor);
    }
    close(descriptor);
    return OGCommandPrint(status);
}
