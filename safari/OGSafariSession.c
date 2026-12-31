#include "OGSafariSession.h"
#include "OGSafariTrust.h"

#include <arpa/inet.h>
#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum {
    OGSessionBuckets = 64,
    OGHostLimit = 255,
    OGOutputMinimum = 4096,
    OGCipherLimit = 256
};

typedef enum {
    OGSessionUndecided,
    OGSessionNative,
    OGSessionModern
} OGSessionMode;

struct OGSafariSession {
    const void *context;
    OGSafariSession *next;
    unsigned references;
    pthread_mutex_t lock;
    volatile OGSessionMode mode;
    SSLSessionState state;
    OSStatus closeStatus;
    SSLReadFunc readFunction;
    SSLWriteFunc writeFunction;
    SSLConnectionRef connection;
    SSL *tls;
    char host[OGHostLimit + 1];
    bool finished;
    bool receivedBytes;
    bool serverPending;
    bool serverAccepted;
    bool serverRejected;
    bool certificatePending;
    bool certificateRequested;
    bool protocolReported;
    OSStatus transportStatus;
    SecTrustRef trust;
    CFArrayRef certificates;
    uint8_t *output;
    size_t outputStart;
    size_t outputLength;
    size_t outputCapacity;
    CFDataRef protocols;
    OGSafariProtocolFunction protocolFunction;
    void *protocolInfo;
    uint8_t selected[256];
    size_t selectedLength;
};

OGSafariNative OGSafariSystem;

static pthread_mutex_t OGRegistryLock = PTHREAD_MUTEX_INITIALIZER;
static OGSafariSession *OGRegistry[OGSessionBuckets];
static pthread_mutex_t OGHostsLock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableSetRef OGNativeHosts = NULL;
static pthread_once_t OGEngineOnce = PTHREAD_ONCE_INIT;
static SSL_CTX *OGEngine = NULL;
static BIO_METHOD *OGTransport = NULL;

static OGSafariSession **OGRegistryBucket(const void *context)
{
    uintptr_t value = (uintptr_t)context >> 4;
    return &OGRegistry[(value ^ value >> 6 ^ value >> 12) % OGSessionBuckets];
}

static void OGSessionFree(OGSafariSession *session)
{
    SSL_free(session->tls);
    if (session->trust != NULL)
        CFRelease(session->trust);
    if (session->certificates != NULL)
        CFRelease(session->certificates);
    if (session->protocols != NULL)
        CFRelease(session->protocols);
    free(session->output);
    pthread_mutex_destroy(&session->lock);
    free(session);
}

void OGSafariSessionRelease(OGSafariSession *session)
{
    if (session == NULL)
        return;
    pthread_mutex_lock(&OGRegistryLock);
    bool last = --session->references == 0;
    pthread_mutex_unlock(&OGRegistryLock);
    if (last)
        OGSessionFree(session);
}

void OGSafariSessionRemove(const void *context)
{
    OGSafariSession *removed = NULL;
    pthread_mutex_lock(&OGRegistryLock);
    for (OGSafariSession **link = OGRegistryBucket(context); *link != NULL; link = &(*link)->next)
    {
        if ((*link)->context == context)
        {
            removed = *link;
            *link = removed->next;
            removed->next = NULL;
            break;
        }
    }
    pthread_mutex_unlock(&OGRegistryLock);
    OGSafariSessionRelease(removed);
}

void OGSafariSessionAdd(SSLContextRef context)
{
    if (context == NULL)
        return;
    OGSafariSessionRemove(context);
    OGSafariSession *session = calloc(1, sizeof(*session));
    if (session == NULL)
        return;
    pthread_mutexattr_t attributes;
    if (pthread_mutexattr_init(&attributes) != 0)
    {
        free(session);
        return;
    }
    pthread_mutexattr_settype(&attributes, PTHREAD_MUTEX_RECURSIVE);
    int result = pthread_mutex_init(&session->lock, &attributes);
    pthread_mutexattr_destroy(&attributes);
    if (result != 0)
    {
        free(session);
        return;
    }
    session->context = context;
    session->references = 1;
    pthread_mutex_lock(&OGRegistryLock);
    OGSafariSession **bucket = OGRegistryBucket(context);
    session->next = *bucket;
    *bucket = session;
    pthread_mutex_unlock(&OGRegistryLock);
}

