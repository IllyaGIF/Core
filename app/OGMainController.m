#import "OGMainController.h"
#import "OGMenuSheet.h"
#import "OGLinkMonitor.h"
#import "OGListSheet.h"
#import "OGMarkView.h"
#import "OGModeSelector.h"
#import "OGServersSheet.h"
#import "OGStyle.h"
#import "OGTheme.h"
#import "OGToast.h"
#import "OGTorSheet.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGNetworkRules.h"
#import "OGTorSettings.h"
#import "OGPublicServers.h"
#import "OGVLESSTunnel.h"
#import "VLESSSubscriptions.h"

#import <QuartzCore/QuartzCore.h>

static const CGFloat OGMainInset = 20.0f;
static const CGFloat OGMainRowHeight = 48.0f;
static const CGFloat OGMainSelectorHeight = 42.0f;
static const CGFloat OGMainMaximumWidth = 420.0f;

@interface OGMainController ()
{
    OGMarkView *_markView;
    UIButton *_reconnectButton;
    UIButton *_menuButton;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    UIView *_healthDot;
    UILabel *_healthLabel;
    UILabel *_speedLabel;
    UIButton *_reportButton;
    OGModeSelector *_modeSelector;
    UIButton *_optionsButton;
    UILabel *_optionsTitle;
    UILabel *_optionsValue;
    UIImageView *_optionsArrow;
    UILabel *_modeInfo;
    OGLinkMonitor *_monitor;
    BOOL _explainedSafeStart;
}

@end

@implementation OGMainController

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _monitor.updated = nil;
    [_monitor stop];
}

- (UILabel *)addLabelWithFont:(UIFont *)font color:(UIColor *)color
{
    UILabel *label = OGMakeLabel(font, color, NSTextAlignmentCenter);
    [self.view addSubview:label];
    return label;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = OGPageColor();
    self.view.clipsToBounds = YES;
    __unsafe_unretained OGMainController *controller = self;

    _markView = [[OGMarkView alloc] initWithFrame:CGRectZero];
    _markView.corePressed = ^{ [controller togglePower]; };
    _markView.modePressed = ^(OGOnegramCoreMode mode) { [controller connectWithMode:mode]; };
    [self.view addSubview:_markView];
    for (NSNumber *direction in @[@(UISwipeGestureRecognizerDirectionLeft), @(UISwipeGestureRecognizerDirectionRight)])
    {
        UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(markSwiped:)];
        swipe.direction = [direction unsignedIntegerValue];
        [_markView addGestureRecognizer:swipe];
    }

    _reconnectButton = OGMakeIconButton(OGIconReload, OGLocalized(@"OnegramCore.Reconnect"), self, @selector(reconnectPressed));
    [self.view addSubview:_reconnectButton];
    _menuButton = OGMakeIconButton(OGIconMenu, OGLocalized(@"Main.Menu"), self, @selector(menuPressed));
    [self.view addSubview:_menuButton];
    _reportButton = OGMakeIconButton(OGIconSupport, OGLocalized(@"Report.Button"), self, @selector(reportPressed));
    [self.view addSubview:_reportButton];

    _titleLabel = [self addLabelWithFont:[UIFont boldSystemFontOfSize:24.0f] color:OGTextColor()];
    _detailLabel = [self addLabelWithFont:[UIFont systemFontOfSize:15.0f] color:OGSecondaryColor()];
    _detailLabel.numberOfLines = 2;
    _healthDot = [[UIView alloc] initWithFrame:CGRectZero];
    _healthDot.layer.cornerRadius = 4.0f;
    [self.view addSubview:_healthDot];
    _healthLabel = [self addLabelWithFont:[UIFont systemFontOfSize:15.0f] color:OGSecondaryColor()];
    _speedLabel = [self addLabelWithFont:[UIFont systemFontOfSize:13.0f] color:OGSecondaryColor()];

    _modeSelector = [[OGModeSelector alloc] initWithFrame:CGRectZero];
    _modeSelector.selected = ^(OGOnegramCoreMode mode) { [controller chooseMode:mode]; };
    [self.view addSubview:_modeSelector];

    _optionsButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _optionsButton.backgroundColor = OGFillColor();
    _optionsButton.layer.cornerRadius = 12.0f;
    [_optionsButton addTarget:self action:@selector(optionsPressed) forControlEvents:UIControlEventTouchUpInside];
    [_optionsButton addTarget:self action:@selector(optionsTouched) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [_optionsButton addTarget:self action:@selector(optionsReleased) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchDragExit | UIControlEventTouchCancel];
    [self.view addSubview:_optionsButton];
    _optionsTitle = OGMakeLabel(OGRegularFont(16.0f), OGTextColor(), NSTextAlignmentLeft);
    [_optionsButton addSubview:_optionsTitle];
    _optionsValue = OGMakeLabel(OGRegularFont(16.0f), OGSecondaryColor(), NSTextAlignmentRight);
    [_optionsButton addSubview:_optionsValue];
    _optionsArrow = [[UIImageView alloc] initWithImage:OGIconImage(OGIconChevron, OGSecondaryColor())];
    [_optionsButton addSubview:_optionsArrow];
    _modeInfo = [self addLabelWithFont:OGRegularFont(13.0f) color:OGSecondaryColor()];
    _modeInfo.numberOfLines = 3;

    _monitor = [[OGLinkMonitor alloc] init];
    _monitor.updated = ^{ [controller updateLink]; };

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    for (NSString *name in @[OGOnegramCoreDidChangeNotification, VLESSSubscriptionsDidChangeNotification, OGPublicServersDidChangeNotification, OGTorSettingsDidChangeNotification])
        [center addObserver:self selector:@selector(statusDidChange) name:name object:nil];
    [center addObserver:self selector:@selector(startMonitor) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:_monitor selector:@selector(stop) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [self updateAnimated:NO];
}

- (UIStatusBarStyle)preferredStatusBarStyle
{
    return [OGTheme statusBarStyle];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self layoutContent];
    [_monitor start];
}

