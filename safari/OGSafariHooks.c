#include "OGSafariPatch.h"
#include "OGSafariSession.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

#define OGSettingPath "/var/mobile/Library/Preferences/dev.IllyaGIF.OnegramCore.safari.plist"
#define OGSettingDomain "dev.IllyaGIF.OnegramCore.safari"
#define OGSettingKey "enabled"

static const double OGOldestSystem = 550.0;
static const double OGModernSystem = 1500.0;

enum {
    OGSettingLimit = 65536,
    OGClientSide = 1,
    OGStreamType = 0,
    OGCertificateNone = 0,
    OGCertificateRequested = 1
};

typedef struct {
    CFIndex version;
    const char *className;
    void (*initialize)(CFTypeRef object);
    CFTypeRef (*copy)(CFAllocatorRef allocator, CFTypeRef object);
    void (*finalize)(CFTypeRef object);
} OGObjectClass;

typedef struct {
    const char *names[2];
    void *replacement;
    void **original;
    const OGSafariResume *resume;
    bool required;
    void *address;
} OGSafariHook;

typedef struct {
    const char *names[2];
    void **function;
    bool required;
} OGSafariGetter;

static OSStatus (*OGNewContext)(Boolean server, SSLContextRef *context);
static SSLContextRef (*OGCreateContext)(CFAllocatorRef allocator, int side, int type);
static OSStatus (*OGDisposeContext)(SSLContextRef context);
static void (*OGFinalizeContext)(CFTypeRef context);
static OSStatus (*OGHandshake)(SSLContextRef context);
static OSStatus (*OGRead)(SSLContextRef context, void *data, size_t length, size_t *processed);
static OSStatus (*OGWrite)(SSLContextRef context, const void *data, size_t length, size_t *processed);
static OSStatus (*OGClose)(SSLContextRef context);
static OSStatus (*OGGetState)(SSLContextRef context, SSLSessionState *state);
static OSStatus (*OGGetBufferedSize)(SSLContextRef context, size_t *size);
static OSStatus (*OGGetVersion)(SSLContextRef context, SSLProtocol *version);
static OSStatus (*OGGetCipher)(SSLContextRef context, SSLCipherSuite *cipher);
static OSStatus (*OGCopyTrust)(SSLContextRef context, SecTrustRef *trust);
static OSStatus (*OGGetTrust)(SSLContextRef context, SecTrustRef *trust);
static OSStatus (*OGCopyCertificates)(SSLContextRef context, CFArrayRef *certificates, Boolean legacy);
static OSStatus (*OGGetCertificateState)(SSLContextRef context, int *state);
static OSStatus (*OGCopyNames)(SSLContextRef context, CFArrayRef *names);
static OSStatus (*OGSetRoots)(SSLContextRef context, CFArrayRef roots, Boolean replace);
static void (*OGSetProtocolFunction)(SSLContextRef context, OGSafariProtocolFunction function, void *info);
static OSStatus (*OGSetProtocolData)(SSLContextRef context, const void *bytes, size_t length);
static const void *(*OGGetProtocolData)(SSLContextRef context, size_t *length);
static OSStatus (*OGSetProtocolList)(SSLContextRef context, CFArrayRef protocols);
static OSStatus (*OGCopyProtocolList)(SSLContextRef context, CFArrayRef *protocols);
static bool OGCertificatesFollowed = false;

static OSStatus OGReplaceNewContext(Boolean server, SSLContextRef *context)
{
    OSStatus status = OGNewContext(server, context);
    if (status == noErr && context != NULL && *context != NULL && !server)
        OGSafariSessionAdd(*context);
    return status;
}

static SSLContextRef OGReplaceCreateContext(CFAllocatorRef allocator, int side, int type)
{
    SSLContextRef context = OGCreateContext(allocator, side, type);
    if (context != NULL && side == OGClientSide && type == OGStreamType)
        OGSafariSessionAdd(context);
    return context;
}

static OSStatus OGReplaceDisposeContext(SSLContextRef context)
{
    if (context != NULL)
        OGSafariSessionRemove(context);
    return OGDisposeContext(context);
}

