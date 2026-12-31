#include "OGSafariTrust.h"
#include "OGSafariRoots.h"
#include "../engine/OGCoreGitHubTLSRoots.h"
#include "../engine/OGCoreTLSRoots.h"

#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <pthread.h>

static pthread_once_t OGAnchorsOnce = PTHREAD_ONCE_INIT;
static CFMutableArrayRef OGAnchors = NULL;

static bool OGAppendCertificate(CFMutableArrayRef array, const X509 *certificate)
{
    unsigned char *bytes = NULL;
    int length = i2d_X509(certificate, &bytes);
    if (length <= 0)
        return false;
    CFDataRef data = CFDataCreate(kCFAllocatorDefault, bytes, length);
    OPENSSL_free(bytes);
    if (data == NULL)
        return false;
    SecCertificateRef converted = SecCertificateCreateWithData(kCFAllocatorDefault, data);
    CFRelease(data);
    if (converted == NULL)
        return false;
    CFArrayAppendValue(array, converted);
    CFRelease(converted);
    return true;
}

static void OGAppendAnchors(const char *text, size_t length)
{
    BIO *source = BIO_new_mem_buf(text, (int)length);
    if (source == NULL)
        return;
    X509 *certificate;
    while ((certificate = PEM_read_bio_X509(source, NULL, NULL, NULL)) != NULL)
    {
        OGAppendCertificate(OGAnchors, certificate);
        X509_free(certificate);
    }
    ERR_clear_error();
    BIO_free(source);
}

static void OGLoadAnchors(void)
{
    OGAnchors = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    if (OGAnchors == NULL)
        return;
    OGAppendAnchors(OGSafariRoots, sizeof(OGSafariRoots) - 1);
    OGAppendAnchors(OGCoreTLSRoots, sizeof(OGCoreTLSRoots) - 1);
    OGAppendAnchors(OGCoreGitHubTLSRoots, sizeof(OGCoreGitHubTLSRoots) - 1);
}

static CFMutableArrayRef OGCopyChain(X509 *leaf, const STACK_OF(X509) *chain)
{
    CFMutableArrayRef array = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    if (array == NULL)
        return NULL;
    if (!OGAppendCertificate(array, leaf))
    {
        CFRelease(array);
        return NULL;
    }
    for (int index = 0; index < sk_X509_num(chain); index++)
    {
        const X509 *certificate = sk_X509_value(chain, index);
        if (certificate != leaf)
            OGAppendCertificate(array, certificate);
    }
    return array;
}

bool OGSafariTrustCreate(const char *host, X509 *leaf, const STACK_OF(X509) *chain, SecTrustRef *trust, CFArrayRef *certificates)
{
    *trust = NULL;
    *certificates = NULL;
    if (host == NULL || leaf == NULL)
        return false;
    CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, host, kCFStringEncodingUTF8);
    if (name == NULL)
        return false;
    SecPolicyRef policy = SecPolicyCreateSSL(true, name);
    CFRelease(name);
    if (policy == NULL)
        return false;
    CFMutableArrayRef array = OGCopyChain(leaf, chain);
    SecTrustRef created = NULL;
    OSStatus status = array != NULL ? SecTrustCreateWithCertificates(array, policy, &created) : errSecAllocate;
    CFRelease(policy);
    if (status != noErr || created == NULL)
    {
        if (created != NULL)
            CFRelease(created);
        if (array != NULL)
            CFRelease(array);
        return false;
    }
    pthread_once(&OGAnchorsOnce, OGLoadAnchors);
    if (OGAnchors != NULL && CFArrayGetCount(OGAnchors) > 0 && SecTrustSetAnchorCertificates(created, OGAnchors) == noErr &&
        SecTrustSetAnchorCertificatesOnly(created, false) != noErr)
    {
        CFRelease(created);
        CFRelease(array);
        return false;
    }
    *trust = created;
    *certificates = array;
    return true;
}

bool OGSafariTrustAccepts(SecTrustRef trust)
{
    SecTrustResultType result = kSecTrustResultInvalid;
    if (trust == NULL || SecTrustEvaluate(trust, &result) != noErr)
        return false;
    return result == kSecTrustResultProceed || result == kSecTrustResultUnspecified;
}
