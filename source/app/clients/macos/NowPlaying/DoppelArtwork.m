#import "DoppelArtwork.h"
#import <ImageIO/ImageIO.h>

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
    NSData *jpeg = nil;
    for (NSNumber *quality in @[@0.88, @0.76, @0.6, @0.45, @0.3, @0.16]) {
        NSMutableData *buffer = [NSMutableData new];
        CGImageDestinationRef output = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)buffer,
            CFSTR("public.jpeg"), 1, NULL);
        if (!output) break;
        NSDictionary *options = @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality:quality};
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