OGSafariSession *OGSafariSessionAcquire(SSLContextRef context)
{
    if (context == NULL)
        return NULL;
    pthread_mutex_lock(&OGRegistryLock);
    OGSafariSession *session = *OGRegistryBucket(context);
    while (session != NULL && session->context != context)
        session = session->next;
    if (session != NULL)
        session->references++;
    pthread_mutex_unlock(&OGRegistryLock);
    return session;
}

OGSafariSession *OGSafariSessionAcquireModern(SSLContextRef context)
{
    OGSafariSession *session = OGSafariSessionAcquire(context);
    if (session == NULL || session->mode == OGSessionModern)
        return session;
    OGSafariSessionRelease(session);
    return NULL;
}

static OGSafariSession *OGSessionAcquireConnection(SSLConnectionRef connection)
{
    OGSafariSession *found = NULL;
    pthread_mutex_lock(&OGRegistryLock);
    for (size_t index = 0; index < OGSessionBuckets && found == NULL; index++)
        for (OGSafariSession *session = OGRegistry[index]; session != NULL && found == NULL; session = session->next)
            if (session->mode == OGSessionModern && session->connection == connection)
                found = session;
    if (found != NULL)
        found->references++;
    pthread_mutex_unlock(&OGRegistryLock);
    return found;
}

static SSLContextRef OGSessionContext(const OGSafariSession *session)
{
    return (SSLContextRef)session->context;
}

static bool OGHostPrefersNative(const char *host)
{
    CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, host, kCFStringEncodingUTF8);
    if (name == NULL)
        return true;
    pthread_mutex_lock(&OGHostsLock);
    bool found = OGNativeHosts != NULL && CFSetContainsValue(OGNativeHosts, name);
    pthread_mutex_unlock(&OGHostsLock);
    CFRelease(name);
    return found;
}

static void OGHostRememberNative(const char *host)
{
    CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, host, kCFStringEncodingUTF8);
    if (name == NULL)
        return;
    pthread_mutex_lock(&OGHostsLock);
    if (OGNativeHosts == NULL)
        OGNativeHosts = CFSetCreateMutable(kCFAllocatorDefault, 0, &kCFTypeSetCallBacks);
    if (OGNativeHosts != NULL)
        CFSetAddValue(OGNativeHosts, name);
    pthread_mutex_unlock(&OGHostsLock);
    CFRelease(name);
}

static bool OGSessionQueue(OGSafariSession *session, const void *data, size_t length)
{
    if (session->outputLength == 0)
        session->outputStart = 0;
    if (session->outputStart + session->outputLength + length > session->outputCapacity && session->outputStart > 0)
    {
        memmove(session->output, session->output + session->outputStart, session->outputLength);
        session->outputStart = 0;
    }
    if (session->outputLength + length > session->outputCapacity)
    {
        size_t capacity = session->outputCapacity == 0 ? OGOutputMinimum : session->outputCapacity;
        while (capacity < session->outputLength + length)
            capacity *= 2;
        uint8_t *grown = realloc(session->output, capacity);
        if (grown == NULL)
            return false;
        session->output = grown;
        session->outputCapacity = capacity;
    }
    memcpy(session->output + session->outputStart + session->outputLength, data, length);
    session->outputLength += length;
    return true;
}

static OSStatus OGSessionFlush(OGSafariSession *session)
{
    while (session->outputLength > 0)
    {
        size_t length = session->outputLength;
        OSStatus status = session->writeFunction(session->connection, session->output + session->outputStart, &length);
        if (status != noErr && status != errSSLWouldBlock)
            return status;
        if (length > session->outputLength)
            return errSSLInternal;
        session->outputStart += length;
        session->outputLength -= length;
        if (status == errSSLWouldBlock && session->outputLength > 0)
            return errSSLWouldBlock;
        if (length == 0)
            return errSSLClosedAbort;
    }
    if (session->outputCapacity > OGOutputMinimum * 8)
    {
        free(session->output);
        session->output = NULL;
        session->outputCapacity = 0;
    }
    session->outputStart = 0;
    return noErr;
}

