#import "OGTorSheet.h"
#import "OGLinkOpener.h"
#import "OGScanSheet.h"
#import "OGTextSheet.h"
#import "OGToast.h"

#import "OGOnegramCore.h"
#import "../client/OGCoreClient.h"
#import "OGTorBridges.h"
#import "OGTorCircumvention.h"
#import "OGTorSettings.h"

static NSString *const OGTorBridgesBotAddress = @"https://t.me/GetBridgesBot";
static NSString *const OGTorBridgesSiteAddress = @"https://bridges.torproject.org/options";
static const NSUInteger OGTorBridgesLimit = 65536;
static const NSTimeInterval OGTorCircuitsDelay = 1.5;

static NSString *OGCountryName(NSString *code)
{
    NSString *name = [[NSLocale currentLocale] displayNameForKey:NSLocaleCountryCode value:[code uppercaseString]];
    return name.length != 0 ? name : [code uppercaseString];
}

static NSArray *OGBridgeLines(NSString *payload)
{
    NSMutableArray *candidates = [NSMutableArray array];
    NSCharacterSet *quotes = [NSCharacterSet characterSetWithCharactersInString:@"'\""];
    NSArray *parts = [payload componentsSeparatedByCharactersInSet:quotes];
    if (parts.count > 1)
        [candidates addObjectsFromArray:parts];
    else
        [candidates addObjectsFromArray:[payload componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *candidate in candidates)
    {
        NSString *line = [candidate stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length != 0 && [OGTorBridges bridgesWithLines:@[line]].count == 1 && ![lines containsObject:line])
            [lines addObject:line];
    }
    return lines;
}

@interface OGTorSheet ()
{
    NSUInteger _bridgeCount;
}

@end

@implementation OGTorSheet

+ (NSString *)summary
{
    NSString *country = [OGTorSettings exitCountry];
    if (country.length != 0)
        return OGCountryName(country);
    return OGLocalized([OGTorSettings bridgeMode] == OGTorBridgeModeCustom ? @"OnegramCore.TorBridgeCustom" : @"OnegramCore.TorBridgeAutomatic");
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"OnegramCore.Mode.Tor");
        __unsafe_unretained OGTorSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(settingsDidChange) name:OGTorSettingsDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(settingsDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
        [self countBridges];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)settingsDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self reload]; });
}

- (void)countBridges
{
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSUInteger count = [OGTorBridges loadBridges].count;
        dispatch_async(dispatch_get_main_queue(), ^
        {
            _bridgeCount = count;
            [self reload];
        });
    });
}

