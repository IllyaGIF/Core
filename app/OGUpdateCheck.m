#import "OGUpdateCheck.h"
#import "OGLinkOpener.h"
#import "OGListSheet.h"
#import "OGToast.h"

#import "../shared/OGUpdateState.h"

#import <notify.h>

NSString *const OGUpdateDidChangeNotification = @"OGUpdateDidChangeNotification";

static NSString *const OGUpdateFormerDisabledKey = @"OGUpdate.disabled";
static NSString *const OGUpdateLaunchedKey = @"OGUpdate.launchedBuild";
static NSString *const OGUpdateOfferedKey = @"OGUpdate.offeredBuild";
static NSString *const OGUpdatePackage = @"dev.illyagif.onegramcore";
static const NSTimeInterval OGUpdateOpenPause = 600.0;
static const NSTimeInterval OGUpdateAnswerWait = 25.0;
static const NSTimeInterval OGUpdateLivingPause = 120.0;
static const NSTimeInterval OGUpdateDownloadSilence = 120.0;
static const NSTimeInterval OGUpdateInstallSilence = 1800.0;

static NSTimeInterval OGUpdateAwaited = 0.0;

@implementation OGUpdateCheck

+ (void)start
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:OGUpdateFormerDisabledKey])
    {
        [OGUpdateState setAutomatic:NO];
        [defaults removeObjectForKey:OGUpdateFormerDisabledKey];
        [defaults synchronize];
    }
    int token = 0;
    notify_register_dispatch(OGUpdateStateNotification, &token, dispatch_get_main_queue(), ^(__unused int current) { [self stateDidChange]; });
}

+ (BOOL)enabled
{
    return [OGUpdateState automatic];
}

+ (void)setEnabled:(BOOL)enabled
{
    [OGUpdateState setAutomatic:enabled];
    if (enabled)
        [OGUpdateState sendRequest:OGUpdateRequestCheck];
}

+ (NSInteger)currentBuild
{
    return [[[NSBundle mainBundle] infoDictionary][@"CFBundleVersion"] integerValue];
}

+ (NSInteger)installedBuild
{
    NSString *path = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Info.plist"];
    return [[NSDictionary dictionaryWithContentsOfFile:path][@"CFBundleVersion"] integerValue];
}

+ (OGUpdatePhase)phaseOfValues:(NSDictionary *)values
{
    OGUpdatePhase phase = [values[OGUpdatePhaseKey] integerValue];
    NSTimeInterval silence = [NSDate timeIntervalSinceReferenceDate] - [values[OGUpdateChangedKey] doubleValue];
    BOOL stopped = (phase == OGUpdatePhaseDownloading && silence > OGUpdateDownloadSilence) || (phase == OGUpdatePhaseInstalling && silence > OGUpdateInstallSilence);
    return stopped ? OGUpdatePhaseIdle : phase;
}

+ (NSString *)newVersion
{
    NSDictionary *values = [OGUpdateState values];
    return [values[OGUpdateBuildKey] integerValue] > [self currentBuild] ? values[OGUpdateVersionKey] : nil;
}

+ (NSString *)failureText:(OGUpdateFailure)failure
{
    switch (failure)
    {
        case OGUpdateFailureSpace:
            return OGLocalized(@"Update.FailedSpace");
        case OGUpdateFailurePackage:
            return OGLocalized(@"Update.FailedPackage");
        case OGUpdateFailureInstall:
            return OGLocalized(@"Update.FailedInstall");
        default:
            return OGLocalized(@"Update.FailedNetwork");
    }
}

+ (NSString *)stateText
{
    NSDictionary *values = [OGUpdateState values];
    switch ([self phaseOfValues:values])
    {
        case OGUpdatePhaseDownloading:
            return [NSString stringWithFormat:OGLocalized(@"Update.Downloading"), (int)([values[OGUpdateProgressKey] doubleValue] * 100.0)];
        case OGUpdatePhaseReady:
            return OGLocalized([values[OGUpdateFailureKey] integerValue] == OGUpdateFailureBusy ? @"Update.Busy" : @"Update.Ready");
        case OGUpdatePhaseInstalling:
            return OGLocalized(@"Update.Installing");
        case OGUpdatePhaseFailed:
            return [self failureText:[values[OGUpdateFailureKey] integerValue]];
        default:
            return OGLocalized(@"Update.Waiting");
    }
}

+ (void)stateDidChange
{
    [[NSNotificationCenter defaultCenter] postNotificationName:OGUpdateDidChangeNotification object:nil];
    NSDictionary *values = [OGUpdateState values];
    BOOL installing = [self phaseOfValues:values] == OGUpdatePhaseInstalling && [UIApplication sharedApplication].applicationState != UIApplicationStateBackground;
    [OGUpdateState setReopensApplication:installing];
    if (installing)
        [OGToast showText:OGLocalized(@"Update.Closing")];
    if (OGUpdateAwaited == 0.0 || [values[OGUpdateAnsweredKey] doubleValue] != OGUpdateAwaited)
        return;
    OGUpdateAwaited = 0.0;
    if ([self newVersion] != nil)
        [self present];
    else if ([self phaseOfValues:values] == OGUpdatePhaseFailed)
        [OGToast showText:[self failureText:[values[OGUpdateFailureKey] integerValue]]];
    else
        [OGToast showText:OGLocalized(@"Update.Latest")];
}

