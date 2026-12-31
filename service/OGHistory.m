#import "OGHistory.h"
#import "OGAppStatus.h"
#import "OGTraffic.h"

#import "../shared/OGServiceChannel.h"

static const NSUInteger OGHistoryLimit = 60;
static const NSTimeInterval OGHistoryShortest = 1.0;

@interface OGHistory ()
{
    NSMutableArray *_entries;
    OGOnegramCoreMode _mode;
    NSDate *_startedAt;
    NSTimeInterval _startedUptime;
    OGTraffic _traffic;
}

@end

@implementation OGHistory

+ (OGHistory *)sharedHistory
{
    static OGHistory *history = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        history = [[OGHistory alloc] init];
    });
    return history;
}

- (NSString *)filePath
{
    return [[OGServiceSocketPath() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"history.plist"];
}

- (void)start
{
    NSArray *stored = [NSArray arrayWithContentsOfFile:[self filePath]];
    @synchronized (self)
    {
        _entries = stored == nil ? [NSMutableArray array] : [stored mutableCopy];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(coreDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
}

- (void)coreDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self followStatus:OGAppStatusCurrent()]; });
}

- (void)followStatus:(OGAppStatus)status
{
    BOOL connected = status.state == OGOnegramCoreStateConnected;
    if (_startedAt != nil && (!connected || status.mode != _mode))
        [self closeWithReason:status.mode == OGOnegramCoreModeNone ? @"stopped" : status.mode != _mode ? @"switched" : @"lost" error:[OGOnegramCore sharedCore].lastError.localizedDescription];
    if (!connected || _startedAt != nil)
        return;
    _mode = status.mode;
    _startedAt = [NSDate date];
    _startedUptime = [NSProcessInfo processInfo].systemUptime;
    _traffic = OGTrafficTotal();
}

- (void)closeWithReason:(NSString *)reason error:(NSString *)error
{
    NSTimeInterval duration = [NSProcessInfo processInfo].systemUptime - _startedUptime;
    OGTraffic traffic = OGTrafficTotal();
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[OGHistoryModeKey] = @(_mode);
    entry[OGHistoryStartKey] = _startedAt;
    entry[OGHistoryDurationKey] = @(duration);
    entry[OGHistoryIncomingKey] = @(traffic.incoming - _traffic.incoming);
    entry[OGHistoryOutgoingKey] = @(traffic.outgoing - _traffic.outgoing);
    entry[OGHistoryReasonKey] = reason;
    if (error.length != 0 && [reason isEqualToString:@"lost"])
        entry[OGHistoryErrorKey] = error;
    _startedAt = nil;
    if (duration < OGHistoryShortest)
        return;
    NSArray *entries;
    @synchronized (self)
    {
        [_entries insertObject:entry atIndex:0];
        while (_entries.count > OGHistoryLimit)
            [_entries removeLastObject];
        entries = [_entries copy];
    }
    if (![entries writeToFile:[self filePath] atomically:YES])
        NSLog(@"Connection history was not saved");
}

- (void)finish
{
    if (_startedAt != nil)
        [self closeWithReason:@"service" error:nil];
}

- (NSArray *)entries
{
    @synchronized (self)
    {
        return [_entries copy] ?: @[];
    }
}

@end
