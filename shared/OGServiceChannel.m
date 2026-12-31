#import "OGServiceChannel.h"

#import <errno.h>
#import <sys/socket.h>

static const uint32_t OGServiceMessageLimit = 4 * 1024 * 1024;

NSString *const OGServiceCommandKey = @"OGServiceCommandKey";
NSString *const OGServiceArgumentKey = @"OGServiceArgumentKey";
NSString *const OGServiceIdentifierKey = @"OGServiceIdentifierKey";
NSString *const OGServiceResultKey = @"OGServiceResultKey";
NSString *const OGServiceStatusKey = @"OGServiceStatusKey";
NSString *const OGServiceServersChangedKey = @"OGServiceServersChangedKey";
NSString *const OGServiceCommandMode = @"OGServiceCommandMode";
NSString *const OGServiceCommandPower = @"OGServiceCommandPower";
NSString *const OGServiceCommandNote = @"OGServiceCommandNote";
NSString *const OGServiceCommandTunnel = @"OGServiceCommandTunnel";
NSString *const OGServiceCommandDismissSystem = @"OGServiceCommandDismissSystem";
NSString *const OGServiceCommandPreferredMode = @"OGServiceCommandPreferredMode";
NSString *const OGServiceCommandReconnect = @"OGServiceCommandReconnect";
NSString *const OGServiceCommandSettings = @"OGServiceCommandSettings";
NSString *const OGServiceCommandLatency = @"OGServiceCommandLatency";
NSString *const OGServiceCommandCircuits = @"OGServiceCommandCircuits";
NSString *const OGServiceCommandIdentity = @"OGServiceCommandIdentity";
NSString *const OGServiceCommandReport = @"OGServiceCommandReport";
NSString *const OGServiceCommandHistory = @"OGServiceCommandHistory";
NSString *const OGHistoryModeKey = @"mode";
NSString *const OGHistoryStartKey = @"start";
NSString *const OGHistoryDurationKey = @"duration";
NSString *const OGHistoryIncomingKey = @"incoming";
NSString *const OGHistoryOutgoingKey = @"outgoing";
NSString *const OGHistoryReasonKey = @"reason";
NSString *const OGHistoryErrorKey = @"error";
NSString *const OGServiceCommandSpeed = @"OGServiceCommandSpeed";
NSString *const OGStatusMode = @"OGStatusMode";
NSString *const OGStatusPreferredMode = @"OGStatusPreferredMode";
NSString *const OGStatusState = @"OGStatusState";
NSString *const OGStatusErrorDomain = @"OGStatusErrorDomain";
NSString *const OGStatusErrorCode = @"OGStatusErrorCode";
NSString *const OGStatusErrorText = @"OGStatusErrorText";
NSString *const OGStatusErrorStage = @"OGStatusErrorStage";
NSString *const OGStatusTorProgress = @"OGStatusTorProgress";
NSString *const OGStatusTorRoute = @"OGStatusTorRoute";
NSString *const OGStatusTorPhase = @"OGStatusTorPhase";
NSString *const OGStatusAttempt = @"OGStatusAttempt";
NSString *const OGStatusOffline = @"OGStatusOffline";
NSString *const OGStatusConnectedAt = @"OGStatusConnectedAt";
NSString *const OGStatusReportSuggested = @"OGStatusReportSuggested";
NSString *const OGStatusInterface = @"OGStatusInterface";
NSString *const OGStatusResolvers = @"OGStatusResolvers";
NSString *const OGStatusTunnelError = @"OGStatusTunnelError";
NSString *const OGStatusOtherTunnel = @"OGStatusOtherTunnel";
NSString *const OGStatusManagedBySystem = @"OGStatusManagedBySystem";
NSString *const OGStatusRestricted = @"OGStatusRestricted";
NSString *const OGStatusPublicCount = @"OGStatusPublicCount";
NSString *const OGStatusTestedSpeed = @"OGStatusTestedSpeed";
NSString *const OGStatusPublicTime = @"OGStatusPublicTime";
NSString *const OGServiceCommandConnections = @"OGServiceCommandConnections";
NSString *const OGServiceCommandUsage = @"OGServiceCommandUsage";
NSString *const OGServiceCommandClearUsage = @"OGServiceCommandClearUsage";
NSString *const OGServiceCommandLeaveSafeStart = @"OGServiceCommandLeaveSafeStart";
NSString *const OGStatusStreamPort = @"OGStatusStreamPort";
NSString *const OGStatusSafeStart = @"OGStatusSafeStart";
NSString *const OGStatusNetworkName = @"OGStatusNetworkName";
NSString *const OGStatusSharingAddresses = @"OGStatusSharingAddresses";
NSString *const OGStatusSharingError = @"OGStatusSharingError";
NSString *const OGConnectionIdentifierKey = @"identifier";
NSString *const OGConnectionProgramKey = @"program";
NSString *const OGConnectionNameKey = @"name";
NSString *const OGConnectionAddressKey = @"address";
NSString *const OGConnectionPortKey = @"port";
NSString *const OGConnectionProtocolKey = @"protocol";
NSString *const OGConnectionRouteKey = @"route";
NSString *const OGConnectionIncomingKey = @"incoming";
NSString *const OGConnectionOutgoingKey = @"outgoing";
NSString *const OGConnectionAgeKey = @"age";
NSString *const OGConnectionQuietKey = @"quiet";
NSString *const OGConnectionClosedKey = @"closed";
NSString *const OGConnectionRouteTunnel = @"tunnel";
NSString *const OGConnectionRouteDirect = @"direct";
NSString *const OGConnectionRouteBlock = @"block";
NSString *const OGConnectionSharedProgram = @"sharing";
NSString *const OGUsageDayKey = @"day";
NSString *const OGUsageMonthKey = @"month";