+ (void)send:(OGUpdateRequest)request
{
    NSTimeInterval time = [OGUpdateState sendRequest:request];
    if (time == 0.0)
    {
        [self openPackage];
        return;
    }
    OGUpdateAwaited = request == OGUpdateRequestCheck ? time : 0.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGUpdateAnswerWait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self verifyRequestSentAt:time]; });
}

+ (void)verifyRequestSentAt:(NSTimeInterval)time
{
    NSDictionary *values = [OGUpdateState values];
    OGUpdatePhase phase = [self phaseOfValues:values];
    if ([values[OGUpdateSeenKey] doubleValue] >= time || phase == OGUpdatePhaseDownloading || phase == OGUpdatePhaseInstalling || [self installedBuild] != [self currentBuild])
        return;
    if ([NSDate timeIntervalSinceReferenceDate] - [values[OGUpdateChangedKey] doubleValue] < OGUpdateLivingPause)
        return;
    OGUpdateAwaited = 0.0;
    [OGToast showText:OGLocalized(@"Update.NoManager")];
}

+ (void)check
{
    [OGToast showText:OGLocalized(@"Update.Checking")];
    [self send:OGUpdateRequestCheck];
}

+ (void)install
{
    [OGToast showText:OGLocalized(@"Update.Started")];
    [self send:OGUpdateRequestInstall];
}

+ (void)present
{
    NSDictionary *values = [OGUpdateState values];
    NSString *version = [self newVersion];
    OGUpdatePhase phase = [self phaseOfValues:values];
    if (version == nil)
        return;
    if (phase == OGUpdatePhaseDownloading || phase == OGUpdatePhaseInstalling)
    {
        [OGToast showText:[self stateText]];
        return;
    }
    NSString *message = [NSString stringWithFormat:OGLocalized(@"Update.Info"), [values[OGUpdateSizeKey] doubleValue] / 1000000.0];
    NSMutableArray *rows = [NSMutableArray arrayWithObject:[OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"Update.Install") action:^{ [self install]; }]];
    if (phase == OGUpdatePhaseFailed)
    {
        message = [NSString stringWithFormat:@"%@\n%@", [self stateText], message];
        [rows addObject:[OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"Update.Open") action:^{ [self openPackage]; }]];
    }
    [rows addObject:[OGListRow rowWithIcon:OGIconClose title:OGLocalized(@"Transfer.Later") action:^{}]];
    [[OGListSheet promptWithTitle:[NSString stringWithFormat:OGLocalized(@"Update.Available"), version] message:message rows:rows] present];
}

+ (void)noteLaunch
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSInteger launched = [defaults integerForKey:OGUpdateLaunchedKey], current = [self currentBuild];
    if (launched == current)
        return;
    [defaults setInteger:current forKey:OGUpdateLaunchedKey];
    [defaults synchronize];
    if (launched != 0 && launched < current)
        [OGToast showText:[NSString stringWithFormat:OGLocalized(@"Update.Done"), [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"]]];
}

+ (void)offerReadyUpdate:(NSDictionary *)values
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSInteger build = [values[OGUpdateBuildKey] integerValue];
    if ([self newVersion] == nil || [self phaseOfValues:values] != OGUpdatePhaseReady || [defaults integerForKey:OGUpdateOfferedKey] == build)
        return;
    for (UIView *view in [OGSheet hostView].subviews)
    {
        if ([view isKindOfClass:[OGSheet class]])
            return;
    }
    [defaults setInteger:build forKey:OGUpdateOfferedKey];
    [defaults synchronize];
    [self present];
}

+ (void)applicationDidOpen
{
    [self noteLaunch];
    NSDictionary *values = [OGUpdateState values];
    [self offerReadyUpdate:values];
    NSTimeInterval passed = [NSDate timeIntervalSinceReferenceDate] - [values[OGUpdateCheckedKey] doubleValue];
    if ([self enabled] && (passed < 0.0 || passed >= OGUpdateOpenPause))
        [OGUpdateState sendRequest:OGUpdateRequestCheck];
}

+ (void)applicationDidHide
{
    [OGUpdateState setReopensApplication:NO];
    NSInteger installed = [self installedBuild];
    if (installed != 0 && installed != [self currentBuild])
        exit(0);
}

+ (void)openPackage
{
    UIApplication *application = [UIApplication sharedApplication];
    for (NSString *prefix in @[@"sileo://package/", @"zbra://packages/", @"cydia://package/"])
    {
        NSURL *link = [NSURL URLWithString:[prefix stringByAppendingString:OGUpdatePackage]];
        if (![application canOpenURL:link])
            continue;
        OGOpenLink(link, ^{ [OGToast showText:OGLocalized(@"Update.NoManager")]; });
        return;
    }
    [OGToast showText:OGLocalized(@"Update.NoManager")];
}

@end
