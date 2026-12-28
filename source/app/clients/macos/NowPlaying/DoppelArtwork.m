#import "DoppelArtwork.h"
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>

@protocol DoppelPlaybackQueue <NSObject>
+ (instancetype)localDestination;
- (instancetype)initWithIdentifiers:(NSArray *)identifiers;
- (void)setArtworkWidth:(double)width;
- (void)setArtworkHeight:(double)height;
- (BOOL)includeArtwork;
- (void)performRequestForDestination:(id)destination completion:(void (^)(id))completion;
- (id<DoppelPlaybackQueue>)contentItemForIdentifier:(NSString *)identifier;
- (id<DoppelPlaybackQueue>)artwork;
- (NSData *)imageData;
@end

static NSData *largerArtwork(NSString *identifier) {
    Class requestClass = NSClassFromString(@"MRPlaybackQueueRequest");
    Class<DoppelPlaybackQueue> destinationClass = NSClassFromString(@"MRDestination");
    if (!identifier.length || ![requestClass instancesRespondToSelector:@selector(initWithIdentifiers:)] ||
        ![destinationClass respondsToSelector:@selector(localDestination)]) return nil;
    @try {
        id<DoppelPlaybackQueue> request = [(id<DoppelPlaybackQueue>)[requestClass alloc] initWithIdentifiers:@[identifier]];
        if (![request respondsToSelector:@selector(setArtworkWidth:)] ||
            ![request respondsToSelector:@selector(setArtworkHeight:)] ||
            ![request respondsToSelector:@selector(includeArtwork)] ||
            ![request respondsToSelector:@selector(performRequestForDestination:completion:)]) return nil;
        [request setArtworkWidth:600];
        [request setArtworkHeight:600];
        id destination = [destinationClass localDestination];
        if (!destination || ![request includeArtwork]) return nil;
        dispatch_semaphore_t ready = dispatch_semaphore_create(0);
        __block id<DoppelPlaybackQueue> queue;
        [request performRequestForDestination:destination completion:^(id response) {
            queue = response;
            dispatch_semaphore_signal(ready);
        }];
        if (dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC)) ||
            ![queue respondsToSelector:@selector(contentItemForIdentifier:)]) return nil;
        id<DoppelPlaybackQueue> item = [queue contentItemForIdentifier:identifier];
        if (![item respondsToSelector:@selector(artwork)]) return nil;
        id<DoppelPlaybackQueue> artwork = [item artwork];
        if (![artwork respondsToSelector:@selector(imageData)]) return nil;
        NSData *data = [artwork imageData];
        return [data isKindOfClass:NSData.class] ? data : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

static CGImageRef thumbnail(NSData *data, NSInteger pixels) {
    if (!data.length) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return NULL;
    NSDictionary *attributes = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSInteger width = [attributes[(__bridge NSString *)kCGImagePropertyPixelWidth] integerValue];
    NSInteger height = [attributes[(__bridge NSString *)kCGImagePropertyPixelHeight] integerValue];
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(MIN(pixels, MAX(width, height)))
    };
    CGImageRef image = width > 0 && height > 0 ?
        CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options) : NULL;
    CFRelease(source);
    return image;
}

static size_t longestEdge(CGImageRef image) {
    return image ? MAX(CGImageGetWidth(image), CGImageGetHeight(image)) : 0;
}

static CVPixelBufferRef pixelBuffer(NSInteger width, NSInteger height, NSDictionary *attributes) {
    id format = attributes[(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey];
    if ([format isKindOfClass:NSArray.class]) format = [format firstObject];
    CVPixelBufferRef buffer = NULL;
    CVPixelBufferCreate(NULL, width, height, format ? [format unsignedIntValue] : kCVPixelFormatType_32BGRA,
        (__bridge CFDictionaryRef)attributes, &buffer);
    return buffer;
}

static BOOL draw(CGImageRef image, CVPixelBufferRef buffer) {
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    CVPixelBufferRef canvas = pixelBuffer(width, height, @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey:@{}});
    if (!canvas) return NO;
    CVPixelBufferLockBaseAddress(canvas, 0);
    CGColorSpaceRef color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(canvas), width, height, 8,
        CVPixelBufferGetBytesPerRow(canvas), color, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    if (context) {
        CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
        CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
        CGContextRelease(context);
    }
    CGColorSpaceRelease(color);
    CVPixelBufferUnlockBaseAddress(canvas, 0);
    VTPixelTransferSessionRef transfer = NULL;
    BOOL drawn = context && VTPixelTransferSessionCreate(NULL, &transfer) == noErr &&
        VTPixelTransferSessionTransferImage(transfer, canvas, buffer) == noErr;
    if (transfer) CFRelease(transfer);
    CVPixelBufferRelease(canvas);
    return drawn;
}

