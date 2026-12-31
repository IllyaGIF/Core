#include "OGFlowMeter.h"

#include <mach/mach_time.h>
#include <pthread.h>
#include <string.h>

enum {
    OGFlowBucketCount = 1024,
    OGFlowNameCapacity = 1024,
    OGFlowNameAddresses = 16,
    OGFlowNone = 0xffff,
    OGFlowSlotBits = 10,
    OGFlowSequenceLimit = 0x3fffff
};

static const double OGFlowQuietLimit = 120.0;

typedef struct {
    OGAddress address;
    char name[OGSiteNameCapacity];
} OGFlowName;

static pthread_mutex_t OGFlowLock = PTHREAD_MUTEX_INITIALIZER;
static OGFlowRecord OGFlowRecords[OGFlowMeterCapacity];
static uint16_t OGFlowNext[OGFlowMeterCapacity];
static uint16_t OGFlowBuckets[OGFlowBucketCount];
static bool OGFlowPrepared = false;
static uint32_t OGFlowSequence = 0;
static void (*OGFlowOpened)(void) = NULL;
static OGFlowName OGFlowNames[OGFlowNameCapacity];

static double OGFlowNow(void)
{
    static mach_timebase_info_data_t base;
    if (base.denom == 0)
        mach_timebase_info(&base);
    return (double)mach_absolute_time() * base.numer / base.denom / 1e9;
}

static size_t OGFlowBucket(uint8_t protocol, uint16_t localPort)
{
    return (localPort ^ (protocol == 17 ? 0x155 : 0)) % OGFlowBucketCount;
}

static void OGFlowPrepare(void)
{
    if (OGFlowPrepared)
        return;
    memset(OGFlowBuckets, 0xff, sizeof(OGFlowBuckets));
    memset(OGFlowNext, 0xff, sizeof(OGFlowNext));
    OGFlowPrepared = true;
}

static void OGFlowUnlink(uint16_t slot)
{
    uint16_t *link = &OGFlowBuckets[OGFlowBucket(OGFlowRecords[slot].protocol, OGFlowRecords[slot].localPort)];
    while (*link != OGFlowNone && *link != slot)
        link = &OGFlowNext[*link];
    if (*link == slot)
        *link = OGFlowNext[slot];
    OGFlowNext[slot] = OGFlowNone;
}

static uint16_t OGFlowFindLocked(uint8_t protocol, uint16_t localPort, OGAddress address, uint16_t port)
{
    uint16_t slot = OGFlowBuckets[OGFlowBucket(protocol, localPort)];
    while (slot != OGFlowNone)
    {
        const OGFlowRecord *record = &OGFlowRecords[slot];
        if (!record->closed && record->protocol == protocol && record->localPort == localPort && record->port == port && OGAddressEqual(record->address, address))
            return slot;
        slot = OGFlowNext[slot];
    }
    return OGFlowNone;
}

static uint16_t OGFlowFreeSlotLocked(double now)
{
    uint16_t quiet = 0, closed = OGFlowNone;
    for (uint16_t slot = 0; slot < OGFlowMeterCapacity; slot++)
    {
        const OGFlowRecord *record = &OGFlowRecords[slot];
        if (record->identifier == 0)
            return slot;
        if (record->usedAt < OGFlowRecords[quiet].usedAt)
            quiet = slot;
        if ((record->closed || now - record->usedAt > OGFlowQuietLimit) && (closed == OGFlowNone || record->usedAt < OGFlowRecords[closed].usedAt))
            closed = slot;
    }
    return closed != OGFlowNone ? closed : quiet;
}

static const char *OGFlowNameLocked(OGAddress address)
{
    const OGFlowName *entry = &OGFlowNames[OGAddressHash(address) % OGFlowNameCapacity];
    return entry->name[0] != 0 && OGAddressEqual(entry->address, address) ? entry->name : "";
}