static int OGTransportWrite(BIO *transport, const char *data, int length)
{
    OGSafariSession *session = BIO_get_data(transport);
    BIO_clear_retry_flags(transport);
    if (length <= 0)
        return 0;
    if (OGSessionQueue(session, data, (size_t)length))
        return length;
    session->transportStatus = errSecAllocate;
    return -1;
}

static int OGTransportRead(BIO *transport, char *data, int length)
{
    OGSafariSession *session = BIO_get_data(transport);
    BIO_clear_retry_flags(transport);
    if (length <= 0)
        return 0;
    OSStatus status = OGSessionFlush(session);
    if (status != noErr && status != errSSLWouldBlock)
    {
        session->transportStatus = status;
        return -1;
    }
    size_t received = (size_t)length;
    status = session->readFunction(session->connection, data, &received);
    if (status != noErr && status != errSSLWouldBlock)
    {
        session->transportStatus = status;
        return -1;
    }
    if (received > (size_t)length)
    {
        session->transportStatus = errSSLInternal;
        return -1;
    }
    if (received > 0)
    {
        session->receivedBytes = true;
        return (int)received;
    }
    if (status == errSSLWouldBlock)
        BIO_set_retry_read(transport);
    else
        session->transportStatus = errSSLClosedAbort;
    return -1;
}

static long OGTransportControl(BIO *transport, int command, long number, void *pointer)
{
    (void)number;
    (void)pointer;
    if (command != BIO_CTRL_FLUSH)
        return 0;
    OGSafariSession *session = BIO_get_data(transport);
    OSStatus status = OGSessionFlush(session);
    if (status == noErr || status == errSSLWouldBlock)
        return 1;
    session->transportStatus = status;
    return -1;
}

static int OGTransportCreate(BIO *transport)
{
    BIO_set_init(transport, 1);
    return 1;
}

static bool OGSessionOption(OGSafariSession *session, SSLSessionOption option)
{
    Boolean value = false;
    return OGSafariSystem.getOption != NULL && OGSafariSystem.getOption(OGSessionContext(session), option, &value) == noErr && value;
}

static void OGSessionReportProtocol(OGSafariSession *session)
{
    if (session->protocolReported)
        return;
    session->protocolReported = true;
    const unsigned char *name = NULL;
    unsigned length = 0;
    SSL_get0_alpn_selected(session->tls, &name, &length);
    if (name != NULL && length > 0 && length < sizeof(session->selected))
    {
        session->selected[0] = (uint8_t)length;
        memcpy(session->selected + 1, name, length);
        session->selectedLength = length + 1;
    }
    if (session->protocolFunction != NULL)
        session->protocolFunction(OGSessionContext(session), session->protocolInfo,
            session->selectedLength > 0 ? session->selected : NULL, session->selectedLength);
}

static int OGVerifyServer(X509_STORE_CTX *store, void *info)
{
    (void)info;
    SSL *tls = X509_STORE_CTX_get_ex_data(store, SSL_get_ex_data_X509_STORE_CTX_idx());
    OGSafariSession *session = tls != NULL ? SSL_get_app_data(tls) : NULL;
    if (session == NULL)
        return 0;
    if (session->serverPending)
    {
        session->serverPending = false;
        session->serverAccepted = true;
        X509_STORE_CTX_set_error(store, X509_V_OK);
        return 1;
    }
    session->serverAccepted = false;
    OGSessionReportProtocol(session);
    SecTrustRef trust = NULL;
    CFArrayRef certificates = NULL;
    if (OGSafariTrustCreate(session->host, X509_STORE_CTX_get0_cert(store), X509_STORE_CTX_get0_untrusted(store), &trust, &certificates))
    {
        if (session->trust != NULL)
            CFRelease(session->trust);
        if (session->certificates != NULL)
            CFRelease(session->certificates);
        session->trust = trust;
        session->certificates = certificates;
        if (OGSessionOption(session, kSSLSessionOptionBreakOnServerAuth))
        {
            session->serverPending = true;
            SSL_set_retry_verify(tls);
            return 1;
        }
        if (OGSafariTrustAccepts(trust))
        {
            session->serverAccepted = true;
            X509_STORE_CTX_set_error(store, X509_V_OK);
            return 1;
        }
    }
    session->serverRejected = true;
    X509_STORE_CTX_set_error(store, X509_V_ERR_CERT_UNTRUSTED);
    return 0;
}

