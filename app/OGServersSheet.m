#import "OGServersSheet.h"
#import "OGLinkOpener.h"
#import "../shared/OGRoutingProfile.h"
#import "../shared/OGRules.h"
#import "OGFileImport.h"
#import "OGScanSheet.h"
#import "OGServerMarks.h"
#import "OGServerText.h"
#import "VLESSChain.h"
#import "OGTextSheet.h"
#import "OGToast.h"

#import "AWGBundle.h"
#import "AWGPremium.h"
#import "OGOnegramCore.h"
#import "OGPublicServers.h"
#import "../client/OGCoreClient.h"
#import "VLESSCertificateTrust.h"
#import "VLESSConfig.h"
#import "VLESSCountry.h"
#import "VLESSLatency.h"
#import "VLESSSubscriptions.h"
#import "OGPlatformQRCode.h"
#import "OGPlatformVersion.h"

static const NSTimeInterval OGServersRefreshInterval = 60.0;
static const NSUInteger OGServersSearchCount = 8;
static const NSInteger OGServersFullScreenVersion = 8;

@interface OGServersSheet () <UIImagePickerControllerDelegate, UINavigationControllerDelegate, UIPopoverControllerDelegate>
{
    NSArray *_serverRows;
    NSTimer *_timer;
    UIImagePickerController *_picker;
    UIPopoverController *_popover;
    NSString *_publicDetail;
    BOOL _acceptsCleartext;
}

@end

static NSString *OGHost(NSString *address)
{
    NSURL *url = [NSURL URLWithString:address];
    return url.host;
}

static NSString *OGTrimmed(NSString *text)
{
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *OGBytesText(long long bytes)
{
    double megabytes = (double)bytes / 1048576.0;
    if (megabytes < 1024.0)
        return [NSString stringWithFormat:@"%.1f %@", megabytes, OGLocalized(@"VLESS.MB")];
    return [NSString stringWithFormat:@"%.2f %@", megabytes / 1024.0, OGLocalized(@"VLESS.GB")];
}

static NSString *OGDateText(NSDate *date)
{
    return [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
}

@implementation OGServersSheet

+ (NSString *)selectedServerTitle
{
    VLESSSubscriptions *store = [VLESSSubscriptions shared];
    if ([OGPublicServers enabled])
        return OGLocalized(@"Public.Short");
    if ([store allLines].count == 0)
        return OGLocalized(@"OnegramCore.Sheet.NoServers");
    NSString *line = store.selectedLine;
    if (line == nil)
        return OGLocalized(@"OnegramCore.VLESSAutomatic");
    NSString *own = [OGServerMarks nameForLine:line];
    if (own != nil)
        return own;
    VLESSConfig *config = [VLESSConfig configFromURI:line];
    return config.name.length != 0 ? VLESSTitleWithoutFlag(config.name, NULL) : config.host;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"VLESS.Title");
        [self addHeaderButton:OGMakeIconButton(OGIconPlus, OGLocalized(@"VLESS.AddServers"), self, @selector(presentAdding))];
        __unsafe_unretained OGServersSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        self.scrolled = ^
        {
            [sheet testServers];
        };
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(storeDidChange) name:VLESSSubscriptionsDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(storeDidChange) name:VLESSSubscriptionsInfoDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(coreDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(latencyDidChange) name:VLESSLatencyDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)present
{
    [super present];
    _timer = [NSTimer scheduledTimerWithTimeInterval:OGServersRefreshInterval target:self selector:@selector(refresh) userInfo:nil repeats:YES];
    [self refresh];
}

- (void)dismissWithCompletion:(void (^)(void))completion
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [_timer invalidate];
    _timer = nil;
    [super dismissWithCompletion:completion];
}

- (void)refresh
{
    [[VLESSSubscriptions shared] refreshIfStale];
    [self testServers];
}

- (void)storeDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        [self reload];
        [self testServers];
    });
}

- (void)latencyDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        for (OGListRow *row in _serverRows)
            [self applyLatencyToRow:row];
        for (OGListRow *row in self.visibleRows)
            [self refreshRow:row];
    });
}

- (void)testServers
{
    NSMutableArray *checked = [NSMutableArray array];
    for (OGListRow *row in self.visibleRows)
    {
        if (row.identifier != nil)
            [checked addObject:row.identifier];
    }
    NSString *selected = [VLESSSubscriptions shared].selectedLine;
    if (selected != nil && ![checked containsObject:selected])
        [checked addObject:selected];
    NSMutableArray *lines = [NSMutableArray arrayWithArray:checked];
    for (OGListRow *row in _serverRows)
    {
        if (row.identifier != nil && ![lines containsObject:row.identifier])
            [lines addObject:row.identifier];
    }
    [[VLESSLatency shared] updateLines:lines checkedLines:checked];
}

- (NSString *)titleForLine:(NSString *)line config:(VLESSConfig *)config code:(NSString **)code
{
    NSString *name = config.name.length != 0 ? VLESSTitleWithoutFlag(config.name, code) : nil;
    NSString *own = [OGServerMarks nameForLine:line];
    return own ?: (name.length != 0 ? name : config.host.length != 0 ? config.host : line);
}

