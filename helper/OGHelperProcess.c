#include "OGHelperProcess.h"
#include "OGInstallPath.h"

#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <syslog.h>
#include <unistd.h>

bool OGHelperProcessStart(const char *command, int output)
{
    static const char *const environment[] = {NULL};
    char helper[MAXPATHLEN];
    posix_spawn_file_actions_t actions;
    if (!OGInstallPath("/usr/libexec/onegram-core-tunnel", helper, sizeof(helper)) || posix_spawn_file_actions_init(&actions) != 0)
        return false;
    const char *arguments[] = {helper, command, NULL};
    pid_t process = 0;
    int failure = output < 0 ? 0 : posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO);
    if (failure == 0)
        failure = posix_spawn(&process, helper, &actions, NULL, (char *const *)arguments, (char *const *)environment);
    posix_spawn_file_actions_destroy(&actions);
    syslog(LOG_NOTICE, "%s: %s", command, failure == 0 ? "started" : strerror(failure));
    if (failure != 0)
        return false;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)process, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^
    {
        waitpid(process, NULL, 0);
        dispatch_source_cancel(source);
    });
    dispatch_resume(source);
    return true;
}

void OGHelperProcessPrepare(void)
{
    setsid();
    umask(022);
    for (int number = 1; number < NSIG; number++)
        signal(number, SIG_DFL);
    for (int descriptor = getdtablesize() - 1; descriptor > STDERR_FILENO; descriptor--)
        close(descriptor);
    setenv("PATH", "/var/jb/usr/local/sbin:/var/jb/usr/local/bin:/var/jb/usr/sbin:/var/jb/usr/bin:/var/jb/sbin:/var/jb/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", 1);
    setenv("HOME", "/var/root", 1);
}

void OGHelperMakeFolder(void)
{
    mkdir("/var/root/Library", 0700);
    mkdir("/var/root/Library/Preferences", 0700);
    mkdir(OGHelperFolder, 0700);
}

static bool OGHelperFileIsLocked(const char *suffix)
{
    char path[MAXPATHLEN];
    int file = OGInstallPath(suffix, path, sizeof(path)) ? open(path, O_RDWR) : -1;
    if (file < 0)
        return false;
    struct flock lock;
    memset(&lock, 0, sizeof(lock));
    lock.l_type = F_WRLCK;
    lock.l_whence = SEEK_SET;
    bool locked = fcntl(file, F_GETLK, &lock) == 0 && lock.l_type != F_UNLCK;
    close(file);
    return locked;
}

bool OGHelperPackagesAreChanging(void)
{
    return OGHelperFileIsLocked("/var/lib/dpkg/lock") || OGHelperFileIsLocked("/var/lib/dpkg/lock-frontend");
}
