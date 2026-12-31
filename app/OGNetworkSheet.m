#import "OGNetworkSheet.h"
#import "OGTextSheet.h"
#import "OGToast.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGNetworkRules.h"

static NSString *OGNetworkActionTitle(OGNetworkAction action)
{
    return OGLocalized(action == OGNetworkActionConnect ? @"Network.Connect" : action == OGNetworkActionDisconnect ? @"Network.Disconnect" : @"Network.Keep");
}

@implementation OGNetworkSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"Network.Title");
        __unsafe_unretained OGNetworkSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        for (NSString *name in @[OGNetworkRulesDidChangeNotification, OGProtectionDidChangeNotification, OGSharingDidChangeNotification, OGOnegramCoreDidChangeNotification])
            [center addObserver:self selector:@selector(settingsDidChange) name:name object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)settingsDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        if (!self.interacting)
            [self reload];
    });
}

- (void)presentActionsWithTitle:(NSString *)title current:(OGNetworkAction)current forgets:(void (^)(void))forgets chosen:(void (^)(OGNetworkAction action))chosen
{
    NSMutableArray *rows = [NSMutableArray array];
    for (NSNumber *value in @[@(OGNetworkActionKeep), @(OGNetworkActionConnect), @(OGNetworkActionDisconnect)])
    {
        OGNetworkAction action = [value integerValue];
        OGListRow *row = [OGListRow rowWithTitle:OGNetworkActionTitle(action) action:^{ chosen(action); }];
        row.checked = action == current;
        [rows addObject:row];
    }
    if (forgets != nil)
    {
        OGListRow *row = [OGListRow rowWithTitle:OGLocalized(@"Common.Delete") action:^{ [OGListSheet confirmDeletionOf:title message:nil action:forgets]; }];
        row.destructive = YES;
        [rows addObject:row];
    }
    [[OGListSheet promptWithTitle:title message:nil rows:rows] present];
}

- (OGListRow *)rowWithTitle:(NSString *)title action:(OGNetworkAction)action forgets:(void (^)(void))forgets chosen:(void (^)(OGNetworkAction action))chosen
{
    OGListRow *row = [OGListRow rowWithTitle:title action:^{ [self presentActionsWithTitle:title current:action forgets:forgets chosen:chosen]; }];
    row.value = OGNetworkActionTitle(action);
    row.opensMore = YES;
    return row;
}

- (NSArray *)networkRows
{
    NSMutableArray *rows = [NSMutableArray array];
    [rows addObject:[self rowWithTitle:OGLocalized(@"Network.Mobile") action:[OGNetworkRules mobileAction] forgets:nil chosen:^(OGNetworkAction action) { [OGNetworkRules setMobileAction:action]; }]];
    [rows addObject:[self rowWithTitle:OGLocalized(@"Network.Wireless") action:[OGNetworkRules wirelessAction] forgets:nil chosen:^(OGNetworkAction action) { [OGNetworkRules setWirelessAction:action]; }]];
    NSDictionary *known = [OGNetworkRules knownNetworks];
    for (NSString *name in [[known allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
    {
        OGNetworkAction action = [OGNetworkRules actionForNetwork:name mobile:NO];
        [rows addObject:[self rowWithTitle:name action:action forgets:^{ [OGNetworkRules forgetNetwork:name]; } chosen:^(OGNetworkAction changed) { [OGNetworkRules setAction:changed forNetwork:name]; }]];
    }
    NSString *current = [OGCoreClient sharedClient].networkName;
    if (current != nil && known[current] == nil)
        [rows addObject:[OGListRow rowWithIcon:OGIconPlus title:[NSString stringWithFormat:OGLocalized(@"Network.AddCurrent"), current] action:^
        {
            [self presentActionsWithTitle:current current:OGNetworkActionKeep forgets:nil chosen:^(OGNetworkAction action) { [OGNetworkRules setAction:action forNetwork:current]; }];
        }]];
    [rows addObject:[OGListRow rowWithIcon:OGIconText title:OGLocalized(@"Network.AddByName") action:^{ [self presentNameEditor]; }]];
    return rows;
}

- (void)presentNameEditor
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Network.AddByName");
    sheet.hint = OGLocalized(@"Network.NameInfo");
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSString *name = [text stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        if (name.length == 0 || [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 32)
        {
            finish(OGLocalized(@"Network.NameInvalid"));
            return;
        }
        [OGNetworkRules setAction:OGNetworkActionDisconnect forNetwork:name];
        finish(nil);
    };
    [sheet present];
}

- (void)presentPasswordEditor
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Sharing.Password");
    sheet.hint = OGLocalized(@"Sharing.PasswordInfo");
    sheet.text = [OGNetworkRules sharingPassword];
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSString *password = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (password.length > 64 || [password rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound)
        {
            finish(OGLocalized(@"Sharing.PasswordInvalid"));
            return;
        }
        [OGNetworkRules setSharingPassword:password];
        finish(nil);
    };
    [sheet present];
}

- (void)presentPortEditor
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Sharing.Port");
    sheet.hint = OGLocalized(@"Sharing.PortInfo");
    sheet.text = [NSString stringWithFormat:@"%u", [OGNetworkRules sharingPort]];
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSInteger port = [text integerValue];
        if (port < 1024 || port > UINT16_MAX)
        {
            finish(OGLocalized(@"Sharing.PortInfo"));
            return;
        }
        [OGNetworkRules setSharingPort:(uint16_t)port];
        finish(nil);
    };
    [sheet present];
}

