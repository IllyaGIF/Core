#include <stdbool.h>
#include <stddef.h>
#include <sys/types.h>

bool OGInstallIsSameFile(const char *path, const char *suffix);
bool OGProcessPath(pid_t process, char *path, size_t size);
bool OGInstallPath(const char *suffix, char *path, size_t size);
