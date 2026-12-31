#import <Foundation/Foundation.h>

typedef struct OGTelegramSocket OGTelegramSocket;

NSInteger OGTelegramDatacenterForHost(NSString *host, BOOL *media);
BOOL OGTelegramHostIsDatacenter(NSString *host);
OGTelegramSocket *OGTelegramSocketOpen(NSInteger datacenter, BOOL media);
void OGTelegramSocketRelay(OGTelegramSocket *socket, int client, const uint8_t *greeting, BOOL (^keepsRunning)(void));
void OGTelegramSocketClose(OGTelegramSocket *socket);

enum { OGTelegramGreetingLength = 64 };

BOOL OGTelegramGreetingRead(uint8_t *greeting, NSInteger *datacenter, BOOL *media);
