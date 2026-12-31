#ifndef OG_DNSTT_H
#define OG_DNSTT_H

#include "OGCoreTLS.h"
#include <stdint.h>

typedef enum {
    OGDnsttResolverUDP,
    OGDnsttResolverHTTPS,
    OGDnsttResolverTLS
} OGDnsttResolverKind;

typedef struct {
    const char *domain;
    const uint8_t *publicKey;
    OGDnsttResolverKind kind;
    const char *resolver;
    const OGCoreTLSTrust *trust;
    int (*cancelled)(void *);
    void *context;
} OGDnsttTarget;

typedef int (*OGDnsttResolverSource)(char resolvers[][64], int capacity);

void OGDnsttSetResolverSource(OGDnsttResolverSource source);
int OGDnsttRelay(int local, const OGDnsttTarget *target);
int OGDnsttProbe(const OGDnsttTarget *target);
int OGDnsttConfiguredResolvers(char resolvers[][64], int capacity);
int OGDnsttSystemResolvers(char resolvers[][64], int capacity);

#endif
