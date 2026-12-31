#include "OGUpdateManifest.h"

#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define OGUpdateHeader "core-update 1\n"
#define OGUpdateSignatureMark "\nsignature "

enum {
    OGUpdateSignatureLength = 64
};

static const uint8_t OGUpdateKey[] = {
    0xfc, 0x19, 0x96, 0x06, 0x0e, 0x65, 0xc1, 0x5d, 0x90, 0x2e, 0x39, 0x7e, 0xaf, 0x4f, 0x41, 0xde,
    0x36, 0xad, 0x55, 0xf5, 0x7b, 0xcd, 0x3a, 0x9c, 0xc2, 0x99, 0x9e, 0xef, 0x1c, 0x9c, 0xcc, 0xfc
};

extern int crypto_sign_ed25519_verify_detached(const unsigned char *signature, const unsigned char *message, unsigned long long length, const unsigned char *key);

static int OGUpdateHexDigit(char character)
{
    if (character >= '0' && character <= '9')
        return character - '0';
    if (character >= 'a' && character <= 'f')
        return character - 'a' + 10;
    return -1;
}

static bool OGUpdateReadHex(const char *text, uint8_t *bytes, size_t count)
{
    if (strlen(text) != count * 2)
        return false;
    for (size_t index = 0; index < count; index++)
    {
        int high = OGUpdateHexDigit(text[index * 2]);
        int low = OGUpdateHexDigit(text[index * 2 + 1]);
        if (high < 0 || low < 0)
            return false;
        bytes[index] = (uint8_t)(high << 4 | low);
    }
    return true;
}

static bool OGUpdateNameIsPlain(const char *name)
{
    return name[0] != '.' && strspn(name, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-") == strlen(name);
}

static void OGUpdateReadPackage(const char *line, const char *architecture, OGUpdateManifest *manifest)
{
    char platform[32], file[sizeof(manifest->file)], digest[OGUpdateDigestLength * 2 + 1];
    unsigned long long size = 0;
    uint8_t bytes[OGUpdateDigestLength];
    if (sscanf(line, "package %31s %95s %llu %64s", platform, file, &size, digest) != 4 || strcmp(platform, architecture) != 0 ||
        size == 0 || size > OGUpdatePackageLimit || !OGUpdateNameIsPlain(file) || !OGUpdateReadHex(digest, bytes, sizeof(bytes)))
        return;
    memcpy(manifest->file, file, sizeof(file));
    memcpy(manifest->digest, bytes, sizeof(bytes));
    manifest->size = size;
}

bool OGUpdateManifestRead(const void *bytes, size_t length, const char *architecture, OGUpdateManifest *manifest)
{
    char text[OGUpdateManifestLimit + 1];
    uint8_t signature[OGUpdateSignatureLength];
    memset(manifest, 0, sizeof(*manifest));
    if (length == 0 || length > OGUpdateManifestLimit || memchr(bytes, 0, length) != NULL)
        return false;
    memcpy(text, bytes, length);
    text[length] = '\0';
    char *mark = strstr(text, OGUpdateSignatureMark);
    if (mark == NULL || strncmp(text, OGUpdateHeader, sizeof(OGUpdateHeader) - 1) != 0)
        return false;
    char *encoded = mark + sizeof(OGUpdateSignatureMark) - 1;
    encoded[strcspn(encoded, "\r\n")] = '\0';
    size_t covered = (size_t)(mark - text) + 1;
    if (!OGUpdateReadHex(encoded, signature, sizeof(signature)) ||
        crypto_sign_ed25519_verify_detached(signature, (const unsigned char *)text, covered, OGUpdateKey) != 0)
        return false;
    text[covered] = '\0';
    char *rest = text;
    for (char *line = strsep(&rest, "\n"); line != NULL; line = strsep(&rest, "\n"))
    {
        sscanf(line, "version %31s", manifest->version);
        sscanf(line, "build %u", &manifest->build);
        OGUpdateReadPackage(line, architecture, manifest);
    }
    return manifest->build != 0 && manifest->version[0] != '\0' && manifest->size != 0;
}

bool OGUpdateFileMatches(int descriptor, const OGUpdateManifest *manifest)
{
    struct stat info;
    if (fstat(descriptor, &info) != 0 || !S_ISREG(info.st_mode) || (uint64_t)info.st_size != manifest->size || lseek(descriptor, 0, SEEK_SET) != 0)
        return false;
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[32768];
    for (;;)
    {
        ssize_t count = read(descriptor, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR)
            continue;
        if (count < 0)
            return false;
        if (count == 0)
            break;
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
    }
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return memcmp(digest, manifest->digest, sizeof(digest)) == 0;
}