static int OGChooseCertificate(SSL *tls, X509 **certificate, EVP_PKEY **key)
{
    (void)certificate;
    (void)key;
    OGSafariSession *session = SSL_get_app_data(tls);
    session->certificateRequested = true;
    if (session->certificatePending)
    {
        session->certificatePending = false;
        return 0;
    }
    if (!OGSessionOption(session, kSSLSessionOptionBreakOnCertRequested))
        return 0;
    session->certificatePending = true;
    return -1;
}

static void OGCreateEngine(void)
{
    if (OPENSSL_init_ssl(OPENSSL_INIT_NO_LOAD_CONFIG | OPENSSL_INIT_NO_ATEXIT, NULL) != 1)
        return;
    OGTransport = BIO_meth_new(BIO_get_new_index() | BIO_TYPE_SOURCE_SINK, "OGSafariTransport");
    if (OGTransport == NULL || BIO_meth_set_write(OGTransport, OGTransportWrite) != 1 || BIO_meth_set_read(OGTransport, OGTransportRead) != 1 ||
        BIO_meth_set_ctrl(OGTransport, OGTransportControl) != 1 || BIO_meth_set_create(OGTransport, OGTransportCreate) != 1)
        return;
    SSL_CTX *engine = SSL_CTX_new(TLS_client_method());
    if (engine == NULL)
        return;
#if defined(__arm64__)
    static const char suites[] = "TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256";
#else
    static const char suites[] = "TLS_CHACHA20_POLY1305_SHA256:TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384";
#endif
    if (SSL_CTX_set_min_proto_version(engine, TLS1_2_VERSION) != 1 || SSL_CTX_set_max_proto_version(engine, TLS1_3_VERSION) != 1 ||
        SSL_CTX_set_ciphersuites(engine, suites) != 1 || SSL_CTX_set1_groups_list(engine, "X25519:P-256:P-384") != 1)
    {
        SSL_CTX_free(engine);
        return;
    }
    SSL_CTX_set_options(engine, SSL_OP_NO_COMPRESSION | SSL_OP_NO_RENEGOTIATION | SSL_OP_NO_TICKET);
    SSL_CTX_set_mode(engine, SSL_MODE_RELEASE_BUFFERS | SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER);
    SSL_CTX_set_session_cache_mode(engine, SSL_SESS_CACHE_OFF);
    SSL_CTX_set_verify(engine, SSL_VERIFY_PEER, NULL);
    SSL_CTX_set_cert_verify_callback(engine, OGVerifyServer, NULL);
    SSL_CTX_set_client_cert_cb(engine, OGChooseCertificate);
    OGEngine = engine;
}

static OSStatus OGIdleRead(SSLConnectionRef connection, void *data, size_t *length)
{
    (void)connection;
    (void)data;
    *length = 0;
    return errSSLClosedAbort;
}

static OSStatus OGIdleWrite(SSLConnectionRef connection, const void *data, size_t *length)
{
    (void)data;
    (void)length;
    OGSafariSession *session = OGSessionAcquireConnection(connection);
    if (session == NULL)
        return errSSLClosedAbort;
    OGSafariSessionClose(session);
    OGSafariSessionRelease(session);
    return noErr;
}

static bool OGSessionLoadHost(OGSafariSession *session)
{
    size_t length = 0;
    SSLContextRef context = OGSessionContext(session);
    if (OGSafariSystem.getHostLength(context, &length) != noErr || length == 0 || length > OGHostLimit)
        return false;
    memset(session->host, 0, sizeof(session->host));
    if (OGSafariSystem.getHost(context, session->host, &length) != noErr)
        return false;
    session->host[OGHostLimit] = 0;
    length = strlen(session->host);
    while (length > 0 && session->host[length - 1] == '.')
        session->host[--length] = 0;
    for (size_t index = 0; index < length; index++)
        if (session->host[index] >= 'A' && session->host[index] <= 'Z')
            session->host[index] += 'a' - 'A';
    return length > 0;
}

static bool OGSessionFlag(OGSafariSession *session, OSStatus (*getter)(SSLContextRef context, Boolean *value))
{
    Boolean value = false;
    return getter != NULL && (getter(OGSessionContext(session), &value) != noErr || value);
}