- (NSArray *)buildSections
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    BOOL connected = core.mode == OGOnegramCoreModeTor && core.state == OGOnegramCoreStateConnected;
    BOOL custom = [OGTorSettings bridgeMode] == OGTorBridgeModeCustom;
    NSMutableArray *sections = [NSMutableArray array];

    NSMutableArray *connection = [NSMutableArray array];
    if (core.mode == OGOnegramCoreModeTor && core.torRoute != nil)
    {
        OGListRow *route = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorRoute") action:nil];
        route.value = core.torRoute.length != 0 ? core.torRoute : OGLocalized(@"OnegramCore.TorRouteDirect");
        [connection addObject:route];
    }
    NSString *country = [OGTorSettings exitCountry];
    OGListRow *exit = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorExitCountry") action:^{ [self presentCountries]; }];
    exit.value = country.length != 0 ? OGCountryName(country) : OGLocalized(@"OnegramCore.TorExitAny");
    exit.opensMore = YES;
    [connection addObject:exit];
    if (connected)
    {
        OGListRow *circuits = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorCircuits") action:^{ [self presentCircuits]; }];
        circuits.opensMore = YES;
        [connection addObject:circuits];
    }
    [sections addObject:[OGListSection sectionWithHeader:nil footer:nil rows:connection]];

    OGListRow *automatic = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorBridgeAutomatic") action:^{ [OGTorSettings setBridgeMode:OGTorBridgeModeAutomatic]; }];
    automatic.checked = !custom;
    OGListRow *own = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorBridgeCustom") action:^
    {
        if (_bridgeCount != 0)
            [OGTorSettings setBridgeMode:OGTorBridgeModeCustom];
        else
            [self presentBridgesSelectingCustom:YES];
    }];
    own.checked = custom;
    OGListRow *bridges = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorMyBridges") action:^{ [self presentBridgesSelectingCustom:NO]; }];
    bridges.value = _bridgeCount != 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)_bridgeCount] : OGLocalized(@"OnegramCore.TorNotSet");
    bridges.opensMore = YES;
    NSMutableArray *bridgeRows = [NSMutableArray arrayWithObjects:automatic, own, bridges, nil];
    if (!custom)
    {
        OGListRow *conceal = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorConceal") action:nil];
        conceal.toggle = @([OGTorSettings concealsTor]);
        conceal.toggled = ^(BOOL value) { [OGTorSettings setConcealsTor:value]; };
        [bridgeRows addObject:conceal];
    }
    OGListRow *get = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorGetBridges") action:^{ [self presentBridgeSources]; }];
    get.opensMore = YES;
    [bridgeRows addObject:get];
    [sections addObject:[OGListSection sectionWithHeader:OGLocalized(@"OnegramCore.TorBridges") footer:OGLocalized(custom ? @"OnegramCore.TorBridgeCustomInfo" : @"OnegramCore.TorBridgeAutomaticInfo") rows:bridgeRows]];

    OGListRow *isolate = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorIsolate") action:nil];
    isolate.toggle = @([OGTorSettings isolatesDestinations]);
    isolate.toggled = ^(BOOL value) { [OGTorSettings setIsolatesDestinations:value]; };
    [sections addObject:[OGListSection sectionWithHeader:OGLocalized(@"OnegramCore.TorAdvanced") footer:OGLocalized(@"OnegramCore.TorIsolateInfo") rows:@[isolate]]];

    OGListRow *entry = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorEntryNodes") action:^
    {
        [self presentNodesWithTitle:OGLocalized(@"OnegramCore.TorEntryNodes") text:[OGTorSettings entryNodes] store:^BOOL(NSString *text) { return [OGTorSettings setEntryNodes:text]; }];
    }];
    entry.value = [OGTorSettings entryNodes].length != 0 ? nil : OGLocalized(@"OnegramCore.TorNotSet");
    entry.opensMore = YES;
    OGListRow *excluded = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorExcludedNodes") action:^
    {
        [self presentNodesWithTitle:OGLocalized(@"OnegramCore.TorExcludedNodes") text:[OGTorSettings excludedNodes] store:^BOOL(NSString *text) { return [OGTorSettings setExcludedNodes:text]; }];
    }];
    excluded.value = [OGTorSettings excludedNodes].length != 0 ? nil : OGLocalized(@"OnegramCore.TorNotSet");
    excluded.opensMore = YES;
    OGListRow *strict = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorStrictNodes") action:nil];
    strict.toggle = @([OGTorSettings strictNodes]);
    strict.toggled = ^(BOOL value) { [OGTorSettings setStrictNodes:value]; };
    OGListRow *options = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorOptions") action:^{ [self presentOptions]; }];
    options.value = [OGTorSettings advancedOptions].length != 0 ? nil : OGLocalized(@"OnegramCore.TorNotSet");
    options.opensMore = YES;
    [sections addObject:[OGListSection sectionWithHeader:OGLocalized(@"OnegramCore.TorNodes") footer:nil rows:@[entry, excluded, strict, options]]];

    OGListRow *clear = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorClearCache") action:^{ [self presentCacheClearing]; }];
    clear.destructive = YES;
    [sections addObject:[OGListSection sectionWithHeader:nil footer:nil rows:@[clear]]];
    return sections;
}

- (void)presentCountries
{
    NSString *current = [OGTorSettings exitCountry];
    OGListRow *any = [OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"OnegramCore.TorExitAny") action:^{ [OGTorSettings setExitCountry:nil]; }];
    any.checked = current.length == 0;
    NSMutableArray *rows = [NSMutableArray arrayWithObject:any];
    NSArray *countries = [[OGTorSettings exitCountries] sortedArrayUsingComparator:^NSComparisonResult(NSString *first, NSString *second)
    {
        return [OGCountryName(first) localizedCaseInsensitiveCompare:OGCountryName(second)];
    }];
    for (NSString *code in countries)
    {
        OGListRow *row = [OGListRow rowWithTitle:OGCountryName(code) action:^{ [OGTorSettings setExitCountry:code]; }];
        row.image = OGFlagImage(code);
        row.checked = [code isEqualToString:current];
        [rows addObject:row];
    }
    [[OGListSheet promptWithTitle:OGLocalized(@"OnegramCore.TorExitCountry") message:OGLocalized(@"OnegramCore.TorExitInfo") rows:rows] present];
}

