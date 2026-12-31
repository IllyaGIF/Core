#import "OGJournal.h"
#import "OGAppStatus.h"
#import "OGBypassGuide.h"
#import "OGRuleBook.h"
#import "OGTraffic.h"
#import "OGTunnelController.h"
#import "OGUpdater.h"

#import "../shared/OGServiceChannel.h"
#import "OGCoreSupport.h"
#import "OGDnstt.h"
#import "OGTorSettings.h"
#import "VLESSConfig.h"
#import "VLESSSubscriptions.h"
#import "OGDiagnostics.h"

#import <SystemConfiguration/SystemConfiguration.h>
#import <netdb.h>
#import <UIKit/UIKit.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/sysctl.h>
#include <unistd.h>

enum {
    OGJournalResolverLimit = 4
};

static const NSTimeInterval OGJournalNameLimit = 8.0;
static const NSUInteger OGJournalLimit = 160 * 1024;
static const NSTimeInterval OGJournalSuggestionDelay = 20.0;
static const NSTimeInterval OGJournalSettleDelay = 10.0;
static const NSTimeInterval OGJournalSaveDelay = 1.0;
static const NSUInteger OGJournalCrashLimit = 12 * 1024;

@interface OGJournal ()
{
    dispatch_queue_t _queue;
    NSMutableString *_text;
    NSDateFormatter *_formatter;
    OGAppStatus _status;
    NSError *_error;
    NSUInteger _torProgress;
    BOOL _reportSuggested;
    NSMutableData *_unsaved;
    BOOL _savePlanned;
}

- (void)append:(NSString *)message;

@end

static void OGJournalSink(NSString *message)
{
    [[OGJournal sharedJournal] append:message];
}

static NSString *OGJournalDeviceModel(void)
{
    char model[64] = {0};
    size_t length = sizeof(model) - 1;
    if (sysctlbyname("hw.machine", model, &length, NULL, 0) != 0)
        return @"?";
    return [NSString stringWithUTF8String:model];
}

static NSString *OGJournalModeName(OGOnegramCoreMode mode)
{
    switch (mode)
    {
        case OGOnegramCoreModeNone: return @"Off";
        case OGOnegramCoreModeVLESS: return @"VLESS";
        case OGOnegramCoreModeWARP: return @"WARP";
        case OGOnegramCoreModeTor: return @"Tor";
        case OGOnegramCoreModeBypass: return @"Bypass";
        default: return [NSString stringWithFormat:@"%ld", (long)mode];
    }
}

static NSString *OGJournalStateName(OGOnegramCoreState state)
{
    switch (state)
    {
        case OGOnegramCoreStateDisabled: return @"disabled";
        case OGOnegramCoreStateConnecting: return @"connecting";
        case OGOnegramCoreStateConnected: return @"connected";
        case OGOnegramCoreStateFailed: return @"failed";
    }
    return [NSString stringWithFormat:@"%ld", (long)state];
}

static NSString *OGJournalErrorText(NSError *error)
{
    if (error == nil)
        return @"-";
    NSString *stage = error.userInfo[@"OGWarpStage"];
    return [NSString stringWithFormat:@"%@/%ld %@%@", error.domain, (long)error.code, stage.length == 0 ? @"" : [stage stringByAppendingString:@": "], error.localizedDescription];
}

static NSString *OGJournalNetworkName(void)
{
    struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET};
    SCNetworkReachabilityRef reachability = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&address);
    if (reachability == NULL)
        return @"?";
    SCNetworkReachabilityFlags flags = 0;
    BOOL known = SCNetworkReachabilityGetFlags(reachability, &flags);
    CFRelease(reachability);
    if (!known)
        return @"?";
    if ((flags & kSCNetworkReachabilityFlagsReachable) == 0)
        return @"none";
    return (flags & kSCNetworkReachabilityFlagsIsWWAN) != 0 ? OGCoreNetworkKey(YES) : @"wifi";
}

static NSString *OGJournalSystemResolvers(void)
{
    char resolvers[OGJournalResolverLimit][64];
    int count = OGDnsttConfiguredResolvers(resolvers, OGJournalResolverLimit);
    NSMutableArray *addresses = [NSMutableArray array];
    for (int index = 0; index < count; index++)
        [addresses addObject:[NSString stringWithUTF8String:resolvers[index]]];
    return count == 0 ? @"-" : [addresses componentsJoinedByString:@" "];
}

