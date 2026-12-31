#import "OGPlatformQRCode.h"
#include "quirc.h"
#include <math.h>

@implementation OGPlatformQRCodeDetection

- (instancetype)initWithPayload:(NSString *)payload
{
    self = [super init];
    if (self != nil)
    {
        _payload = payload;
    }
    return self;
}

@end

@interface OGPlatformQRCodeDetector ()
{
    struct quirc *_decoder;
    int _width;
    int _height;
}

@end

@implementation OGPlatformQRCodeDetector

- (void)dealloc
{
    if (_decoder != NULL)
        quirc_destroy(_decoder);
}

- (uint8_t *)beginWithWidth:(int)width height:(int)height
{
    if (_decoder == NULL)
    {
        _decoder = quirc_new();
        if (_decoder == NULL)
            return NULL;
    }
    if (width != _width || height != _height)
    {
        if (quirc_resize(_decoder, width, height) < 0)
        {
            _width = 0;
            _height = 0;
            return NULL;
        }
        _width = width;
        _height = height;
    }
    return quirc_begin(_decoder, NULL, NULL);
}

- (NSArray *)decodeCurrentBuffer
{
    quirc_end(_decoder);
    NSMutableArray *result = [[NSMutableArray alloc] init];
    int count = quirc_count(_decoder);
    for (int index = 0; index < count; index++)
    {
        struct quirc_code code;
        struct quirc_data data;
        quirc_extract(_decoder, index, &code);
        quirc_decode_error_t error = quirc_decode(&code, &data);
        if (error == QUIRC_ERROR_DATA_ECC)
        {
            quirc_flip(&code);
            error = quirc_decode(&code, &data);
        }
        if (error != QUIRC_SUCCESS || data.payload_len <= 0)
            continue;
        NSString *payload = [[NSString alloc] initWithBytes:data.payload length:(NSUInteger)data.payload_len encoding:NSUTF8StringEncoding];
        if (payload == nil)
            payload = [[NSString alloc] initWithBytes:data.payload length:(NSUInteger)data.payload_len encoding:NSISOLatin1StringEncoding];
        if (payload.length != 0)
            [result addObject:[[OGPlatformQRCodeDetection alloc] initWithPayload:payload]];
    }
    return result;
}

- (NSArray *)detectInGrayscalePixels:(const uint8_t *)pixels width:(int)width height:(int)height bytesPerRow:(size_t)bytesPerRow
{
    if (pixels == NULL || width <= 0 || height <= 0)
        return @[];
    uint8_t *buffer = [self beginWithWidth:width height:height];
    if (buffer == NULL)
        return @[];
    for (int row = 0; row < height; row++)
        memcpy(buffer + (size_t)row * width, pixels + (size_t)row * bytesPerRow, (size_t)width);
    NSArray *detections = [self decodeCurrentBuffer];
    if (detections.count != 0)
        return detections;

    buffer = quirc_begin(_decoder, NULL, NULL);
    for (int row = 0; row < height; row++)
    {
        const uint8_t *source = pixels + (size_t)row * bytesPerRow;
        uint8_t *target = buffer + (size_t)row * width;
        for (int column = 0; column < width; column++)
            target[column] = (uint8_t)(255 - source[column]);
    }
    return [self decodeCurrentBuffer];
}

@end

NSArray *OGPlatformDetectQRCodes(UIImage *image)
{
    CGImageRef source = image.CGImage;
    if (source == NULL)
        return @[];
    size_t sourceWidth = CGImageGetWidth(source);
    size_t sourceHeight = CGImageGetHeight(source);
    if (sourceWidth == 0 || sourceHeight == 0)
        return @[];
    double scale = MIN(1.0, 1280.0 / MAX(sourceWidth, sourceHeight));
    int width = MAX(1, (int)floor(sourceWidth * scale));
    int height = MAX(1, (int)floor(sourceHeight * scale));
    NSMutableData *pixels = [[NSMutableData alloc] initWithLength:(NSUInteger)(width * height)];
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width, colorSpace, kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (context == NULL)
        return @[];
    CGContextSetGrayFillColor(context, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0, 0, width, height));
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), source);
    CGContextRelease(context);
    OGPlatformQRCodeDetector *detector = [[OGPlatformQRCodeDetector alloc] init];
    return [detector detectInGrayscalePixels:pixels.bytes width:width height:height bytesPerRow:(size_t)width];
}
