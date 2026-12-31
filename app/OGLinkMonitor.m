#import "OGLinkMonitor.h"
#import "OGAppStatus.h"

#import "../client/OGCoreClient.h"

static const NSTimeInterval OGLinkMeasureInterval = 5.0;
static const NSTimeInterval OGLinkSpeedInterval = 12.0;
static const NSTimeInterval OGLinkCalmSpeedInterval = 60.0;
static const NSUInteger OGLinkFrequentSpeedCount = 5;

@interface OGLinkMonitor ()
{
    NSTimer *_timer;
    dispatch_queue_t _queue;
    OGAppStatus _status;
    NSUInteger _generation;
    BOOL _measuring;
    NSTimeInterval _measuredAt;
    BOOL _measuringSpeed;
    NSTimeInterval _speedMeasuredAt;
    NSUInteger _speedAttempts;
    NSUInteger _speedCount;
    double _speedTotal;
}

@end

@implementation OGLinkMonitor

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.link", NULL);
        _status = OGAppStatusCurrent();
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(coreDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
        [self resetConnection];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate];
}

- (void)coreDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        OGAppStatus status = OGAppStatusCurrent();
        if (OGAppStatusEqual(status, self->_status))
            return;
        self->_status = status;
        [self resetConnection];
        [self tick];
    });
}

- (void)resetConnection
{
    _generation++;
    _measuring = NO;
    _measuredAt = 0.0;
    _latency = 0;
    _quality = OGLinkQualityChecking;
    _measuringSpeed = NO;
    _speedMeasuredAt = 0.0;
    _speedAttempts = 0;
    _speedCount = 0;
    _speedTotal = 0.0;
}

- (void)start
{
    if (_timer != nil)
        return;
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [self tick];
}

- (void)stop
{
    [_timer invalidate];
    _timer = nil;
}

- (BOOL)needsSpeedAt:(NSTimeInterval)now
{
    NSTimeInterval interval = _speedAttempts < OGLinkFrequentSpeedCount ? OGLinkSpeedInterval : OGLinkCalmSpeedInterval;
    return _speedAttempts == 0 || now - _speedMeasuredAt >= interval;
}

- (void)tick
{
    if (_timer == nil)
        return;
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    if (_status.state == OGOnegramCoreStateConnected && !_measuring && !_measuringSpeed)
    {
        if (_measuredAt == 0.0 || now - _measuredAt >= OGLinkMeasureInterval)
            [self measure];
        else if ([self needsSpeedAt:now])
            [self measureSpeed];
    }
    if (_updated != nil)
        _updated();
}

- (void)measureSpeed
{
    _measuringSpeed = YES;
    _speedAttempts++;
    NSUInteger generation = _generation;
    dispatch_async(_queue, ^
    {
        double speed = [[OGCoreClient sharedClient] measureSpeed];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            if (generation != self->_generation)
                return;
            self->_measuringSpeed = NO;
            self->_speedMeasuredAt = [NSProcessInfo processInfo].systemUptime;
            if (speed > 0.0)
            {
                self->_speedTotal += speed;
                self->_speedCount++;
            }
            if (self->_updated != nil)
                self->_updated();
        });
    });
}

- (void)measure
{
    _measuring = YES;
    NSUInteger generation = _generation;
    dispatch_async(_queue, ^
    {
        NSInteger latency = [[OGCoreClient sharedClient] measureLatency];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            if (generation != self->_generation)
                return;
            self->_measuring = NO;
            self->_measuredAt = [NSProcessInfo processInfo].systemUptime;
            self->_latency = latency;
            self->_quality = latency < 0 ? OGLinkQualityNoResponse : latency < 250 ? OGLinkQualityGood : latency < 700 ? OGLinkQualityFair : OGLinkQualityPoor;
            if (self->_updated != nil)
                self->_updated();
        });
    });
}

- (NSString *)speedText
{
    double current = _measuringSpeed ? [OGCoreClient sharedClient].testedSpeed : 0.0;
    NSUInteger count = _speedCount + (current > 0.0 ? 1 : 0);
    if (count == 0)
        return NSLocalizedString(_measuringSpeed || _speedAttempts == 0 ? @"Speed.Measuring" : @"Speed.Unknown", nil);
    double average = (_speedTotal + current) / (double)count;
    return [NSString stringWithFormat:NSLocalizedString(@"Speed.Average", nil), average * 8.0 / 1000000.0];
}

- (NSString *)durationText
{
    NSTimeInterval connectedAt = [OGCoreClient sharedClient].connectedAt;
    if (connectedAt == 0.0)
        return nil;
    int seconds = (int)([NSProcessInfo processInfo].systemUptime - connectedAt);
    if (seconds >= 3600)
        return [NSString stringWithFormat:@"%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60];
    return [NSString stringWithFormat:@"%d:%02d", seconds / 60, seconds % 60];
}

@end
