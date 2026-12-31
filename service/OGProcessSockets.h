#ifndef OGProcessSockets_h
#define OGProcessSockets_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

size_t OGProcessList(pid_t *processes, size_t capacity);
uint64_t OGProcessGroup(pid_t process);
bool OGProcessPath(pid_t process, char *path, size_t capacity);
typedef void (*OGProcessPortVisitor)(void *context, int protocol, uint16_t port);

void OGProcessEachPort(pid_t process, OGProcessPortVisitor visit, void *context);
bool OGProcessOwnsPort(pid_t process, int protocol, uint16_t port);

#endif
