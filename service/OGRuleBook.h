#import <Foundation/Foundation.h>

#import "../shared/OGAddress.h"
#import "../shared/OGRules.h"

typedef NS_ENUM(uint8_t, OGFlowRoute) {
    OGFlowRouteTunnel,
    OGFlowRouteDirect,
    OGFlowRouteBlock,
    OGFlowRouteTunnelByName,
    OGFlowRouteDirectByName,
    OGFlowRouteTunnelIfUnnamed
};

typedef NS_ENUM(NSInteger, OGNameDecision) {
    OGNameDecisionPass,
    OGNameDecisionHandled,
    OGNameDecisionTunnel
};

typedef void (^OGNameAnswer)(const uint8_t *bytes, size_t length);

@interface OGRuleBook : NSObject

+ (OGRuleBook *)sharedBook;
@property (atomic, readonly) BOOL watchesNames;
@property (atomic, readonly) NSString *nameServer;
- (void)reload;
- (OGFlowRoute)routeForAddress:(OGAddress)address protocol:(int)protocol localPort:(uint16_t)localPort port:(uint16_t)port;
- (OGFlowRoute)routeForHost:(NSString *)host port:(uint16_t)port;
- (OGFlowRoute)routeForName:(NSString *)name route:(OGFlowRoute)route;
- (OGFlowRoute)routeForGreeting:(NSData *)greeting route:(OGFlowRoute)route;
- (OGNameDecision)answerQuery:(NSData *)query invents:(BOOL)invents receiver:(OGNameAnswer)receiver;
- (void)rememberAnswer:(const uint8_t *)bytes length:(size_t)length query:(NSData *)query;
- (NSString *)summary;

@end
