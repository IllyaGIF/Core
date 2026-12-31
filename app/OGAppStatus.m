#import "OGAppStatus.h"

static UIColor *OGAppColor(uint32_t value)
{
    return [UIColor colorWithRed:((value >> 16) & 0xff) / 255.0f green:((value >> 8) & 0xff) / 255.0f blue:(value & 0xff) / 255.0f alpha:1.0f];
}

OGAppStatus OGAppStatusCurrent(void)
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    OGAppStatus status = {core.mode, core.state};
    if (status.mode == OGOnegramCoreModeNone)
        status.state = OGOnegramCoreStateDisabled;
    return status;
}

BOOL OGAppStatusEqual(OGAppStatus first, OGAppStatus second)
{
    return first.mode == second.mode && first.state == second.state;
}

UIColor *OGAppModeColor(OGOnegramCoreMode mode)
{
    switch (mode)
    {
        case OGOnegramCoreModeBypass: return OGAppColor(0x2aa1dd);
        case OGOnegramCoreModeWARP: return OGAppColor(0xff7a00);
        case OGOnegramCoreModeVLESS: return OGAppColor(0xff5fb0);
        case OGOnegramCoreModeTor: return OGAppColor(0x7d4cdb);
        default: return OGAppColor(0x000000);
    }
}

UIColor *OGAppStateColor(OGOnegramCoreState state)
{
    switch (state)
    {
        case OGOnegramCoreStateConnecting: return OGAppColor(0xffc800);
        case OGOnegramCoreStateConnected: return OGAppColor(0x2fc84f);
        case OGOnegramCoreStateFailed: return OGAppColor(0xf0201a);
        default: return OGAppColor(0x000000);
    }
}

NSString *OGAppModeTitle(OGOnegramCoreMode mode)
{
    switch (mode)
    {
        case OGOnegramCoreModeBypass: return NSLocalizedString(@"Mode.Bypass", nil);
        case OGOnegramCoreModeWARP: return @"WARP";
        case OGOnegramCoreModeVLESS: return @"VLESS";
        case OGOnegramCoreModeTor: return @"Tor";
        default: return @"Core";
    }
}

NSString *OGAppStateTitle(OGOnegramCoreState state)
{
    switch (state)
    {
        case OGOnegramCoreStateConnecting: return NSLocalizedString(@"State.Connecting", nil);
        case OGOnegramCoreStateConnected: return NSLocalizedString(@"State.Connected", nil);
        case OGOnegramCoreStateFailed: return NSLocalizedString(@"State.Failed", nil);
        default: return NSLocalizedString(@"State.Disabled", nil);
    }
}

NSString *OGAppStatusIconName(OGAppStatus status)
{
    static NSString *const modes[] = {nil, @"Bypass", @"WARP", @"VLESS", @"Tor"};
    static NSString *const states[] = {nil, @"Connecting", @"Connected", @"Failed"};
    if (status.mode <= OGOnegramCoreModeNone || status.mode > OGOnegramCoreModeTor || status.state <= OGOnegramCoreStateDisabled || status.state > OGOnegramCoreStateFailed)
        return nil;
    return [NSString stringWithFormat:@"%@-%@", modes[status.mode], states[status.state]];
}