static bool OGSessionVerifiesNormally(OGSafariSession *session)
{
    if (OGSessionOption(session, kSSLSessionOptionBreakOnServerAuth))
        return true;
    Boolean verifies = false;
    return OGSafariSystem.getVerifies(OGSessionContext(session), &verifies) == noErr && verifies &&
        !OGSessionFlag(session, OGSafariSystem.getAllowsAnyRoot) && !OGSessionFlag(session, OGSafariSystem.getAllowsExpiredCertificates) &&
        !OGSessionFlag(session, OGSafariSystem.getAllowsExpiredRoots);
}

static bool OGSessionHasCertificate(OGSafariSession *session)
{
    CFArrayRef certificates = NULL;
    return OGSafariSystem.getCertificate(OGSessionContext(session), &certificates) != noErr ||
        (certificates != NULL && CFArrayGetCount(certificates) > 0);
}

static size_t OGLoadCiphers(SSLContextRef context, OSStatus (*getCount)(SSLContextRef, size_t *),
    OSStatus (*getCiphers)(SSLContextRef, SSLCipherSuite *, size_t *), SSLCipherSuite *ciphers)
{
    size_t count = 0;
    if (getCount == NULL || getCiphers == NULL || getCount(context, &count) != noErr || count == 0 || count > OGCipherLimit)
        return 0;
    return getCiphers(context, ciphers, &count) == noErr ? count : 0;
}

static bool OGSessionAllowsStaticKeys(OGSafariSession *session)
{
    static const SSLCipherSuite suites[] = {0x002f, 0x0035, 0x003c, 0x003d, 0x009c, 0x009d};
    SSLCipherSuite ciphers[OGCipherLimit];
    size_t count = OGLoadCiphers(OGSessionContext(session), OGSafariSystem.getEnabledCipherCount, OGSafariSystem.getEnabledCiphers, ciphers);
    for (size_t index = 0; index < count; index++)
        for (size_t suite = 0; suite < sizeof(suites) / sizeof(suites[0]); suite++)
            if (ciphers[index] == suites[suite])
                return true;
    return false;
}

static bool OGIsAddress(const char *host)
{
    struct in_addr shortAddress;
    struct in6_addr longAddress;
    return inet_pton(AF_INET, host, &shortAddress) == 1 || inet_pton(AF_INET6, host, &longAddress) == 1;
}

static SSL *OGSessionCreateTLS(OGSafariSession *session)
{
#if defined(__arm64__)
#define OGForwardSuites "ECDHE+AESGCM:ECDHE+CHACHA20:ECDHE+AES"
#else
#define OGForwardSuites "ECDHE+CHACHA20:ECDHE+AESGCM:ECDHE+AES"
#endif
    pthread_once(&OGEngineOnce, OGCreateEngine);
    if (OGEngine == NULL)
        return NULL;
    SSL *tls = SSL_new(OGEngine);
    BIO *transport = tls != NULL ? BIO_new(OGTransport) : NULL;
    if (transport == NULL)
    {
        SSL_free(tls);
        return NULL;
    }
    BIO_set_data(transport, session);
    SSL_set_bio(tls, transport, transport);
    SSL_set_app_data(tls, session);
    SSL_set_connect_state(tls);
    const char *suites = OGSessionAllowsStaticKeys(session) ? OGForwardSuites ":RSA+AESGCM:RSA+AES:!aNULL:!eNULL:!PSK" : OGForwardSuites ":!aNULL:!eNULL:!PSK";
    bool prepared = SSL_set_cipher_list(tls, suites) == 1 && (OGIsAddress(session->host) || SSL_set_tlsext_host_name(tls, session->host) == 1);
    if (prepared && session->protocols != NULL)
        prepared = SSL_set_alpn_protos(tls, CFDataGetBytePtr(session->protocols), (unsigned)CFDataGetLength(session->protocols)) == 0;
    if (!prepared)
    {
        SSL_free(tls);
        return NULL;
    }
    return tls;
}

static void OGSessionRefreshConnection(OGSafariSession *session)
{
    SSLConnectionRef connection = NULL;
    if (OGSafariSystem.getConnection(OGSessionContext(session), &connection) == noErr)
        session->connection = connection;
}

