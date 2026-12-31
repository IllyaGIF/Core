#import "OGRespring.h"
#import "OGListSheet.h"
#import "OGSafariHelper.h"
#import "OGToast.h"

#import "../shared/OGNetworkRules.h"
#import "../shared/OGStatusBarMode.h"
#import "OGPlatformVersion.h"

#import <errno.h>
#import <notify.h>
#import <signal.h>
#import <sys/sysctl.h>

static NSString *const OGRespringOfferedKey = @"OGRespring.offered";
static const NSInteger OGRespringLastVersion = 12;
static const NSTimeInterval OGRespringDelay = 0.4;

@implementation OGRespring

+ (BOOL)needed
{
    if (OGPlatformMajorVersion() > OGRespringLastVersion || ![[NSFileManager defaultManager] fileExistsAtPath:@OGStatusBarLibrary] ||
        ![OGSafariHelper installed] || ![OGNetworkRules showsModeInStatusBar])
        return NO;
    if ([[NSDictionary dictionaryWithContentsOfFile:@OGStatusBarStartsPath][@OGStatusBarBlockedKey] boolValue])
        return NO;
    static int token = 0;
    static BOOL registered = NO;
    if (!registered)
        registered = notify_register_check(OGStatusBarReadyName, &token) == NOTIFY_STATUS_OK;
    uint64_t generation = 0;
    return registered && notify_get_state(token, &generation) == NOTIFY_STATUS_OK && generation != OGStatusBarGeneration;
}

+ (void)offerIfNeeded
{
    NSString *build = [[NSBundle mainBundle] infoDictionary][@"CFBundleVersion"];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![self needed] || [[defaults stringForKey:OGRespringOfferedKey] isEqualToString:build])
        return;
    for (UIView *view in [OGSheet hostView].subviews)
    {
        if ([view isKindOfClass:[OGSheet class]])
            return;
    }
    [defaults setObject:build forKey:OGRespringOfferedKey];
    [defaults synchronize];
    [self offer];
}

+ (void)offer
{
    NSArray *rows = @[
        [OGListRow rowWithIcon:OGIconReload title:OGLocalized(@"Respring.Accept") action:^{ [self performSelector:@selector(restart) withObject:nil afterDelay:OGRespringDelay]; }],
        [OGListRow rowWithIcon:OGIconClose title:OGLocalized(@"Respring.Later") action:^{}]
    ];
    [[OGListSheet promptWithTitle:OGLocalized(@"Respring.Title") message:OGLocalized(@"Respring.Message") rows:rows] present];
}

+ (pid_t)homeScreenProcess
{
    int request[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t size = 0;
    if (sysctl(request, 4, NULL, &size, NULL, 0) != 0)
        return 0;
    size += size / 4;
    NSMutableData *storage = [NSMutableData dataWithLength:size];
    struct kinfo_proc *processes = storage.mutableBytes;
    if (sysctl(request, 4, processes, &size, NULL, 0) != 0)
        return 0;
    for (size_t index = 0; index < size / sizeof(*processes); index++)
    {
        if (strcmp(processes[index].kp_proc.p_comm, "SpringBoard") == 0)
            return processes[index].kp_proc.p_pid;
    }
    return 0;
}

+ (void)restart
{
    pid_t process = [self homeScreenProcess];
    if (process <= 0 || kill(process, SIGTERM) != 0)
        [OGToast showText:OGLocalized(@"Respring.Failed")];
}

@end
