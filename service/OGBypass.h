#ifndef OGBypass_h
#define OGBypass_h

#include "OGCoreSocket.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum {
    OGBypassPlain,
    OGBypassRecords,
    OGBypassSegments,
    OGBypassMixed,
    OGBypassLate,
    OGBypassLateRecords,
    OGBypassShreds,
    OGBypassUrgent,
    OGBypassUrgentRecords,
    OGBypassWindow,
    OGBypassLateStart,
    OGBypassScatter,
    OGBypassManyRecords,
    OGBypassMethodCount
} OGBypassMethod;

typedef enum {
    OGBypassProtocolUnknown,
    OGBypassProtocolSecure,
    OGBypassProtocolWeb
} OGBypassProtocol;

enum {
    OGBypassGreetingLimit = 16384,
    OGBypassReplyLimit = 4096,
    OGBypassNameLimit = 256
};

typedef struct {
    OGBypassProtocol protocol;
    bool complete;
    bool repeatable;
    size_t nameOffset;
    size_t nameLength;
    char name[OGBypassNameLimit];
} OGBypassGreeting;

typedef struct {
    OGCoreSocketAddress address;
    OGBypassMethod methods[OGBypassMethodCount];
    size_t methodCount;
    int hedgeMilliseconds;
    int limitMilliseconds;
    int (*cancelled)(void *context);
    void *context;
} OGBypassRequest;

typedef struct {
    int descriptor;
    OGBypassMethod method;
    bool connected;
    bool refused;
    int milliseconds;
    size_t replyLength;
    uint8_t reply[OGBypassReplyLimit];
} OGBypassResult;

OGBypassGreeting OGBypassReadGreeting(const uint8_t *bytes, size_t length);
bool OGBypassSend(int descriptor, const uint8_t *bytes, size_t length, const OGBypassGreeting *greeting, OGBypassMethod method);
bool OGBypassOpen(const OGBypassRequest *request, const uint8_t *bytes, size_t length, const OGBypassGreeting *greeting, OGBypassResult *result);
const char *OGBypassMethodName(OGBypassMethod method);

#endif
