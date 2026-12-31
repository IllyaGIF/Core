#include "OGBypass.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

enum {
    OGBypassAttemptLimit = 3,
    OGBypassPartLimit = 20,
    OGBypassManyRecordsShare = 5,
    OGBypassRecordHeader = 5,
    OGBypassReplyMinimum = 6,
    OGBypassPollStep = 100,
    OGBypassSmallWindow = 2048,
    OGBypassLargeWindow = 131072,
    OGBypassWireLimit = OGBypassGreetingLimit + 64
};

typedef enum {
    OGBypassPartOrdinary,
    OGBypassPartLate,
    OGBypassPartUrgent
} OGBypassPartKind;

typedef struct {
    size_t end;
    OGBypassPartKind kind;
} OGBypassPart;

typedef struct {
    uint8_t bytes[OGBypassWireLimit];
    size_t length;
    OGBypassPart parts[OGBypassPartLimit];
    size_t partCount;
} OGBypassWire;

typedef struct {
    int descriptor;
    OGBypassMethod method;
    bool sent;
    int64_t started;
    size_t replyLength;
    uint8_t reply[OGBypassReplyLimit];
} OGBypassAttempt;

static int64_t OGBypassClock(void)
{
    struct timeval now;
    gettimeofday(&now, NULL);
    return (int64_t)now.tv_sec * 1000 + now.tv_usec / 1000;
}

static size_t OGBypassRead16(const uint8_t *bytes)
{
    return (size_t)bytes[0] << 8 | bytes[1];
}

static bool OGBypassSkip(const uint8_t *bytes, size_t length, size_t *offset, size_t prefix)
{
    if (*offset + prefix > length)
        return false;
    size_t size = prefix == 1 ? bytes[*offset] : OGBypassRead16(bytes + *offset);
    *offset += prefix + size;
    return *offset <= length;
}

static bool OGBypassCopyName(const uint8_t *bytes, size_t length, char *name)
{
    if (length == 0 || length >= OGBypassNameLimit)
        return false;
    for (size_t index = 0; index < length; index++)
    {
        if (bytes[index] <= ' ' || bytes[index] >= 0x7f)
            return false;
        name[index] = (char)tolower(bytes[index]);
    }
    name[length] = 0;
    return true;
}

static void OGBypassFindSecureName(const uint8_t *bytes, size_t length, OGBypassGreeting *greeting)
{
    size_t offset = 43;
    if (!OGBypassSkip(bytes, length, &offset, 1) || !OGBypassSkip(bytes, length, &offset, 2) || !OGBypassSkip(bytes, length, &offset, 1))
        return;
    offset += 2;
    while (offset + 4 <= length)
    {
        size_t type = OGBypassRead16(bytes + offset);
        size_t size = OGBypassRead16(bytes + offset + 2);
        offset += 4;
        if (offset + size > length)
            return;
        if (type == 0)
        {
            size_t nameLength = size < 5 ? 0 : OGBypassRead16(bytes + offset + 3);
            if (nameLength + 5 > size || !OGBypassCopyName(bytes + offset + 5, nameLength, greeting->name))
                return;
            greeting->nameOffset = offset + 5;
            greeting->nameLength = nameLength;
            return;
        }
        offset += size;
    }
}

static bool OGBypassStartsWebRequest(const uint8_t *bytes, size_t length, bool *repeatable)
{
    static const char *const methods[] = {"GET ", "HEAD ", "OPTIONS ", "POST ", "PUT ", "PATCH ", "DELETE "};
    for (size_t index = 0; index < sizeof(methods) / sizeof(methods[0]); index++)
    {
        size_t size = strlen(methods[index]);
        if (length < size || memcmp(bytes, methods[index], size) != 0)
            continue;
        *repeatable = index < 3;
        return true;
    }
    return false;
}

static void OGBypassFindWebName(const uint8_t *bytes, size_t length, OGBypassGreeting *greeting)
{
    for (size_t start = 0; start + 2 < length; start++)
    {
        if (bytes[start] != '\n')
            continue;
        const uint8_t *line = bytes + start + 1;
        size_t left = length - start - 1;
        if (left >= 2 && line[0] == '\r' && line[1] == '\n')
        {
            greeting->complete = true;
            greeting->repeatable = greeting->repeatable && left == 2;
            return;
        }
        if (greeting->nameLength != 0 || left < 6 || strncasecmp((const char *)line, "host:", 5) != 0)
            continue;
        size_t offset = 5;
        while (offset < left && (line[offset] == ' ' || line[offset] == '\t'))
            offset++;
        size_t end = offset;
        while (end < left && line[end] != '\r' && line[end] != '\n' && line[end] != ':')
            end++;
        if (end == left || !OGBypassCopyName(line + offset, end - offset, greeting->name))
            continue;
        greeting->nameOffset = start + 1 + offset;
        greeting->nameLength = end - offset;
    }
}

