#import "OGRulesSheet.h"
#import "OGProgramList.h"
#import "OGTextSheet.h"
#import "OGToast.h"

#import "../shared/OGRoutingProfile.h"
#import "../shared/OGRules.h"
#import "VLESSSubscriptions.h"

static NSString *OGRuleActionTitle(OGRuleAction action)
{
    switch (action)
    {
        case OGRuleActionTunnel: return OGLocalized(@"Rules.Tunnel");
        case OGRuleActionDirect: return OGLocalized(@"Rules.Direct");
        case OGRuleActionBlock: return OGLocalized(@"Rules.Block");
        default: return OGLocalized(@"Rules.Usual");
    }
}

static NSString *OGRuleCountText(NSUInteger count)
{
    return count == 0 ? OGLocalized(@"Rules.None") : [NSString stringWithFormat:@"%lu", (unsigned long)count];
}

@interface OGObservedRulesSheet : OGListSheet

- (NSArray *)buildSections;

@end

@implementation OGObservedRulesSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        __unsafe_unretained OGObservedRulesSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(rulesDidChange) name:OGRulesDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)rulesDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self reload]; });
}

- (NSArray *)buildSections
{
    return @[];
}

@end

@interface OGProgramRulesSheet : OGObservedRulesSheet
{
    NSArray *_programs;
}

@end

@implementation OGProgramRulesSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"Rules.Programs");
        [OGProgramList load:^(NSArray *programs)
        {
            self->_programs = programs;
            [self reload];
        }];
    }
    return self;
}

- (void)presentActionsForProgram:(OGProgram *)program
{
    NSString *identifier = program.identifier;
    OGRuleAction current = [OGRules actionForProgram:identifier];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSNumber *value in @[@(OGRuleActionNone), @(OGRuleActionDirect), @(OGRuleActionTunnel), @(OGRuleActionBlock)])
    {
        OGRuleAction action = (OGRuleAction)[value integerValue];
        OGListRow *row = [OGListRow rowWithTitle:OGRuleActionTitle(action) action:^{ [OGRules setAction:action forProgram:identifier]; }];
        row.checked = action == current;
        [rows addObject:row];
    }
    [[OGListSheet promptWithTitle:program.title message:nil rows:rows] present];
}

- (NSArray *)buildSections
{
    if (_programs == nil)
        return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Common.Loading") rows:@[]]];
    NSMutableArray *rows = [NSMutableArray array];
    for (OGProgram *program in _programs)
    {
        OGRuleAction action = [OGRules actionForProgram:program.identifier];
        OGListRow *row = [OGListRow rowWithTitle:program.title action:^{ [self presentActionsForProgram:program]; }];
        row.image = program.icon;
        row.value = action == OGRuleActionNone ? nil : OGRuleActionTitle(action);
        row.opensMore = YES;
        [rows addObject:row];
    }
    return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(rows.count == 0 ? @"Rules.NoPrograms" : @"Rules.ProgramsInfo") rows:rows]];
}

@end

@interface OGActionRulesSheet : OGObservedRulesSheet

@property (nonatomic) OGRuleAction ruleAction;

@end

@implementation OGActionRulesSheet

+ (OGActionRulesSheet *)sheetWithAction:(OGRuleAction)action
{
    OGActionRulesSheet *sheet = [[OGActionRulesSheet alloc] initWithFrame:CGRectZero];
    sheet.ruleAction = action;
    sheet.title = OGRuleActionTitle(action);
    [sheet reload];
    return sheet;
}

- (NSString *)detailOfItem:(NSDictionary *)item
{
    switch ((OGRuleKind)[item[OGRuleKindKey] integerValue])
    {
        case OGRuleKindExactSite: return OGLocalized(@"Rules.Kind.Exact");
        case OGRuleKindWord: return OGLocalized(@"Rules.Kind.Word");
        case OGRuleKindPattern: return OGLocalized(@"Rules.Kind.Pattern");
        case OGRuleKindNetwork: return OGLocalized(@"Rules.Kind.Network");
        case OGRuleKindPort: return OGLocalized(@"Rules.Kind.Port");
        case OGRuleKindList: return OGLocalized(@"Rules.Kind.List");
        default: return nil;
    }
}

