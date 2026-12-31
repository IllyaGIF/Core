#include "OGInstallPath.h"

#include <stdint.h>
#include <string.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <unistd.h>

extern int proc_pidpath(int process, void *buffer, uint32_t size);

static const char OGInstallHelperPath[] = "/usr/libexec/onegram-core-tunnel";
static const char OGInstallMovedFolder[] = "/var/stash/";

bool OGProcessPath(pid_t process, char *path, size_t size)
{
    char buffer[4 * MAXPATHLEN];
    int length = proc_pidpath(process, buffer, sizeof(buffer));
    if (length <= 0 || (size_t)length >= size)
        return false;
    memcpy(path, buffer, (size_t)length);
    path[length] = '\0';
    return true;
}

static const char *OGInstallPrefix(void)
{
    static char prefix[MAXPATHLEN];
    static bool known = false;
    if (known)
        return prefix;
    known = true;
    size_t suffix = sizeof(OGInstallHelperPath) - 1;
    size_t length = OGProcessPath(getpid(), prefix, sizeof(prefix)) ? strlen(prefix) : 0;
    bool matches = length >= suffix && strcmp(prefix + length - suffix, OGInstallHelperPath) == 0 && strstr(prefix, OGInstallMovedFolder) == NULL;
    prefix[matches ? length - suffix : 0] = '\0';
    return prefix;
}

bool OGInstallPath(const char *suffix, char *path, size_t size)
{
    return strlcpy(path, OGInstallPrefix(), size) < size && strlcat(path, suffix, size) < size;
}

bool OGInstallIsSameFile(const char *path, const char *suffix)
{
    char installed[MAXPATHLEN];
    struct stat first, second;
    return OGInstallPath(suffix, installed, sizeof(installed)) && stat(path, &first) == 0 && stat(installed, &second) == 0 &&
        first.st_dev == second.st_dev && first.st_ino == second.st_ino;
}