- (BOOL)row:(OGListRow *)row matches:(NSString *)search
{
    return search.length == 0 || [row.title rangeOfString:search options:NSCaseInsensitiveSearch].location != NSNotFound || [row.detail rangeOfString:search options:NSCaseInsensitiveSearch].location != NSNotFound;
}

- (NSArray *)sortedRows:(NSArray *)rows
{
    OGServerOrder order = [OGServerMarks order];
    if (order == OGServerOrderStored)
        return rows;
    if (order == OGServerOrderName)
        return [rows sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(OGListRow *first, OGListRow *second) { return [first.title localizedStandardCompare:second.title]; }];
    VLESSLatency *latency = [VLESSLatency shared];
    int (^cost)(OGListRow *) = ^int(OGListRow *row)
    {
        NSNumber *value = row.identifier == nil ? nil : [latency latencyForLine:row.identifier];
        return row.identifier == nil ? INT_MAX : value == nil ? INT_MAX - 2 : [value intValue] < 0 ? INT_MAX - 1 : [value intValue];
    };
    return [rows sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(OGListRow *first, OGListRow *second)
    {
        int left = cost(first), right = cost(second);
        return left < right ? NSOrderedAscending : left > right ? NSOrderedDescending : NSOrderedSame;
    }];
}

- (NSArray *)rowsForLines:(NSArray *)lines selected:(NSString *)selected manual:(BOOL)manual excluded:(NSSet *)excluded
{
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *line in lines)
    {
        if ([excluded containsObject:line])
            continue;
        OGListRow *row = [self rowForLine:line selected:selected manual:manual];
        if ([self row:row matches:self.searchText])
            [rows addObject:row];
    }
    return [self sortedRows:rows];
}

- (OGListRow *)orderRow
{
    NSArray *titles = @[@"Order.Stored", @"Order.Latency", @"Order.Name"];
    OGListRow *row = [OGListRow rowWithTitle:OGLocalized(@"Order.Title") action:^
    {
        NSMutableArray *rows = [NSMutableArray array];
        for (NSUInteger index = 0; index < titles.count; index++)
        {
            OGListRow *choice = [OGListRow rowWithTitle:OGLocalized(titles[index]) action:^
            {
                [OGServerMarks setOrder:(OGServerOrder)index];
                [self reload];
            }];
            choice.checked = [OGServerMarks order] == (OGServerOrder)index;
            [rows addObject:choice];
        }
        [[OGListSheet promptWithTitle:OGLocalized(@"Order.Title") message:nil rows:rows] present];
    }];
    row.value = OGLocalized(titles[MIN((NSUInteger)[OGServerMarks order], titles.count - 1)]);
    row.opensMore = YES;
    return row;
}

- (void)addServers:(NSArray *)rows header:(NSString *)header card:(OGListRow *)card toSections:(NSMutableArray *)sections servers:(NSMutableArray *)servers
{
    if (rows.count == 0 && (card == nil || self.searchText.length != 0))
        return;
    [servers addObjectsFromArray:rows];
    NSArray *shown = card == nil ? rows : [@[card] arrayByAddingObjectsFromArray:rows];
    [sections addObject:[OGListSection sectionWithHeader:header footer:nil rows:shown]];
}