- (OGListRow *)copyRowWithTitle:(NSString *)title value:(NSString *)value
{
    OGListRow *row = [OGListRow rowWithTitle:title action:^
    {
        [UIPasteboard generalPasteboard].string = value;
        [OGToast showText:OGLocalized(@"Common.Copied")];
    }];
    row.value = value;
    return row;
}

- (OGListSection *)sharingSection
{
    OGCoreClient *client = [OGCoreClient sharedClient];
    OGListRow *enabled = [OGListRow rowWithTitle:OGLocalized(@"Sharing.Title") action:nil];
    enabled.toggle = @([OGNetworkRules sharesConnection]);
    enabled.toggled = ^(BOOL value) { [OGNetworkRules setSharesConnection:value]; };
    if (![OGNetworkRules sharesConnection])
        return [OGListSection sectionWithHeader:nil footer:OGLocalized(@"Sharing.Info") rows:@[enabled]];
    NSMutableArray *rows = [NSMutableArray arrayWithObject:enabled];
    for (NSString *address in client.sharingAddresses)
    {
        [rows addObject:[self copyRowWithTitle:OGLocalized(@"Sharing.Address") value:address]];
        [rows addObject:[self copyRowWithTitle:OGLocalized(@"Sharing.Configuration") value:[NSString stringWithFormat:@"http://%@:%u/core.pac", address, [OGNetworkRules sharingPort]]]];
    }
    OGListRow *port = [OGListRow rowWithTitle:OGLocalized(@"Sharing.Port") action:^{ [self presentPortEditor]; }];
    port.value = [NSString stringWithFormat:@"%u", [OGNetworkRules sharingPort]];
    port.opensMore = YES;
    [rows addObject:port];
    NSString *secret = [OGNetworkRules sharingPassword];
    if (secret.length != 0)
        [rows addObject:[self copyRowWithTitle:OGLocalized(@"Sharing.User") value:@"core"]];
    OGListRow *password = [OGListRow rowWithTitle:OGLocalized(@"Sharing.Password") action:^{ [self presentPasswordEditor]; }];
    password.value = secret.length == 0 ? OGLocalized(@"Sharing.NoPassword") : secret;
    password.valueColor = secret.length == 0 ? OGBadColor() : nil;
    password.opensMore = YES;
    [rows addObject:password];
    NSError *error = client.sharingError;
    NSString *footer = error != nil ? [NSString stringWithFormat:OGLocalized(@"Sharing.Failed"), error.localizedDescription] : OGLocalized(client.sharingAddresses.count == 0 ? @"Sharing.NoNetwork" : @"Sharing.HowTo");
    return [OGListSection sectionWithHeader:nil footer:footer rows:rows];
}

- (NSArray *)buildSections
{
    OGListRow *protection = [OGListRow rowWithTitle:OGLocalized(@"Protection.Title") action:nil];
    protection.toggle = @([OGNetworkRules blocksUnprotected]);
    protection.toggled = ^(BOOL value) { [OGNetworkRules setBlocksUnprotected:value]; };
    return @[
        [OGListSection sectionWithHeader:nil footer:OGLocalized(@"Protection.Info") rows:@[protection]],
        [OGListSection sectionWithHeader:OGLocalized(@"Network.Rules") footer:OGLocalized(@"Network.Info") rows:[self networkRows]],
        [self sharingSection]
    ];
}

@end