static CGImageRef sharpened(CGImageRef image, NSInteger pixels) {
    if (@available(macOS 26.0, *)) {
        if (!image || !VTLowLatencySuperResolutionScalerConfiguration.supported) return NULL;
        CMVideoDimensions least = VTLowLatencySuperResolutionScalerConfiguration.minimumDimensions;
        double fit = MAX(1, MAX((double)least.width / CGImageGetWidth(image), (double)least.height / CGImageGetHeight(image)));
        NSInteger width = 2 * (NSInteger)ceil(CGImageGetWidth(image) * fit / 2);
        NSInteger height = 2 * (NSInteger)ceil(CGImageGetHeight(image) * fit / 2);
        NSArray<NSNumber *> *factors = [[VTLowLatencySuperResolutionScalerConfiguration
            supportedScaleFactorsForFrameWidth:width frameHeight:height] sortedArrayUsingSelector:@selector(compare:)];
        NSNumber *factor = factors.lastObject;
        for (NSNumber *next in factors) if (MAX(width, height) * next.doubleValue >= pixels) { factor = next; break; }
        if (!factor) return NULL;
        VTLowLatencySuperResolutionScalerConfiguration *configuration = [[VTLowLatencySuperResolutionScalerConfiguration alloc]
            initWithFrameWidth:width frameHeight:height scaleFactor:factor.floatValue];
        CVPixelBufferRef source = pixelBuffer(width, height, configuration.sourcePixelBufferAttributes);
        CVPixelBufferRef target = pixelBuffer(lround(width * factor.doubleValue), lround(height * factor.doubleValue),
            configuration.destinationPixelBufferAttributes);
        CGImageRef result = NULL;
        VTFrameProcessor *processor = [VTFrameProcessor new];
        if (source && target && draw(image, source) && [processor startSessionWithConfiguration:configuration error:nil]) {
            VTFrameProcessorFrame *from = [[VTFrameProcessorFrame alloc] initWithBuffer:source presentationTimeStamp:kCMTimeZero];
            VTFrameProcessorFrame *to = [[VTFrameProcessorFrame alloc] initWithBuffer:target presentationTimeStamp:kCMTimeZero];
            if (from && to && [processor processWithParameters:[[VTLowLatencySuperResolutionScalerParameters alloc]
                initWithSourceFrame:from destinationFrame:to] error:nil]) VTCreateCGImageFromCVPixelBuffer(target, NULL, &result);
            [processor endSession];
        }
        CVPixelBufferRelease(source);
        CVPixelBufferRelease(target);
        return result;
    }
    return NULL;
}

NSData *DoppelArtworkJPEG(NSData *original, NSString *identifier, NSInteger pixels) {
    if (pixels != 96 && pixels != 600) return nil;
    CGImageRef image = thumbnail(original, pixels);
    if (pixels == 600 && longestEdge(image) < 600 && identifier.length) {
        CGImageRef large = thumbnail(largerArtwork(identifier), pixels);
        if (longestEdge(large) > longestEdge(image)) {
            if (image) CGImageRelease(image);
            image = large;
        } else {
            if (large) CGImageRelease(large);
        }
    }
    if (!image) return nil;
    if (pixels == 600 && longestEdge(image) < 600) {
        CGImageRef clear = sharpened(image, pixels);
        if (clear) {
            CGImageRelease(image);
            image = clear;
        }
    }
    NSData *jpeg = nil;
    for (NSNumber *quality in @[@0.88, @0.76, @0.6, @0.45, @0.3, @0.16]) {
        NSMutableData *buffer = [NSMutableData new];
        CGImageDestinationRef output = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)buffer,
            CFSTR("public.jpeg"), 1, NULL);
        if (!output) break;
        NSDictionary *options = @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality:quality,
            (__bridge NSString *)kCGImageDestinationImageMaxPixelSize:@(MIN((size_t)pixels, longestEdge(image)))};
        CGImageDestinationAddImage(output, image, (__bridge CFDictionaryRef)options);
        BOOL success = CGImageDestinationFinalize(output);
        CFRelease(output);
        if (success && buffer.length < 120000) {
            jpeg = buffer;
            break;
        }
    }
    CGImageRelease(image);
    return jpeg;
}