static bool OGSessionPrepare(OGSafariSession *session)
{
    if (session->readFunction == NULL || session->writeFunction == NULL || !OGSessionLoadHost(session) || OGHostPrefersNative(session->host) ||
        OGSessionHasCertificate(session) || !OGSessionVerifiesNormally(session))
        return false;
    session->tls = OGSessionCreateTLS(session);
    ERR_clear_error();
    if (session->tls == NULL)
        return false;
    if (OGSafariSystem.setFunctions(OGSessionContext(session), OGIdleRead, OGIdleWrite) == noErr)
    {
        OGSessionRefreshConnection(session);
        return true;
    }
    SSL_free(session->tls);
    session->tls = NULL;
    return false;
}

bool OGSafariSessionBegin(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    if (session->mode == OGSessionUndecided)
        session->mode = OGSessionPrepare(session) ? OGSessionModern : OGSessionNative;
    bool modern = session->mode == OGSessionModern;
    pthread_mutex_unlock(&session->lock);
    return modern;
}

void OGSafariSessionDecline(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    if (session->mode == OGSessionUndecided)
        session->mode = OGSessionNative;
    pthread_mutex_unlock(&session->lock);
}

void OGSafariSessionSetFunctions(OGSafariSession *session, SSLReadFunc readFunction, SSLWriteFunc writeFunction)
{
    pthread_mutex_lock(&session->lock);
    session->readFunction = readFunction;
    session->writeFunction = writeFunction;
    pthread_mutex_unlock(&session->lock);
}

void OGSafariSessionSetProtocols(OGSafariSession *session, const void *bytes, size_t length)
{
    CFDataRef protocols = bytes != NULL && length > 0 ? CFDataCreate(kCFAllocatorDefault, bytes, (CFIndex)length) : NULL;
    pthread_mutex_lock(&session->lock);
    CFDataRef previous = session->protocols;
    session->protocols = protocols;
    pthread_mutex_unlock(&session->lock);
    if (previous != NULL)
        CFRelease(previous);
}

void OGSafariSessionSetProtocolFunction(OGSafariSession *session, OGSafariProtocolFunction function, void *info)
{
    pthread_mutex_lock(&session->lock);
    session->protocolFunction = function;
    session->protocolInfo = info;
    pthread_mutex_unlock(&session->lock);
}

static OSStatus OGSessionEnd(OGSafariSession *session, OSStatus status)
{
    bool closed = status == errSSLClosedGraceful || status == errSSLClosedNoNotify;
    session->state = closed ? kSSLClosed : kSSLAborted;
    session->closeStatus = closed ? status : errSSLClosedAbort;
    return status;
}

static OSStatus OGAlertStatus(unsigned long error)
{
    if (ERR_GET_LIB(error) != ERR_LIB_SSL)
        return errSSLProtocol;
    switch (ERR_GET_REASON(error))
    {
        case SSL_R_UNSUPPORTED_PROTOCOL:
        case SSL_AD_REASON_OFFSET + SSL_AD_PROTOCOL_VERSION:
            return errSSLPeerProtocolVersion;
        case SSL_AD_REASON_OFFSET + SSL_AD_HANDSHAKE_FAILURE:
            return errSSLPeerHandshakeFail;
        case SSL_AD_REASON_OFFSET + SSL_AD_INSUFFICIENT_SECURITY:
            return errSSLPeerInsufficientSecurity;
        case SSL_AD_REASON_OFFSET + SSL_AD_INTERNAL_ERROR:
            return errSSLPeerInternalError;
        case SSL_AD_REASON_OFFSET + SSL_AD_BAD_CERTIFICATE:
            return errSSLPeerBadCert;
        case SSL_AD_REASON_OFFSET + SSL_AD_CERTIFICATE_UNKNOWN:
            return errSSLPeerCertUnknown;
        case SSL_AD_REASON_OFFSET + SSL_AD_ACCESS_DENIED:
            return errSSLPeerAccessDenied;
        default:
            return errSSLProtocol;
    }
}

