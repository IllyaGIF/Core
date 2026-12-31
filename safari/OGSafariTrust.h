#ifndef OGSafariTrust_h
#define OGSafariTrust_h

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <openssl/x509.h>
#include <stdbool.h>

bool OGSafariTrustCreate(const char *host, X509 *leaf, const STACK_OF(X509) *chain, SecTrustRef *trust, CFArrayRef *certificates);
bool OGSafariTrustAccepts(SecTrustRef trust);

#endif