- (void)presentBridgeSources
{
    NSArray *rows = @[
        [OGListRow rowWithIcon:OGIconSupport title:OGLocalized(@"OnegramCore.TorGetBridgesBot") action:^{ OGOpenLink([NSURL URLWithString:OGTorBridgesBotAddress], nil); }],
        [OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"OnegramCore.TorGetBridgesSite") action:^{ OGOpenLink([NSURL URLWithString:OGTorBridgesSiteAddress], nil); }]
    ];
    [[OGListSheet promptWithTitle:OGLocalized(@"OnegramCore.TorGetBridges") message:OGLocalized(@"OnegramCore.TorGetBridgesInfo") rows:rows] present];
}

- (void)presentBridgesSelectingCustom:(BOOL)selectsCustom
{
    NSString *stored = [OGTorBridges storedText];
    if (stored == nil)
    {
        [OGToast showText:OGLocalized(@"OnegramCore.TorBridgeStorage")];
        return;
    }
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"OnegramCore.TorMyBridges");
    sheet.hint = OGLocalized(@"OnegramCore.TorBridgeHint");
    sheet.text = stored;
    if ([OGScanSheet isAvailable])
    {
        __unsafe_unretained OGTextSheet *editor = sheet;
        sheet.scanRequested = ^{ [self scanBridgesIntoSheet:editor]; };
    }
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
        {
            NSString *error = [self storeBridges:text];
            NSUInteger count = error == nil ? [OGTorBridges loadBridges].count : 0;
            dispatch_async(dispatch_get_main_queue(), ^
            {
                finish(error);
                if (error != nil)
                    return;
                _bridgeCount = count;
                if (count == 0 && [OGTorSettings bridgeMode] == OGTorBridgeModeCustom)
                    [OGTorSettings setBridgeMode:OGTorBridgeModeAutomatic];
                else if (count != 0 && selectsCustom)
                    [OGTorSettings setBridgeMode:OGTorBridgeModeCustom];
                [self reload];
                OGOnegramCore *core = [OGOnegramCore sharedCore];
                if (core.mode == OGOnegramCoreModeTor)
                    [core reconnect];
            });
        });
    };
    [sheet present];
}

- (NSString *)storeBridges:(NSString *)text
{
    if (text.length > OGTorBridgesLimit)
        return OGLocalized(@"OnegramCore.TorBridgeTooLong");
    NSUInteger line = 0;
    if ([OGTorBridges saveText:text invalidLine:&line])
        return nil;
    return line != 0 ? [NSString stringWithFormat:OGLocalized(@"OnegramCore.TorBridgeInvalid"), (unsigned long)line] : OGLocalized(@"OnegramCore.TorBridgeStorage");
}

- (void)scanBridgesIntoSheet:(OGTextSheet *)sheet
{
    OGScanSheet *scanner = [[OGScanSheet alloc] initWithFrame:CGRectZero];
    scanner.hint = OGLocalized(@"OnegramCore.TorBridgeScanHint");
    scanner.invalidHint = OGLocalized(@"OnegramCore.TorBridgeScanInvalid");
    scanner.accepts = ^BOOL(NSString *payload) { return OGBridgeLines(payload).count != 0; };
    scanner.scanned = ^(NSString *payload) { [sheet appendText:[OGBridgeLines(payload) componentsJoinedByString:@"\n"]]; };
    [scanner present];
}

- (void)presentNodesWithTitle:(NSString *)title text:(NSString *)text store:(BOOL (^)(NSString *text))store
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = title;
    sheet.hint = OGLocalized(@"OnegramCore.TorNodesInfo");
    sheet.text = [text stringByReplacingOccurrencesOfString:@"," withString:@"\n"];
    sheet.saved = ^(NSString *value, void (^finish)(NSString *error))
    {
        finish(store(value) ? nil : OGLocalized(@"OnegramCore.TorNodesInvalid"));
        [self reload];
    };
    [sheet present];
}