static OSStatus OGSessionResult(OGSafariSession *session, int result)
{
    int error = SSL_get_error(session->tls, result);
    unsigned long reason = ERR_peek_last_error();
    ERR_clear_error();
    OSStatus output = OGSessionFlush(session);
    switch (error)
    {
        case SSL_ERROR_WANT_RETRY_VERIFY:
            return errSSLServerAuthCompleted;
        case SSL_ERROR_WANT_X509_LOOKUP:
            return errSSLClientCertRequested;
        case SSL_ERROR_WANT_READ:
        case SSL_ERROR_WANT_WRITE:
            return output == noErr || output == errSSLWouldBlock ? errSSLWouldBlock : OGSessionEnd(session, output);
        case SSL_ERROR_ZERO_RETURN:
            return OGSessionEnd(session, errSSLClosedGraceful);
    }
    if (session->serverRejected)
        return OGSessionEnd(session, errSSLXCertChainInvalid);
    bool refused = session->transportStatus == errSSLClosedGraceful && !session->receivedBytes;
    if (!session->finished && ((session->transportStatus == noErr && error == SSL_ERROR_SSL) || refused))
        OGHostRememberNative(session->host);
    if (session->transportStatus != noErr)
        return OGSessionEnd(session, session->transportStatus);
    return OGSessionEnd(session, OGAlertStatus(reason));
}

static OSStatus OGSessionAdvance(OGSafariSession *session)
{
    if (session->state == kSSLConnected)
        return noErr;
    if (session->state == kSSLClosed || session->state == kSSLAborted)
        return session->closeStatus;
    session->state = kSSLHandshake;
    if (!session->finished)
    {
        if (session->certificatePending && OGSessionHasCertificate(session))
        {
            OGHostRememberNative(session->host);
            return OGSessionEnd(session, errSSLFatalAlert);
        }
        session->transportStatus = noErr;
        ERR_clear_error();
        int result = SSL_do_handshake(session->tls);
        if (result != 1)
            return OGSessionResult(session, result);
        if (!session->serverAccepted || session->trust == NULL)
            return OGSessionEnd(session, errSSLXCertChainInvalid);
        session->finished = true;
    }
    OSStatus status = OGSessionFlush(session);
    if (status == noErr)
        session->state = kSSLConnected;
    else if (status != errSSLWouldBlock)
        OGSessionEnd(session, status);
    return status;
}

OSStatus OGSafariSessionHandshake(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    OGSessionRefreshConnection(session);
    OSStatus status = OGSessionAdvance(session);
    pthread_mutex_unlock(&session->lock);
    return status;
}

OSStatus OGSafariSessionRead(OGSafariSession *session, void *data, size_t length, size_t *processed)
{
    if (processed == NULL || (data == NULL && length > 0))
        return errSecParam;
    *processed = 0;
    pthread_mutex_lock(&session->lock);
    OGSessionRefreshConnection(session);
    OSStatus status = OGSessionAdvance(session);
    if (status == noErr && length > 0)
    {
        session->transportStatus = noErr;
        ERR_clear_error();
        int result = SSL_read_ex(session->tls, data, length, processed);
        if (result != 1)
            status = OGSessionResult(session, result);
    }
    pthread_mutex_unlock(&session->lock);
    return status;
}

OSStatus OGSafariSessionWrite(OGSafariSession *session, const void *data, size_t length, size_t *processed)
{
    if (processed == NULL || (data == NULL && length > 0))
        return errSecParam;
    *processed = 0;
    pthread_mutex_lock(&session->lock);
    OGSessionRefreshConnection(session);
    OSStatus status = OGSafariBadRequest;
    if (session->state == kSSLClosed || session->state == kSSLAborted)
        status = session->closeStatus;
    else if (session->state == kSSLConnected)
    {
        status = OGSessionFlush(session);
        if (status == noErr && length > 0)
        {
            session->transportStatus = noErr;
            ERR_clear_error();
            int result = SSL_write_ex(session->tls, data, length, processed);
            status = result == 1 ? OGSessionFlush(session) : OGSessionResult(session, result);
        }
        if (status != noErr && status != errSSLWouldBlock && session->state == kSSLConnected)
            OGSessionEnd(session, status);
    }
    pthread_mutex_unlock(&session->lock);
    return status;
}