- (void)startMonitor
{
    [_monitor start];
}

- (void)willAnimateRotationToInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration
{
    [super willAnimateRotationToInterfaceOrientation:orientation duration:duration];
    [self layoutContent];
}

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    dispatch_async(dispatch_get_main_queue(), ^{ [OGTheme systemDidChange]; });
    [self layoutContent];
}

- (void)layoutContent
{
    CGSize size = self.view.bounds.size;
    CGFloat top = [OGSheet topInset];
    self.view.layer.cornerRadius = top == 0.0f ? 6.0f : 0.0f;
    CGFloat width = MIN(size.width, OGMainMaximumWidth);
    CGFloat left = floorf((size.width - width) / 2.0f) + OGMainInset;
    CGFloat contentWidth = width - OGMainInset * 2.0f;
    _reconnectButton.frame = CGRectMake(6.0f, top + 2.0f, 44.0f, 44.0f);
    _menuButton.frame = CGRectMake(size.width - 50.0f, top + 2.0f, 44.0f, 44.0f);
    _reportButton.frame = CGRectMake(size.width - 94.0f, top + 2.0f, 44.0f, 44.0f);

    CGFloat optionsTop = size.height - MAX(16.0f, [OGSheet bottomInset]) - OGMainRowHeight;
    CGFloat selectorTop = optionsTop - 10.0f - OGMainSelectorHeight;
    CGFloat textTop = selectorTop - 18.0f - 76.0f;
    CGFloat markTop = top + 26.0f;
    CGFloat side = MIN(MIN(size.width, textTop - markTop + 28.0f), 460.0f);
    _markView.frame = CGRectMake(floorf((size.width - side) / 2.0f), floorf(markTop + (textTop - markTop - side) / 2.0f), side, side);

    _titleLabel.frame = CGRectMake(left, textTop, contentWidth, 30.0f);
    _detailLabel.frame = CGRectMake(left, textTop + 34.0f, contentWidth, MIN(40.0f, OGTextHeight(_detailLabel.text, _detailLabel.font, contentWidth)));
    _speedLabel.frame = CGRectMake(left, textTop + 58.0f, contentWidth, 18.0f);
    [self layoutHealth];
    _modeSelector.frame = CGRectMake(left, selectorTop, contentWidth, OGMainSelectorHeight);
    _optionsButton.frame = CGRectMake(left, optionsTop, contentWidth, OGMainRowHeight);
    _modeInfo.frame = CGRectMake(left, optionsTop, contentWidth, OGMainRowHeight);
    CGFloat titleWidth = MIN(contentWidth * 0.5f, OGTextWidth(_optionsTitle.text, _optionsTitle.font));
    _optionsTitle.frame = CGRectMake(16.0f, 13.0f, titleWidth, 22.0f);
    _optionsArrow.frame = CGRectMake(contentWidth - 34.0f, 12.0f, 24.0f, 24.0f);
    _optionsValue.frame = CGRectMake(26.0f + titleWidth, 13.0f, contentWidth - 38.0f - 26.0f - titleWidth, 22.0f);
}

