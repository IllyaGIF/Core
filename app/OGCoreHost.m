#import <Foundation/Foundation.h>

#import "OGDiagnostics.h"
#import "GCDAsyncSocketOpenSSL.h"
#import "Ios6DiagnosticLog.h"

#import <openssl/ssl.h>

void GCDAsyncSocketInitializeOpenSSL(void)
{
    OPENSSL_init_ssl(OPENSSL_INIT_LOAD_SSL_STRINGS | OPENSSL_INIT_LOAD_CRYPTO_STRINGS, NULL);
}

int TGIOS6NativeDiagnosticsEnabled(void)
{
    return OGDiagnosticsEnabled() ? 1 : 0;
}

void TGIOS6NativeDiagnosticWrite(const char *bytes, size_t length)
{
    if (bytes == NULL || length == 0 || !OGDiagnosticsEnabled())
        return;
    NSLog(@"%.*s", (int)MIN(length, (size_t)INT_MAX), bytes);
}