- (NSArray *)buildSections
{
    VLESSSubscriptions *store = [VLESSSubscriptions shared];
    BOOL public = [OGPublicServers enabled];
    BOOL searching = self.searchText.length != 0;
    NSString *selected = public ? nil : store.selectedLine;
    NSArray *manual = [store manualLines];
    NSArray *all = [store allLines];
    NSDictionary *premium = [store premium];
    NSString *premiumLine = premium[@"line"];
    NSMutableArray *servers = [NSMutableArray array];
    NSMutableArray *sections = [NSMutableArray array];
    self.searchHint = all.count > OGServersSearchCount || searching ? OGLocalized(@"Servers.Search") : nil;
    if (!searching)
    {
        OGListRow *shared = [OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"Public.Title") action:^{ [self selectPublicServers]; }];
        shared.wrapsDetail = YES;
        shared.detail = [self publicServersDetail];
        _publicDetail = shared.detail;
        shared.checked = public;
        [sections addObject:[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Public.Info") rows:@[shared]]];
        OGListRow *automatic = [OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"OnegramCore.VLESSAutomatic") action:^{ [self selectLine:nil]; }];
        automatic.detail = OGLocalized(@"Servers.AutomaticInfo");
        automatic.checked = !public && selected == nil;
        if (all.count != 0)
            [sections addObject:[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Servers.HoldInfo") rows:all.count > 1 ? @[automatic, [self orderRow]] : @[automatic]]];
    }
    NSMutableArray *favorites = [NSMutableArray array];
    for (NSString *line in all)
    {
        if ([OGServerMarks isFavorite:line])
            [favorites addObject:line];
    }
    NSSet *manualSet = [NSSet setWithArray:manual];
    NSMutableSet *shown = [NSMutableSet setWithArray:favorites];
    NSMutableArray *favoriteRows = [NSMutableArray array];
    for (NSString *line in favorites)
        [favoriteRows addObjectsFromArray:[self rowsForLines:@[line] selected:selected manual:[manualSet containsObject:line] excluded:nil]];
    [self addServers:[self sortedRows:favoriteRows] header:OGLocalized(@"Servers.Favorites") card:nil toSections:sections servers:servers];
    [self addServers:[self rowsForLines:manual selected:selected manual:YES excluded:shown] header:OGLocalized(@"VLESS.MyServers") card:nil toSections:sections servers:servers];
    [shown addObjectsFromArray:manual];
    if (premiumLine != nil)
        [self addServers:[self rowsForLines:@[premiumLine] selected:selected manual:NO excluded:shown] header:nil card:[self cardForPremium:premium] toSections:sections servers:servers];
    for (NSDictionary *subscription in [store subscriptions])
    {
        BOOL collapsed = !searching && [OGServerMarks isCollapsed:subscription[@"url"]];
        NSArray *rows = collapsed ? @[] : [self rowsForLines:subscription[@"lines"] selected:selected manual:NO excluded:shown];
        [self addServers:rows header:nil card:[self cardForSubscription:subscription] toSections:sections servers:servers];
    }
    if (all.count == 0)
        [sections addObject:[OGListSection sectionWithHeader:nil footer:OGLocalized(@"VLESS.NoServers") rows:@[[OGListRow rowWithIcon:OGIconPlus title:OGLocalized(@"VLESS.AddServers") action:^{ [self presentAdding]; }]]]];
    else if (searching && servers.count == 0)
        [sections addObject:[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Servers.NotFound") rows:@[]]];
    _serverRows = servers;
    return sections;
}

- (OGListRow *)rowForLine:(NSString *)line selected:(NSString *)selected manual:(BOOL)manual
{
    VLESSConfig *config = [VLESSConfig configFromURI:line];
    NSString *reason = config == nil ? OGLocalized(@"VLESS.InvalidServer") : [config unsupportedReason];
    NSString *code = nil;
    NSString *title = [self titleForLine:line config:config code:&code];
    OGListRow *row = [OGListRow rowWithTitle:title action:^
    {
        if (reason != nil)
            [OGToast showText:OGReasonText(reason)];
        else
            [self selectLine:line];
    }];
    row.held = ^{ [self presentServer:line title:title manual:manual]; };
    row.image = OGFlagImage(code ?: VLESSCountryCodeForName(title));
    row.detail = OGReasonText(reason) ?: [config tags];
    row.detailColor = reason == nil ? nil : OGBadColor();
    row.detailBase = row.detail;
    row.checked = [line isEqualToString:selected];
    if (reason == nil)
        row.identifier = line;
    if (manual)
        row.removed = ^{ [self removeManualLine:line title:title]; };
    [self applyLatencyToRow:row];
    return row;
}

- (void)applyLatencyToRow:(OGListRow *)row
{
    if (row.identifier == nil)
        return;
    VLESSLatency *latency = [VLESSLatency shared];
    NSNumber *value = [latency latencyForLine:row.identifier];
    NSString *failure = OGReasonText([latency failureForLine:row.identifier]);
    NSNumber *response = [latency responseForLine:row.identifier];
    NSString *detail = row.detailBase;
    if (response != nil)
    {
        NSString *text = [NSString stringWithFormat:OGLocalized(@"Servers.Response"), [response intValue]];
        detail = detail.length == 0 ? text : [NSString stringWithFormat:@"%@ · %@", text, detail];
    }
    row.detail = failure ?: detail;
    row.detailColor = failure == nil ? nil : OGBadColor();
    if (value == nil)
    {
        row.value = [latency isTestingLine:row.identifier] ? @"…" : nil;
        row.valueColor = nil;
    }
    else if ([value intValue] < 0)
    {
        row.value = OGLocalized(@"VLESS.LatencyNone");
        row.valueColor = OGBadColor();
    }
    else
    {
        int milliseconds = [value intValue];
        row.value = [NSString stringWithFormat:OGLocalized(@"VLESS.LatencyFormat"), milliseconds];
        row.valueColor = milliseconds < 300 ? OGGoodColor() : milliseconds < 800 ? OGFairColor() : OGBadColor();
    }
}

- (void)applyExpiry:(long long)expire toRow:(OGListRow *)row
{
    if (expire > 100000000000LL)
        expire /= 1000;
    if (expire <= 0)
        return;
    NSTimeInterval left = (NSTimeInterval)expire - [[NSDate date] timeIntervalSince1970];
    int days = (int)ceil(left / 86400.0);
    row.value = left <= 0.0 ? OGLocalized(@"VLESS.Expired") : [NSString stringWithFormat:OGLocalized(@"VLESS.DaysLeft"), days];
    row.valueColor = days <= 3 ? OGBadColor() : nil;
}

- (OGListRow *)cardForPremium:(NSDictionary *)premium
{
    OGListRow *row = [OGListRow rowWithTitle:OGLocalized(@"VLESS.PremiumTitle") action:^{ [self presentPremium:premium]; }];
    row.emphasized = YES;
    row.opensMore = YES;
    [self applyExpiry:[premium[@"expire"] longLongValue] toRow:row];
    NSString *country = premium[@"countryName"];
    if (country.length != 0)
        row.detail = [NSString stringWithFormat:OGLocalized(@"VLESS.PremiumCountry"), country];
    return row;
}

- (OGListRow *)cardForSubscription:(NSDictionary *)subscription
{
    NSString *url = subscription[@"url"];
    NSString *title = subscription[@"title"];
    NSString *host = OGHost(url);
    OGListRow *row = [OGListRow rowWithTitle:title.length != 0 ? title : host.length != 0 ? host : url action:^{ [self presentSubscription:subscription]; }];
    row.emphasized = YES;
    row.opensMore = YES;
    row.wrapsDetail = YES;
    [self applyExpiry:[subscription[@"expire"] longLongValue] toRow:row];
    NSMutableArray *details = [NSMutableArray array];
    long long limit = [subscription[@"total"] longLongValue];
    if (limit > 0)
    {
        long long used = [subscription[@"upload"] longLongValue] + [subscription[@"download"] longLongValue];
        [details addObject:[NSString stringWithFormat:OGLocalized(@"VLESS.Traffic"), OGBytesText(used), OGBytesText(limit)]];
        row.progress = @((double)used / (double)limit);
    }
    NSString *error = subscription[@"lastError"];
    NSNumber *fetched = subscription[@"fetchedAt"];
    int count = [subscription[@"count"] intValue];
    if (error.length != 0)
    {
        [details addObject:OGReasonText(error)];
        row.detailColor = OGBadColor();
    }
    else if (fetched != nil)
        [details addObject:[NSString stringWithFormat:OGLocalized(@"VLESS.Updated"), OGDateText([NSDate dateWithTimeIntervalSinceReferenceDate:[fetched doubleValue]]), count]];
    else
        [details addObject:[NSString stringWithFormat:OGLocalized(@"VLESS.ServerCount"), count]];
    for (NSString *key in @[@"skipped", @"announce"])
    {
        if ([subscription[key] length] != 0)
            [details addObject:subscription[key]];
    }
    row.detail = [details componentsJoinedByString:@"\n"];
    row.removed = ^{ [self removeSubscription:url]; };
    return row;
}

- (NSString *)publicServersDetail
{
    OGCoreClient *client = [OGCoreClient sharedClient];
    NSString *detail = OGLocalized(@"Public.Detail");
    if (client.publicServerCount == 0 || client.publicServerTime == 0.0)
        return detail;
    NSString *date = OGDateText([NSDate dateWithTimeIntervalSinceReferenceDate:client.publicServerTime]);
    return [NSString stringWithFormat:@"%@\n%@", detail, [NSString stringWithFormat:OGLocalized(@"VLESS.Updated"), date, (int)client.publicServerCount]];
}

- (void)coreDidChange
{
    NSString *detail = [self publicServersDetail];
    if ([detail isEqualToString:_publicDetail])
        return;
    _publicDetail = detail;
    [self reload];
}

- (void)selectPublicServers
{
    [OGPublicServers setEnabled:YES];
    [self reload];
    if (!_connectsAfterAdding)
        return;
    _connectsAfterAdding = NO;
    [[OGOnegramCore sharedCore] setMode:OGOnegramCoreModeVLESS];
    [self dismissWithCompletion:nil];
}

- (void)selectLine:(NSString *)line
{
    VLESSConfig *config = line == nil ? nil : [VLESSConfig configFromURI:line];
    if (config != nil && [[VLESSCertificateTrust shared] hasChangedCertificateForConfig:config])
    {
        OGListRow *trust = [OGListRow rowWithTitle:OGLocalized(@"VLESS.TrustCertificate") action:^
        {
            [[VLESSCertificateTrust shared] trustChangedCertificateForConfig:config];
            [[OGCoreClient sharedClient] sendSettings];
            [self selectLine:line];
        }];
        trust.destructive = YES;
        [[OGListSheet promptWithTitle:config.host message:OGLocalized(@"VLESS.CertificateChanged") rows:@[trust]] present];
        return;
    }
    NSString *error = nil;
    if (![[VLESSSubscriptions shared] selectLine:line error:&error])
        [OGToast showText:OGReasonText(error)];
    else
        [OGPublicServers setEnabled:NO];
    [self reload];
}

- (void)removeManualLine:(NSString *)line title:(NSString *)title
{
    [OGListSheet confirmDeletionOf:title message:OGLocalized(@"VLESS.DeleteNote") action:^
    {
        NSString *error = nil;
        if (![[VLESSSubscriptions shared] removeManualLine:line error:&error])
            [OGToast showText:OGReasonText(error)];
        [self reload];
    }];
}

- (void)presentServer:(NSString *)line title:(NSString *)title manual:(BOOL)manual
{
    BOOL favorite = [OGServerMarks isFavorite:line];
    NSMutableArray *rows = [NSMutableArray array];
    [rows addObject:[OGListRow rowWithIcon:favorite ? OGIconClose : OGIconCheck title:OGLocalized(favorite ? @"Servers.Unfavorite" : @"Servers.Favorite") action:^
    {
        [OGServerMarks setFavorite:!favorite line:line];
        [self reload];
    }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconText title:OGLocalized(@"Servers.Rename") action:^{ [self presentRenamingOfServer:line title:title]; }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconMenu title:OGLocalized(manual ? @"Servers.Edit" : @"Servers.EditCopy") action:^{ [self presentEditingOfServer:line manual:manual]; }]];
    NSString *relay = [VLESSChain relayLineForLine:line];
    OGListRow *chain = [OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"Chain.Title") action:^{ [self presentRelaysForServer:line]; }];
    chain.value = relay == nil ? OGLocalized(@"Rules.None") : [self titleOfRelay:relay];
    chain.opensMore = YES;
    [rows addObject:chain];
    [rows addObject:[OGListRow rowWithIcon:OGIconCopy title:OGLocalized(@"Servers.CopyLink") action:^
    {
        [UIPasteboard generalPasteboard].string = line;
        [OGToast showText:OGLocalized(@"Common.Copied")];
    }]];
    if (manual)
    {
        OGListRow *removal = [OGListRow rowWithIcon:OGIconTrash title:OGLocalized(@"Common.Delete") action:^{ [self removeManualLine:line title:title]; }];
        removal.image = OGIconImage(OGIconTrash, OGBadColor());
        removal.destructive = YES;
        [rows addObject:removal];
    }
    [[OGListSheet promptWithTitle:title message:OGReasonText([[VLESSLatency shared] failureForLine:line]) rows:rows] present];
}

- (NSString *)titleOfRelay:(NSString *)line
{
    NSString *code = nil;
    return [self titleForLine:line config:[VLESSConfig configFromURI:line] code:&code];
}

- (void)setRelay:(NSString *)relay forServer:(NSString *)line
{
    [VLESSChain setRelayLine:relay forLine:line];
    [[NSNotificationCenter defaultCenter] postNotificationName:VLESSSubscriptionsDidChangeNotification object:nil];
    [self testServers];
}

- (void)presentRelaysForServer:(NSString *)line
{
    NSString *current = [VLESSChain relayLineForLine:line];
    NSMutableArray *rows = [NSMutableArray array];
    OGListRow *none = [OGListRow rowWithTitle:OGLocalized(@"Chain.None") action:^{ [self setRelay:nil forServer:line]; }];
    none.checked = current == nil;
    [rows addObject:none];
    NSString *refusal = nil;
    for (NSString *relay in [[VLESSSubscriptions shared] allLines])
    {
        NSString *reason = [VLESSChain reasonLine:line cannotUseRelay:relay];
        if (reason != nil)
        {
            refusal = refusal ?: reason;
            continue;
        }
        OGListRow *row = [OGListRow rowWithTitle:[self titleOfRelay:relay] action:^{ [self setRelay:relay forServer:line]; }];
        row.detail = [[VLESSConfig configFromURI:relay] tags];
        row.checked = [relay isEqualToString:current];
        [rows addObject:row];
    }
    NSString *message = OGLocalized(@"Chain.Info");
    if (rows.count == 1 && refusal != nil)
        message = [NSString stringWithFormat:@"%@\n%@", message, OGReasonText(refusal)];
    [[OGListSheet promptWithTitle:OGLocalized(@"Chain.Title") message:message rows:rows] present];
}

- (void)moveRelaysFromServer:(NSString *)line toServer:(NSString *)changed
{
    for (NSString *other in [[VLESSSubscriptions shared] allLines])
    {
        if ([[VLESSChain relayLineForLine:other] isEqualToString:line])
            [VLESSChain setRelayLine:changed forLine:other];
    }
    NSString *relay = [VLESSChain relayLineForLine:line];
    if (relay == nil)
        return;
    [VLESSChain setRelayLine:nil forLine:line];
    [VLESSChain setRelayLine:relay forLine:changed];
}

- (void)presentRenamingOfServer:(NSString *)line title:(NSString *)title
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Servers.Rename");
    sheet.hint = OGLocalized(@"Servers.RenameInfo");
    sheet.text = title;
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSString *name = [[text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
        [OGServerMarks setName:name line:line];
        finish(nil);
        [self reload];
    };
    [sheet present];
}

- (void)presentEditingOfServer:(NSString *)line manual:(BOOL)manual
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(manual ? @"Servers.Edit" : @"Servers.EditCopy");
    sheet.hint = OGLocalized(@"Servers.EditInfo");
    sheet.text = [OGServerText textFromLine:line];
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSString *changed = [OGServerText lineFromText:text];
        NSString *error = nil;
        if (changed == nil)
        {
            finish(OGLocalized(@"Servers.EditInvalid"));
            return;
        }
        if (![[VLESSSubscriptions shared] replaceManualLine:manual ? line : nil withLine:changed error:&error])
        {
            finish(OGReasonText(error));
            return;
        }
        if (manual && ![line isEqualToString:changed])
        {
            [OGServerMarks moveMarksFromLine:line toLine:changed];
            [self moveRelaysFromServer:line toServer:changed];
        }
        finish(nil);
        [self reload];
        [self testServers];
    };
    [sheet present];
}

- (void)presentSettingsOfSubscription:(NSDictionary *)subscription
{
    NSString *url = subscription[@"url"];
    NSString *title = [subscription[@"title"] length] != 0 ? subscription[@"title"] : OGHost(url);
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Subscription.Settings");
    sheet.hint = OGLocalized(@"Subscription.SettingsInfo");
    sheet.text = [NSString stringWithFormat:@"%@\n%@", title, subscription[@"userAgent"] ?: @""];
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSArray *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        NSString *agent = lines.count > 1 ? OGTrimmed(lines[1]) : nil;
        NSString *entered = OGTrimmed(lines[0]);
        BOOL kept = subscription[@"customTitle"] == nil && [entered isEqualToString:title];
        NSString *error = nil;
        if (![[VLESSSubscriptions shared] setTitle:kept ? nil : entered userAgent:agent forURL:url error:&error])
        {
            finish(error);
            return;
        }
        finish(nil);
        [self refreshSubscription:url];
    };
    [sheet present];
}

