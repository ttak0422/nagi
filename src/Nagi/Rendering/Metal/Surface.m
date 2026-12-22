#import <QuartzCore/CATransaction.h>
#import "Surface.h"
#import "Rendering/Canvas.h"
#import <Metal/Metal.h>
#include <stdbool.h>

static CAMetalLayer *surface;
static id<MTLCommandQueue> queue;
static id<MTLTexture> texture;
static CGContextRef canvas;
static int cols, rows;

// The reader updates a single persistent texture. While the layer is waiting
// for a drawable, new frames replace the pending presentation in place.
static dispatch_queue_t presenter;
static NSObject *frameLock;
static id<MTLTexture> pending;
static int pendingBackground;
static id<MTLCommandBuffer> reading;
static BOOL failed;

CAMetalLayer *createMetalSurface(void) {
    surface = [CAMetalLayer layer];
    surface.device = MTLCreateSystemDefaultDevice();
    queue = [surface.device newCommandQueue];
    if (!queue) return nil;
    presenter = dispatch_queue_create("nagi.presentation", DISPATCH_QUEUE_SERIAL);
    frameLock = [NSObject new];
    surface.framebufferOnly = NO;
    surface.pixelFormat = MTLPixelFormatBGRA8Unorm;
    surface.magnificationFilter = kCAFilterNearest;
    surface.contentsGravity = kCAGravityTopLeft;
    surface.contentsScale = Scale;
    return surface;
}

Canvas currentCanvas(void) { return (Canvas){canvas, rows}; }

// The RPC reader owns the bitmap and allocates a new texture on resize.
int beginFrame(int width, int height) {
    NSUInteger w = (NSUInteger)width*CellW*Scale, h = (NSUInteger)height*CellH*Scale;
    if (canvas && texture && cols == width && rows == height &&
        texture.width == w && texture.height == h) return 1;
    if (canvas) CGContextRelease(canvas);
    cols = width; rows = height;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    canvas = CGBitmapContextCreate(NULL,w,h,8,w*4,cs,kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    if (!canvas) return 0;
    CGContextScaleCTM(canvas,Scale,Scale);
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
        MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    texture = [surface.device newTextureWithDescriptor:desc];
    return texture != nil;
}

static void upload(const bool *dirty) {
    size_t stride = CGBitmapContextGetBytesPerRow(canvas);
    const char *bytes = CGBitmapContextGetData(canvas);
    int pixels = CellH*Scale;
    for (int row = 0; row < rows;) {
        if (!dirty[row]) { row++; continue; }
        int first = row++;
        while (row < rows && dirty[row]) row++;
        int y = first*pixels;
        [texture replaceRegion:MTLRegionMake2D(0,y,texture.width,(row-first)*pixels) mipmapLevel:0
            withBytes:bytes+stride*y bytesPerRow:stride];
    }
}

static void configureLayer(CGSize size, int background) {
    static int lastBackground = -1;
    if (background == lastBackground && CGSizeEqualToSize(surface.drawableSize, size)) return;
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (background != lastBackground) {
            CGColorRef color = CGColorCreateSRGB(((background>>16)&255)/255.,
                ((background>>8)&255)/255., (background&255)/255., 1);
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            surface.superlayer.backgroundColor = color;
            [CATransaction commit];
            CGColorRelease(color);
            lastBackground = background;
        }
        surface.drawableSize = size;
    });
}

static void submitLatest(void) {
    for (;;) @autoreleasepool {
        id<MTLTexture> source;
        int background;
        @synchronized (frameLock) {
            source = pending;
            background = pendingBackground;
        }
        // Never block the input loop or hold the upload lock across nextDrawable.
        configureLayer(CGSizeMake(source.width,source.height),background);
        id<CAMetalDrawable> drawable = [surface nextDrawable];
        @synchronized (frameLock) {
            // A resize or theme change superseded this drawable during acquisition.
            if (source != pending || background != pendingBackground) continue;
            pending = nil;
            if (!drawable) { failed = YES; return; }
            reading = [queue commandBuffer];
            id<MTLBlitCommandEncoder> encoder = [reading blitCommandEncoder];
            if (!encoder) { failed = YES; return; }
            [encoder copyFromTexture:source toTexture:drawable.texture];
            [encoder endEncoding];
            [reading presentDrawable:drawable];
            [reading commit];
            return;
        }
    }
}

// Allow CPU painting to overlap the GPU blit. Only the next write into the
// shared texture (or a synchronous frame observer) needs to fence that read.
static BOOL finishRead(void) {
    if (failed) return NO;
    if (!reading) return YES;
    if (reading.status != MTLCommandBufferStatusCompleted) [reading waitUntilCompleted];
    failed = reading.status != MTLCommandBufferStatusCompleted;
    reading = nil;
    return !failed;
}

int present(int background, const bool *dirty) {
    @synchronized (frameLock) {
        if (!finishRead()) return 0;
        upload(dirty);
        BOOL schedule = !pending;
        pending = texture;
        pendingBackground = background;
        if (schedule) dispatch_async(presenter, ^{ submitLatest(); });
    }
    return 1;
}

// Integration probes read pixels and benchmarks time GPU completion.
int waitForPresentation(void) {
    dispatch_sync(presenter, ^{});
    @synchronized (frameLock) { return finishRead(); }
}
void frame(void (*draw)(void)) { @autoreleasepool { draw(); } }

// Borrowed until the next resize. Read only after presentation completes.
void *currentTexture(void) { return (__bridge void *)texture; }
