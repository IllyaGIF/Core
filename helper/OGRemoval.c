#include "OGRemoval.h"
#include "OGHelperProcess.h"
#include "OGInstallPath.h"

#include <dirent.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <string.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <syslog.h>
#include <unistd.h>

enum {
    OGRemovalStartDelay = 60,
    OGRemovalConfirmDelay = 10,
    OGRemovalConfirmCount = 6,
    OGRemovalRetryDelay = 360
};

static bool OGRemovalIsChecking = false;

int OGRemovalRun(void)
{
    OGHelperProcessPrepare();
    char manager[MAXPATHLEN];
    if (!OGInstallPath("/usr/bin/dpkg", manager, sizeof(manager)))
        return 1;
    execl(manager, "dpkg", "-r", OGHelperPackage, (char *)NULL);
    syslog(LOG_ERR, "package was not removed: %s", strerror(errno));
    return 1;
}

static bool OGRemovalPathIsMissing(const char *suffix)
{
    struct stat info;
    char path[MAXPATHLEN];
    return OGInstallPath(suffix, path, sizeof(path)) && lstat(path, &info) != 0 && errno == ENOENT;
}

static bool OGRemovalSeesOtherApplications(void)
{
    char path[MAXPATHLEN];
    DIR *directory = OGInstallPath("/Applications", path, sizeof(path)) ? opendir(path) : NULL;
    if (directory == NULL)
        return false;
    bool found = false;
    for (const struct dirent *item = readdir(directory); item != NULL && !found; item = readdir(directory))
    {
        size_t length = strlen(item->d_name);
        found = length > 4 && strcmp(item->d_name + length - 4, ".app") == 0;
    }
    closedir(directory);
    return found;
}

static bool OGRemovalApplicationIsMissing(void)
{
    return OGRemovalPathIsMissing("/Applications/OnegramCore.app") && OGRemovalSeesOtherApplications() && !OGHelperPackagesAreChanging();
}

static void OGRemovalCheckAfter(int delay, int confirmations)
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)delay * (int64_t)NSEC_PER_SEC), dispatch_get_main_queue(), ^
    {
        if (!OGRemovalApplicationIsMissing())
        {
            OGRemovalIsChecking = false;
            return;
        }
        if (confirmations > 1)
        {
            OGRemovalCheckAfter(OGRemovalConfirmDelay, confirmations - 1);
            return;
        }
        OGHelperProcessStart("remove", -1);
        OGRemovalCheckAfter(OGRemovalRetryDelay, OGRemovalConfirmCount);
    });
}

static void OGRemovalCheck(int delay)
{
    if (OGRemovalIsChecking)
        return;
    OGRemovalIsChecking = true;
    OGRemovalCheckAfter(delay, OGRemovalConfirmCount);
}

void OGRemovalWatchApplication(void)
{
    OGRemovalCheck(OGRemovalStartDelay);
    char applications[MAXPATHLEN];
    int directory = OGInstallPath("/Applications", applications, sizeof(applications)) ? open(applications, O_EVTONLY) : -1;
    if (directory < 0)
    {
        syslog(LOG_ERR, "applications are not watched: %s", strerror(errno));
        return;
    }
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)directory, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{ OGRemovalCheck(OGRemovalConfirmDelay); });
    dispatch_resume(source);
}