static void OGReplaceFinalizeContext(CFTypeRef context)
{
    OGSafariSessionRemove(context);
    OGFinalizeContext(context);
}

static OSStatus OGReplaceSetFunctions(SSLContextRef context, SSLReadFunc readFunction, SSLWriteFunc writeFunction)
{
    OGSafariSession *session = OGSafariSessionAcquireModern(context);
    if (session != NULL)
    {
        OGSafariSessionRelease(session);
        return OGSafariBadRequest;
    }
    OSStatus status = OGSafariSystem.setFunctions(context, readFunction, writeFunction);
    session = status == noErr ? OGSafariSessionAcquire(context) : NULL;
    if (session != NULL)
        OGSafariSessionSetFunctions(session, readFunction, writeFunction);
    OGSafariSessionRelease(session);
    return status;
}

static OSStatus OGReplaceHandshake(SSLContextRef context)
{
    OGSafariSession *session = OGSafariSessionAcquire(context);
    bool modern = session != NULL && OGSafariSessionBegin(session);
    OSStatus status = modern ? OGSafariSessionHandshake(session) : OGHandshake(context);
    OGSafariSessionRelease(session);
    return status;
}

static OSStatus OGReplaceRead(SSLContextRef context, void *data, size_t length, size_t *processed)
{
    OGSafariSession *session = OGSafariSessionAcquire(context);
    bool modern = session != NULL && OGSafariSessionBegin(session);
    OSStatus status = modern ? OGSafariSessionRead(session, data, length, processed) : OGRead(context, data, length, processed);
    OGSafariSessionRelease(session);
    return status;
}

static OSStatus OGReplaceWrite(SSLContextRef context, const void *data, size_t length, size_t *processed)
{
    OGSafariSession *session = OGSafariSessionAcquireModern(context);
    OSStatus status = session != NULL ? OGSafariSessionWrite(session, data, length, processed) : OGWrite(context, data, length, processed);
    OGSafariSessionRelease(session);
    return status;
}

static OSStatus OGReplaceClose(SSLContextRef context)
{
    if (context == NULL)
        return errSecParam;
    OGSafariSession *session = OGSafariSessionAcquireModern(context);
    OSStatus status = session != NULL ? OGSafariSessionClose(session) : OGClose(context);
    OGSafariSessionRelease(session);
    return status;
}

static OSStatus OGReplaceGetState(SSLContextRef context, SSLSessionState *state)
{
    OGSafariSession *session = state != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGGetState(context, state);
    *state = OGSafariSessionState(session);
    OGSafariSessionRelease(session);
    return noErr;
}

static OSStatus OGReplaceGetBufferedSize(SSLContextRef context, size_t *size)
{
    OGSafariSession *session = size != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGGetBufferedSize(context, size);
    *size = OGSafariSessionBufferedSize(session);
    OGSafariSessionRelease(session);
    return noErr;
}

static OSStatus OGReplaceGetVersion(SSLContextRef context, SSLProtocol *version)
{
    OGSafariSession *session = version != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGGetVersion(context, version);
    *version = OGSafariSessionProtocolVersion(session);
    OGSafariSessionRelease(session);
    return noErr;
}

static OSStatus OGReplaceGetCipher(SSLContextRef context, SSLCipherSuite *cipher)
{
    if (context == NULL)
        return errSecParam;
    OGSafariSession *session = OGSafariSessionAcquireModern(context);
    OSStatus status = session != NULL ? OGSafariSessionCipher(session, cipher) : OGGetCipher(context, cipher);
    OGSafariSessionRelease(session);
    return status;
}

static OSStatus OGReplaceCopyTrust(SSLContextRef context, SecTrustRef *trust)
{
    OGSafariSession *session = trust != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGCopyTrust(context, trust);
    *trust = OGSafariSessionTrust(session, true);
    OGSafariSessionRelease(session);
    return noErr;
}

static OSStatus OGReplaceGetTrust(SSLContextRef context, SecTrustRef *trust)
{
    OGSafariSession *session = trust != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGGetTrust(context, trust);
    *trust = OGSafariSessionTrust(session, false);
    OGSafariSessionRelease(session);
    return noErr;
}