- (void)refreshSubscription:(NSString *)url
{
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *error = nil;
        BOOL updated = [[VLESSSubscriptions shared] refreshSubscription:url error:&error];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast hideProgress];
            [OGToast showText:updated ? OGLocalized(@"Subscription.Updated") : OGReasonText(error)];
            [self reload];
            [self testServers];
        });
    });
}

- (void)removeSubscription:(NSString *)url
{
    NSArray *subscriptions = [[VLESSSubscriptions shared] subscriptions];
    NSUInteger index = [[subscriptions valueForKey:@"url"] indexOfObject:url];
    if (index == NSNotFound)
        return;
    NSString *name = [subscriptions[index][@"title"] length] != 0 ? subscriptions[index][@"title"] : OGHost(url);
    [OGListSheet confirmDeletionOf:name message:OGLocalized(@"VLESS.DeleteNote") action:^
    {
        NSArray *current = [[VLESSSubscriptions shared] subscriptions];
        NSUInteger at = [[current valueForKey:@"url"] indexOfObject:url];
        if (at == NSNotFound) { [self reload]; return; }
        NSString *error = nil;
        if (![[VLESSSubscriptions shared] removeAtIndex:at error:&error])
            [OGToast showText:OGReasonText(error)];
        [self reload];
    }];
}

