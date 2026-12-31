#import "OGSafariHelper.h"

#import "OGPlatformVersion.h"

#import <signal.h>
#import <sys/sysctl.h>

static NSString *const OGSafariLibraryPath = @"/Library/MobileSubstrate/DynamicLibraries/OnegramCoreSafari.dylib";
static NSString *const OGSafariLoaderPath = @"/Library/MobileSubstrate/MobileSubstrate.dylib";
static NSString *const OGSafariSettingsPath = @"/var/mobile/Library/Preferences/dev.IllyaGIF.OnegramCore.safari.plist";
static NSString *const OGSafariEnabledKey = @"enabled";

@implementation OGSafariHelper

+ (BOOL)available
{
    return OGPlatformMajorVersion() >= 5 && OGPlatformMajorVersion() < 10 && [[NSFileManager defaultManager] fileExistsAtPath:OGSafariLibraryPath];
}

+ (BOOL)installed
{
    return [[NSFileManager defaultManager] fileExistsAtPath:OGSafariLoaderPath];
}

+ (BOOL)enabled
{
    return [[NSDictionary dictionaryWithContentsOfFile:OGSafariSettingsPath][OGSafariEnabledKey] boolValue];
}

+ (void)restartSafari
{
    int request[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t size = 0;
    if (sysctl(request, 4, NULL, &size, NULL, 0) != 0)
        return;
    size += size / 4;
    struct kinfo_proc *processes = malloc(size);
    if (processes != NULL && sysctl(request, 4, processes, &size, NULL, 0) == 0)
    {
        for (size_t index = 0; index < size / sizeof(*processes); index++)
        {
            const char *name = processes[index].kp_proc.p_comm;
            if (strcmp(name, "MobileSafari") == 0 || strncmp(name, "com.apple.WebKit", 16) == 0)
                kill(processes[index].kp_proc.p_pid, SIGTERM);
        }
    }
    free(processes);
}

+ (BOOL)setEnabled:(BOOL)enabled error:(NSError **)error
{
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{OGSafariEnabledKey: @(enabled)} format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
    if (data == nil || ![data writeToFile:OGSafariSettingsPath options:NSDataWritingAtomic error:error])
        return NO;
    [self restartSafari];
    return YES;
}

@end
