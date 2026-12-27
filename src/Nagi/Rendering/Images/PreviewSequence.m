#import "PreviewSequence.h"

// Limit decoded pixels, not file size. ImageIO applies EXIF orientation while
// downsampling. Keep original dimensions for the buffer's text description.
id decodeImageFile(NSURL *url, BOOL animate, CGSize *size) {
    id source = CFBridgingRelease(CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL));
    if (!source) return nil;
    CGImageSourceRef src = (__bridge CGImageSourceRef)source;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    NSInteger w = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] integerValue];
    NSInteger h = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] integerValue];
    NSInteger orientation = [info[(__bridge NSString *)kCGImagePropertyOrientation] integerValue];
    if (w <= 0 || h <= 0) return nil;
    BOOL rotated = orientation >= 5 && orientation <= 8;
    *size = rotated ? CGSizeMake(h,w) : CGSizeMake(w,h);
    if (animate) {
        PreviewSequence *sequence = [PreviewSequence decodeSource:src];
        if (sequence) return sequence;
    }
    CGFloat scale = MIN(1, sqrt(16.*1024*1024 / ((double)w*h)));
    return CFBridgingRelease(CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(MIN(8192, floor(MAX(w,h)*scale)))
    }));
}

@implementation PreviewSequence

// Decode bounded sequences off the UI thread. Oversized images use the static path.
+ (instancetype)decode:(NSString *)url {
    if (![url hasPrefix:@"data:image/gif;"] && ![url hasPrefix:@"data:image/webp;"]) return nil;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:[url componentsSeparatedByString:@","].lastObject options:0];
    if (!data) return nil;
    id source = CFBridgingRelease(CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL));
    return source ? [self decodeSource:(__bridge CGImageSourceRef)source] : nil;
}

+ (instancetype)decodeSource:(CGImageSourceRef)src {
    size_t count = CGImageSourceGetCount(src);
    if (count < 2 || count > 256) return nil;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyProperties(src,NULL));
    NSDictionary *info = props[@"{GIF}"] ?: props[@"{WebP}"];
    NSUInteger w = [info[@"CanvasPixelWidth"] unsignedIntegerValue];
    NSUInteger h = [info[@"CanvasPixelHeight"] unsignedIntegerValue];
    if (!w || !h || w > 4096 || h > 4096 || w*h*count > 8*1024*1024) return nil;
    NSMutableArray *frames = [NSMutableArray array], *ends = [NSMutableArray array];
    double elapsed = 0;
    NSUInteger bytes = 0;
    for (size_t i=0; i<count; i++) {
        NSDictionary *meta = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,i,NULL));
        NSDictionary *frame = meta[@"{GIF}"] ?: meta[@"{WebP}"];
        double seconds = [frame[@"UnclampedDelayTime"] ?: frame[@"DelayTime"] doubleValue];
        elapsed += seconds > 0 ? MAX(1./60.,seconds) : 0.1;
        CGImageRef image = CGImageSourceCreateImageAtIndex(src,i,(__bridge CFDictionaryRef)@{
            (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES
        });
        if (!image) return nil;
        bytes += CGImageGetBytesPerRow(image)*CGImageGetHeight(image);
        [frames addObject:CFBridgingRelease(image)];
        if (bytes > 32*1024*1024) return nil;
        [ends addObject:@(elapsed)];
    }
    PreviewSequence *seq = [PreviewSequence new];
    seq.frames = frames;
    seq.ends = ends;
    seq.loops = info[@"LoopCount"] ? [info[@"LoopCount"] unsignedIntegerValue] : 1;
    seq.bytes = bytes;
    return seq;
}

- (id)frameAt:(double)now delay:(int *)delay {
    double elapsed = MAX(0,now-_start), duration = _ends.lastObject.doubleValue;
    if (_loops && elapsed >= duration*_loops) return _frames.lastObject;
    double offset = fmod(elapsed,duration);
    NSUInteger i = 0;
    while (i+1 < _frames.count && _ends[i].doubleValue <= offset) i++;
    int ms = MAX(1,(int)ceil(MIN(3600,_ends[i].doubleValue-offset)*1000));
    if (!*delay || ms < *delay) *delay = ms;
    return _frames[i];
}
@end
