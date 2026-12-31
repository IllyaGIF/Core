#import "OGUsageSheet.h"
#import "OGProgramList.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGServiceChannel.h"

@interface OGUsageSheet ()
{
    NSDictionary *_usage;
    NSDictionary *_programs;
    BOOL _loaded;
}

@end

@implementation OGUsageSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"Usage.Title");
        __unsafe_unretained OGUsageSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        [OGProgramList loadIndex:^(NSDictionary *programs)
        {
            self->_programs = programs;
            [self reload];
        }];
        [self load];
    }
    return self;
}

- (void)load
{
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSDictionary *usage = [[OGCoreClient sharedClient] usage];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            self->_usage = usage;
            self->_loaded = YES;
            [self reload];
        });
    });
}

- (NSString *)titleOfProgram:(NSString *)identifier
{
    if ([identifier isEqualToString:OGConnectionSharedProgram])
        return OGLocalized(@"Sharing.Title");
    if ([identifier isEqualToString:@"-"])
        return OGLocalized(@"Connections.UnknownProgram");
    return [(OGProgram *)_programs[identifier] title] ?: identifier;
}

static long long OGUsageTotal(NSArray *traffic)
{
    return [traffic[0] longLongValue] + [traffic[1] longLongValue];
}

- (OGListSection *)sectionForPrograms:(NSDictionary *)usage header:(NSString *)header
{
    NSArray *identifiers = [[usage allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *first, NSString *second)
    {
        long long left = OGUsageTotal(usage[first]), right = OGUsageTotal(usage[second]);
        return left > right ? NSOrderedAscending : left < right ? NSOrderedDescending : [first compare:second];
    }];
    NSMutableArray *rows = [NSMutableArray array];
    long long incoming = 0, outgoing = 0;
    long long largest = identifiers.count == 0 ? 0 : OGUsageTotal(usage[identifiers[0]]);
    for (NSString *identifier in identifiers)
    {
        NSArray *traffic = usage[identifier];
        OGListRow *row = [OGListRow rowWithTitle:[self titleOfProgram:identifier] action:nil];
        row.image = [(OGProgram *)_programs[identifier] icon];
        row.value = OGTrafficText(OGUsageTotal(traffic));
        row.detail = [NSString stringWithFormat:@"↓ %@  ↑ %@", OGTrafficText([traffic[0] longLongValue]), OGTrafficText([traffic[1] longLongValue])];
        row.progress = largest == 0 ? nil : @((double)OGUsageTotal(traffic) / (double)largest);
        row.comparesProgress = YES;
        [rows addObject:row];
        incoming += [traffic[0] longLongValue];
        outgoing += [traffic[1] longLongValue];
    }
    NSString *footer = rows.count == 0 ? OGLocalized(@"Usage.Empty") : [NSString stringWithFormat:OGLocalized(@"Usage.Total"), OGTrafficText(incoming), OGTrafficText(outgoing)];
    return [OGListSection sectionWithHeader:header footer:footer rows:rows];
}

- (NSArray *)buildSections
{
    if (!_loaded || _usage == nil)
        return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(_loaded ? @"Error.Service" : @"Common.Loading") rows:@[]]];
    NSMutableArray *sections = [NSMutableArray arrayWithObjects:[self sectionForPrograms:_usage[OGUsageDayKey] header:OGLocalized(@"Usage.Day")], [self sectionForPrograms:_usage[OGUsageMonthKey] header:OGLocalized(@"Usage.Month")], nil];
    if ([_usage[OGUsageMonthKey] count] != 0)
    {
        OGListRow *clear = [OGListRow rowWithIcon:OGIconTrash title:OGLocalized(@"Usage.Clear") action:^
        {
            [OGListSheet confirmDeletionOf:OGLocalized(@"Usage.Title") message:nil action:^
            {
                [[OGCoreClient sharedClient] clearUsage];
                [self load];
            }];
        }];
        clear.image = OGIconImage(OGIconTrash, OGBadColor());
        clear.destructive = YES;
        [sections addObject:[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Usage.Info") rows:@[clear]]];
    }
    return sections;
}

@end