static OSStatus OGReplaceCopyCertificates(SSLContextRef context, CFArrayRef *certificates, Boolean legacy)
{
    if (context == NULL)
        return errSecParam;
    bool plain = certificates != NULL && (!OGCertificatesFollowed || !legacy);
    OGSafariSession *session = plain ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGCopyCertificates(context, certificates, legacy);
    *certificates = OGSafariSessionCopyCertificates(session);
    OGSafariSessionRelease(session);
    return *certificates != NULL ? noErr : OGSafariBadRequest;
}

static OSStatus OGReplaceGetCertificateState(SSLContextRef context, int *state)
{
    OGSafariSession *session = state != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGGetCertificateState(context, state);
    *state = OGSafariSessionCertificateRequested(session) ? OGCertificateRequested : OGCertificateNone;
    OGSafariSessionRelease(session);
    return noErr;
}

static OSStatus OGReplaceCopyNames(SSLContextRef context, CFArrayRef *names)
{
    OGSafariSession *session = names != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGCopyNames(context, names);
    *names = OGSafariSessionCopyAuthorities(session);
    OGSafariSessionRelease(session);
    return noErr;
}

static OSStatus OGReplaceSetRoots(SSLContextRef context, CFArrayRef roots, Boolean replace)
{
    OGSafariSession *session = OGSafariSessionAcquire(context);
    if (session != NULL)
        OGSafariSessionDecline(session);
    OGSafariSessionRelease(session);
    return OGSetRoots(context, roots, replace);
}

static void OGReplaceSetProtocolFunction(SSLContextRef context, OGSafariProtocolFunction function, void *info)
{
    OGSafariSession *session = OGSafariSessionAcquire(context);
    if (session != NULL)
        OGSafariSessionSetProtocolFunction(session, function, info);
    OGSafariSessionRelease(session);
    OGSetProtocolFunction(context, function, info);
}

static OSStatus OGReplaceSetProtocolData(SSLContextRef context, const void *bytes, size_t length)
{
    OSStatus status = OGSetProtocolData(context, bytes, length);
    OGSafariSession *session = status == noErr ? OGSafariSessionAcquire(context) : NULL;
    if (session != NULL)
        OGSafariSessionSetProtocols(session, bytes, length);
    OGSafariSessionRelease(session);
    return status;
}

static const void *OGReplaceGetProtocolData(SSLContextRef context, size_t *length)
{
    OGSafariSession *session = length != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGGetProtocolData(context, length);
    const void *bytes = OGSafariSessionSelectedProtocol(session, length);
    OGSafariSessionRelease(session);
    return bytes;
}

static CFDataRef OGCopyProtocolBytes(CFArrayRef protocols)
{
    CFMutableDataRef data = CFDataCreateMutable(kCFAllocatorDefault, 0);
    CFIndex count = data != NULL && protocols != NULL ? CFArrayGetCount(protocols) : 0;
    for (CFIndex index = 0; index < count; index++)
    {
        CFStringRef protocol = CFArrayGetValueAtIndex(protocols, index);
        char name[256];
        if (CFGetTypeID(protocol) != CFStringGetTypeID() || !CFStringGetCString(protocol, name, sizeof(name), kCFStringEncodingUTF8))
            continue;
        UInt8 length = (UInt8)strlen(name);
        if (length == 0)
            continue;
        CFDataAppendBytes(data, &length, 1);
        CFDataAppendBytes(data, (const UInt8 *)name, length);
    }
    return data;
}

static OSStatus OGReplaceSetProtocolList(SSLContextRef context, CFArrayRef protocols)
{
    OSStatus status = OGSetProtocolList(context, protocols);
    OGSafariSession *session = status == noErr ? OGSafariSessionAcquire(context) : NULL;
    CFDataRef data = session != NULL ? OGCopyProtocolBytes(protocols) : NULL;
    if (data != NULL)
    {
        OGSafariSessionSetProtocols(session, CFDataGetBytePtr(data), (size_t)CFDataGetLength(data));
        CFRelease(data);
    }
    OGSafariSessionRelease(session);
    return status;
}

