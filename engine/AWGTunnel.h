#import <Foundation/Foundation.h>
#import "OGMASQUE.h"

@class AWGConfig;
@class AWGHandshake;
@class OGMASQUEIdentity;

typedef NS_ENUM(NSInteger, AWGTunnelState) {
    AWGTunnelStateIdle = 0,
    AWGTunnelStateConnecting,
    AWGTunnelStateConnected,
    AWGTunnelStateReconnecting,
    AWGTunnelStateFailed
};

@protocol AWGTunnelDelegate <NSObject>
@optional
- (void)tunnelDidChangeState:(AWGTunnelState)state;
- (void)tunnelDidFailWithError:(NSError *)error;
- (void)tunnel:(id)tunnel didRoamToConfig:(AWGConfig *)config;
@end

@protocol AWGRawPacketDelegate <NSObject>
- (void)awgDidReceiveRawPacket:(const uint8_t *)bytes length:(size_t)length;
@end

int awg_grow_sockbuf(int fd, int opt, int want);

typedef struct { const uint8_t *bytes; size_t length; } AWGRawPacket;

@interface AWGTunnel : NSObject

@property (nonatomic, readonly) AWGTunnelState state;
@property (nonatomic, readonly) uint16_t socksPort;
@property (nonatomic, assign) id<AWGTunnelDelegate> delegate;
@property (retain) id<AWGRawPacketDelegate> rawPacketDelegate;

@property (nonatomic, assign) BOOL startsSOCKSListener;
- (void)handleSOCKSClient:(int)clientFd;
@property (nonatomic, readonly) NSTimeInterval handshakeAge;

@property (nonatomic, assign) unsigned int connectSeconds;
@property (nonatomic, assign) BOOL mobileNetwork;
@property (nonatomic, readonly) NSUInteger recentRttMilliseconds;
@property (nonatomic, readonly) BOOL waitingForReply;
- (void)getReceivedBytes:(uint64_t *)received sentBytes:(uint64_t *)sent;
@property (nonatomic, readonly) NSTimeInterval lastPayloadAt;
@property (nonatomic, readonly) NSTimeInterval lastDataAt;
@property (nonatomic, readonly) BOOL trafficConfirmed;
@property (nonatomic, readonly) uint64_t bytesSent;
@property (nonatomic, readonly) uint64_t bytesReceived;
@property (nonatomic, readonly) BOOL masqueIdentityRejected;
@property (nonatomic, readonly) AWGConfig *config;
@property (nonatomic, readonly) NSArray *raceOutcomes;
@property (nonatomic, readonly) BOOL pathCut;
@property (nonatomic, readonly) BOOL canRoam;
@property (nonatomic, readonly) NSString *localIPv4;
@property (nonatomic, readonly) NSString *localIPv6;
@property (nonatomic, copy) NSArray *(^roamingCandidates)(AWGConfig *current);

- (instancetype)initWithConfig:(AWGConfig *)config;
- (instancetype)initWithConfigs:(NSArray *)candidates;
- (instancetype)initWithMASQUEIdentity:(OGMASQUEIdentity *)identity transport:(OGMASQUETransport)transport;
- (instancetype)initWithMASQUEIdentity:(OGMASQUEIdentity *)identity transport:(OGMASQUETransport)transport host:(NSString *)host;
- (instancetype)initWithMASQUEIdentity:(OGMASQUEIdentity *)identity transport:(OGMASQUETransport)transport host:(NSString *)host port:(uint16_t)port;
- (instancetype)initWithMASQUEIdentity:(OGMASQUEIdentity *)identity transport:(OGMASQUETransport)transport host:(NSString *)host port:(uint16_t)port serverName:(NSString *)serverName;
- (BOOL)startWithError:(NSError **)error cancelled:(BOOL (^)(void))cancelled;
- (BOOL)startWithError:(NSError **)error;
- (void)stop;
- (BOOL)roam;

- (void)relayClient:(int)clientFd host:(NSString *)host port:(uint16_t)port
            okReply:(NSData *)okReply failReply:(NSData *)failReply
        initialData:(NSData *)initialData;

- (NSData *)relayDNSQuery:(NSData *)query;

- (void)sendRawIPPackets:(const AWGRawPacket *)packets count:(size_t)count;

@property (nonatomic, assign) int utunFd;

- (void)sendTunnelPacket:(NSData *)packet;
- (void)sendTunnelPacketBytes:(const uint8_t *)bytes length:(size_t)length;
- (void)deliverData:(NSData *)data toConnection:(uint32_t)connectionID;
- (void)deliverData:(NSData *)data toFd:(int)clientFd connectionID:(uint32_t)connectionID;

@end
