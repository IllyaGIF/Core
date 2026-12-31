#import "OGConnectionLog.h"
#import "OGFlowMeter.h"
#import "OGProgramFinder.h"
#import "OGRuleBook.h"

#import "../shared/OGServiceChannel.h"
#import "OGOnegramCore.h"

static const NSTimeInterval OGLogLookupDelay = 0.15;
static const NSTimeInterval OGLogLookupInterval = 1.0;
static const NSTimeInterval OGLogCountInterval = 20.0;
static const NSTimeInterval OGLogSaveInterval = 300.0;
static const NSUInteger OGLogShownLimit = 250;
static const NSUInteger OGLogDayLimit = 31;
static NSString *const OGLogUnknownProgram = @"-";

@interface OGConnectionLog ()
{
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    BOOL _lookupPlanned;
    NSTimeInterval _lookedUpAt;
    NSTimeInterval _savedAt;
    NSMutableDictionary *_programs;
    NSMutableDictionary *_counted;
    NSMutableDictionary *_days;
    BOOL _changed;
}

@end

static NSTimeInterval OGLogUptime(void)
{
    return [NSProcessInfo processInfo].systemUptime;
}

@implementation OGConnectionLog

+ (OGConnectionLog *)sharedLog
{
    static OGConnectionLog *log = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        log = [[OGConnectionLog alloc] init];
    });
    return log;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.connections", DISPATCH_QUEUE_SERIAL);
        _programs = [NSMutableDictionary dictionary];
        _counted = [NSMutableDictionary dictionary];
        _days = [NSMutableDictionary dictionary];
        _savedAt = OGLogUptime();
    }
    return self;
}

- (NSString *)filePath
{
    return [[OGServiceSocketPath() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"usage.plist"];
}

static void OGLogConnectionOpened(void)
{
    [[OGConnectionLog sharedLog] planLookup];
}

- (void)start
{
    dispatch_sync(_queue, ^{ [self loadDays]; });
    OGFlowMeterSetOpened(OGLogConnectionOpened);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(coreDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
    [self coreDidChange];
}

- (void)loadDays
{
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfFile:[self filePath]];
    for (NSString *day in stored)
    {
        if ([stored[day] isKindOfClass:[NSDictionary class]])
            _days[day] = [stored[day] mutableCopy];
    }
}

- (void)coreDidChange
{
    BOOL needed = [OGOnegramCore sharedCore].mode != OGOnegramCoreModeNone;
    dispatch_async(_queue, ^
    {
        if (needed == (self->_timer != NULL))
            return;
        if (!needed)
        {
            dispatch_source_cancel(self->_timer);
#if !OS_OBJECT_USE_OBJC
            dispatch_release(self->_timer);
#endif
            self->_timer = NULL;
            [self count];
            [self save];
            return;
        }
        self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
        dispatch_source_set_timer(self->_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGLogCountInterval * NSEC_PER_SEC)), (uint64_t)(OGLogCountInterval * NSEC_PER_SEC), 5 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(self->_timer, ^{ [self count]; });
        dispatch_resume(self->_timer);
    });
}

- (void)planLookup
{
    dispatch_async(_queue, ^
    {
        if (self->_lookupPlanned)
            return;
        self->_lookupPlanned = YES;
        NSTimeInterval delay = MAX(OGLogLookupDelay, self->_lookedUpAt + OGLogLookupInterval - OGLogUptime());
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), self->_queue, ^{ [self lookUpPrograms]; });
    });
}

- (NSData *)records
{
    NSMutableData *records = [NSMutableData dataWithLength:OGFlowMeterCapacity * sizeof(OGFlowRecord)];
    [records setLength:OGFlowMeterCopy(records.mutableBytes, OGFlowMeterCapacity) * sizeof(OGFlowRecord)];
    return records;
}

- (void)lookUpPrograms
{
    @autoreleasepool
    {
        _lookupPlanned = NO;
        _lookedUpAt = OGLogUptime();
        NSData *data = [self records];
        const OGFlowRecord *records = data.bytes;
        size_t count = data.length / sizeof(*records);
        NSDictionary *programs = nil;
        for (size_t index = 0; index < count; index++)
        {
            NSNumber *identifier = @(records[index].identifier);
            if (records[index].shared || records[index].protocol == 0 || _programs[identifier] != nil)
                continue;
            if (programs == nil)
                programs = [[OGProgramFinder sharedFinder] programsAtPorts];
            _programs[identifier] = programs[@((uint32_t)records[index].protocol << 16 | records[index].localPort)] ?: OGLogUnknownProgram;
        }
        [self countRecords:records count:count];
    }
}

- (NSString *)programOfRecord:(const OGFlowRecord *)record
{
    return record->shared ? OGConnectionSharedProgram : _programs[@(record->identifier)] ?: OGLogUnknownProgram;
}

- (NSString *)today
{
    NSDateComponents *day = [[NSCalendar currentCalendar] components:NSYearCalendarUnit | NSMonthCalendarUnit | NSDayCalendarUnit fromDate:[NSDate date]];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)day.year, (long)day.month, (long)day.day];
}

