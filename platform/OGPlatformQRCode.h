#import <UIKit/UIKit.h>

@interface OGPlatformQRCodeDetection : NSObject

@property (nonatomic, strong, readonly) NSString *payload;

@end

@interface OGPlatformQRCodeDetector : NSObject

- (NSArray *)detectInGrayscalePixels:(const uint8_t *)pixels width:(int)width height:(int)height bytesPerRow:(size_t)bytesPerRow;

@end

FOUNDATION_EXPORT NSArray *OGPlatformDetectQRCodes(UIImage *image);