OGBypassGreeting OGBypassReadGreeting(const uint8_t *bytes, size_t length)
{
    OGBypassGreeting greeting;
    memset(&greeting, 0, sizeof(greeting));
    if (length >= 2 && bytes[0] == 22 && bytes[1] == 3)
    {
        greeting.protocol = OGBypassProtocolSecure;
        size_t record = length < OGBypassRecordHeader ? 0 : OGBypassRead16(bytes + 3) + OGBypassRecordHeader;
        size_t hello = length < 9 ? 0 : ((size_t)bytes[6] << 16 | OGBypassRead16(bytes + 7)) + 9;
        greeting.complete = record != 0 && length >= record;
        greeting.repeatable = greeting.complete && length == record && hello == record && bytes[5] == 1;
        if (greeting.repeatable)
            OGBypassFindSecureName(bytes, length, &greeting);
        return greeting;
    }
    if (OGBypassStartsWebRequest(bytes, length, &greeting.repeatable))
    {
        greeting.protocol = OGBypassProtocolWeb;
        OGBypassFindWebName(bytes, length, &greeting);
    }
    return greeting;
}

const char *OGBypassMethodName(OGBypassMethod method)
{
    static const char *const names[] = {"plain", "records", "segments", "mixed", "late", "late records", "shreds", "urgent", "urgent records", "window", "late start", "scatter", "many records"};
    return method < OGBypassMethodCount ? names[method] : "unknown";
}

static size_t OGBypassNameCut(const OGBypassGreeting *greeting)
{
    const char *name = greeting->name;
    size_t end = greeting->nameLength;
    size_t labelEnd = end;
    while (labelEnd > 0 && name[labelEnd - 1] != '.')
        labelEnd--;
    if (labelEnd == 0)
        return greeting->nameOffset + end / 2;
    size_t labelStart = --labelEnd;
    while (labelStart > 0 && name[labelStart - 1] != '.')
        labelStart--;
    if (labelEnd - labelStart <= 3 && labelStart > 0)
    {
        labelEnd = --labelStart;
        while (labelStart > 0 && name[labelStart - 1] != '.')
            labelStart--;
    }
    size_t half = (labelEnd - labelStart) / 2;
    return greeting->nameOffset + labelStart + (half == 0 ? 1 : half);
}

static void OGBypassAddPart(OGBypassWire *wire, size_t end, OGBypassPartKind kind)
{
    size_t previous = wire->partCount == 0 ? 0 : wire->parts[wire->partCount - 1].end;
    if (end <= previous || end > wire->length || wire->partCount == OGBypassPartLimit)
        return;
    wire->parts[wire->partCount++] = (OGBypassPart){end, kind};
}

static void OGBypassSplitRecord(OGBypassWire *wire, size_t cut, size_t end)
{
    size_t first = cut - OGBypassRecordHeader;
    size_t second = end - cut;
    memmove(wire->bytes + cut + OGBypassRecordHeader, wire->bytes + cut, wire->length - cut);
    memcpy(wire->bytes + cut, wire->bytes, 3);
    wire->bytes[3] = (uint8_t)(first >> 8);
    wire->bytes[4] = (uint8_t)first;
    wire->bytes[cut + 3] = (uint8_t)(second >> 8);
    wire->bytes[cut + 4] = (uint8_t)second;
    wire->length += OGBypassRecordHeader;
}

static bool OGBypassUsesRecords(OGBypassMethod method)
{
    return method == OGBypassRecords || method == OGBypassMixed || method == OGBypassLateRecords || method == OGBypassUrgentRecords || method == OGBypassWindow ||
        method == OGBypassLateStart || method == OGBypassScatter;
}