- (void)layoutHealth
{
    CGFloat textWidth = OGTextWidth(_healthLabel.text, _healthLabel.font);
    CGFloat x = floorf((self.view.bounds.size.width - textWidth - 16.0f) / 2.0f);
    CGFloat y = CGRectGetMinY(_titleLabel.frame) + 34.0f;
    _healthDot.frame = CGRectMake(x, y + 6.0f, 8.0f, 8.0f);
    _healthLabel.frame = CGRectMake(x + 16.0f, y, textWidth, 20.0f);
}

- (void)statusDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        [self updateAnimated:YES];
        [self explainSafeStart];
    });
}

- (void)explainSafeStart
{
    if (![OGCoreClient sharedClient].startedSafely)
    {
        _explainedSafeStart = NO;
        return;
    }
    if (_explainedSafeStart)
        return;
    _explainedSafeStart = YES;
    NSArray *rows = @[
        [OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"SafeStart.Leave") action:^{ [[OGCoreClient sharedClient] leaveSafeStart]; }],
        [OGListRow rowWithIcon:OGIconSupport title:OGLocalized(@"Report.Title") action:^{ [OGMenuSheet presentReport]; }],
        [OGListRow rowWithIcon:OGIconClose title:OGLocalized(@"Transfer.Later") action:^{}]
    ];
    [[OGListSheet promptWithTitle:OGLocalized(@"SafeStart.Title") message:OGLocalized(@"SafeStart.Info") rows:rows] present];
}

- (OGOnegramCoreMode)displayedMode
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    return core.mode != OGOnegramCoreModeNone ? core.mode : core.preferredMode;
}

- (NSString *)torPhaseText:(NSString *)phase
{
    if ([phase hasPrefix:@"conn"] || [phase isEqualToString:@"handshake"] || [phase isEqualToString:@"onehop_create"])
        return OGLocalized(@"OnegramCore.TorPhase.Relay");
    if ([phase hasSuffix:@"_status"] || [phase isEqualToString:@"loading_keys"])
        return OGLocalized(@"OnegramCore.TorPhase.Directory");
    if ([phase hasSuffix:@"_descriptors"] || [phase isEqualToString:@"enough_dirinfo"])
        return OGLocalized(@"OnegramCore.TorPhase.Relays");
    if ([phase hasPrefix:@"ap_"] || [phase isEqualToString:@"circuit_create"])
        return OGLocalized(@"OnegramCore.TorPhase.Circuit");
    return OGLocalized(@"State.Connecting");
}

- (NSString *)errorText:(NSError *)error
{
    if ([error.domain isEqualToString:@"OnegramTor"])
    {
        NSString *key = error.code == 4 ? @"OnegramCore.TorOptionsRejected" : error.code == 3 ? @"OnegramCore.TorBridgeFailed" : error.code == 2 ? @"OnegramCore.TorStalled" : @"OnegramCore.TorUnavailable";
        return OGLocalized(key);
    }
    if ([error.domain isEqualToString:@"Onegram.VLESS"])
    {
        NSString *reason = error.localizedDescription;
        if (error.code == OGVLESSFailureNoAnswer && reason.length != 0 && [reason rangeOfString:@"\n"].location == NSNotFound && [reason rangeOfString:error.domain].location == NSNotFound)
            return OGReasonText(reason);
        if (error.code == OGVLESSFailureAddressMissing)
            return OGLocalized(@"VLESS.AddressMissing");
        if (error.code == OGVLESSFailureEveryServer)
            return OGLocalized(@"VLESS.EveryServerFailed");
        if (error.code == OGVLESSFailureNoAnswer)
            return OGLocalized(@"VLESS.NoAnswer");
        if (error.code == OGVLESSFailurePublicServers)
            return OGLocalized(@"Public.NoneWorking");
        if (error.code == OGVLESSFailurePublicLists)
            return OGLocalized(@"Public.NoLists");
    }
    if ([error.domain isEqualToString:@"OGBypass"])
        return OGLocalized(@"Error.Bypass");
    if ([error.domain isEqualToString:@"AWGTunnel"] && error.code == 7)
        return OGLocalized(@"OnegramCore.HandshakeTimeout");
    NSString *stage = error.userInfo[@"OGWarpStage"];
    NSString *reason = OGReasonText(error.localizedDescription);
    return stage.length == 0 ? reason : [NSString stringWithFormat:@"%@ · %@", OGLocalized(stage), reason];
}