NSString *OGServiceSocketPath(void)
{
    return @"/var/mobile/Library/OnegramCore/service";
}

BOOL OGServiceAddress(struct sockaddr_un *address)
{
    memset(address, 0, sizeof(*address));
    address->sun_len = sizeof(*address);
    address->sun_family = AF_UNIX;
    return strlcpy(address->sun_path, [OGServiceSocketPath() fileSystemRepresentation], sizeof(address->sun_path)) < sizeof(address->sun_path);
}

static BOOL OGServiceTransfer(int descriptor, uint8_t *bytes, size_t length, BOOL sends)
{
    while (length != 0)
    {
        ssize_t count = sends ? send(descriptor, bytes, length, 0) : recv(descriptor, bytes, length, 0);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

BOOL OGServiceSend(int descriptor, NSDictionary *message)
{
    NSString *failure = nil;
    NSData *body = [NSPropertyListSerialization dataFromPropertyList:message format:NSPropertyListBinaryFormat_v1_0 errorDescription:&failure];
    if (body == nil || body.length > OGServiceMessageLimit)
    {
        NSLog(@"Service message was not encoded: %@", failure);
        return NO;
    }
    uint32_t length = (uint32_t)body.length;
    NSMutableData *frame = [NSMutableData dataWithBytes:&length length:sizeof(length)];
    [frame appendData:body];
    return OGServiceTransfer(descriptor, frame.mutableBytes, frame.length, YES);
}

NSDictionary *OGServiceReceive(int descriptor)
{
    uint32_t length = 0;
    if (!OGServiceTransfer(descriptor, (uint8_t *)&length, sizeof(length), NO) || length > OGServiceMessageLimit)
        return nil;
    NSMutableData *body = [NSMutableData dataWithLength:length];
    if (!OGServiceTransfer(descriptor, body.mutableBytes, length, NO))
        return nil;
    id message = [NSPropertyListSerialization propertyListFromData:body mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL];
    return [message isKindOfClass:[NSDictionary class]] ? message : nil;
}
