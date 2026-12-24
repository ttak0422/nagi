#import "ImageView.h"
#import "Rendering/Canvas.h"
#import "Rendering/Images/PreviewSequence.h"
#import <QuartzCore/QuartzCore.h>

@interface NagiImageView : NSView
@property int token;
@property ImageActivate activate;
@property NSRect cells;
@property NSProgress *load;
@property CALayer *picture;
@property PreviewSequence *sequence;
@property NSTimer *timer;
@end

static NSMutableDictionary<NSNumber *, NagiImageView *> *views;
static __weak NSView *host;
static NSRect grid;

@implementation NagiImageView {
    CGFloat _scale;
    NSPoint _offset;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    _picture = [CALayer layer];
    _picture.minificationFilter = kCAFilterTrilinear;
    [self.layer addSublayer:_picture];
    _scale = 1;
    return self;
}

- (void)animate {
    int delay = 0;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _picture.contents = [_sequence frameAt:CACurrentMediaTime() delay:&delay];
    [CATransaction commit];
    if (delay) {
        __weak NagiImageView *view = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:delay/1000. repeats:NO block:^(NSTimer *unused __unused) {
            [view animate];
        }];
    }
}

- (void)layoutPage {
    NSRect cells = self.cells;
    if (NSIsEmptyRect(cells) || !_picture.contents) {
        [_timer invalidate];
        [self removeFromSuperview];
        return;
    }
    self.frame = NSMakeRect(NSMinX(grid) + NSMinX(cells)*CellW, NSMaxY(grid) - NSMaxY(cells)*CellH,
                            cells.size.width*CellW, cells.size.height*CellH);
    self.layer.backgroundColor = host.layer.backgroundColor ?: NSColor.windowBackgroundColor.CGColor;
    if (!self.superview) {
        [host addSubview:self];
        if (_sequence) [self animate];
    }
}

- (void)layout {
    [super layout];
    CGImageRef image = (__bridge CGImageRef)_picture.contents;
    if (!image) return;
    CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    NSRect box = self.bounds;
    CGFloat factor = MIN(NSWidth(box)/w, NSHeight(box)/h) * _scale;
    w *= factor;
    h *= factor;
    CGFloat dx = MAX(0, (w - NSWidth(box))/2), dy = MAX(0, (h - NSHeight(box))/2);
    _offset.x = MAX(-dx, MIN(dx, _offset.x));
    _offset.y = MAX(-dy, MIN(dy, _offset.y));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _picture.frame = NSMakeRect(NSMidX(box) - w/2 + _offset.x, NSMidY(box) - h/2 + _offset.y, w, h);
    [CATransaction commit];
}

- (void)magnifyWithEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat x = p.x - NSMidX(self.bounds), y = p.y - NSMidY(self.bounds);
    CGFloat scale = MAX(1, MIN(16, _scale * (1 + event.magnification)));
    _offset.x = x + (_offset.x - x) * scale/_scale;
    _offset.y = y + (_offset.y - y) * scale/_scale;
    _scale = scale;
    self.needsLayout = YES;
}
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:host];
    self.activate(self.token);
    if (event.clickCount == 2) {
        _scale = _scale == 1 ? 2 : 1;
        _offset = NSZeroPoint;
        self.needsLayout = YES;
    }
}
- (void)mouseDragged:(NSEvent *)event {
    _offset.x += event.deltaX;
    _offset.y -= event.deltaY;
    self.needsLayout = YES;
}
- (void)mouseUp:(NSEvent *)event {}
- (void)scrollWheel:(NSEvent *)event {
    CGFloat step = event.hasPreciseScrollingDeltas ? 1 : 32;
    _offset.x += event.scrollingDeltaX * step;
    _offset.y -= event.scrollingDeltaY * step;
    self.needsLayout = YES;
}
@end

void layoutImageViews(NSView *editor, NSRect surface) {
    host = editor;
    grid = surface;
    for (NagiImageView *view in views.objectEnumerator) [view layoutPage];
}

// Limit decoded pixels, not file size. ImageIO applies EXIF orientation while
// downsampling. Keep original dimensions for the buffer's text description.
static id decode(NSURL *url, NSString **description) {
    id source = CFBridgingRelease(CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL));
    if (!source) return nil;
    CGImageSourceRef src = (__bridge CGImageSourceRef)source;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    NSInteger w = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] integerValue];
    NSInteger h = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] integerValue];
    NSInteger orientation = [info[(__bridge NSString *)kCGImagePropertyOrientation] integerValue];
    if (w <= 0 || h <= 0) return nil;
    BOOL rotated = orientation >= 5 && orientation <= 8;
    *description = [NSString stringWithFormat:@"%ld × %ld px", rotated ? h : w, rotated ? w : h];
    PreviewSequence *sequence = [PreviewSequence decodeSource:src];
    if (sequence) return sequence;
    CGFloat scale = MIN(1, sqrt(16.*1024*1024 / ((double)w*h)));
    return CFBridgingRelease(CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(MIN(8192, floor(MAX(w,h)*scale)))
    }));
}

void openImage(int token, const char *path, ImageReady ready, ImageActivate activate) {
    NSURL *url = [NSURL fileURLWithPath:@(path)];
    dispatch_async(dispatch_get_main_queue(), ^{
        static dispatch_queue_t queue;
        if (!views) {
            views = [NSMutableDictionary new];
            // Avoid decoding several large rasters in parallel while rapidly browsing files.
            queue = dispatch_queue_create("nagi.images", dispatch_queue_attr_make_with_autorelease_frequency(
                DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM));
        }
        NagiImageView *view = [[NagiImageView alloc] initWithFrame:NSZeroRect];
        view.token = token;
        view.activate = activate;
        NSProgress *load = [NSProgress discreteProgressWithTotalUnitCount:-1];
        view.load = load;
        views[@(token)] = view;
        dispatch_async(queue, ^{
            if (load.cancelled) return;
            NSString *description = nil;
            id image = decode(url, &description);
            if (load.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                NagiImageView *target = views[@(token)];
                if (target.load != load || !image) return;
                if ([image isKindOfClass:PreviewSequence.class]) {
                    target.sequence = image;
                    target.sequence.start = CACurrentMediaTime();
                    target.picture.contents = target.sequence.frames.firstObject;
                } else target.picture.contents = image;
                [target layoutPage];
            });
            ready(token, image ? description.UTF8String : NULL, image ? NULL : "Cannot decode image");
        });
    });
}

void placeImage(int token, int left, int top, int width, int height) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NagiImageView *view = views[@(token)];
        view.cells = NSMakeRect(left, top, width, height);
        [view layoutPage];
    });
}

void closeImage(int token) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NagiImageView *view = views[@(token)];
        [view.load cancel];
        [view.timer invalidate];
        [view removeFromSuperview];
        [views removeObjectForKey:@(token)];
    });
}
