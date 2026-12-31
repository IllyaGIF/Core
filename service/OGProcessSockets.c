#include "OGProcessSockets.h"

#include <arpa/inet.h>
#include <stdlib.h>
#include <sys/socket.h>

enum {
    OGProcessAll = 1,
    OGProcessDescriptors = 1,
    OGProcessGroupInfo = 20,
    OGProcessSocketInfo = 3,
    OGDescriptorSocket = 2,
    OGSocketKindInternet = 1,
    OGSocketKindTCP = 2,
    OGDescriptorLimit = 1024
};

typedef struct {
    int32_t descriptor;
    uint32_t type;
} OGDescriptorInfo;

typedef struct {
    uint8_t file[24];
    uint8_t status[136];
    uint64_t identifiers[2];
    int32_t type;
    int32_t protocol;
    int32_t family;
    int16_t values[8];
    uint32_t mark;
    uint32_t buffers[12];
    int32_t kind;
    uint32_t reserved;
    int32_t foreignPort;
    int32_t localPort;
    uint8_t rest[1024];
} OGSocketInfo;

_Static_assert(offsetof(OGSocketInfo, localPort) == 268, "socket information layout");

extern int proc_listpids(uint32_t type, uint32_t typeInfo, void *buffer, int size);
extern int proc_pidinfo(int process, int flavor, uint64_t argument, void *buffer, int size);
extern int proc_pidfdinfo(int process, int descriptor, int flavor, void *buffer, int size);
extern int proc_pidpath(int process, void *buffer, uint32_t size);

size_t OGProcessList(pid_t *processes, size_t capacity)
{
    int size = proc_listpids(OGProcessAll, 0, processes, (int)(capacity * sizeof(*processes)));
    return size <= 0 ? 0 : (size_t)size / sizeof(*processes);
}

uint64_t OGProcessGroup(pid_t process)
{
    uint64_t groups[5] = {0};
    return proc_pidinfo(process, OGProcessGroupInfo, 0, groups, (int)sizeof(groups)) >= (int)(2 * sizeof(groups[0])) ? groups[0] : 0;
}

bool OGProcessPath(pid_t process, char *path, size_t capacity)
{
    return proc_pidpath(process, path, (uint32_t)capacity) > 0;
}

void OGProcessEachPort(pid_t process, OGProcessPortVisitor visit, void *context)
{
    OGDescriptorInfo descriptors[OGDescriptorLimit];
    int size = proc_pidinfo(process, OGProcessDescriptors, 0, descriptors, (int)sizeof(descriptors));
    int count = size <= 0 ? 0 : size / (int)sizeof(descriptors[0]);
    for (int index = 0; index < count; index++)
    {
        OGSocketInfo info;
        if (descriptors[index].type != OGDescriptorSocket || proc_pidfdinfo(process, descriptors[index].descriptor, OGProcessSocketInfo, &info, (int)sizeof(info)) <= 0)
            continue;
        if (info.kind == OGSocketKindTCP || info.kind == OGSocketKindInternet)
            visit(context, info.protocol, ntohs((uint16_t)info.localPort));
    }
}

typedef struct {
    int protocol;
    uint16_t port;
    bool found;
} OGPortSearch;

static void OGComparePort(void *context, int protocol, uint16_t port)
{
    OGPortSearch *search = context;
    if (protocol == search->protocol && port == search->port)
        search->found = true;
}

bool OGProcessOwnsPort(pid_t process, int protocol, uint16_t port)
{
    OGPortSearch search = {protocol, port, false};
    OGProcessEachPort(process, OGComparePort, &search);
    return search.found;
}
