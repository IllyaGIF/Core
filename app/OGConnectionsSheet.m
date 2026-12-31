#import "OGConnectionsSheet.h"
#import "OGProgramList.h"
#import "OGToast.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGRules.h"
#import "../shared/OGServiceChannel.h"

static const NSTimeInterval OGConnectionsInterval = 2.0;

@interface OGConnectionsSheet ()
{
    NSArray *_connections;
    NSDictionary *_programs;
    BOOL _loaded;
    BOOL _loading;
}

@end

@implementation OGConnectionsSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.title = OGLocalized(@"Connections.Title");
        self.searchHint = OGLocalized(@"Servers.Search");
        __unsafe_unretained OGConnectionsSheet *sheet = self;
        self.sections = ^NSArray *
        {
            return [sheet buildSections];
        };
        [OGProgramList loadIndex:^(NSDictionary *programs)
        {
            self->_programs = programs;
            [self reload];
        }];
    }
    return self;
}

- (void)didMoveToWindow
{
    [super didMoveToWindow];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(update) object:nil];
    if (self.window != nil)
        [self update];
}

- (void)update
{
    if (self.window == nil)
        return;
    [self performSelector:@selector(update) withObject:nil afterDelay:OGConnectionsInterval];
    if (_loading || self.interacting || [UIApplication sharedApplication].applicationState != UIApplicationStateActive)
        return;
    _loading = YES;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSArray *connections = [[OGCoreClient sharedClient] connections];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            self->_loading = NO;
            self->_loaded = YES;
            self->_connections = connections;
            if (self.window != nil && !self.interacting)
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

- (NSString *)titleOfRoute:(NSString *)route
{
    if ([route isEqualToString:OGConnectionRouteBlock])
        return OGLocalized(@"Connections.Blocked");
    return OGLocalized([route isEqualToString:OGConnectionRouteDirect] ? @"Connections.Direct" : @"Connections.Tunnel");
}

- (OGListRow *)rowForConnection:(NSDictionary *)connection
{
    NSString *name = connection[OGConnectionNameKey], *address = connection[OGConnectionAddressKey];
    NSString *title = name.length != 0 ? name : address;
    NSString *route = connection[OGConnectionRouteKey];
    BOOL blocked = [route isEqualToString:OGConnectionRouteBlock];
    OGListRow *row = [OGListRow rowWithTitle:title action:^{ [self presentConnection:connection title:title]; }];
    NSMutableArray *parts = [NSMutableArray arrayWithObject:[self titleOfRoute:route]];
    if (![connection[OGConnectionProtocolKey] isEqualToString:@"DNS"])
    {
        [parts insertObject:[self titleOfProgram:connection[OGConnectionProgramKey]] atIndex:0];
        [parts addObject:[NSString stringWithFormat:@"%@ %@", connection[OGConnectionProtocolKey], connection[OGConnectionPortKey]]];
    }
    if (!blocked)
        [parts addObject:[NSString stringWithFormat:@"↓ %@ ↑ %@", OGTrafficText([connection[OGConnectionIncomingKey] longLongValue]), OGTrafficText([connection[OGConnectionOutgoingKey] longLongValue])]];
    row.detail = [parts componentsJoinedByString:@" · "];
    row.detailColor = blocked ? OGBadColor() : nil;
    row.image = [(OGProgram *)_programs[connection[OGConnectionProgramKey]] icon];
    return row;
}

- (NSArray *)buildSections
{
    if (!_loaded)
        return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(@"Common.Loading") rows:@[]]];
    NSMutableArray *active = [NSMutableArray array];
    NSMutableArray *finished = [NSMutableArray array];
    NSString *search = self.searchText;
    for (NSDictionary *connection in _connections)
    {
        OGListRow *row = [self rowForConnection:connection];
        if (search.length != 0 && [row.title rangeOfString:search options:NSCaseInsensitiveSearch].location == NSNotFound && [row.detail rangeOfString:search options:NSCaseInsensitiveSearch].location == NSNotFound)
            continue;
        [[connection[OGConnectionClosedKey] boolValue] ? finished : active addObject:row];
    }
    if (active.count + finished.count == 0)
        return @[[OGListSection sectionWithHeader:nil footer:OGLocalized(_connections == nil ? @"Error.Service" : search.length != 0 ? @"Servers.NotFound" : @"Connections.Empty") rows:@[]]];
    NSMutableArray *sections = [NSMutableArray array];
    if (active.count != 0)
        [sections addObject:[OGListSection sectionWithHeader:[NSString stringWithFormat:OGLocalized(@"Connections.Active"), (int)active.count] footer:OGLocalized(@"Connections.Info") rows:active]];
    if (finished.count != 0)
        [sections addObject:[OGListSection sectionWithHeader:OGLocalized(@"Connections.Finished") footer:nil rows:finished]];
    return sections;
}

