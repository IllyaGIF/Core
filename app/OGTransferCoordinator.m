#import "OGTransferCoordinator.h"
#import "OGLinkOpener.h"
#import "OGListSheet.h"
#import "OGSenkoTransfer.h"
#import "OGVlessCoreTransfer.h"
#import "OGToast.h"

#import "OGCoreTransfer.h"
#import "VLESSSubscriptions.h"

#import <UIKit/UIKit.h>

NSString *const OGTransferDidFinishNotification = @"OGTransferDidFinishNotification";

static NSString *const OGTransferOfferedKey = @"OGTransferOffered";
static NSString *const OGTransferFinishedKey = @"OGTransferFinished";

@implementation OGTransferCoordinator

+ (OGTransferCoordinator *)sharedCoordinator
{
    static OGTransferCoordinator *coordinator = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        coordinator = [[OGTransferCoordinator alloc] init];
    });
    return coordinator;
}

- (BOOL)available
{
    if ([[NSUserDefaults standardUserDefaults] boolForKey:OGTransferFinishedKey])
        return NO;
    return [[UIApplication sharedApplication] canOpenURL:[NSURL URLWithString:[OGCoreTransferOnegramScheme stringByAppendingString:@"://"]]];
}

- (void)offerIfNeeded
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:OGTransferOfferedKey] || !self.available)
    {
        [OGSenkoTransfer offerIfNeeded];
        [OGVlessCoreTransfer offerIfNeeded];
        return;
    }
    [defaults setBool:YES forKey:OGTransferOfferedKey];
    [defaults synchronize];
    NSArray *rows = @[
        [OGListRow rowWithIcon:OGIconMove title:NSLocalizedString(@"Transfer.Accept", nil) action:^{ [self begin]; }],
        [OGListRow rowWithIcon:OGIconClose title:NSLocalizedString(@"Transfer.Later", nil) action:^{}]
    ];
    [[OGListSheet promptWithTitle:NSLocalizedString(@"Transfer.Title", nil) message:NSLocalizedString(@"Transfer.Offer", nil) rows:rows] present];
}

- (void)showMessage:(NSString *)message
{
    [OGToast showText:message];
}

- (void)begin
{
    NSError *error = nil;
    NSURL *request = [OGCoreTransfer beginRequest:&error];
    if (request == nil)
        [self showMessage:error.localizedDescription];
    else
        OGOpenLink(request, ^{ [self showMessage:NSLocalizedString(@"Transfer.NoOnegram", nil)]; });
}

- (NSData *)takeSharedSettings
{
    UIPasteboard *pasteboard = [UIPasteboard pasteboardWithName:OGCoreTransferPasteboardName create:NO];
    NSData *sealed = [pasteboard dataForPasteboardType:OGCoreTransferPasteboardType];
    pasteboard.items = @[];
    return sealed;
}

- (BOOL)handleURL:(NSURL *)url
{
    if (![OGCoreTransfer isResponse:url])
        return NO;
    NSData *sealed = [OGCoreTransfer sealedSettingsFromResponse:url] ?: [self takeSharedSettings];
    if (sealed == nil)
    {
        [self showMessage:NSLocalizedString(@"Transfer.Empty", nil)];
        return YES;
    }
    NSError *error = nil;
    NSDictionary *settings = [OGCoreTransfer openSealedSettings:sealed error:&error];
    if (settings == nil)
    {
        [self showMessage:error.localizedDescription];
        return YES;
    }
    if (![OGCoreTransfer applySettings:settings error:&error])
    {
        [self showMessage:[NSString stringWithFormat:NSLocalizedString(@"Transfer.Partial", nil), error.localizedDescription]];
        return YES;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:YES forKey:OGTransferOfferedKey];
    [defaults setBool:YES forKey:OGTransferFinishedKey];
    [defaults synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:OGTransferDidFinishNotification object:self];
    [self showMessage:[NSString stringWithFormat:NSLocalizedString(@"Transfer.Done", nil), (int)[[VLESSSubscriptions shared] allLines].count]];
    return YES;
}

@end