static OSStatus OGReplaceCopyProtocolList(SSLContextRef context, CFArrayRef *protocols)
{
    OGSafariSession *session = protocols != NULL ? OGSafariSessionAcquireModern(context) : NULL;
    if (session == NULL)
        return OGCopyProtocolList(context, protocols);
    size_t length = 0;
    const UInt8 *bytes = OGSafariSessionSelectedProtocol(session, &length);
    CFStringRef name = bytes != NULL ? CFStringCreateWithBytes(kCFAllocatorDefault, bytes + 1, (CFIndex)length - 1, kCFStringEncodingUTF8, false) : NULL;
    *protocols = name != NULL ? CFArrayCreate(kCFAllocatorDefault, (const void **)&name, 1, &kCFTypeArrayCallBacks) : NULL;
    if (name != NULL)
        CFRelease(name);
    OGSafariSessionRelease(session);
    return *protocols != NULL ? noErr : OGSafariBadRequest;
}

#if defined(__arm__)

#define OGDefineResume(name, slot, moveContext, ...) \
    static uintptr_t slot __attribute__((used)) = 0; \
    __attribute__((naked)) static void name##Entry(void) \
    { \
        __asm__ volatile( \
            "push {r4, r7, lr}\n" \
            "add r7, sp, #4\n" \
            moveContext "\n" \
            "movw r12, :lower16:(_" #slot " - (1f + 4))\n" \
            "movt r12, :upper16:(_" #slot " - (1f + 4))\n" \
            "1:\n" \
            "add r12, pc\n" \
            "ldr.w pc, [r12]\n"); \
    } \
    static const OGSafariResume name = {{0xb590, 0xaf01, __VA_ARGS__, 0xbf04, 0xf06f, 0x0031, 0xbd90}, name##Entry, &slot}

OGDefineResume(OGCloseResume, OGCloseTarget, "mov r4, r0", 0x4604, 0x2c00);
OGDefineResume(OGCipherResume, OGCipherTarget, "mov r4, r1", 0x2800, 0x460c);
OGDefineResume(OGCertificatesResume, OGCertificatesTarget, "mov r4, r1", 0x2800, 0x460c);

#define OGResume(name) &name

#else

#define OGResume(name) NULL

#endif

static OGSafariHook OGReleaseHook = {
    {"_SSLDisposeContext", "SSLDisposeContext"}, OGReplaceDisposeContext, (void **)&OGDisposeContext, NULL, true, NULL
};

static OGSafariHook OGHooks[] = {
    {{"SSLSetIOFuncs"}, OGReplaceSetFunctions, (void **)&OGSafariSystem.setFunctions, NULL, true, NULL},
    {{"SSLHandshake"}, OGReplaceHandshake, (void **)&OGHandshake, NULL, true, NULL},
    {{"SSLRead"}, OGReplaceRead, (void **)&OGRead, NULL, true, NULL},
    {{"SSLWrite"}, OGReplaceWrite, (void **)&OGWrite, NULL, true, NULL},
    {{"SSLGetSessionState"}, OGReplaceGetState, (void **)&OGGetState, NULL, true, NULL},
    {{"SSLGetNegotiatedProtocolVersion"}, OGReplaceGetVersion, (void **)&OGGetVersion, NULL, false, NULL},
    {{"SSLGetBufferedReadSize"}, OGReplaceGetBufferedSize, (void **)&OGGetBufferedSize, NULL, false, NULL},
    {{"SSLClose"}, OGReplaceClose, (void **)&OGClose, OGResume(OGCloseResume), false, NULL},
    {{"SSLGetNegotiatedCipher"}, OGReplaceGetCipher, (void **)&OGGetCipher, OGResume(OGCipherResume), false, NULL},
    {{"SSLCopyPeerTrust"}, OGReplaceCopyTrust, (void **)&OGCopyTrust, NULL, false, NULL},
    {{"SSLGetPeerSecTrust", "_SSLGetPeerSecTrust"}, OGReplaceGetTrust, (void **)&OGGetTrust, NULL, false, NULL},
    {{"_SSLCopyPeerCertificates", "SSLCopyPeerCertificates"}, OGReplaceCopyCertificates, (void **)&OGCopyCertificates, OGResume(OGCertificatesResume), false, NULL},
    {{"SSLGetClientCertificateState"}, OGReplaceGetCertificateState, (void **)&OGGetCertificateState, NULL, false, NULL},
    {{"SSLCopyDistinguishedNames"}, OGReplaceCopyNames, (void **)&OGCopyNames, NULL, false, NULL},
    {{"_SSLSetTrustedRoots", "SSLSetTrustedRoots"}, OGReplaceSetRoots, (void **)&OGSetRoots, NULL, false, NULL},
    {{"SSLSetALPNFunc"}, OGReplaceSetProtocolFunction, (void **)&OGSetProtocolFunction, NULL, false, NULL},
    {{"SSLSetALPNData"}, OGReplaceSetProtocolData, (void **)&OGSetProtocolData, NULL, false, NULL},
    {{"SSLGetALPNData"}, OGReplaceGetProtocolData, (void **)&OGGetProtocolData, NULL, false, NULL},
    {{"SSLSetALPNProtocols"}, OGReplaceSetProtocolList, (void **)&OGSetProtocolList, NULL, false, NULL},
    {{"SSLCopyALPNProtocols"}, OGReplaceCopyProtocolList, (void **)&OGCopyProtocolList, NULL, false, NULL},
    {{"_SSLNewContext", "SSLNewContext"}, OGReplaceNewContext, (void **)&OGNewContext, NULL, false, NULL},
    {{"SSLCreateContext"}, OGReplaceCreateContext, (void **)&OGCreateContext, NULL, false, NULL}
};

static const OGSafariGetter OGGetters[] = {
    {{"SSLGetConnection"}, (void **)&OGSafariSystem.getConnection, true},
    {{"SSLGetPeerDomainNameLength"}, (void **)&OGSafariSystem.getHostLength, true},
    {{"SSLGetPeerDomainName"}, (void **)&OGSafariSystem.getHost, true},
    {{"SSLGetCertificate"}, (void **)&OGSafariSystem.getCertificate, true},
    {{"_SSLGetEnableCertVerify", "SSLGetEnableCertVerify"}, (void **)&OGSafariSystem.getVerifies, true},
    {{"SSLGetSessionOption"}, (void **)&OGSafariSystem.getOption, false},
    {{"_SSLGetAllowsAnyRoot", "SSLGetAllowsAnyRoot"}, (void **)&OGSafariSystem.getAllowsAnyRoot, false},
    {{"_SSLGetAllowsExpiredCerts", "SSLGetAllowsExpiredCerts"}, (void **)&OGSafariSystem.getAllowsExpiredCertificates, false},
    {{"_SSLGetAllowsExpiredRoots", "SSLGetAllowsExpiredRoots"}, (void **)&OGSafariSystem.getAllowsExpiredRoots, false},
    {{"SSLGetNumberEnabledCiphers"}, (void **)&OGSafariSystem.getEnabledCipherCount, false},
    {{"SSLGetEnabledCiphers"}, (void **)&OGSafariSystem.getEnabledCiphers, false},
    {{"SSLGetNumberSupportedCiphers"}, (void **)&OGSafariSystem.getSupportedCipherCount, false},
    {{"SSLGetSupportedCiphers"}, (void **)&OGSafariSystem.getSupportedCiphers, false}
};

static const size_t OGHookCount = sizeof(OGHooks) / sizeof(OGHooks[0]);
static const size_t OGGetterCount = sizeof(OGGetters) / sizeof(OGGetters[0]);

static CFPropertyListRef OGCopySettings(bool *denied)
{
    int file = open(OGSettingPath, O_RDONLY);
    *denied = file < 0 && (errno == EPERM || errno == EACCES);
    if (file < 0)
        return NULL;
    CFMutableDataRef data = CFDataCreateMutable(kCFAllocatorDefault, 0);
    UInt8 buffer[1024];
    ssize_t count = 0;
    while (data != NULL && CFDataGetLength(data) < OGSettingLimit && (count = read(file, buffer, sizeof(buffer))) > 0)
        CFDataAppendBytes(data, buffer, count);
    close(file);
    CFPropertyListRef settings = data != NULL && count == 0 ? CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, NULL, NULL) : NULL;
    if (data != NULL)
        CFRelease(data);
    return settings;
}

