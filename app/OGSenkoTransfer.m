#import "OGSenkoTransfer.h"
#import "OGLinkOpener.h"
#import "OGListSheet.h"
#import "OGToast.h"
#import "OGTransferCoordinator.h"

#import "../shared/OGTunnelProtocol.h"
#import "VLESSConfig.h"
#import "VLESSSubscriptions.h"

#import <sys/socket.h>
#import <sys/time.h>
#import <sys/un.h>
#import <unistd.h>

static NSString *const OGSenkoProfilePath = @"/var/mobile/Library/Preferences/Senko/amneziawg.conf";
static NSString *const OGSenkoAddress = @"senko://";
static NSString *const OGSenkoFingerprintKey = @"OGSenkoTransferFingerprint";
static NSString *const OGSenkoExplainedKey = @"OGSenkoTransferExplained";

@implementation OGSenkoTransfer

+ (BOOL)installed
{
    return [[UIApplication sharedApplication] canOpenURL:[NSURL URLWithString:OGSenkoAddress]];
}

+ (NSData *)readAll:(int)descriptor length:(NSUInteger)length
{
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = data.mutableBytes;
    NSUInteger filled = 0;
    while (filled < length)
    {
        ssize_t count = recv(descriptor, bytes + filled, length - filled, 0);
        if (count <= 0)
            return nil;
        filled += (NSUInteger)count;
    }
    return data;
}

+ (NSString *)fetchLiveText
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, OGImportSocketPath, sizeof(address.sun_path));
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0)
        return nil;
    struct timeval timeout = {6, 0};
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    NSString *text = nil;
    uint8_t selector = OGImportSenkoConfig;
    if (connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0 &&
        send(descriptor, &selector, sizeof(selector), 0) == (ssize_t)sizeof(selector))
    {
        NSData *header = [self readAll:descriptor length:4];
        const uint8_t *size = header.bytes;
        NSUInteger length = header == nil ? 0 : (NSUInteger)(size[0] << 24 | size[1] << 16 | size[2] << 8 | size[3]);
        NSData *body = length != 0 && length <= OGImportSizeLimit ? [self readAll:descriptor length:length] : nil;
        if (body != nil)
            text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    }
    close(descriptor);
    return text;
}

+ (BOOL)available
{
    return [self installed];
}

+ (NSArray *)partsOfLine:(NSString *)line prefix:(NSString *)prefix
{
    if (![line hasPrefix:prefix])
        return nil;
    NSString *rest = [line substringFromIndex:prefix.length];
    NSRange space = [rest rangeOfString:@" "];
    return space.location == NSNotFound ? nil : @[[rest substringToIndex:space.location], [rest substringFromIndex:NSMaxRange(space)]];
}

+ (NSMutableDictionary *)subscriptionFromText:(NSString *)text
{
    NSRange space = [text rangeOfString:@" "];
    NSString *address = space.location == NSNotFound ? text : [text substringToIndex:space.location];
    NSString *title = space.location == NSNotFound ? @"" : [text substringFromIndex:NSMaxRange(space)];
    NSMutableDictionary *subscription = [NSMutableDictionary dictionaryWithObjectsAndKeys:address, @"url", [NSMutableArray array], @"lines", nil];
    if (title.length != 0)
        subscription[@"title"] = title;
    return subscription;
}

+ (NSDictionary *)settingsFromText:(NSString *)text manual:(NSMutableArray *)manual
{
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
    {
        NSArray *subscription = [self partsOfLine:raw prefix:@"SUB "];
        NSArray *server = [self partsOfLine:raw prefix:@"SRV "];
        if (subscription != nil)
            groups[subscription[0]] = [self subscriptionFromText:subscription[1]];
        else if (server != nil && [VLESSConfig configFromURI:server[1]] != nil)
            [groups[server[0]][@"lines"] ?: manual addObject:server[1]];
    }
    return @{@"manual": manual, @"subscriptions": [groups allValues]};
}

+ (BOOL)importText:(NSString *)text announce:(BOOL)announce
{
    NSMutableArray *manual = [NSMutableArray array];
    NSDictionary *settings = [self settingsFromText:text ?: @"" manual:manual];
    NSString *profile = [NSString stringWithContentsOfFile:OGSenkoProfilePath encoding:NSUTF8StringEncoding error:NULL];
    [manual addObjectsFromArray:[VLESSConfig linesFromText:profile ?: @""]];
    NSUInteger count = manual.count;
    for (NSDictionary *subscription in settings[@"subscriptions"])
        count += [subscription[@"lines"] count];
    if (count == 0 && [settings[@"subscriptions"] count] == 0)
    {
        if (announce)
            [OGToast showText:OGLocalized(@"Senko.Empty")];
        return NO;
    }
    NSString *error = nil;
    if (![[VLESSSubscriptions shared] mergeTransferredState:settings error:&error])
    {
        if (announce)
            [OGToast showText:OGReasonText(error)];
        return NO;
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:OGTransferDidFinishNotification object:nil];
    [OGToast showText:[NSString stringWithFormat:OGLocalized(@"Senko.Done"), (int)count, (int)[settings[@"subscriptions"] count]]];
    return YES;
}

+ (void)explain
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:YES forKey:OGSenkoExplainedKey];
    [defaults synchronize];
    NSArray *rows = @[[OGListRow rowWithIcon:OGIconMove title:OGLocalized(@"Senko.Open") action:^
    {
        OGOpenLink([NSURL URLWithString:OGSenkoAddress], ^{ [OGToast showText:OGLocalized(@"Senko.NotOpened")]; });
    }]];
    [[OGListSheet promptWithTitle:OGLocalized(@"Senko.Title") message:OGLocalized(@"Senko.NoAccess") rows:rows] present];
}

+ (void)offerIfNeeded
{
    if (![self installed])
        return;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *text = [self fetchLiveText];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            if (text.length == 0)
            {
                if (![defaults boolForKey:OGSenkoExplainedKey])
                    [self explain];
                return;
            }
            NSString *fingerprint = [NSString stringWithFormat:@"%lu:%lu", (unsigned long)text.length, (unsigned long)text.hash];
            if ([fingerprint isEqualToString:[defaults objectForKey:OGSenkoFingerprintKey]])
                return;
            [defaults setObject:fingerprint forKey:OGSenkoFingerprintKey];
            [defaults synchronize];
            [self importText:text announce:NO];
        });
    });
}

+ (void)begin
{
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *text = [self fetchLiveText];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast hideProgress];
            if (text.length == 0)
                [self explain];
            else
                [self importText:text announce:YES];
        });
    });
}

@end
