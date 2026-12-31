#import "OGMenuSheet.h"
#import "OGConnectionsSheet.h"
#import "OGFileImport.h"
#import "OGNetworkSheet.h"
#import "OGUpdateCheck.h"
#import "OGUsageSheet.h"
#import "OGWelcomeSheet.h"
#import "OGHistorySheet.h"
#import "OGReadingSheet.h"
#import "OGTheme.h"
#import "OGLinkOpener.h"
#import "OGRespring.h"
#import "OGRulesSheet.h"
#import "OGSafariHelper.h"
#import "OGSenkoTransfer.h"
#import "OGSystemTunnel.h"
#import "OGTextSheet.h"
#import "OGVlessCoreTransfer.h"
#import "OGToast.h"
#import "OGTransferCoordinator.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGNetworkRules.h"
#import "../shared/OGRules.h"
#import "../shared/OGStatusBarMode.h"
#import "OGCoreTransfer.h"
#import "OGPlatformVersion.h"

@implementation OGMenuSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"Main.Menu");
        __unsafe_unretained OGMenuSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(reload) name:UIApplicationWillEnterForegroundNotification object:nil];
        [center addObserver:self selector:@selector(reload) name:OGTransferDidFinishNotification object:nil];
        [center addObserver:self selector:@selector(reload) name:OGRulesDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(reload) name:OGUpdateDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

+ (NSString *)signature
{
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    return [NSString stringWithFormat:@"Core %@ (%@) · by IllyaGIF", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"]];
}

- (void)changeSystemTunnel:(BOOL)enabled
{
    [[OGSystemTunnel sharedTunnel] setEnabled:enabled completion:^(NSError *error)
    {
        if (error != nil)
            [OGToast showText:[NSString stringWithFormat:OGLocalized(@"System.Failed"), error.localizedDescription]];
        [self reload];
    }];
}

- (void)changeSafari:(BOOL)enabled
{
    NSError *error = nil;
    if (enabled && ![OGSafariHelper installed])
        [OGToast showText:OGLocalized(@"Safari.NeedsSubstrate")];
    else if (![OGSafariHelper setEnabled:enabled error:&error])
        [OGToast showText:error.localizedDescription];
    else
        [OGToast showText:OGLocalized(@"Safari.Restarted")];
    [self reload];
}

- (void)presentLineEditor
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Line.Title");
    sheet.hint = OGLocalized(@"Line.Info");
    sheet.text = [OGRules lineDownload] == 0.0 && [OGRules lineUpload] == 0.0 ? @"" : [NSString stringWithFormat:@"%g\n%g", [OGRules lineDownload], [OGRules lineUpload]];
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSMutableArray *numbers = [NSMutableArray array];
        for (NSString *part in [[text stringByReplacingOccurrencesOfString:@"," withString:@"."] componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        {
            if (part.length != 0)
                [numbers addObject:@([part doubleValue])];
        }
        BOOL valid = numbers.count == 0 || numbers.count == 2;
        for (NSNumber *number in numbers)
            valid = valid && [number doubleValue] >= 0.0 && [number doubleValue] <= 10000.0;
        if (!valid)
        {
            finish(OGLocalized(@"Line.Invalid"));
            return;
        }
        [OGRules setLineDownload:numbers.count == 0 ? 0.0 : [numbers[0] doubleValue] upload:numbers.count == 0 ? 0.0 : [numbers[1] doubleValue]];
        finish(nil);
    };
    [sheet present];
}

- (void)presentThemes
{
    NSMutableArray *choices = [NSMutableArray arrayWithArray:@[@[@"Theme.Light", @(OGThemeChoiceLight)], @[@"Theme.Dark", @(OGThemeChoiceDark)]]];
    if ([OGTheme followsSystem])
        [choices insertObject:@[@"Theme.System", @(OGThemeChoiceSystem)] atIndex:0];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSArray *choice in choices)
    {
        OGThemeChoice value = [choice[1] integerValue];
        OGListRow *row = [OGListRow rowWithTitle:OGLocalized(choice[0]) action:^{ [OGTheme setChoice:value]; }];
        row.checked = [OGTheme choice] == value;
        [rows addObject:row];
    }
    [[OGListSheet promptWithTitle:OGLocalized(@"Theme.Title") message:nil rows:rows] present];
}

- (NSArray *)deviceRows
{
    NSArray *names = @[@"Theme.System", @"Theme.Light", @"Theme.Dark"];
    OGListRow *theme = [OGListRow rowWithIcon:OGIconPhoto title:OGLocalized(@"Theme.Title") action:^{ [self presentThemes]; }];
    theme.value = OGLocalized(names[(NSUInteger)[OGTheme choice]]);
    theme.opensMore = YES;
    OGListRow *history = [OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"History.Title") action:^{ [[[OGHistorySheet alloc] initWithFrame:CGRectZero] present]; }];
    history.opensMore = YES;
    OGListRow *journal = [OGListRow rowWithIcon:OGIconText title:OGLocalized(@"Journal.Title") action:^{ [OGReadingSheet presentJournal]; }];
    journal.opensMore = YES;
    OGListRow *save = [OGListRow rowWithIcon:OGIconCopy title:OGLocalized(@"Backup.Save") action:^{ [OGFileImport presentBackupSaving]; }];
    save.opensMore = YES;
    OGListRow *restore = [OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"Backup.Restore") action:^{ [OGFileImport presentFiles]; }];
    restore.opensMore = YES;
    NSMutableArray *rows = [NSMutableArray arrayWithObject:theme];
    if (OGPlatformMajorVersion() <= 12 && [[NSFileManager defaultManager] fileExistsAtPath:@OGStatusBarLibrary])
    {
        OGListRow *mode = [OGListRow rowWithTitle:OGLocalized(@"StatusBar.Title") action:nil];
        mode.detail = OGLocalized([OGSafariHelper installed] ? @"StatusBar.Info" : @"Safari.NeedsSubstrate");
        mode.wrapsDetail = YES;
        BOOL blocked = [[NSDictionary dictionaryWithContentsOfFile:@OGStatusBarStartsPath][@OGStatusBarBlockedKey] boolValue];
        mode.toggle = @([OGNetworkRules showsModeInStatusBar] && !blocked);
        if (blocked)
            mode.detail = OGLocalized(@"StatusBar.Blocked");
        mode.toggled = ^(BOOL value)
        {
            if (value)
                [[NSFileManager defaultManager] removeItemAtPath:@OGStatusBarStartsPath error:NULL];
            [OGNetworkRules setShowsModeInStatusBar:value];
        };
        [rows addObject:mode];
        if ([OGRespring needed])
        {
            OGListRow *respring = [OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"Respring.Accept") action:^{ [OGRespring offer]; }];
            respring.detail = OGLocalized(@"Respring.Needed");
            respring.wrapsDetail = YES;
            [rows addObject:respring];
        }
    }
    OGListRow *icon = [OGListRow rowWithTitle:OGLocalized(@"HomeIcon.Title") action:nil];
    icon.detail = OGLocalized(@"HomeIcon.Info");
    icon.wrapsDetail = YES;
    icon.toggle = @([OGNetworkRules changesHomeIcon]);
    icon.toggled = ^(BOOL value) { [OGNetworkRules setChangesHomeIcon:value]; };
    [rows addObject:icon];
    OGListRow *guide = [OGListRow rowWithIcon:OGIconSupport title:OGLocalized(@"Welcome.Choose") action:^{ [OGWelcomeSheet presentGuide]; }];
    guide.opensMore = YES;
    OGListRow *update = [OGListRow rowWithTitle:OGLocalized(@"Update.Title") action:nil];
    update.detail = OGLocalized(@"Update.TitleInfo");
    update.wrapsDetail = YES;
    update.toggle = @([OGUpdateCheck enabled]);
    update.toggled = ^(BOOL value) { [OGUpdateCheck setEnabled:value]; };
    OGListRow *check = [OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"Update.Check") action:^{ [OGUpdateCheck check]; }];
    [rows addObjectsFromArray:@[history, journal, save, restore, guide, update, check]];
    return rows;
}

