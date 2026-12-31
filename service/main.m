#import "OGCommandLine.h"
#import "OGErasure.h"
#import "OGService.h"
#import "OGUpdater.h"

#import <signal.h>
#import <string.h>

int main(int argc, char *argv[])
{
    @autoreleasepool
    {
        signal(SIGPIPE, SIG_IGN);
        if (argc < 2)
            return 1;
        if (strcmp(argv[1], "--erase") == 0)
            return OGErasureRun();
        if (strcmp(argv[1], "--update") == 0)
            return argc < 3 ? 1 : OGUpdaterRun([NSString stringWithUTF8String:argv[2]]);
        if (OGCommandLineAccepts(argv[1]))
            return OGCommandLineRun(argv[1]);
        return OGServiceMain([NSString stringWithUTF8String:argv[1]]);
    }
}