- (void)presentOptions
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"OnegramCore.TorOptions");
    sheet.hint = OGLocalized(@"OnegramCore.TorOptionsInfo");
    sheet.text = [OGTorSettings advancedOptions];
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSUInteger line = 0;
        BOOL stored = [OGTorSettings setAdvancedOptions:text invalidLine:&line];
        finish(stored ? nil : [NSString stringWithFormat:OGLocalized(@"OnegramCore.TorOptionsInvalid"), (unsigned long)MAX(line, (NSUInteger)1)]);
        [self reload];
    };
    [sheet present];
}

- (void)presentCacheClearing
{
    OGListRow *clear = [OGListRow rowWithTitle:OGLocalized(@"OnegramCore.TorClearCacheConfirm") action:^
    {
        [OGTorSettings scheduleCacheClearing];
        [[OGCoreClient sharedClient] sendSettings];
        [OGToast showText:OGLocalized(@"OnegramCore.TorClearCacheScheduled")];
    }];
    clear.destructive = YES;
    [[OGListSheet promptWithTitle:OGLocalized(@"OnegramCore.TorClearCache") message:OGLocalized(@"OnegramCore.TorClearCacheInfo") rows:@[clear]] present];
}

- (NSString *)roleAtIndex:(NSUInteger)index count:(NSUInteger)count
{
    if (index + 1 == count && count > 1)
        return OGLocalized(@"OnegramCore.TorNodeExit");
    if (index == 0)
        return OGLocalized([OGOnegramCore sharedCore].torRoute.length != 0 ? @"OnegramCore.TorNodeBridge" : @"OnegramCore.TorNodeGuard");
    return OGLocalized(@"OnegramCore.TorNodeMiddle");
}

- (NSArray *)sectionsForCircuits:(NSArray *)circuits
{
    NSMutableArray *sections = [NSMutableArray array];
    NSUInteger number = 0;
    for (NSDictionary *circuit in circuits)
    {
        NSArray *nodes = circuit[@"nodes"];
        NSMutableArray *rows = [NSMutableArray array];
        for (NSUInteger index = 0; index < nodes.count; index++)
        {
            NSDictionary *node = nodes[index];
            NSString *name = node[@"name"];
            NSString *fingerprint = node[@"fingerprint"];
            if (name.length == 0)
                name = fingerprint.length > 8 ? [fingerprint substringToIndex:8] : fingerprint;
            NSString *country = node[@"country"];
            OGListRow *row = [OGListRow rowWithTitle:name action:nil];
            row.image = OGFlagImage(country);
            row.detail = [self roleAtIndex:index count:nodes.count];
            row.value = country == nil ? nil : OGCountryName(country);
            [rows addObject:row];
        }
        [sections addObject:[OGListSection sectionWithHeader:[NSString stringWithFormat:OGLocalized(@"OnegramCore.TorCircuitHeader"), (unsigned long)++number] footer:nil rows:rows]];
    }
    return sections;
}

- (void)loadCircuitsIntoSheet:(OGListSheet *)sheet
{
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSArray *circuits = [[OGOnegramCore sharedCore] torCircuits];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            __unsafe_unretained OGListSheet *target = sheet;
            NSArray *circuitSections = [self sectionsForCircuits:circuits];
            sheet.sections = ^NSArray *
            {
                OGListRow *renew = [OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"OnegramCore.TorNewIdentity") action:^{ [self renewCircuitsInSheet:target]; }];
                OGListSection *identity = [OGListSection sectionWithHeader:nil footer:OGLocalized(circuits.count != 0 ? @"OnegramCore.TorNewIdentityInfo" : @"OnegramCore.TorNoCircuits") rows:@[renew]];
                return [@[identity] arrayByAddingObjectsFromArray:circuitSections];
            };
            [sheet reload];
        });
    });
}

- (void)presentCircuits
{
    OGListSheet *sheet = [[OGListSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"OnegramCore.TorCircuits");
    sheet.sections = ^NSArray *
    {
        return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Common.Loading") rows:@[]]];
    };
    [sheet present];
    [self loadCircuitsIntoSheet:sheet];
}

- (void)renewCircuitsInSheet:(OGListSheet *)sheet
{
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        BOOL renewed = [[OGOnegramCore sharedCore] torNewIdentity];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast showText:OGLocalized(renewed ? @"OnegramCore.TorNewIdentityDone" : @"OnegramCore.TorNotConnected")];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGTorCircuitsDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self loadCircuitsIntoSheet:sheet]; });
        });
    });
}

@end