- (NSArray *)connectionRows
{
    NSMutableArray *rows = [NSMutableArray array];
    if ([OGSystemTunnel sharedTunnel].available)
    {
        OGListRow *system = [OGListRow rowWithTitle:OGLocalized(@"System.Title") action:nil];
        system.detail = OGLocalized(@"System.Info");
        system.wrapsDetail = YES;
        system.toggle = @([OGSystemTunnel sharedTunnel].enabled);
        system.toggled = ^(BOOL value) { [self changeSystemTunnel:value]; };
        [rows addObject:system];
    }
    if ([OGSafariHelper available])
    {
        OGListRow *safari = [OGListRow rowWithTitle:OGLocalized(@"Safari.Title") action:nil];
        safari.detail = OGLocalized(@"Safari.Info");
        safari.wrapsDetail = YES;
        safari.toggle = @([OGSafariHelper enabled]);
        safari.toggled = ^(BOOL value) { [self changeSafari:value]; };
        [rows addObject:safari];
    }
    OGListRow *line = [OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"Line.Title") action:^{ [self presentLineEditor]; }];
    line.value = [OGRules lineDownload] == 0.0 && [OGRules lineUpload] == 0.0 ? OGLocalized(@"Line.Unknown") : [NSString stringWithFormat:@"%g / %g", [OGRules lineDownload], [OGRules lineUpload]];
    line.opensMore = YES;
    [rows addObject:line];
    return rows;
}

