#import "OGScanSheet.h"
#import "OGSheet.h"
#import "OGStyle.h"
#import "OGToast.h"

#import "OGPlatformQRCode.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>

@interface OGScanSheet () <AVCaptureVideoDataOutputSampleBufferDelegate>
{
    AVCaptureDevice *_device;
    AVCaptureSession *_session;
    AVCaptureVideoDataOutput *_output;
    AVCaptureVideoPreviewLayer *_previewLayer;
    dispatch_queue_t _queue;
    OGPlatformQRCodeDetector *_detector;
    CAShapeLayer *_frameLayer;
    UILabel *_hintLabel;
    UIButton *_closeButton;
    UIButton *_torchButton;
    NSString *_reportedPayload;
    BOOL _finished;
}

@end

@implementation OGScanSheet

+ (BOOL)isAvailable
{
    return NSClassFromString(@"AVCaptureVideoDataOutput") != nil && [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo] != nil;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.backgroundColor = [UIColor blackColor];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _detector = [[OGPlatformQRCodeDetector alloc] init];
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.scan", NULL);
        _frameLayer = [CAShapeLayer layer];
        _frameLayer.fillColor = [UIColor clearColor].CGColor;
        _frameLayer.strokeColor = [UIColor whiteColor].CGColor;
        _frameLayer.lineWidth = 4.0f;
        _frameLayer.lineCap = kCALineCapRound;
        _frameLayer.lineJoin = kCALineJoinRound;
        [self.layer addSublayer:_frameLayer];
        _hintLabel = OGMakeLabel(OGRegularFont(15.0f), [UIColor whiteColor], NSTextAlignmentCenter);
        _hintLabel.numberOfLines = 0;
        [self addSubview:_hintLabel];
        _closeButton = OGMakeIconButton(OGIconClose, OGLocalized(@"Common.Close"), self, @selector(closePressed));
        [_closeButton setImage:OGIconImage(OGIconClose, [UIColor whiteColor]) forState:UIControlStateNormal];
        [self addSubview:_closeButton];
        _torchButton = OGMakeIconButton(OGIconTorch, OGLocalized(@"Scan.Torch"), self, @selector(torchPressed));
        [_torchButton setImage:OGIconImage(OGIconTorch, [UIColor whiteColor]) forState:UIControlStateNormal];
        [self addSubview:_torchButton];
    }
    return self;
}

- (void)dealloc
{
    [_output setSampleBufferDelegate:nil queue:NULL];
}

- (void)setHint:(NSString *)hint
{
    _hint = [hint copy];
    _hintLabel.text = hint;
}

- (BOOL)prepareSession
{
    _device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:_device error:&error];
    if (input == nil)
    {
        [OGToast showText:error.localizedDescription ?: OGLocalized(@"Scan.Unavailable")];
        return NO;
    }
    _session = [[AVCaptureSession alloc] init];
    if ([_session canSetSessionPreset:AVCaptureSessionPreset640x480])
        _session.sessionPreset = AVCaptureSessionPreset640x480;
    [_session addInput:input];
    _output = [[AVCaptureVideoDataOutput alloc] init];
    _output.alwaysDiscardsLateVideoFrames = YES;
    NSNumber *planar = @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
    BOOL supportsPlanar = [_output respondsToSelector:@selector(availableVideoCVPixelFormatTypes)] && [_output.availableVideoCVPixelFormatTypes containsObject:planar];
    if (!supportsPlanar)
    {
        [OGToast showText:OGLocalized(@"Scan.Unavailable")];
        return NO;
    }
    _output.videoSettings = @{(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: planar};
    [_output setSampleBufferDelegate:self queue:_queue];
    [_session addOutput:_output];
    _previewLayer = [AVCaptureVideoPreviewLayer layerWithSession:_session];
    _previewLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    [self.layer insertSublayer:_previewLayer atIndex:0];
    _torchButton.hidden = !_device.hasTorch;
    return YES;
}

- (void)present
{
    if (![self prepareSession])
        return;
    UIView *host = [OGSheet hostView];
    [host endEditing:YES];
    self.frame = host.bounds;
    self.alpha = 0.0f;
    [host addSubview:self];
    AVCaptureSession *session = _session;
    dispatch_async(_queue, ^
    {
        [session startRunning];
    });
    [UIView animateWithDuration:0.2 animations:^{ self.alpha = 1.0f; }];
}