static void OGBypassSplitName(OGBypassWire *wire, const OGBypassGreeting *greeting)
{
    size_t step = greeting->nameLength / OGBypassManyRecordsShare + 1;
    size_t first = greeting->nameOffset + 1;
    size_t end = wire->length;
    for (size_t count = (greeting->nameLength - 1) / step + 1; count > 0; count--)
    {
        size_t cut = first + (count - 1) * step;
        if (cut < end)
            OGBypassSplitRecord(wire, cut, end);
        end = cut;
    }
}

static void OGBypassMixCase(uint8_t *bytes, size_t length)
{
    for (size_t index = 0; index < length; index += 2)
        bytes[index] = (uint8_t)toupper(bytes[index]);
}

static void OGBypassPrepare(OGBypassWire *wire, const uint8_t *bytes, size_t length, const OGBypassGreeting *greeting, OGBypassMethod method)
{
    memcpy(wire->bytes, bytes, length);
    wire->length = length;
    wire->partCount = 0;
    if (method != OGBypassPlain && greeting->nameLength != 0)
    {
        size_t cut = OGBypassNameCut(greeting);
        size_t nameEnd = greeting->nameOffset + greeting->nameLength;
        size_t header = 0;
        if (greeting->protocol == OGBypassProtocolSecure && OGBypassUsesRecords(method))
        {
            OGBypassSplitRecord(wire, cut, wire->length);
            header = OGBypassRecordHeader;
        }
        else if (greeting->protocol == OGBypassProtocolSecure && method == OGBypassManyRecords)
            OGBypassSplitName(wire, greeting);
        else if (greeting->protocol == OGBypassProtocolWeb)
            OGBypassMixCase(wire->bytes + greeting->nameOffset, greeting->nameLength);
        switch (method)
        {
            case OGBypassSegments:
            case OGBypassMixed:
            case OGBypassWindow:
                OGBypassAddPart(wire, 1, OGBypassPartOrdinary);
                OGBypassAddPart(wire, cut + header / 2, OGBypassPartOrdinary);
                break;
            case OGBypassLate:
            case OGBypassLateRecords:
                OGBypassAddPart(wire, cut, OGBypassPartOrdinary);
                OGBypassAddPart(wire, cut + header + 1, OGBypassPartLate);
                OGBypassAddPart(wire, nameEnd + header, OGBypassPartOrdinary);
                break;
            case OGBypassShreds:
                OGBypassAddPart(wire, 1, OGBypassPartOrdinary);
                for (size_t position = greeting->nameOffset + 1; position < nameEnd; position += greeting->nameLength / 16 + 1)
                    OGBypassAddPart(wire, position, OGBypassPartOrdinary);
                break;
            case OGBypassUrgent:
                OGBypassAddPart(wire, 1, OGBypassPartUrgent);
                OGBypassAddPart(wire, cut, OGBypassPartOrdinary);
                break;
            case OGBypassUrgentRecords:
                OGBypassAddPart(wire, cut, OGBypassPartUrgent);
                break;
            case OGBypassLateStart:
                OGBypassAddPart(wire, 1, OGBypassPartLate);
                OGBypassAddPart(wire, cut + header / 2, OGBypassPartOrdinary);
                break;
            case OGBypassScatter:
                OGBypassAddPart(wire, 1, OGBypassPartLate);
                OGBypassAddPart(wire, greeting->nameOffset + 1, OGBypassPartOrdinary);
                OGBypassAddPart(wire, cut + header / 2 + 1, OGBypassPartLate);
                OGBypassAddPart(wire, nameEnd + header, OGBypassPartOrdinary);
                break;
            case OGBypassManyRecords:
                OGBypassAddPart(wire, 1, OGBypassPartOrdinary);
                OGBypassAddPart(wire, greeting->nameOffset + 3, OGBypassPartOrdinary);
                break;
            default:
                break;
        }
    }
    if (wire->partCount == OGBypassPartLimit)
        wire->partCount--;
    OGBypassAddPart(wire, wire->length, OGBypassPartOrdinary);
}

static bool OGBypassSendBytes(int descriptor, const uint8_t *bytes, size_t length, int flags)
{
#ifdef MSG_NOSIGNAL
    flags |= MSG_NOSIGNAL;
#endif
    while (length != 0)
    {
        ssize_t count = send(descriptor, bytes, length, flags);
        if (count < 0 && errno == EINTR)
            continue;
        if (count < 0 && errno == EAGAIN)
        {
            struct pollfd item = {descriptor, POLLOUT, 0};
            if (poll(&item, 1, 2000) > 0)
                continue;
            return false;
        }
        if (count <= 0)
            return false;
        bytes += count;
        length -= (size_t)count;
    }
    return true;
}