static NSString *OGJournalNameCheck(void)
{
    NSArray *names = @[@"youtube.com", @"google.com", @"ya.ru"];
    NSMutableDictionary *results = [NSMutableDictionary dictionary];
    dispatch_group_t group = dispatch_group_create();
    for (NSString *name in names)
    {
        dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
        {
            struct addrinfo hints = {.ai_family = AF_INET, .ai_socktype = SOCK_STREAM};
            struct addrinfo *addresses = NULL;
            int status = getaddrinfo([name UTF8String], NULL, &hints, &addresses);
            if (status == 0)
                freeaddrinfo(addresses);
            @synchronized (results)
            {
                results[name] = status == 0 ? @"found" : [NSString stringWithFormat:@"error %d", status];
            }
        });
    }
    dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGJournalNameLimit * NSEC_PER_SEC)));
#if !OS_OBJECT_USE_OBJC
    dispatch_release(group);
#endif
    NSMutableArray *lines = [NSMutableArray array];
    @synchronized (results)
    {
        for (NSString *name in names)
            [lines addObject:[NSString stringWithFormat:@"%@ %@", name, results[name] ?: @"no answer"]];
    }
    return [lines componentsJoinedByString:@", "];
}

static NSUInteger OGJournalHostCount(void)
{
    NSString *text = [NSString stringWithContentsOfFile:@"/etc/hosts" encoding:NSUTF8StringEncoding error:NULL];
    NSUInteger count = 0;
    for (NSString *line in [text componentsSeparatedByString:@"\n"])
    {
        NSString *entry = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (entry.length != 0 && ![entry hasPrefix:@"#"] && ![entry hasSuffix:@"localhost"] && ![entry hasSuffix:@"broadcasthost"])
            count++;
    }
    return count;
}

static NSString *OGJournalReplace(NSString *text, NSString *pattern, NSString *replacement)
{
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:NULL];
    return [expression stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:replacement];
}

@implementation OGJournal

+ (OGJournal *)sharedJournal
{
    static OGJournal *journal = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        journal = [[OGJournal alloc] init];
    });
    return journal;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.journal", DISPATCH_QUEUE_SERIAL);
        _text = [NSMutableString string];
        _formatter = [[NSDateFormatter alloc] init];
        _formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        _formatter.dateFormat = @"HH:mm:ss.SSS";
    }
    return self;
}

- (void)start
{
    dispatch_sync(_queue, ^{ [self loadPreviousText]; });
    NSDictionary *info = [OGCoreResourceBundle() infoDictionary];
    [self append:[NSString stringWithFormat:@"service started on %@, Core %@ (%@)", [NSDate date], info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"]]];
    OGCoreSetLogSink(OGJournalSink);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(coreDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
    [self recordStatus];
}

- (NSString *)filePath
{
    return [[OGServiceSocketPath() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"journal.log"];
}

- (void)loadPreviousText
{
    NSData *data = [NSData dataWithContentsOfFile:[self filePath]];
    NSString *previous = data == nil ? nil : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (previous != nil)
        [_text appendString:previous];
    [self trimText];
}

- (void)trimText
{
    if (_text.length <= OGJournalLimit)
        return;
    NSRange tail = NSMakeRange(_text.length - OGJournalLimit / 2, OGJournalLimit / 2);
    NSRange lineEnd = [_text rangeOfString:@"\n" options:0 range:tail];
    [_text deleteCharactersInRange:NSMakeRange(0, NSMaxRange(lineEnd))];
    _unsaved = nil;
    NSError *error = nil;
    if (![_text writeToFile:[self filePath] atomically:YES encoding:NSUTF8StringEncoding error:&error])
        NSLog(@"Journal was not saved: %@", error);
}

- (void)saveText
{
    _savePlanned = NO;
    if (_unsaved.length == 0)
        return;
    int descriptor = open([[self filePath] fileSystemRepresentation], O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (descriptor < 0 || write(descriptor, _unsaved.bytes, _unsaved.length) != (ssize_t)_unsaved.length)
        NSLog(@"Journal was not saved: %s", strerror(errno));
    if (descriptor >= 0)
        close(descriptor);
    _unsaved = nil;
}

- (void)append:(NSString *)message
{
    NSDate *date = [NSDate date];
    dispatch_async(_queue, ^
    {
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [_formatter stringFromDate:date], message];
        [_text appendString:line];
        if (_unsaved == nil)
            _unsaved = [NSMutableData data];
        [_unsaved appendData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [self trimText];
        if (_savePlanned)
            return;
        _savePlanned = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGJournalSaveDelay * NSEC_PER_SEC)), _queue, ^{ [self saveText]; });
    });
}

- (void)finish
{
    [self append:@"service stopped on request"];
    dispatch_sync(_queue, ^{ [self saveText]; });
}

- (NSString *)lastCrash
{
    NSString *library = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) lastObject];
    NSString *directory = [library stringByAppendingPathComponent:@"Logs/CrashReporter"];
    NSString *newest = nil;
    NSDate *newestDate = nil;
    NSFileManager *manager = [NSFileManager defaultManager];
    for (NSString *name in [manager contentsOfDirectoryAtPath:directory error:NULL])
    {
        if (![name hasPrefix:[[NSProcessInfo processInfo] processName]])
            continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDate *date = [[manager attributesOfItemAtPath:path error:NULL] fileModificationDate];
        if (newestDate == nil || [date compare:newestDate] == NSOrderedDescending)
        {
            newest = path;
            newestDate = date;
        }
    }
    NSDictionary *record = newest == nil ? nil : [NSDictionary dictionaryWithContentsOfFile:newest];
    NSString *text = record == nil ? nil : [record[@"description"] description];
    if (text == nil && newest != nil)
        text = [NSString stringWithContentsOfFile:newest encoding:NSUTF8StringEncoding error:NULL];
    return text.length <= OGJournalCrashLimit ? text : [text substringToIndex:OGJournalCrashLimit];
}