static bool OGSettingEnabled(void)
{
    bool denied = false;
    bool enabled = false;
    CFPropertyListRef settings = OGCopySettings(&denied);
    if (settings != NULL)
    {
        CFTypeRef value = CFGetTypeID(settings) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(settings, CFSTR(OGSettingKey)) : NULL;
        enabled = value != NULL && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
        CFRelease(settings);
    }
    else if (denied)
    {
        CFTypeRef value = CFPreferencesCopyValue(CFSTR(OGSettingKey), CFSTR(OGSettingDomain), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        enabled = value != NULL && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
        if (value != NULL)
            CFRelease(value);
    }
    return enabled;
}

static void *OGFindFunction(void *library, const char * const *names)
{
    void *address = names[0] != NULL ? dlsym(library, names[0]) : NULL;
    return address == NULL && names[1] != NULL ? dlsym(library, names[1]) : address;
}

static bool OGFindRelease(void *library)
{
    CFTypeID (*getType)(void) = (CFTypeID (*)(void))dlsym(library, "SSLContextGetTypeID");
    if (getType == NULL)
        OGReleaseHook.address = OGFindFunction(library, OGReleaseHook.names);
    else
    {
        const OGObjectClass *(*getClass)(CFTypeID type) = (const OGObjectClass *(*)(CFTypeID))dlsym(RTLD_DEFAULT, "_CFRuntimeGetClassWithTypeID");
        const OGObjectClass *objectClass = getClass != NULL ? getClass(getType()) : NULL;
        if (objectClass == NULL || objectClass->className == NULL || strcmp(objectClass->className, "SSLContext") != 0)
            return false;
        OGReleaseHook.address = (void *)objectClass->finalize;
        OGReleaseHook.replacement = OGReplaceFinalizeContext;
        OGReleaseHook.original = (void **)&OGFinalizeContext;
    }
    return OGSafariPatchPossible(OGReleaseHook.address, OGReleaseHook.resume);
}

static bool OGHookReady(const char *name)
{
    for (size_t index = 0; index < OGHookCount; index++)
        if (strcmp(OGHooks[index].names[0], name) == 0)
            return OGHooks[index].address != NULL;
    return false;
}

static bool OGFindHooks(void *library)
{
    for (size_t index = 0; index < OGHookCount; index++)
    {
        OGSafariHook *hook = &OGHooks[index];
        hook->address = OGFindFunction(library, hook->names);
        if (hook->original == (void **)&OGCopyCertificates)
        {
            void *followed = OGSafariPatchFollow(hook->address);
            OGCertificatesFollowed = followed != NULL;
            hook->address = OGCertificatesFollowed ? followed : hook->address;
        }
        if (!OGSafariPatchPossible(hook->address, hook->resume))
            hook->address = NULL;
        if (hook->address == NULL && hook->required)
            return false;
    }
    return (OGHookReady("SSLCopyPeerTrust") || OGHookReady("SSLGetPeerSecTrust")) && (OGHookReady("_SSLNewContext") || OGHookReady("SSLCreateContext"));
}

static bool OGFindGetters(void *library)
{
    for (size_t index = 0; index < OGGetterCount; index++)
    {
        *OGGetters[index].function = OGFindFunction(library, OGGetters[index].names);
        if (*OGGetters[index].function == NULL && OGGetters[index].required)
            return false;
    }
    return true;
}

static void OGInstall(const OGSafariHook *hook)
{
    if (hook->address != NULL)
        OGSafariPatchApply(hook->address, hook->replacement, hook->original, hook->resume);
}

__attribute__((constructor)) static void OGSafariStart(void)
{
    if (kCFCoreFoundationVersionNumber < OGOldestSystem || kCFCoreFoundationVersionNumber >= OGModernSystem || !OGSettingEnabled())
        return;
    void *library = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
    if (library == NULL || !OGFindGetters(library) || !OGFindRelease(library) || !OGFindHooks(library) || !OGSafariPatchPrepare())
        return;
    OGInstall(&OGReleaseHook);
    for (size_t index = 0; index < OGHookCount; index++)
        OGInstall(&OGHooks[index]);
}