static bool OGBypassSendLate(int descriptor, const uint8_t *bytes, size_t length)
{
    struct sockaddr_storage local;
    socklen_t localSize = sizeof(local);
    bool modern = getsockname(descriptor, (struct sockaddr *)&local, &localSize) == 0 && local.ss_family == AF_INET6;
    int level = modern ? IPPROTO_IPV6 : IPPROTO_IP;
    int option = modern ? IPV6_UNICAST_HOPS : IP_TTL;
    int usual = 0;
    int nearest = 1;
    socklen_t size = sizeof(usual);
    if (getsockopt(descriptor, level, option, &usual, &size) != 0 || setsockopt(descriptor, level, option, &nearest, sizeof(nearest)) != 0)
        return OGBypassSendBytes(descriptor, bytes, length, 0);
    bool sent = OGBypassSendBytes(descriptor, bytes, length, 0);
    return setsockopt(descriptor, level, option, &usual, sizeof(usual)) == 0 && sent;
}

static bool OGBypassSendUrgent(int descriptor, const uint8_t *bytes, size_t length)
{
    uint8_t part[OGBypassWireLimit + 1];
    memcpy(part, bytes, length);
    part[length] = 'a';
    return OGBypassSendBytes(descriptor, part, length + 1, MSG_OOB);
}

bool OGBypassSend(int descriptor, const uint8_t *bytes, size_t length, const OGBypassGreeting *greeting, OGBypassMethod method)
{
    OGBypassWire wire;
    if (length > OGBypassGreetingLimit)
        return OGBypassSendBytes(descriptor, bytes, length, 0);
    OGBypassPrepare(&wire, bytes, length, greeting, method);
    size_t start = 0;
    for (size_t index = 0; index < wire.partCount; index++)
    {
        OGBypassPart part = wire.parts[index];
        const uint8_t *data = wire.bytes + start;
        size_t size = part.end - start;
        bool sent = part.kind == OGBypassPartLate ? OGBypassSendLate(descriptor, data, size) :
            part.kind == OGBypassPartUrgent ? OGBypassSendUrgent(descriptor, data, size) : OGBypassSendBytes(descriptor, data, size, 0);
        if (!sent)
            return false;
        start = part.end;
    }
    return true;
}

static int OGBypassStart(const OGCoreSocketAddress *address, OGBypassMethod method)
{
    int descriptor = socket(address->storage.ss_family, SOCK_STREAM, IPPROTO_TCP);
    int flags = descriptor < 0 ? -1 : fcntl(descriptor, F_GETFL, 0);
    int enabled = 1;
    int window = OGBypassSmallWindow;
    if (flags >= 0 && OGCoreSocketPrepare(descriptor) >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 &&
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &enabled, sizeof(enabled)) == 0 &&
        (method != OGBypassWindow || setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &window, sizeof(window)) == 0) &&
        (connect(descriptor, (const struct sockaddr *)&address->storage, address->length) == 0 || errno == EINPROGRESS))
        return descriptor;
    if (descriptor >= 0)
        close(descriptor);
    return -1;
}

typedef enum {
    OGBypassReplyPartial,
    OGBypassReplyGood,
    OGBypassReplyRefusal,
    OGBypassReplyForeign
} OGBypassReplyKind;

static OGBypassReplyKind OGBypassReadReply(const uint8_t *bytes, size_t length, OGBypassProtocol protocol)
{
    if (length < OGBypassReplyMinimum)
        return OGBypassReplyPartial;
    if (protocol == OGBypassProtocolWeb)
        return memcmp(bytes, "HTTP/", 5) == 0 ? OGBypassReplyGood : OGBypassReplyForeign;
    if (bytes[0] == 22 && bytes[1] == 3 && bytes[5] == 2)
        return OGBypassReplyGood;
    return bytes[0] == 21 && bytes[1] == 3 ? OGBypassReplyRefusal : OGBypassReplyForeign;
}