- (void)presentSubscription:(NSDictionary *)subscription
{
    NSString *url = subscription[@"url"];
    BOOL collapsed = [OGServerMarks isCollapsed:url];
    NSMutableArray *rows = [NSMutableArray array];
    [rows addObject:[OGListRow rowWithIcon:collapsed ? OGIconPlus : OGIconMenu title:OGLocalized(collapsed ? @"Subscription.Expand" : @"Subscription.Collapse") action:^
    {
        [OGServerMarks setCollapsed:!collapsed group:url];
        [self reload];
    }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"Subscription.Refresh") action:^{ [self refreshSubscription:url]; }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconText title:OGLocalized(@"Subscription.Settings") action:^{ [self presentSettingsOfSubscription:subscription]; }]];
    for (NSArray *link in @[@[@"supportURL", @"VLESS.Support", @(OGIconSupport)], @[@"siteURL", @"VLESS.Website", @(OGIconGlobe)]])
    {
        NSURL *address = [subscription[link[0]] length] == 0 ? nil : [NSURL URLWithString:subscription[link[0]]];
        if (address != nil)
            [rows addObject:[OGListRow rowWithIcon:[link[2] integerValue] title:OGLocalized(link[1]) action:^{ OGOpenLink(address, nil); }]];
    }
    [rows addObject:[OGListRow rowWithIcon:OGIconCopy title:OGLocalized(@"VLESS.CopyLink") action:^
    {
        [UIPasteboard generalPasteboard].string = url;
        [OGToast showText:OGLocalized(@"Common.Copied")];
    }]];
    OGListRow *removal = [OGListRow rowWithIcon:OGIconTrash title:OGLocalized(@"VLESS.DeleteSubscription") action:^{ [self removeSubscription:url]; }];
    removal.image = OGIconImage(OGIconTrash, OGBadColor());
    removal.destructive = YES;
    [rows addObject:removal];
    NSString *title = subscription[@"title"];
    [[OGListSheet promptWithTitle:title.length != 0 ? title : OGHost(url) message:nil rows:rows] present];
}