- (void)finishWithPayload:(NSString *)payload
{
    if (_finished)
        return;
    _finished = YES;
    [self setTorchEnabled:NO];
    AVCaptureSession *session = _session;
    dispatch_async(_queue, ^
    {
        [session stopRunning];
    });
    [UIView animateWithDuration:0.2 animations:^{ self.alpha = 0.0f; } completion:^(__unused BOOL finished)
    {
        [self removeFromSuperview];
        if (payload != nil && _scanned != nil)
            _scanned(payload);
    }];
}

- (void)closePressed
{
    [self finishWithPayload:nil];
}

- (void)setTorchEnabled:(BOOL)enabled
{
    AVCaptureTorchMode mode = enabled ? AVCaptureTorchModeOn : AVCaptureTorchModeOff;
    if (!_device.hasTorch || _device.torchMode == mode || ![_device isTorchModeSupported:mode] || ![_device lockForConfiguration:NULL])
        return;
    _device.torchMode = mode;
    [_device unlockForConfiguration];
}

- (void)torchPressed
{
    [self setTorchEnabled:_device.torchMode != AVCaptureTorchModeOn];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    CGFloat side = floorf(MIN(size.width, size.height) * 0.66f);
    CGRect frame = CGRectMake(floorf((size.width - side) / 2.0f), floorf((size.height - side) / 2.0f) - 20.0f, side, side);
    CGFloat arm = 28.0f, radius = 16.0f;
    UIBezierPath *path = [UIBezierPath bezierPath];
    for (NSUInteger corner = 0; corner < 4; corner++)
    {
        CGFloat horizontal = corner == 0 || corner == 3 ? 1.0f : -1.0f;
        CGFloat vertical = corner < 2 ? 1.0f : -1.0f;
        CGPoint point = CGPointMake(horizontal > 0.0f ? CGRectGetMinX(frame) : CGRectGetMaxX(frame), vertical > 0.0f ? CGRectGetMinY(frame) : CGRectGetMaxY(frame));
        [path moveToPoint:CGPointMake(point.x, point.y + vertical * (radius + arm))];
        [path addLineToPoint:CGPointMake(point.x, point.y + vertical * radius)];
        [path addQuadCurveToPoint:CGPointMake(point.x + horizontal * radius, point.y) controlPoint:point];
        [path addLineToPoint:CGPointMake(point.x + horizontal * (radius + arm), point.y)];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _previewLayer.frame = self.bounds;
    _frameLayer.frame = self.bounds;
    _frameLayer.path = path.CGPath;
    [CATransaction commit];
    CGFloat top = [OGSheet topInset] + 6.0f;
    _closeButton.frame = CGRectMake(size.width - 50.0f, top, 44.0f, 44.0f);
    _torchButton.frame = CGRectMake(6.0f, top, 44.0f, 44.0f);
    _hintLabel.frame = CGRectMake(32.0f, CGRectGetMaxY(frame) + 20.0f, size.width - 64.0f, 60.0f);
}

- (void)captureOutput:(AVCaptureOutput *)__unused output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer fromConnection:(AVCaptureConnection *)__unused connection
{
    CVImageBufferRef image = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (image == NULL)
        return;
    CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    NSArray *detections = [_detector detectInGrayscalePixels:CVPixelBufferGetBaseAddressOfPlane(image, 0) width:(int)CVPixelBufferGetWidthOfPlane(image, 0) height:(int)CVPixelBufferGetHeightOfPlane(image, 0) bytesPerRow:CVPixelBufferGetBytesPerRowOfPlane(image, 0)];
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    if (detections.count == 0)
        return;
    NSMutableArray *payloads = [NSMutableArray array];
    for (OGPlatformQRCodeDetection *detection in detections)
    {
        if (detection.payload != nil)
            [payloads addObject:detection.payload];
    }
    dispatch_async(dispatch_get_main_queue(), ^
    {
        for (NSString *payload in payloads)
            [self handlePayload:payload];
    });
}

- (void)handlePayload:(NSString *)payload
{
    if (_finished || [payload isEqualToString:_reportedPayload])
        return;
    _reportedPayload = payload;
    NSString *progress = nil;
    NSString *assembled = _assembles == nil ? payload : _assembles(payload, &progress);
    if (assembled == nil)
    {
        _hintLabel.text = progress;
        return;
    }
    if (_accepts != nil && !_accepts(assembled))
    {
        _hintLabel.text = _invalidHint;
        return;
    }
    [self finishWithPayload:assembled];
}

@end