static OGFlowRecord *OGFlowCreateLocked(uint8_t protocol, uint16_t localPort, OGAddress address, uint16_t port, uint8_t route)
{
    double now = OGFlowNow();
    uint16_t slot = OGFlowFreeSlotLocked(now);
    OGFlowRecord *record = &OGFlowRecords[slot];
    if (record->identifier != 0)
        OGFlowUnlink(slot);
    memset(record, 0, sizeof(*record));
    OGFlowSequence = OGFlowSequence % OGFlowSequenceLimit + 1;
    record->identifier = OGFlowSequence << OGFlowSlotBits | slot;
    record->protocol = protocol;
    record->localPort = localPort;
    record->address = address;
    record->port = port;
    record->route = route;
    record->startedAt = now;
    record->usedAt = now;
    strlcpy(record->name, OGFlowNameLocked(address), sizeof(record->name));
    uint16_t *bucket = &OGFlowBuckets[OGFlowBucket(protocol, localPort)];
    OGFlowNext[slot] = *bucket;
    *bucket = slot;
    return record;
}

static OGFlowRecord *OGFlowRecordLocked(uint32_t identifier)
{
    uint32_t slot = identifier & ((1U << OGFlowSlotBits) - 1);
    return identifier != 0 && slot < OGFlowMeterCapacity && OGFlowRecords[slot].identifier == identifier ? &OGFlowRecords[slot] : NULL;
}

static void OGFlowNotify(void)
{
    if (OGFlowOpened != NULL)
        OGFlowOpened();
}

void OGFlowMeterSetOpened(void (*opened)(void))
{
    OGFlowOpened = opened;
}

uint32_t OGFlowMeterOpen(uint8_t protocol, uint16_t localPort, OGAddress address, uint16_t port, uint8_t route)
{
    pthread_mutex_lock(&OGFlowLock);
    OGFlowPrepare();
    uint16_t slot = OGFlowFindLocked(protocol, localPort, address, port);
    bool created = slot == OGFlowNone;
    OGFlowRecord *record = created ? OGFlowCreateLocked(protocol, localPort, address, port, route) : &OGFlowRecords[slot];
    record->route = route;
    record->usedAt = OGFlowNow();
    uint32_t identifier = record->identifier;
    pthread_mutex_unlock(&OGFlowLock);
    if (created)
        OGFlowNotify();
    return identifier;
}

uint32_t OGFlowMeterOpenShared(const char *name, OGAddress address, uint16_t port, uint8_t route)
{
    pthread_mutex_lock(&OGFlowLock);
    OGFlowPrepare();
    OGFlowRecord *record = OGFlowCreateLocked(6, 0, address, port, route);
    record->shared = true;
    strlcpy(record->name, name, sizeof(record->name));
    uint32_t identifier = record->identifier;
    pthread_mutex_unlock(&OGFlowLock);
    OGFlowNotify();
    return identifier;
}

void OGFlowMeterBlockName(const char *name, uint8_t route)
{
    pthread_mutex_lock(&OGFlowLock);
    OGFlowPrepare();
    OGFlowRecord *record = NULL;
    for (size_t slot = 0; slot < OGFlowMeterCapacity && record == NULL; slot++)
        if (OGFlowRecords[slot].identifier != 0 && OGFlowRecords[slot].protocol == 0 && strcmp(OGFlowRecords[slot].name, name) == 0)
            record = &OGFlowRecords[slot];
    if (record == NULL)
    {
        OGAddress none;
        memset(&none, 0, sizeof(none));
        record = OGFlowCreateLocked(0, 0, none, 0, route);
        strlcpy(record->name, name, sizeof(record->name));
        record->closed = true;
    }
    record->usedAt = OGFlowNow();
    pthread_mutex_unlock(&OGFlowLock);
}