- (void)performPremium:(BOOL (^)(NSString **notice, NSString **error))operation
{
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *notice = nil;
        NSString *error = nil;
        BOOL succeeded = operation(&notice, &error);
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast hideProgress];
            [OGToast showText:succeeded ? notice : OGReasonText(error)];
            [self reload];
        });
    });
}

- (void)presentPremium:(NSDictionary *)premium
{
    NSMutableArray *rows = [NSMutableArray array];
    NSArray *countries = premium[@"countries"];
    if (countries.count > 1)
        [rows addObject:[OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"VLESS.PremiumChangeCountry") action:^{ [self presentPremiumCountries:premium]; }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"VLESS.PremiumRefresh") action:^
    {
        [self performPremium:^BOOL(__unused NSString **notice, NSString **error) { return [[AWGPremium shared] refresh:error]; }];
    }]];
    OGListRow *removal = [OGListRow rowWithIcon:OGIconTrash title:OGLocalized(@"VLESS.PremiumRemove") action:^
    {
        [OGListSheet confirmDeletionOf:OGLocalized(@"VLESS.PremiumTitle") message:nil action:^
        {
            [self performPremium:^BOOL(NSString **notice, NSString **error)
            {
                NSString *warning = nil;
                BOOL removed = [[AWGPremium shared] forget:&warning error:error];
                if (removed && warning.length != 0)
                    *notice = [NSString stringWithFormat:OGLocalized(@"VLESS.PremiumSlotWarning"), warning];
                return removed;
            }];
        }];
    }];
    removal.image = OGIconImage(OGIconTrash, OGBadColor());
    removal.destructive = YES;
    [rows addObject:removal];
    [[OGListSheet promptWithTitle:OGLocalized(@"VLESS.PremiumTitle") message:nil rows:rows] present];
}

