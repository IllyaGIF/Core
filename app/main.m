#import "OGAppDelegate.h"

#import "../shared/OGSecureLookup.h"

#import <signal.h>

int main(int argc, char *argv[])
{
    @autoreleasepool
    {
        signal(SIGPIPE, SIG_IGN);
        OGSecureLookupInstall();
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([OGAppDelegate class]));
    }
}