- (NSArray *)buildSections
{
    NSMutableArray *rows = [NSMutableArray arrayWithObject:[OGListRow rowWithIcon:OGIconPlus title:OGLocalized(@"Rules.Add") action:^{ [self presentEditor]; }]];
    for (NSDictionary *item in [OGRules itemsWithAction:_ruleAction])
    {
        NSString *value = item[OGRuleValueKey];
        OGListRow *row = [OGListRow rowWithTitle:value action:nil];
        row.detail = [self detailOfItem:item];
        row.removed = ^{ [OGListSheet confirmDeletionOf:value message:nil action:^{ [OGRules removeItem:item]; }]; };
        [rows addObject:row];
    }
    return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Rules.ItemsInfo") rows:rows]];
}

- (void)presentEditor
{
    OGRuleAction action = _ruleAction;
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGRuleActionTitle(action);
    sheet.hint = OGLocalized(@"Rules.AddInfo");
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        NSMutableArray *items = [NSMutableArray array];
        NSString *invalid = nil;
        for (NSString *part in [text componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@", ;\t\r\n"]])
        {
            if (part.length == 0)
                continue;
            NSDictionary *item = [OGRules itemFromText:part action:action];
            if (item != nil)
                [items addObject:item];
            else if (invalid == nil)
                invalid = part;
        }
        if (invalid != nil || items.count == 0)
        {
            finish([NSString stringWithFormat:OGLocalized(@"Rules.Invalid"), invalid ?: @""]);
            return;
        }
        [OGRules addItems:items];
        finish(nil);
    };
    [sheet present];
}

@end

@interface OGRulesSheet ()

- (NSArray *)buildSections;

@end

@implementation OGRulesSheet

+ (NSString *)summary
{
    NSUInteger count = [OGRules items].count + ([OGRules russianSitesGoDirectly] ? 1 : 0) + ([OGRules blocksAdvertising] ? 1 : 0) + ([OGRules tunnelsOnlyChosen] ? 1 : 0) +
        ([OGRules profileText] != nil || [OGRules profileSubscription] != nil ? 1 : 0);
    return OGRuleCountText(count);
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"Rules.Title");
        __unsafe_unretained OGRulesSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(rulesDidChange) name:OGRulesDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(rulesDidChange) name:VLESSSubscriptionsInfoDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)rulesDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self reload]; });
}

- (OGListRow *)switchWithTitle:(NSString *)title value:(BOOL)value changed:(void (^)(BOOL value))changed
{
    OGListRow *row = [OGListRow rowWithTitle:title action:nil];
    row.toggle = @(value);
    row.toggled = changed;
    return row;
}

- (OGListRow *)rowForAction:(OGRuleAction)action
{
    OGListRow *row = [OGListRow rowWithTitle:OGRuleActionTitle(action) action:^{ [[OGActionRulesSheet sheetWithAction:action] present]; }];
    row.value = OGRuleCountText([OGRules itemsWithAction:action].count);
    row.opensMore = YES;
    return row;
}

- (NSArray *)profileRows
{
    NSMutableArray *rows = [NSMutableArray array];
    NSString *chosen = [OGRules profileSubscription];
    for (NSDictionary *subscription in [[VLESSSubscriptions shared] subscriptions])
    {
        OGRoutingProfile *profile = subscription[@"routing"] == nil ? nil : [OGRoutingProfile profileFromText:subscription[@"routing"]];
        if (profile == nil)
            continue;
        NSString *address = subscription[@"url"];
        BOOL checked = [address isEqualToString:chosen];
        OGListRow *row = [OGListRow rowWithTitle:subscription[@"title"] ?: profile.name action:^{ [OGRules setProfileSubscription:checked ? nil : address]; }];
        row.detail = [NSString stringWithFormat:OGLocalized(@"Rules.ProfileCount"), (int)profile.items.count];
        row.checked = checked;
        [rows addObject:row];
    }
    OGRoutingProfile *own = [OGRoutingProfile profileFromText:[OGRules profileText]];
    if (own != nil)
    {
        OGListRow *row = [OGListRow rowWithTitle:own.name action:^{ [OGRules setProfileSubscription:nil]; }];
        row.detail = [NSString stringWithFormat:OGLocalized(@"Rules.ProfileCount"), (int)own.items.count];
        row.checked = chosen == nil;
        row.removed = ^{ [OGListSheet confirmDeletionOf:own.name message:nil action:^{ [OGRules setProfileText:nil]; }]; };
        [rows addObject:row];
    }
    [rows addObject:[OGListRow rowWithIcon:OGIconPaste title:OGLocalized(@"Rules.ProfilePaste") action:^{ [self pasteProfile]; }]];
    return rows;
}

