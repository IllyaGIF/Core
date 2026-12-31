#ifndef OGSafariSession_h
#define OGSafariSession_h

#include <CoreFoundation/CoreFoundation.h>
#include <Security/SecureTransport.h>
#include <Security/Security.h>
#include <stdbool.h>

enum {
    OGSafariBadRequest = -909
};

typedef void (*OGSafariProtocolFunction)(SSLContextRef context, void *info, const void *bytes, size_t length);

typedef struct {
    OSStatus (*setFunctions)(SSLContextRef context, SSLReadFunc readFunction, SSLWriteFunc writeFunction);
    OSStatus (*getConnection)(SSLContextRef context, SSLConnectionRef *connection);
    OSStatus (*getHostLength)(SSLContextRef context, size_t *length);
    OSStatus (*getHost)(SSLContextRef context, char *host, size_t *length);
    OSStatus (*getCertificate)(SSLContextRef context, CFArrayRef *certificates);
    OSStatus (*getOption)(SSLContextRef context, SSLSessionOption option, Boolean *value);
    OSStatus (*getVerifies)(SSLContextRef context, Boolean *value);
    OSStatus (*getAllowsAnyRoot)(SSLContextRef context, Boolean *value);
    OSStatus (*getAllowsExpiredCertificates)(SSLContextRef context, Boolean *value);
    OSStatus (*getAllowsExpiredRoots)(SSLContextRef context, Boolean *value);
    OSStatus (*getEnabledCipherCount)(SSLContextRef context, size_t *count);
    OSStatus (*getEnabledCiphers)(SSLContextRef context, SSLCipherSuite *ciphers, size_t *count);
    OSStatus (*getSupportedCipherCount)(SSLContextRef context, size_t *count);
    OSStatus (*getSupportedCiphers)(SSLContextRef context, SSLCipherSuite *ciphers, size_t *count);
} OGSafariNative;

extern OGSafariNative OGSafariSystem;

typedef struct OGSafariSession OGSafariSession;

void OGSafariSessionAdd(SSLContextRef context);
void OGSafariSessionRemove(const void *context);
OGSafariSession *OGSafariSessionAcquire(SSLContextRef context);
OGSafariSession *OGSafariSessionAcquireModern(SSLContextRef context);
void OGSafariSessionRelease(OGSafariSession *session);

void OGSafariSessionDecline(OGSafariSession *session);
void OGSafariSessionSetFunctions(OGSafariSession *session, SSLReadFunc readFunction, SSLWriteFunc writeFunction);
void OGSafariSessionSetProtocols(OGSafariSession *session, const void *bytes, size_t length);
void OGSafariSessionSetProtocolFunction(OGSafariSession *session, OGSafariProtocolFunction function, void *info);

bool OGSafariSessionBegin(OGSafariSession *session);
OSStatus OGSafariSessionHandshake(OGSafariSession *session);
OSStatus OGSafariSessionRead(OGSafariSession *session, void *data, size_t length, size_t *processed);
OSStatus OGSafariSessionWrite(OGSafariSession *session, const void *data, size_t length, size_t *processed);
OSStatus OGSafariSessionClose(OGSafariSession *session);

SSLSessionState OGSafariSessionState(OGSafariSession *session);
size_t OGSafariSessionBufferedSize(OGSafariSession *session);
OSStatus OGSafariSessionCipher(OGSafariSession *session, SSLCipherSuite *cipher);
SSLProtocol OGSafariSessionProtocolVersion(OGSafariSession *session);
SecTrustRef OGSafariSessionTrust(OGSafariSession *session, bool retained);
CFArrayRef OGSafariSessionCopyCertificates(OGSafariSession *session);
CFArrayRef OGSafariSessionCopyAuthorities(OGSafariSession *session);
bool OGSafariSessionCertificateRequested(OGSafariSession *session);
const void *OGSafariSessionSelectedProtocol(OGSafariSession *session, size_t *length);

#endif