static bool OGBypassAccept(OGBypassAttempt *attempt, OGBypassResult *result, int64_t now)
{
    int flags = fcntl(attempt->descriptor, F_GETFL, 0);
    if (flags < 0 || fcntl(attempt->descriptor, F_SETFL, flags & ~O_NONBLOCK) != 0)
        return false;
    if (attempt->method == OGBypassWindow)
    {
        int window = OGBypassLargeWindow;
        setsockopt(attempt->descriptor, SOL_SOCKET, SO_RCVBUF, &window, sizeof(window));
    }
    if (result->descriptor >= 0)
        close(result->descriptor);
    result->descriptor = attempt->descriptor;
    result->method = attempt->method;
    result->milliseconds = (int)(now - attempt->started);
    result->replyLength = attempt->replyLength;
    memcpy(result->reply, attempt->reply, attempt->replyLength);
    attempt->descriptor = -1;
    return true;
}

static bool OGBypassAdvance(OGBypassAttempt *attempt, const uint8_t *bytes, size_t length, const OGBypassGreeting *greeting, OGBypassResult *result, bool *finished)
{
    if (!attempt->sent)
    {
        int failure = 0;
        socklen_t size = sizeof(failure);
        if (getsockopt(attempt->descriptor, SOL_SOCKET, SO_ERROR, &failure, &size) != 0 || failure != 0)
            return false;
        result->connected = true;
        attempt->sent = true;
        return OGBypassSend(attempt->descriptor, bytes, length, greeting, attempt->method);
    }
    ssize_t count = recv(attempt->descriptor, attempt->reply + attempt->replyLength, sizeof(attempt->reply) - attempt->replyLength, 0);
    if (count < 0 && (errno == EAGAIN || errno == EINTR))
        return true;
    if (count <= 0)
        return false;
    attempt->replyLength += (size_t)count;
    OGBypassReplyKind kind = OGBypassReadReply(attempt->reply, attempt->replyLength, greeting->protocol);
    if (kind == OGBypassReplyPartial)
        return true;
    if (kind == OGBypassReplyForeign)
        return false;
    if (!OGBypassAccept(attempt, result, OGBypassClock()))
        return false;
    result->refused = kind == OGBypassReplyRefusal;
    *finished = kind == OGBypassReplyGood;
    return false;
}

static void OGBypassDropOldest(OGBypassAttempt *attempts, size_t *active)
{
    size_t oldest = 0;
    for (size_t index = 1; index < *active; index++)
    {
        if (attempts[index].started < attempts[oldest].started)
            oldest = index;
    }
    close(attempts[oldest].descriptor);
    attempts[oldest] = attempts[--*active];
}

bool OGBypassOpen(const OGBypassRequest *request, const uint8_t *bytes, size_t length, const OGBypassGreeting *greeting, OGBypassResult *result)
{
    OGBypassAttempt attempts[OGBypassAttemptLimit];
    size_t active = 0;
    size_t next = 0;
    bool finished = false;
    int64_t started = OGBypassClock();
    int64_t latest = 0;
    memset(result, 0, sizeof(*result));
    result->descriptor = -1;
    while (!finished && (active != 0 || next < request->methodCount) && !(request->cancelled != NULL && request->cancelled(request->context)))
    {
        int64_t now = OGBypassClock();
        if (now < started || now - started >= request->limitMilliseconds)
            break;
        if (next < request->methodCount && (active == 0 || now - latest >= request->hedgeMilliseconds))
        {
            if (active == OGBypassAttemptLimit)
                OGBypassDropOldest(attempts, &active);
            OGBypassAttempt *attempt = &attempts[active];
            attempt->method = request->methods[next++];
            attempt->descriptor = OGBypassStart(&request->address, attempt->method);
            attempt->sent = false;
            attempt->started = now;
            attempt->replyLength = 0;
            latest = now;
            if (attempt->descriptor >= 0)
                active++;
            continue;
        }
        struct pollfd items[OGBypassAttemptLimit];
        for (size_t index = 0; index < active; index++)
            items[index] = (struct pollfd){attempts[index].descriptor, attempts[index].sent ? POLLIN : POLLOUT, 0};
        int ready = poll(items, (nfds_t)active, OGBypassPollStep);
        if (ready < 0 && errno != EINTR)
            break;
        for (size_t index = active; ready > 0 && index-- > 0 && !finished;)
        {
            if (items[index].revents == 0 || OGBypassAdvance(&attempts[index], bytes, length, greeting, result, &finished))
                continue;
            if (attempts[index].descriptor >= 0)
                close(attempts[index].descriptor);
            attempts[index] = attempts[--active];
            latest = 0;
        }
    }
    for (size_t index = 0; index < active; index++)
        close(attempts[index].descriptor);
    return result->descriptor >= 0;
}