- (void)presentPremiumCountries:(NSDictionary *)premium
{
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *country in premium[@"countries"])
    {
        NSString *code = country[@"code"];
        OGListRow *row = [OGListRow rowWithTitle:country[@"name"] action:^
        {
            [self performPremium:^BOOL(__unused NSString **notice, NSString **error) { return [[AWGPremium shared] selectCountry:code error:error]; }];
        }];
        row.image = OGFlagImage(code);
        row.checked = [code isEqualToString:premium[@"country"]];
        [rows addObject:row];
    }
    [[OGListSheet promptWithTitle:OGLocalized(@"VLESS.PremiumCountries") message:nil rows:rows] present];
}

+ (BOOL)isImportable:(NSString *)payload
{
    NSString *text = OGTrimmed(payload);
    return [OGRoutingProfile isLink:text] || [AWGPremium isKeyText:text] || [VLESSSubscriptions isSubscriptionLink:text] || [VLESSConfig linesFromText:text].count != 0;
}

- (void)importText:(NSString *)text finish:(void (^)(NSString *error))finish
{
    OGRoutingProfile *profile = [OGRoutingProfile isLink:text] ? [OGRoutingProfile profileFromText:text] : nil;
    if (profile != nil)
    {
        [OGRules setProfileText:text];
        [OGRules setProfileSubscription:nil];
        finish(nil);
        [OGToast showText:OGLocalized(@"Rules.ProfileAdded")];
        return;
    }
    if (![OGServersSheet isImportable:text])
    {
        finish(OGLocalized(@"VLESS.NothingToImport"));
        return;
    }
    if (!_acceptsCleartext && [VLESSSubscriptions isSubscriptionLink:text] && [VLESSSubscriptions isCleartextLink:text])
    {
        finish(nil);
        OGListRow *accept = [OGListRow rowWithIcon:OGIconCheck title:OGLocalized(@"Subscription.AddCleartext") action:^
        {
            self->_acceptsCleartext = YES;
            [self importPayload:text];
        }];
        OGListRow *refuse = [OGListRow rowWithIcon:OGIconClose title:OGLocalized(@"Transfer.Later") action:^{}];
        [[OGListSheet promptWithTitle:OGLocalized(@"Subscription.Cleartext") message:OGLocalized(@"Subscription.CleartextInfo") rows:@[accept, refuse]] present];
        return;
    }
    _acceptsCleartext = NO;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *error = nil;
        NSString *notice = nil;
        BOOL added = NO;
        if ([AWGPremium isKeyText:text])
        {
            added = [[AWGPremium shared] activateKey:text error:&error];
            notice = OGLocalized(@"VLESS.PremiumAdded");
        }
        else if ([VLESSSubscriptions isSubscriptionLink:text])
            added = [[VLESSSubscriptions shared] addURL:text error:&error] != nil;
        else
        {
            NSString *skipped = nil;
            added = [[VLESSSubscriptions shared] addText:text skipped:&skipped error:&error];
            if (skipped.length != 0)
                notice = [NSString stringWithFormat:OGLocalized(@"VLESS.ImportSkipped"), skipped];
        }
        dispatch_async(dispatch_get_main_queue(), ^
        {
            finish(added ? nil : OGReasonText(error) ?: OGLocalized(@"VLESS.InvalidServer"));
            if (!added)
                return;
            [OGToast showText:notice ?: OGLocalized(@"Servers.Added")];
            [self reload];
            [self testServers];
            [OGPublicServers setEnabled:NO];
            if (!_connectsAfterAdding)
                return;
            _connectsAfterAdding = NO;
            [[OGOnegramCore sharedCore] setMode:OGOnegramCoreModeVLESS];
        });
    });
}

- (void)importPayload:(NSString *)payload
{
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    [self importText:OGTrimmed(payload) finish:^(NSString *error)
    {
        [OGToast hideProgress];
        [OGToast showText:OGReasonText(error)];
    }];
}