void OGFlowMeterDescribe(uint32_t identifier, const char *name, uint8_t route)
{
    pthread_mutex_lock(&OGFlowLock);
    OGFlowRecord *record = OGFlowRecordLocked(identifier);
    if (record != NULL)
    {
        record->route = route;
        if (name != NULL && name[0] != 0)
            strlcpy(record->name, name, sizeof(record->name));
    }
    pthread_mutex_unlock(&OGFlowLock);
}

void OGFlowMeterClose(uint32_t identifier)
{
    pthread_mutex_lock(&OGFlowLock);
    OGFlowRecord *record = OGFlowRecordLocked(identifier);
    if (record != NULL)
    {
        record->closed = true;
        record->usedAt = OGFlowNow();
    }
    pthread_mutex_unlock(&OGFlowLock);
}

void OGFlowMeterAdd(uint32_t identifier, size_t incoming, size_t outgoing)
{
    pthread_mutex_lock(&OGFlowLock);
    OGFlowRecord *record = OGFlowRecordLocked(identifier);
    if (record != NULL)
    {
        record->incoming += (int64_t)incoming;
        record->outgoing += (int64_t)outgoing;
        record->usedAt = OGFlowNow();
    }
    pthread_mutex_unlock(&OGFlowLock);
}

void OGFlowMeterCount(uint8_t protocol, uint16_t localPort, OGAddress address, uint16_t port, uint8_t route, size_t incoming, size_t outgoing)
{
    pthread_mutex_lock(&OGFlowLock);
    OGFlowPrepare();
    uint16_t slot = OGFlowFindLocked(protocol, localPort, address, port);
    bool created = slot == OGFlowNone && outgoing != 0;
    OGFlowRecord *record = slot != OGFlowNone ? &OGFlowRecords[slot] : created ? OGFlowCreateLocked(protocol, localPort, address, port, route) : NULL;
    if (record != NULL)
    {
        record->incoming += (int64_t)incoming;
        record->outgoing += (int64_t)outgoing;
        record->usedAt = OGFlowNow();
    }
    pthread_mutex_unlock(&OGFlowLock);
    if (created)
        OGFlowNotify();
}

size_t OGFlowMeterCopy(OGFlowRecord *records, size_t capacity)
{
    size_t count = 0;
    double now = OGFlowNow();
    pthread_mutex_lock(&OGFlowLock);
    for (size_t slot = 0; slot < OGFlowMeterCapacity && count < capacity; slot++)
    {
        OGFlowRecord *record = &OGFlowRecords[slot];
        if (record->identifier == 0)
            continue;
        records[count] = *record;
        records[count].closed = record->closed || now - record->usedAt > OGFlowQuietLimit;
        records[count].startedAt = now - record->startedAt;
        records[count++].usedAt = now - record->usedAt;
    }
    pthread_mutex_unlock(&OGFlowLock);
    return count;
}

void OGFlowMeterCloseAll(void)
{
    pthread_mutex_lock(&OGFlowLock);
    for (size_t slot = 0; slot < OGFlowMeterCapacity; slot++)
        OGFlowRecords[slot].closed = true;
    pthread_mutex_unlock(&OGFlowLock);
}

void OGFlowNamesRemember(const uint8_t *answer, size_t length)
{
    uint8_t question[512];
    char name[OGSiteNameCapacity];
    OGAddress addresses[OGFlowNameAddresses];
    if (length < 17)
        return;
    size_t copied = length < sizeof(question) ? length : sizeof(question);
    memcpy(question, answer, copied);
    question[2] = 1;
    if (!OGSiteNameFromQuery(question, copied, name, sizeof(name)))
        return;
    size_t count = OGSiteAddressesFromAnswer(answer, length, addresses, OGFlowNameAddresses);
    pthread_mutex_lock(&OGFlowLock);
    for (size_t index = 0; index < count; index++)
    {
        OGFlowName *entry = &OGFlowNames[OGAddressHash(addresses[index]) % OGFlowNameCapacity];
        entry->address = addresses[index];
        strlcpy(entry->name, name, sizeof(entry->name));
    }
    pthread_mutex_unlock(&OGFlowLock);
}