- (BOOL)showsRestrictionForMode:(OGOnegramCoreMode)mode
{
    return mode == OGOnegramCoreModeWARP || mode == OGOnegramCoreModeBypass || (mode == OGOnegramCoreModeVLESS && ![OGPublicServers enabled]);
}

- (NSString *)detailTextForStatus:(OGAppStatus)status
{
    NSString *text = [self plainDetailTextForStatus:status];
    BOOL blocked = [OGNetworkRules blocksUnprotected] && status.mode != OGOnegramCoreModeNone && status.state != OGOnegramCoreStateConnected && [text rangeOfString:@"\n"].location == NSNotFound;
    return blocked && OGTextWidth(text, _detailLabel.font) < _detailLabel.bounds.size.width ? [NSString stringWithFormat:@"%@\n%@", text, OGLocalized(@"Protection.Active")] : text;
}

- (NSString *)plainDetailTextForStatus:(OGAppStatus)status
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    if ([core.lastError.domain isEqualToString:OGCoreServiceErrorDomain])
        return core.lastError.localizedDescription;
    NSError *tunnelError = [OGCoreClient sharedClient].tunnelError;
    NSString *other = [OGCoreClient sharedClient].otherTunnel;
    if (other != nil && (tunnelError != nil || status.state == OGOnegramCoreStateFailed))
        return [NSString stringWithFormat:OGLocalized(@"Error.OtherTunnel"), other];
    if (tunnelError != nil)
        return [NSString stringWithFormat:OGLocalized(@"Error.Tunnel"), tunnelError.localizedDescription];
    if ([OGCoreClient sharedClient].restricted && [self showsRestrictionForMode:status.mode])
        return OGLocalized(@"Status.Restricted");
    if (status.state == OGOnegramCoreStateFailed)
        return [self errorText:core.lastError] ?: OGAppStateTitle(status.state);
    if (status.state != OGOnegramCoreStateConnecting)
        return OGAppStateTitle(status.state);
    if (status.mode == OGOnegramCoreModeBypass)
        return OGLocalized(@"Bypass.Checking");
    if (status.mode == OGOnegramCoreModeVLESS && [OGPublicServers enabled])
        return OGLocalized(@"Public.Searching");
    if (OGCoreHasMetrics(status.mode) && core.connectionMetrics.offline)
        return OGLocalized(@"OnegramCore.Offline");
    if (status.mode == OGOnegramCoreModeTor && core.torProgress != 0)
        return [NSString stringWithFormat:@"%@ · %lu%%", [self torPhaseText:core.torPhase], (unsigned long)core.torProgress];
    if (status.mode == OGOnegramCoreModeWARP && core.connectionMetrics.attempt > 1)
        return [NSString stringWithFormat:OGLocalized(@"OnegramCore.Attempt"), (unsigned long)core.connectionMetrics.attempt];
    return OGAppStateTitle(status.state);
}

- (void)updateAnimated:(BOOL)animated
{
    OGAppStatus status = OGAppStatusCurrent();
    OGOnegramCoreMode mode = [self displayedMode];
    BOOL active = status.mode != OGOnegramCoreModeNone;
    [_markView setStatus:status animated:animated];
    [_modeSelector setMode:mode active:active animated:animated];
    _titleLabel.text = OGAppModeTitle(status.mode);
    _reconnectButton.hidden = !active;
    BOOL hasServers = mode == OGOnegramCoreModeVLESS;
    BOOL hasOptions = hasServers || mode == OGOnegramCoreModeTor;
    _optionsButton.hidden = !hasOptions;
    _modeInfo.hidden = hasOptions;
    _modeInfo.text = OGLocalized(mode == OGOnegramCoreModeWARP ? @"OnegramCore.WarpInfo" : @"OnegramCore.BypassInfo");
    _optionsTitle.text = OGLocalized(hasServers ? @"VLESS.Title" : @"Tor.Options");
    _optionsValue.text = hasServers ? [OGServersSheet selectedServerTitle] : [OGTorSheet summary];
    _optionsButton.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", _optionsTitle.text, _optionsValue.text];
    [self updateLink];
    [self layoutContent];
}