- (NSString *)messageForConnection:(NSDictionary *)connection
{
    NSMutableArray *lines = [NSMutableArray array];
    if (![connection[OGConnectionProtocolKey] isEqualToString:@"DNS"])
    {
        [lines addObject:[self titleOfProgram:connection[OGConnectionProgramKey]]];
        [lines addObject:[NSString stringWithFormat:@"%@ · %@ %@", connection[OGConnectionAddressKey], connection[OGConnectionProtocolKey], connection[OGConnectionPortKey]]];
        [lines addObject:[NSString stringWithFormat:@"↓ %@  ↑ %@", OGTrafficText([connection[OGConnectionIncomingKey] longLongValue]), OGTrafficText([connection[OGConnectionOutgoingKey] longLongValue])]];
    }
    [lines addObject:[self titleOfRoute:connection[OGConnectionRouteKey]]];
    return [lines componentsJoinedByString:@"\n"];
}

- (OGListRow *)ruleRow:(NSString *)key icon:(OGIcon)icon action:(void (^)(void))action
{
    return [OGListRow rowWithIcon:icon title:OGLocalized(key) action:^
    {
        action();
        [OGToast showText:OGLocalized(@"Connections.RuleAdded")];
    }];
}

- (void)presentConnection:(NSDictionary *)connection title:(NSString *)title
{
    NSMutableArray *rows = [NSMutableArray array];
    NSArray *choices = @[@[@"Connections.MakeDirect", @(OGIconMove), @(OGRuleActionDirect)], @[@"Connections.MakeTunnel", @(OGIconGlobe), @(OGRuleActionTunnel)], @[@"Connections.MakeBlock", @(OGIconClose), @(OGRuleActionBlock)]];
    for (NSArray *choice in choices)
    {
        NSDictionary *item = [OGRules itemFromText:title action:(OGRuleAction)[choice[2] integerValue]];
        if (item != nil)
            [rows addObject:[self ruleRow:choice[0] icon:(OGIcon)[choice[1] integerValue] action:^{ [OGRules addItems:@[item]]; }]];
    }
    NSString *program = connection[OGConnectionProgramKey];
    if (_programs[program] != nil)
    {
        OGListRow *row = [OGListRow rowWithIcon:OGIconMenu title:[NSString stringWithFormat:OGLocalized(@"Connections.WholeProgram"), [self titleOfProgram:program]] action:^{ [self presentProgram:program]; }];
        row.opensMore = YES;
        [rows addObject:row];
    }
    [rows addObject:[OGListRow rowWithIcon:OGIconCopy title:OGLocalized(@"Connections.Copy") action:^
    {
        [UIPasteboard generalPasteboard].string = title;
        [OGToast showText:OGLocalized(@"Common.Copied")];
    }]];
    [[OGListSheet promptWithTitle:title message:[self messageForConnection:connection] rows:rows] present];
}

- (void)presentProgram:(NSString *)program
{
    NSMutableArray *rows = [NSMutableArray array];
    OGRuleAction current = [OGRules actionForProgram:program];
    for (NSArray *choice in @[@[@"Rules.Usual", @(OGRuleActionNone)], @[@"Rules.Direct", @(OGRuleActionDirect)], @[@"Rules.Tunnel", @(OGRuleActionTunnel)], @[@"Rules.Block", @(OGRuleActionBlock)]])
    {
        OGRuleAction action = (OGRuleAction)[choice[1] integerValue];
        OGListRow *row = [OGListRow rowWithTitle:OGLocalized(choice[0]) action:^{ [OGRules setAction:action forProgram:program]; }];
        row.checked = action == current;
        [rows addObject:row];
    }
    [[OGListSheet promptWithTitle:[self titleOfProgram:program] message:nil rows:rows] present];
}

@end