- (void)coreDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self recordStatus]; });
}

- (void)recordStatus
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    OGAppStatus status = OGAppStatusCurrent();
    NSError *error = core.lastError;
    NSUInteger progress = status.mode == OGOnegramCoreModeTor ? core.torProgress : 0;
    if (progress != _torProgress)
    {
        _torProgress = progress;
        if (progress != 0)
            [self append:[NSString stringWithFormat:@"tor %lu%% %@ via %@", (unsigned long)progress, core.torPhase, core.torRoute ?: @"-"]];
    }
    if (OGAppStatusEqual(status, _status) && (error == _error || [error isEqual:_error]))
        return;
    BOOL attemptChanged = status.mode != _status.mode || (status.state != _status.state && (status.state == OGOnegramCoreStateConnected || _status.state == OGOnegramCoreStateConnected || status.state == OGOnegramCoreStateDisabled));
    _status = status;
    _error = error;
    [self append:[NSString stringWithFormat:@"%@ %@, error %@, network %@", OGJournalModeName(status.mode), OGJournalStateName(status.state), OGJournalErrorText(error), OGJournalNetworkName()]];

    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(stopRecording) object:nil];
    if (status.state == OGOnegramCoreStateConnecting || status.state == OGOnegramCoreStateFailed)
        OGDiagnosticsActive = true;
    else
        [self performSelector:@selector(stopRecording) withObject:nil afterDelay:OGJournalSettleDelay];

    if (attemptChanged)
    {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(suggestReport) object:nil];
        [self setReportSuggested:NO];
        if (status.state == OGOnegramCoreStateConnecting)
            [self performSelector:@selector(suggestReport) withObject:nil afterDelay:OGJournalSuggestionDelay];
    }
    if (status.state == OGOnegramCoreStateFailed)
        [self setReportSuggested:YES];
}

- (void)stopRecording
{
    OGDiagnosticsActive = false;
}

- (void)suggestReport
{
    [self setReportSuggested:YES];
}

- (BOOL)reportSuggested
{
    return _reportSuggested;
}

- (void)setReportSuggested:(BOOL)suggested
{
    if (_reportSuggested == suggested)
        return;
    _reportSuggested = suggested;
    if (_suggestionChanged != nil)
        _suggestionChanged();
}

- (NSString *)textWithoutServers:(NSString *)text
{
    NSMutableDictionary *replacements = [NSMutableDictionary dictionary];
    NSUInteger index = 0;
    for (NSString *line in [[VLESSSubscriptions shared] allLines])
    {
        ++index;
        VLESSConfig *config = [VLESSConfig configFromURI:line];
        NSString *replacement = [NSString stringWithFormat:@"<server %lu>", (unsigned long)index];
        for (NSString *secret in @[config.name ?: @"", config.host ?: @"", config.sni ?: @"", config.hostHeader ?: @"", config.authority ?: @"", config.path ?: @"", config.serviceName ?: @"", config.uuid ?: @"", config.password ?: @"", config.username ?: @"", config.obfsPassword ?: @"", config.publicKey ?: @"", config.shortID ?: @""])
            if (secret.length > 2 && replacements[secret] == nil)
                replacements[secret] = replacement;
    }
    NSArray *secrets = [[replacements allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *first, NSString *second)
    {
        return [@(second.length) compare:@(first.length)];
    }];
    NSMutableString *result = [text mutableCopy];
    for (NSString *secret in secrets)
        [result replaceOccurrencesOfString:secret withString:replacements[secret] options:NSCaseInsensitiveSearch range:NSMakeRange(0, result.length)];
    return result;
}

