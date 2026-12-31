#import "OGHistorySheet.h"
#import "OGAppStatus.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGServiceChannel.h"

@interface OGHistorySheet ()
{
    NSArray *_records;
    BOOL _loaded;
}

@end

static NSString *OGHistoryDurationText(NSTimeInterval duration)
{
    long seconds = (long)duration;
    if (seconds < 3600)
        return [NSString stringWithFormat:@"%ld:%02ld", seconds / 60, seconds % 60];
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld", seconds / 3600, seconds / 60 % 60, seconds % 60];
}

@implementation OGHistorySheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"History.Title");
        __unsafe_unretained OGHistorySheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
        {
            NSArray *records = [[OGCoreClient sharedClient] history];
            dispatch_async(dispatch_get_main_queue(), ^
            {
                self->_records = records;
                self->_loaded = YES;
                [self reload];
            });
        });
    }
    return self;
}

- (OGListRow *)rowForRecord:(NSDictionary *)record
{
    OGListRow *row = [OGListRow rowWithTitle:OGAppModeTitle([record[OGHistoryModeKey] integerValue]) action:nil];
    NSString *date = [NSDateFormatter localizedStringFromDate:record[OGHistoryStartKey] dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
    NSString *traffic = [NSString stringWithFormat:@"↓ %@  ↑ %@", OGTrafficText([record[OGHistoryIncomingKey] longLongValue]), OGTrafficText([record[OGHistoryOutgoingKey] longLongValue])];
    NSString *reason = OGLocalized([@"History." stringByAppendingString:record[OGHistoryReasonKey]]);
    NSString *error = record[OGHistoryErrorKey];
    row.value = OGHistoryDurationText([record[OGHistoryDurationKey] doubleValue]);
    row.detail = [NSString stringWithFormat:@"%@\n%@\n%@", date, traffic, error == nil ? reason : [NSString stringWithFormat:@"%@: %@", reason, OGReasonText(error)]];
    row.wrapsDetail = YES;
    return row;
}

- (NSArray *)buildSections
{
    if (!_loaded)
        return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Common.Loading") rows:@[]]];
    if (_records.count == 0)
        return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(_records == nil ? @"Error.Service" : @"History.Empty") rows:@[]]];
    NSMutableArray *rows = [NSMutableArray array];
    NSTimeInterval total = 0.0;
    long long incoming = 0, outgoing = 0;
    for (NSDictionary *record in _records)
    {
        [rows addObject:[self rowForRecord:record]];
        total += [record[OGHistoryDurationKey] doubleValue];
        incoming += [record[OGHistoryIncomingKey] longLongValue];
        outgoing += [record[OGHistoryOutgoingKey] longLongValue];
    }
    NSString *summary = [NSString stringWithFormat:OGLocalized(@"History.Summary"), (int)_records.count, OGHistoryDurationText(total), OGTrafficText(incoming), OGTrafficText(outgoing)];
    return @[[OGListSection sectionWithHeader:nil footer:summary rows:@[]], [OGListSection sectionWithHeader:nil footer:nil rows:rows]];
}

@end