- (void)updateLink
{
    OGAppStatus status = OGAppStatusCurrent();
    BOOL connected = status.state == OGOnegramCoreStateConnected && [OGCoreClient sharedClient].tunnelError == nil;
    _detailLabel.hidden = connected;
    _healthDot.hidden = !connected;
    _healthLabel.hidden = !connected;
    _speedLabel.hidden = !connected;
    _reportButton.hidden = connected || ![OGCoreClient sharedClient].reportSuggested;
    if (!connected)
    {
        NSString *detail = [self detailTextForStatus:status];
        if (![detail isEqualToString:_detailLabel.text])
        {
            _detailLabel.text = detail;
            [self layoutContent];
        }
        return;
    }
    UIColor *color = OGSecondaryColor();
    NSString *text = OGLocalized(@"OnegramCore.Sheet.HealthChecking");
    switch (_monitor.quality)
    {
        case OGLinkQualityGood:
            color = OGGoodColor();
            text = [NSString stringWithFormat:OGLocalized(@"OnegramCore.Sheet.HealthGood"), (int)_monitor.latency];
            break;
        case OGLinkQualityFair:
            color = OGFairColor();
            text = [NSString stringWithFormat:OGLocalized(@"OnegramCore.Sheet.HealthFair"), (int)_monitor.latency];
            break;
        case OGLinkQualityPoor:
            color = OGBadColor();
            text = [NSString stringWithFormat:OGLocalized(@"OnegramCore.Sheet.HealthPoor"), (int)_monitor.latency];
            break;
        case OGLinkQualityNoResponse:
            color = OGBadColor();
            text = OGLocalized(@"Link.NoResponse");
            break;
        default:
            break;
    }
    _healthDot.backgroundColor = color;
    _healthLabel.text = text;
    NSString *duration = _monitor.durationText;
    _speedLabel.text = duration == nil ? _monitor.speedText : [NSString stringWithFormat:@"%@   %@", _monitor.speedText, duration];
    [self layoutHealth];
}

- (void)togglePower
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    if (core.mode != OGOnegramCoreModeNone)
        [core setMode:OGOnegramCoreModeNone];
    else
        [self connectWithMode:core.preferredMode];
}

- (BOOL)needsServersForMode:(OGOnegramCoreMode)mode
{
    return mode == OGOnegramCoreModeVLESS && ![OGPublicServers enabled] && [[VLESSSubscriptions shared] allLines].count == 0;
}

- (void)connectWithMode:(OGOnegramCoreMode)mode
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    if ([self needsServersForMode:mode])
    {
        if (core.mode == OGOnegramCoreModeNone)
            [core setPreferredMode:mode];
        [self presentServersConnecting:YES];
    }
    else if (core.mode != mode)
        [core setMode:mode];
    else if (core.state == OGOnegramCoreStateFailed)
        [core reconnect];
}

- (void)chooseMode:(OGOnegramCoreMode)mode
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    if (core.mode != OGOnegramCoreModeNone)
        [self connectWithMode:mode];
    else
        [core setPreferredMode:mode];
}

- (void)markSwiped:(UISwipeGestureRecognizer *)recognizer
{
    [self chooseMode:[_modeSelector modeBesideCurrent:recognizer.direction == UISwipeGestureRecognizerDirectionLeft ? 1 : -1]];
}

- (void)presentServersConnecting:(BOOL)connects
{
    OGServersSheet *sheet = [[OGServersSheet alloc] initWithFrame:CGRectZero];
    sheet.connectsAfterAdding = connects;
    [sheet present];
}

- (void)optionsTouched
{
    _optionsButton.backgroundColor = OGPressedColor();
}

- (void)optionsReleased
{
    _optionsButton.backgroundColor = OGFillColor();
}

- (void)optionsPressed
{
    if ([self displayedMode] == OGOnegramCoreModeTor)
        [[[OGTorSheet alloc] initWithFrame:CGRectZero] present];
    else
        [self presentServersConnecting:NO];
}

- (void)reconnectPressed
{
    [[OGOnegramCore sharedCore] reconnect];
}

- (void)reportPressed
{
    [OGMenuSheet presentReport];
}

- (void)menuPressed
{
    [[[OGMenuSheet alloc] initWithFrame:CGRectZero] present];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation
{
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || orientation == UIInterfaceOrientationPortrait;
}

@end
