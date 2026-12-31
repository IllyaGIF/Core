#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, OGLinkQuality) {
    OGLinkQualityChecking,
    OGLinkQualityGood,
    OGLinkQualityFair,
    OGLinkQualityPoor,
    OGLinkQualityNoResponse
};

@interface OGLinkMonitor : NSObject

@property (nonatomic, copy) void (^updated)(void);
@property (nonatomic, readonly) OGLinkQuality quality;
@property (nonatomic, readonly) NSInteger latency;
@property (nonatomic, readonly) NSString *speedText;
@property (nonatomic, readonly) NSString *durationText;
- (void)start;
- (void)stop;

@end
