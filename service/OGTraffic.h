#import <Foundation/Foundation.h>

typedef struct {
    int64_t incoming;
    int64_t outgoing;
} OGTraffic;

void OGTrafficAddIncoming(size_t length);
void OGTrafficAddOutgoing(size_t length);
void OGTrafficAttach(uint32_t identifier);
OGTraffic OGTrafficTotal(void);
