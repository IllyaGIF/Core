#import "OGWelcomeSheet.h"
#import "OGAppStatus.h"
#import "OGMainController.h"

#import "VLESSSubscriptions.h"

static NSString *const OGWelcomeShownKey = @"OGWelcomeShown";

@implementation OGWelcomeSheet

+ (BOOL)presentIfNeeded
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:OGWelcomeShownKey])
        return NO;
    [defaults setBool:YES forKey:OGWelcomeShownKey];
    [defaults synchronize];
    if ([[VLESSSubscriptions shared] allLines].count != 0)
        return NO;
    [self presentGuide];
    return YES;
}

+ (void)presentGuide
{
    OGWelcomeSheet *sheet = [[OGWelcomeSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Welcome.Title");
    sheet.message = OGLocalized(@"Welcome.Message");
    sheet.dismissesOnAction = YES;
    __unsafe_unretained OGWelcomeSheet *shown = sheet;
    sheet.sections = ^NSArray *
    {
        return [shown buildSections];
    };
    [sheet reload];
    [sheet present];
}

- (OGListRow *)rowForMode:(OGOnegramCoreMode)mode info:(NSString *)key
{
    OGListRow *row = [OGListRow rowWithTitle:OGAppModeTitle(mode) action:^
    {
        UIViewController *controller = [UIApplication sharedApplication].delegate.window.rootViewController;
        if ([controller isKindOfClass:[OGMainController class]])
            [(OGMainController *)controller connectWithMode:mode];
    }];
    row.detail = OGLocalized(key);
    row.wrapsDetail = YES;
    row.opensMore = YES;
    return row;
}

- (NSArray *)buildSections
{
    NSArray *modes = @[
        [self rowForMode:OGOnegramCoreModeBypass info:@"Welcome.Bypass"],
        [self rowForMode:OGOnegramCoreModeWARP info:@"Welcome.WARP"],
        [self rowForMode:OGOnegramCoreModeVLESS info:@"Welcome.VLESS"],
        [self rowForMode:OGOnegramCoreModeTor info:@"Welcome.Tor"]
    ];
    return @[
        [OGListSection sectionWithHeader:OGLocalized(@"Welcome.Choose") footer:OGLocalized(@"Welcome.Info") rows:modes]
    ];
}

@end