- (void)pasteProfile
{
    NSString *text = [UIPasteboard generalPasteboard].string;
    OGRoutingProfile *profile = [OGRoutingProfile profileFromText:text];
    if (profile == nil)
    {
        [OGToast showText:OGLocalized(@"Rules.ProfileInvalid")];
        return;
    }
    [OGRules setProfileText:text];
    [OGRules setProfileSubscription:nil];
    [OGToast showText:profile.skippedCount == 0 ? OGLocalized(@"Rules.ProfileAdded") : [NSString stringWithFormat:OGLocalized(@"Rules.ProfileSkipped"), (int)profile.skippedCount]];
}

- (void)presentNameServerEditor
{
    OGTextSheet *sheet = [[OGTextSheet alloc] initWithFrame:CGRectZero];
    sheet.title = OGLocalized(@"Rules.NameServer");
    sheet.hint = OGLocalized(@"Rules.NameServerInfo");
    sheet.text = [OGRules nameServer] ?: @"";
    sheet.saved = ^(NSString *text, void (^finish)(NSString *error))
    {
        if (text.length != 0 && ![OGRules nameServerIsValid:text])
        {
            finish(OGLocalized(@"Rules.NameServerInvalid"));
            return;
        }
        [OGRules setNameServer:text];
        finish(nil);
    };
    [sheet present];
}

- (NSArray *)buildSections
{
    NSArray *switches = @[
        [self switchWithTitle:OGLocalized(@"Rules.Russian") value:[OGRules russianSitesGoDirectly] changed:^(BOOL value) { [OGRules setRussianSitesGoDirectly:value]; }],
        [self switchWithTitle:OGLocalized(@"Rules.Advertising") value:[OGRules blocksAdvertising] changed:^(BOOL value) { [OGRules setBlocksAdvertising:value]; }],
        [self switchWithTitle:OGLocalized(@"Rules.Local") value:[OGRules localNetworkGoesDirectly] changed:^(BOOL value) { [OGRules setLocalNetworkGoesDirectly:value]; }],
        [self switchWithTitle:OGLocalized(@"Rules.OnlyChosen") value:[OGRules tunnelsOnlyChosen] changed:^(BOOL value) { [OGRules setTunnelsOnlyChosen:value]; }]
    ];
    OGListRow *programs = [OGListRow rowWithTitle:OGLocalized(@"Rules.Programs") action:^{ [[[OGProgramRulesSheet alloc] initWithFrame:CGRectZero] present]; }];
    NSUInteger count = 0;
    for (NSDictionary *item in [OGRules items])
        count += [item[OGRuleKindKey] integerValue] == OGRuleKindProgram ? 1 : 0;
    programs.value = OGRuleCountText(count);
    programs.opensMore = YES;
    OGListRow *server = [OGListRow rowWithTitle:OGLocalized(@"Rules.NameServer") action:^{ [self presentNameServerEditor]; }];
    server.value = [OGRules nameServer] ?: OGLocalized(@"Rules.NameServerAutomatic");
    server.opensMore = YES;
    OGListRow *atOnce = [self switchWithTitle:OGLocalized(@"Rules.AtOnce") value:[OGRules answersNamesAtOnce] changed:^(BOOL value) { [OGRules setAnswersNamesAtOnce:value]; }];
    return @[
        [OGListSection sectionWithHeader:nil footer:OGLocalized(@"Rules.SwitchesInfo") rows:switches],
        [OGListSection sectionWithHeader:OGLocalized(@"Rules.Own") footer:OGLocalized(@"Rules.Info") rows:@[[self rowForAction:OGRuleActionDirect], [self rowForAction:OGRuleActionBlock], [self rowForAction:OGRuleActionTunnel], programs]],
        [OGListSection sectionWithHeader:OGLocalized(@"Rules.Profile") footer:OGLocalized(@"Rules.ProfileInfo") rows:[self profileRows]],
        [OGListSection sectionWithHeader:OGLocalized(@"Rules.Names") footer:OGLocalized(@"Rules.AtOnceInfo") rows:@[server, atOnce]]
    ];
}

@end