- (void)presentAdding
{
    NSMutableArray *rows = [NSMutableArray array];
    [rows addObject:[OGListRow rowWithIcon:OGIconPaste title:OGLocalized(@"VLESS.Paste") action:^{ [self importPayload:[UIPasteboard generalPasteboard].string ?: @""]; }]];
    if ([OGScanSheet isAvailable])
        [rows addObject:[OGListRow rowWithIcon:OGIconScan title:OGLocalized(@"VLESS.ScanQR") action:^{ [self presentScanner]; }]];
    if ([UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypePhotoLibrary])
        [rows addObject:[OGListRow rowWithIcon:OGIconPhoto title:OGLocalized(@"VLESS.QRPhoto") action:^{ [self presentPhotos]; }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"Files.Title") action:^{ [OGFileImport presentFiles]; }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconText title:OGLocalized(@"Servers.Type") action:^{ [self presentTyping]; }]];
    [[OGListSheet promptWithTitle:OGLocalized(@"VLESS.AddServers") message:OGLocalized(@"Servers.AddInfo") rows:rows] present];
}

- (void)presentTyping
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"VLESS.AddServers");
    sheet.hint = OGLocalized(@"VLESS.ServersHint");
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        [self importText:text finish:finish];
    };
    [sheet present];
}

- (void)presentScanner
{
    OGScanSheet *scanner = [[OGScanSheet alloc] initWithFrame:CGRectZero];
    scanner.hint = OGLocalized(@"VLESS.QRHint");
    scanner.invalidHint = OGLocalized(@"VLESS.QRInvalid");
    scanner.accepts = ^BOOL(NSString *payload)
    {
        return [OGServersSheet isImportable:payload];
    };
    AWGBundleFrames *frames = [[AWGBundleFrames alloc] init];
    scanner.assembles = ^NSString *(NSString *payload, NSString **progress)
    {
        AWGBundleFrame frame = [frames addText:payload];
        if (frame == AWGBundleFrameForeign)
            return payload;
        if (frame == AWGBundleFrameComplete)
            return [frames joinedText];
        *progress = [NSString stringWithFormat:OGLocalized(@"VLESS.QRFrames"), (int)frames.received, (int)frames.expected];
        return nil;
    };
    scanner.scanned = ^(NSString *payload) { [self importPayload:payload]; };
    [scanner present];
}

- (void)presentPhotos
{
    if (_picker != nil)
        return;
    _picker = [[UIImagePickerController alloc] init];
    _picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    _picker.delegate = self;
    _picker.modalPresentationStyle = UIModalPresentationFullScreen;
    UIViewController *presenter = [UIApplication sharedApplication].delegate.window.rootViewController;
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad && OGPlatformMajorVersion() < OGServersFullScreenVersion)
    {
        CGRect bounds = self.bounds;
        _popover = [(UIPopoverController *)[NSClassFromString(@"UIPopoverController") alloc] initWithContentViewController:_picker];
        _popover.delegate = self;
        [_popover presentPopoverFromRect:CGRectMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds), 1.0f, 1.0f) inView:self permittedArrowDirections:0 animated:YES];
        return;
    }
    if ([presenter respondsToSelector:@selector(presentViewController:animated:completion:)])
        [presenter presentViewController:_picker animated:YES completion:nil];
    else
        [presenter presentModalViewController:_picker animated:YES];
}

- (void)closePicker
{
    _picker.delegate = nil;
    _picker = nil;
    if (_popover != nil)
    {
        _popover.delegate = nil;
        [_popover dismissPopoverAnimated:YES];
        _popover = nil;
        return;
    }
    UIViewController *presenter = [UIApplication sharedApplication].delegate.window.rootViewController;
    if ([presenter respondsToSelector:@selector(dismissViewControllerAnimated:completion:)])
        [presenter dismissViewControllerAnimated:YES completion:nil];
    else
        [presenter dismissModalViewControllerAnimated:YES];
}

- (void)popoverControllerDidDismissPopover:(UIPopoverController *)__unused popover
{
    _picker.delegate = nil;
    _picker = nil;
    _popover = nil;
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)__unused picker
{
    [self closePicker];
}

- (void)imagePickerController:(UIImagePickerController *)__unused picker didFinishPickingMediaWithInfo:(NSDictionary *)info
{
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    [self closePicker];
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *payload = nil;
        AWGBundleFrames *frames = [[AWGBundleFrames alloc] init];
        for (OGPlatformQRCodeDetection *detection in OGPlatformDetectQRCodes(image))
        {
            AWGBundleFrame frame = [frames addText:detection.payload];
            if (frame == AWGBundleFrameComplete)
                payload = [frames joinedText];
            else if (frame == AWGBundleFrameForeign && [OGServersSheet isImportable:detection.payload])
                payload = detection.payload;
            if (payload != nil)
                break;
        }
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast hideProgress];
            if (payload != nil)
                [self importPayload:payload];
            else if (frames.received != 0)
                [OGToast showText:[NSString stringWithFormat:OGLocalized(@"VLESS.QRPartial"), (int)frames.received, (int)frames.expected]];
            else
                [OGToast showText:OGLocalized(@"VLESS.QRNotFound")];
        });
    });
}

@end
