#ifndef OGTunnelProtocol_h
#define OGTunnelProtocol_h

#include <netinet/in.h>
#include <stdint.h>

#define OGTunnelSocketPath "/var/run/onegram-core-tunnel"
#define OGImportSocketPath "/var/run/onegram-core-import"
#define OGTunnelLocalAddress "198.18.0.1"
#define OGTunnelPeerAddress "198.18.0.2"
#define OGTunnelLocalAddressIPv6 "fd4f:4743:6f72::1"
#define OGTunnelPeerAddressIPv6 "fd4f:4743:6f72::2"
#define OGTunnelSystemAddress "198.18.0.5"
#define OGTunnelSystemPeerAddress "198.18.0.6"
#define OGTunnelSystemAddressIPv6 "fd4f:4743:6f72::5"
#define OGTunnelSystemPeerAddressIPv6 "fd4f:4743:6f72::6"

enum {
    OGTunnelProtocolMark = 0x4f475431,
    OGTunnelMTU = 1280,
    OGTunnelResolverLimit = 4,
    OGImportSenkoConfig = 1,
    OGImportVlessCoreKey = 2,
    OGImportVlessCoreStore = 3,
    OGImportCoreSeal = 4,
    OGImportSystemTunnel = 5,
    OGImportReleaseHold = 6,
    OGImportInstallUpdate = 7,
    OGTunnelNameCapacity = 16,
    OGImportSizeLimit = 4 * 1024 * 1024
};

typedef enum {
    OGTunnelScopeNone = 0,
    OGTunnelScopeEverything
} OGTunnelScope;

typedef enum {
    OGTunnelMessageConfigure = 1,
    OGTunnelMessageInterface,
    OGTunnelMessageNetwork,
    OGTunnelMessageFailure
} OGTunnelMessageType;

typedef struct {
    uint32_t mark;
    uint32_t type;
    uint32_t scope;
    uint32_t interfaceIndex;
    int32_t failure;
    uint32_t resolverCount;
    struct in_addr resolvers[OGTunnelResolverLimit];
    uint32_t managedBySystem;
    uint32_t holds;
    char otherTunnel[OGTunnelNameCapacity];
} OGTunnelMessage;

#endif
