#ifndef OGUpdateManifest_h
#define OGUpdateManifest_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define OGUpdateDirectory "/var/mobile/Library/OnegramCore/update"
#define OGUpdateManifestPath OGUpdateDirectory "/manifest"
#define OGUpdatePackagePath OGUpdateDirectory "/package"

enum {
    OGUpdateManifestLimit = 4096,
    OGUpdatePackageLimit = 128 * 1024 * 1024,
    OGUpdateDigestLength = 32
};

typedef enum {
    OGUpdateReplyNone,
    OGUpdateReplyRefused,
    OGUpdateReplyAccepted,
    OGUpdateReplyBusy,
    OGUpdateReplyFailed,
    OGUpdateReplyInstalled
} OGUpdateReply;

typedef struct {
    char version[32];
    char file[96];
    uint32_t build;
    uint64_t size;
    uint8_t digest[OGUpdateDigestLength];
} OGUpdateManifest;

bool OGUpdateManifestRead(const void *bytes, size_t length, const char *architecture, OGUpdateManifest *manifest);
bool OGUpdateFileMatches(int descriptor, const OGUpdateManifest *manifest);

#endif