- (NSString *)textWithoutSecrets:(NSString *)text
{
    NSString *result = [self textWithoutServers:text];
    result = OGJournalReplace(result, @"\\b(?!https?:)[a-z][a-z0-9+.-]*://\\S+", @"<link>");
    result = OGJournalReplace(result, @"\\bhttps?://(?!api\\.cloudflareclient\\.com|bridges\\.torproject\\.org)\\S+", @"<url>");
    result = OGJournalReplace(result, @"\\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\b", @"<id>");
    result = OGJournalReplace(result, @"[A-Za-z0-9+/_=-]{32,}", @"<key>");
    result = OGJournalReplace(result, @"\\b(?!127\\.|162\\.159\\.|188\\.114\\.|104\\.1[6-9]\\.|8\\.[0-9]+\\.|1\\.[01]\\.[01]\\.1\\b|149\\.154\\.|91\\.108\\.)([0-9]{1,3}\\.[0-9]{1,3})\\.[0-9]{1,3}\\.[0-9]{1,3}\\b", @"$1.x.x");
    return OGJournalReplace(result, @"(?<![0-9a-f:])(?!2606:4700:)([0-9a-f]{1,4}:[0-9a-f]{1,4}):[0-9a-f:]*:[0-9a-f:]+", @"$1:x");
}

- (NSString *)report
{
    __block NSString *journal = nil;
    dispatch_sync(_queue, ^{ journal = [_text copy]; });
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    OGAppStatus status = OGAppStatusCurrent();
    UIDevice *device = [UIDevice currentDevice];
    NSDictionary *info = [OGCoreResourceBundle() infoDictionary];
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss Z";
    NSMutableString *report = [NSMutableString string];
    [report appendFormat:@"Core %@ (%@)\n", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"]];
    [report appendFormat:@"%@, iOS %@\n", OGJournalDeviceModel(), device.systemVersion];
    [report appendFormat:@"%@, region %@\n", [formatter stringFromDate:[NSDate date]], [[NSLocale currentLocale] objectForKey:NSLocaleCountryCode] ?: @"-"];
    [report appendFormat:@"Network: %@\n", OGJournalNetworkName()];
    [report appendFormat:@"Mode: %@, %@, chosen %@\n", OGJournalModeName(status.mode), OGJournalStateName(status.state), OGJournalModeName(core.preferredMode)];
    [report appendFormat:@"Error: %@\n", OGJournalErrorText(core.lastError)];
    [report appendFormat:@"Tunnel: %@\n", [[OGTunnelController sharedController] summary]];
    [report appendFormat:@"System DNS: %@\n", OGJournalSystemResolvers()];
    [report appendFormat:@"Names: %@, own hosts %lu\n", OGJournalNameCheck(), (unsigned long)OGJournalHostCount()];
    OGTraffic traffic = OGTrafficTotal();
    [report appendFormat:@"Traffic: %lld KB in, %lld KB out\n", traffic.incoming / 1024, traffic.outgoing / 1024];
    [report appendFormat:@"Rules: %@\n", [[OGRuleBook sharedBook] summary]];
    [report appendFormat:@"Bypass: %@\n", [[OGBypassGuide sharedGuide] summary]];
    if (OGCoreHasMetrics(status.mode))
        [report appendFormat:@"Attempt: %lu, offline %d\n", (unsigned long)core.connectionMetrics.attempt, core.connectionMetrics.offline ? 1 : 0];
    [report appendFormat:@"Tor: %lu%% %@ via %@, bridges %d, hidden %d, exit %@\n", (unsigned long)core.torProgress, core.torPhase ?: @"-", core.torRoute ?: @"-", (int)[OGTorSettings bridgeMode], [OGTorSettings concealsTor] ? 1 : 0, [OGTorSettings exitCountry] ?: @"-"];
    [report appendFormat:@"Update: %@\n", OGUpdaterSummary()];
    [report appendFormat:@"Servers: %lu\n\n", (unsigned long)[[VLESSSubscriptions shared] allLines].count];
    [report appendString:journal];
    NSString *crash = [self lastCrash];
    if (crash != nil)
        [report appendFormat:@"\nLast crash:\n%@\n", crash];
    return [self textWithoutSecrets:report];
}

@end