- (void)addIncoming:(int64_t)incoming outgoing:(int64_t)outgoing program:(NSString *)program day:(NSString *)day
{
    NSMutableDictionary *programs = _days[day];
    if (programs == nil)
    {
        programs = [NSMutableDictionary dictionary];
        _days[day] = programs;
        NSArray *days = [[_days allKeys] sortedArrayUsingSelector:@selector(compare:)];
        for (NSUInteger index = 0; index + OGLogDayLimit < days.count; index++)
            [_days removeObjectForKey:days[index]];
    }
    NSArray *known = programs[program];
    programs[program] = @[@([known[0] longLongValue] + incoming), @([known[1] longLongValue] + outgoing)];
    _changed = YES;
}

- (void)countRecords:(const OGFlowRecord *)records count:(size_t)count
{
    NSString *day = [self today];
    NSMutableDictionary *counted = [NSMutableDictionary dictionaryWithCapacity:count];
    NSMutableDictionary *programs = [NSMutableDictionary dictionaryWithCapacity:count];
    for (size_t index = 0; index < count; index++)
    {
        const OGFlowRecord *record = &records[index];
        NSNumber *identifier = @(record->identifier);
        NSArray *known = _counted[identifier];
        int64_t incoming = record->incoming - [known[0] longLongValue];
        int64_t outgoing = record->outgoing - [known[1] longLongValue];
        if (incoming > 0 || outgoing > 0)
            [self addIncoming:incoming outgoing:outgoing program:[self programOfRecord:record] day:day];
        counted[identifier] = @[@(record->incoming), @(record->outgoing)];
        if (_programs[identifier] != nil)
            programs[identifier] = _programs[identifier];
    }
    _counted = counted;
    _programs = programs;
}

- (void)count
{
    @autoreleasepool
    {
        NSData *data = [self records];
        [self countRecords:data.bytes count:data.length / sizeof(OGFlowRecord)];
        if (OGLogUptime() - _savedAt >= OGLogSaveInterval)
            [self save];
    }
}

- (void)save
{
    _savedAt = OGLogUptime();
    if (_changed && ![_days writeToFile:[self filePath] atomically:YES])
        NSLog(@"Traffic of programs was not saved");
    _changed = NO;
}

- (void)finish
{
    dispatch_sync(_queue, ^
    {
        [self count];
        [self save];
    });
}

static NSString *OGLogRouteName(uint8_t route)
{
    if (route == OGFlowRouteBlock)
        return OGConnectionRouteBlock;
    return route == OGFlowRouteDirect || route == OGFlowRouteDirectByName ? OGConnectionRouteDirect : OGConnectionRouteTunnel;
}

- (NSArray *)connections
{
    __block NSArray *connections = nil;
    dispatch_sync(_queue, ^
    {
        NSData *data = [self records];
        const OGFlowRecord *records = data.bytes;
        NSMutableArray *found = [NSMutableArray array];
        for (size_t index = 0; index < data.length / sizeof(*records); index++)
        {
            const OGFlowRecord *record = &records[index];
            char address[OGAddressTextCapacity];
            OGAddressWrite(record->address, address);
            [found addObject:@{
                OGConnectionIdentifierKey: @(record->identifier), OGConnectionProgramKey: [self programOfRecord:record],
                OGConnectionNameKey: [NSString stringWithUTF8String:record->name] ?: @"", OGConnectionAddressKey: record->port == 0 ? @"" : [NSString stringWithUTF8String:address],
                OGConnectionPortKey: @(record->port), OGConnectionProtocolKey: record->protocol == 17 ? @"UDP" : record->protocol == 0 ? @"DNS" : @"TCP",
                OGConnectionRouteKey: OGLogRouteName(record->route), OGConnectionIncomingKey: @(record->incoming), OGConnectionOutgoingKey: @(record->outgoing),
                OGConnectionAgeKey: @(record->startedAt), OGConnectionQuietKey: @(record->usedAt), OGConnectionClosedKey: @(record->closed)}];
        }
        [found sortUsingComparator:^NSComparisonResult(NSDictionary *first, NSDictionary *second)
        {
            NSComparisonResult order = [first[OGConnectionClosedKey] compare:second[OGConnectionClosedKey]];
            return order != NSOrderedSame ? order : [first[OGConnectionQuietKey] compare:second[OGConnectionQuietKey]];
        }];
        connections = [found subarrayWithRange:NSMakeRange(0, MIN(found.count, OGLogShownLimit))];
    });
    return connections;
}

- (NSDictionary *)usage
{
    __block NSDictionary *usage = nil;
    dispatch_sync(_queue, ^
    {
        [self count];
        NSMutableDictionary *month = [NSMutableDictionary dictionary];
        for (NSString *day in self->_days)
        {
            NSDictionary *programs = self->_days[day];
            for (NSString *program in programs)
            {
                NSArray *known = month[program], *added = programs[program];
                month[program] = @[@([known[0] longLongValue] + [added[0] longLongValue]), @([known[1] longLongValue] + [added[1] longLongValue])];
            }
        }
        usage = @{OGUsageDayKey: [self->_days[[self today]] copy] ?: @{}, OGUsageMonthKey: month};
    });
    return usage;
}

- (void)clearUsage
{
    dispatch_sync(_queue, ^
    {
        [self count];
        [self->_days removeAllObjects];
        self->_changed = YES;
        [self save];
    });
}

@end