OSStatus OGSafariSessionClose(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    OSStatus status = noErr;
    if (session->state != kSSLClosed && session->state != kSSLAborted)
    {
        OGSessionRefreshConnection(session);
        if (session->finished)
        {
            ERR_clear_error();
            SSL_shutdown(session->tls);
            ERR_clear_error();
            status = OGSessionFlush(session);
            if (status != noErr && status != errSSLWouldBlock)
                status = noErr;
        }
        OGSessionEnd(session, errSSLClosedGraceful);
    }
    pthread_mutex_unlock(&session->lock);
    return status;
}

SSLSessionState OGSafariSessionState(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    SSLSessionState state = session->state;
    pthread_mutex_unlock(&session->lock);
    return state;
}

size_t OGSafariSessionBufferedSize(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    int size = SSL_pending(session->tls);
    pthread_mutex_unlock(&session->lock);
    return size > 0 ? (size_t)size : 0;
}

static SSLCipherSuite OGClosestCipher(SSLCipherSuite cipher)
{
    switch (cipher)
    {
        case 0x1301:
            return 0xc02f;
        case 0x1302:
        case 0x1303:
        case 0xcca8:
            return 0xc030;
        case 0xcca9:
            return 0xc02c;
        default:
            return cipher;
    }
}

OSStatus OGSafariSessionCipher(OGSafariSession *session, SSLCipherSuite *cipher)
{
    if (cipher == NULL)
        return errSecParam;
    pthread_mutex_lock(&session->lock);
    const SSL_CIPHER *current = session->finished ? SSL_get_current_cipher(session->tls) : NULL;
    SSLCipherSuite value = current != NULL ? SSL_CIPHER_get_protocol_id(current) : 0;
    pthread_mutex_unlock(&session->lock);
    if (current == NULL)
        return OGSafariBadRequest;
    SSLCipherSuite supported[OGCipherLimit];
    size_t count = OGLoadCiphers(OGSessionContext(session), OGSafariSystem.getSupportedCipherCount, OGSafariSystem.getSupportedCiphers, supported);
    bool known = false;
    for (size_t index = 0; index < count; index++)
        known = known || supported[index] == value;
    *cipher = known ? value : OGClosestCipher(value);
    return noErr;
}

SSLProtocol OGSafariSessionProtocolVersion(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    SSLProtocol version = session->finished ? kTLSProtocol12 : kSSLProtocolUnknown;
    pthread_mutex_unlock(&session->lock);
    return version;
}

SecTrustRef OGSafariSessionTrust(OGSafariSession *session, bool retained)
{
    pthread_mutex_lock(&session->lock);
    SecTrustRef trust = session->trust;
    if (trust != NULL && retained)
        CFRetain(trust);
    pthread_mutex_unlock(&session->lock);
    return trust;
}

CFArrayRef OGSafariSessionCopyCertificates(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    CFArrayRef certificates = session->certificates != NULL ? CFArrayCreateCopy(kCFAllocatorDefault, session->certificates) : NULL;
    pthread_mutex_unlock(&session->lock);
    return certificates;
}

CFArrayRef OGSafariSessionCopyAuthorities(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    const STACK_OF(X509_NAME) *names = session->certificateRequested ? SSL_get0_peer_CA_list(session->tls) : NULL;
    CFMutableArrayRef authorities = names != NULL ? CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks) : NULL;
    for (int index = 0; authorities != NULL && index < sk_X509_NAME_num(names); index++)
    {
        unsigned char *bytes = NULL;
        int length = i2d_X509_NAME(sk_X509_NAME_value(names, index), &bytes);
        if (length <= 0)
            continue;
        CFDataRef data = CFDataCreate(kCFAllocatorDefault, bytes, length);
        OPENSSL_free(bytes);
        if (data == NULL)
            continue;
        CFArrayAppendValue(authorities, data);
        CFRelease(data);
    }
    pthread_mutex_unlock(&session->lock);
    return authorities;
}

bool OGSafariSessionCertificateRequested(OGSafariSession *session)
{
    pthread_mutex_lock(&session->lock);
    bool requested = session->certificateRequested;
    pthread_mutex_unlock(&session->lock);
    return requested;
}

const void *OGSafariSessionSelectedProtocol(OGSafariSession *session, size_t *length)
{
    pthread_mutex_lock(&session->lock);
    *length = session->selectedLength;
    const void *bytes = session->selectedLength > 0 ? session->selected : NULL;
    pthread_mutex_unlock(&session->lock);
    return bytes;
}