- (NSArray *)buildSections
{
    NSMutableArray *rows = [NSMutableArray array];
    NSString *version = [OGUpdateCheck newVersion];
    if (version != nil)
    {
        OGListRow *release = [OGListRow rowWithIcon:OGIconReload title:[NSString stringWithFormat:OGLocalized(@"Update.Available"), version] action:^{ [OGUpdateCheck present]; }];
        release.detail = [OGUpdateCheck stateText];
        release.wrapsDetail = YES;
        [rows addObject:release];
    }
    if ([OGTransferCoordinator sharedCoordinator].available)
        [rows addObject:[OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"Main.Transfer") action:^{ [[OGTransferCoordinator sharedCoordinator] begin]; }]];
    if ([OGSenkoTransfer available])
        [rows addObject:[OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"Senko.Transfer") action:^{ [OGSenkoTransfer begin]; }]];
    if ([OGVlessCoreTransfer available])
        [rows addObject:[OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"VlessCore.Transfer") action:^{ [OGVlessCoreTransfer begin]; }]];
    OGListRow *rules = [OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"Rules.Title") action:^{ [[[OGRulesSheet alloc] initWithFrame:CGRectZero] present]; }];
    rules.value = [OGRulesSheet summary];
    rules.opensMore = YES;
    OGListRow *network = [OGListRow rowWithIcon:OGIconGlobe title:OGLocalized(@"Network.Title") action:^{ [[[OGNetworkSheet alloc] initWithFrame:CGRectZero] present]; }];
    network.opensMore = YES;
    OGListRow *connections = [OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"Connections.Title") action:^{ [[[OGConnectionsSheet alloc] initWithFrame:CGRectZero] present]; }];
    connections.opensMore = YES;
    OGListRow *usage = [OGListRow rowWithIcon:OGIconMenu title:OGLocalized(@"Usage.Title") action:^{ [[[OGUsageSheet alloc] initWithFrame:CGRectZero] present]; }];
    usage.opensMore = YES;
    [rows insertObjects:@[rules, network, connections, usage] atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 4)]];
    [rows addObjectsFromArray:[self connectionRows]];
    OGListRow *report = [OGListRow rowWithIcon:OGIconSupport title:OGLocalized(@"Report.Title") action:^{ [OGMenuSheet presentReport]; }];
    report.opensMore = YES;
    [rows addObject:report];
    return @[
        [OGListSection sectionWithHeader:nil footer:OGLocalized(@"Main.MenuInfo") rows:rows],
        [OGListSection sectionWithHeader:nil footer:nil rows:[self deviceRows]],
        [OGListSection sectionWithHeader:nil footer:[OGMenuSheet signature] rows:@[]]
    ];
}

+ (void)takeReport:(void (^)(NSString *report))completion
{
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *report = [[OGSystemTunnel sharedTunnel] reportWithState:[[OGCoreClient sharedClient] report]];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            if (report.length == 0)
                [OGToast showText:OGLocalized(@"Error.Service")];
            else
                completion(report);
        });
    });
}

+ (void)sendReport:(NSString *)report
{
    BOOL sharesPasteboard = OGPlatformMajorVersion() < 10;
    if (sharesPasteboard)
        [UIPasteboard removePasteboardWithName:OGCoreReportPasteboardName];
    UIPasteboard *pasteboard = sharesPasteboard ? [UIPasteboard pasteboardWithName:OGCoreReportPasteboardName create:YES] : [UIPasteboard generalPasteboard];
    if (sharesPasteboard)
        pasteboard.persistent = YES;
    [pasteboard setData:[report dataUsingEncoding:NSUTF8StringEncoding] forPasteboardType:OGCoreReportPasteboardType];
    OGOpenLink([OGCoreTransfer reportRequest], ^{ [OGToast showText:OGLocalized(@"Transfer.NoOnegram")]; });
}

+ (void)presentReport
{
    NSArray *rows = @[
        [OGListRow rowWithIcon:OGIconSupport title:OGLocalized(@"Report.Send") action:^
        {
            [self takeReport:^(NSString *report) { [self sendReport:report]; }];
        }],
        [OGListRow rowWithIcon:OGIconCopy title:OGLocalized(@"Report.Copy") action:^
        {
            [self takeReport:^(NSString *report)
            {
                [UIPasteboard generalPasteboard].string = report;
                [OGToast showText:OGLocalized(@"Common.Copied")];
            }];
        }]
    ];
    [[OGListSheet promptWithTitle:OGLocalized(@"Report.Title") message:OGLocalized(@"Report.Info") rows:rows] present];
}

@end
