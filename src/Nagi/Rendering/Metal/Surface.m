#import <QuartzCore/CATransaction.h>
#import "Surface.h"
#import "Cursor.h"
#import "Crt.h"
#import "Rendering/Canvas.h"
#import <Metal/Metal.h>

static CAMetalLayer *surface;
static id<MTLCommandQueue> queue;
static id<MTLTexture> texture;
static CGContextRef canvas;
static uint64_t bitmapVersion;
static int cols, rows;

// Core Graphics and Metal share one persistent bitmap. While the layer is
// waiting for a drawable, new frames replace the pending presentation in place.
static dispatch_queue_t presenter;
static NSObject *frameLock;
static id<MTLTexture> pending;
static int pendingBackground;
static CursorSmear pendingSmear;
static CrtOptions pendingCrt;
static BOOL crtUnavailable;
static vector_float2 surfaceWarp;
static id<MTLRenderPipelineState> cursorPipeline;
static id<MTLTexture> capture;
static id<MTLCommandBuffer> reading;
static BOOL failed;

CAMetalLayer *createMetalSurface(void) {
    surface = [CAMetalLayer layer];
    surface.device = MTLCreateSystemDefaultDevice();
    queue = [surface.device newCommandQueue];
    if (!queue) return nil;
    presenter = dispatch_queue_create("nagi.presentation", DISPATCH_QUEUE_SERIAL);
    frameLock = [NSObject new];
    // Coalesce into the pending bitmap instead of queuing an extra frame
    // of old scroll positions ahead of the display.
    surface.maximumDrawableCount = 2;
    surface.framebufferOnly = NO;
    surface.pixelFormat = MTLPixelFormatBGRA8Unorm;
    surface.magnificationFilter = kCAFilterNearest;
    surface.contentsGravity = kCAGravityTopLeft;
    surface.contentsScale = Scale;
    // The ordinary cursor stays visible during compilation and on failure.
    id<MTLDevice> device = surface.device;
    MTLPixelFormat format = surface.pixelFormat;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        id<MTLRenderPipelineState> pipeline = createCursorPipeline(device,format);
        dispatch_async(presenter, ^{ cursorPipeline = pipeline; });
    });
    return surface;
}

Canvas currentCanvas(void) { return (Canvas){canvas, rows}; }

// The RPC reader owns the bitmap and allocates a new texture on resize.
int beginFrame(int width, int height) {
    NSUInteger w = (NSUInteger)width*CellW*Scale, h = (NSUInteger)height*CellH*Scale;
    if (canvas && texture && cols == width && rows == height &&
        texture.width == w && texture.height == h) return 1;
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
        MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    NSUInteger alignment = [surface.device minimumLinearTextureAlignmentForPixelFormat:desc.pixelFormat];
    NSUInteger stride = (w*4 + alignment-1) / alignment * alignment;
    id<MTLBuffer> buffer = [surface.device newBufferWithLength:stride*h options:MTLResourceStorageModeShared];
    id<MTLTexture> next = [buffer newTextureWithDescriptor:desc offset:0 bytesPerRow:stride];
    if (!next) return 0;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(buffer.contents,w,h,8,stride,cs,
        kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    if (!bitmap) return 0;
    CGContextScaleCTM(bitmap,Scale,Scale);
    if (canvas) CGContextRelease(canvas);
    canvas = bitmap;
    texture = next;
    cols = width; rows = height;
    return 1;
}

// At 4:3 both axes use full curvature. Limit the bow of the top and bottom
// edges by the width on tall displays, and of the sides by the height on wide ones.
static vector_float2 crtWarp(CGSize size, float curvature) {
    vector_float2 span = {3 * size.width, 4 * size.height};
    return (0.10f * curvature) * (span.yx / simd_reduce_max(span));
}

// Convert a top-down point in displayed cells to the source location sampled
// by Crt.metal. The top-left anchored drawable can lag a window resize.
CGPoint gridPointForSurface(CGPoint cell) {
    if (!simd_any(surfaceWarp > 0)) return cell;
    CGSize size = surface.drawableSize;
    CGFloat cx = size.width / (2 * Scale * CellW), cy = size.height / (2 * Scale * CellH);
    CGFloat x = cell.x / cx - 1, y = cell.y / cy - 1;
    return CGPointMake(cell.x + (cell.x - cx) * surfaceWarp.x * y*y,
                       cell.y + (cell.y - cy) * surfaceWarp.y * x*x);
}

static void configureLayer(CGSize size, int background, vector_float2 warp) {
    static int lastBackground = -1;
    if (background == lastBackground && simd_equal(surfaceWarp,warp) && CGSizeEqualToSize(surface.drawableSize, size)) return;
    dispatch_sync(dispatch_get_main_queue(), ^{
        surfaceWarp = warp;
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
        CrtOptions crt;
        BOOL smear;
        @synchronized (frameLock) {
            if (failed) return;
            source = pending;
            background = pendingBackground;
            crt = pendingCrt;
            smear = pendingSmear.width > 0 && cursorPipeline;
        }
        // Compilation, allocations and nextDrawable must not block the input loop.
        id<MTLTexture> input = prepareCrt(source,crt,smear);
        CGSize size = CGSizeMake(source.width,source.height);
        vector_float2 warp = input ? crtWarp(size,crt.curvature) : (vector_float2){0,0};
        // The curved tube has a black surround. A flat screen extends into the padding.
        int surround = crt.curvature > 0 ? 0 : crt.background;
        configureLayer(size,input ? surround : background,warp);
        id<CAMetalDrawable> drawable = [surface nextDrawable];
        @synchronized (frameLock) {
            if (failed) return;
            // A resize or theme change superseded this drawable during acquisition.
            if (source != pending || background != pendingBackground ||
                crt.color != pendingCrt.color || (crt.color >= 0 && memcmp(&crt,&pendingCrt,sizeof(crt)))) continue;
            // Only a transition from direct sampling to a composited cursor
            // needs another target. Ordinary blits always take the latest smear.
            smear = pendingSmear.width > 0 && cursorPipeline;
            if (input == source && smear) continue;
            crtUnavailable = crt.color >= 0 && !input;
            pending = nil;
            if (!drawable || reading.status == MTLCommandBufferStatusError) { failed = YES; return; }
            reading = [queue commandBuffer];
            if (input != source) {
                id<MTLTexture> destination = input ?: drawable.texture;
                id<MTLBlitCommandEncoder> encoder = [reading blitCommandEncoder];
                if (!encoder) { failed = YES; return; }
                [encoder copyFromTexture:source toTexture:destination];
                [encoder endEncoding];
                if (smear) drawCursorSmear(reading,destination,cursorPipeline,pendingSmear);
            }
            if (input && !drawCrt(reading,input,drawable.texture,crt,warp,background,bitmapVersion)) { failed = YES; return; }
            if (capture && capture.width == source.width && capture.height == source.height) {
                id<MTLBlitCommandEncoder> encoder = [reading blitCommandEncoder];
                [encoder copyFromTexture:drawable.texture toTexture:capture];
                [encoder endEncoding];
            }
            [reading presentDrawable:drawable];
            [reading commit];
            return;
        }
    }
}

static BOOL finishRead(void) {
    if (failed) return NO;
    if (!reading) return YES;
    if (reading.status != MTLCommandBufferStatusCompleted) [reading waitUntilCompleted];
    failed = reading.status != MTLCommandBufferStatusCompleted;
    reading = nil;
    return !failed;
}

// Only Core Graphics writes need a fence. Cursor ticks can share the last
// bitmap, and the queue orders all reads before the next paint's fence.
int frame(int background, int (*draw)(void), const CursorSmear *smear, const CrtOptions *crt) {
    @autoreleasepool {
        @synchronized (frameLock) {
            if (failed || (draw && !finishRead())) return 0;
            // Stop retrying only an unchanged timer tick after a failed pass.
            // New content, settings or a cursor transition get a fresh attempt.
            if (crtUnavailable && crt && !pending && !draw && !smear && !pendingSmear.width &&
                !memcmp(crt,&pendingCrt,sizeof(*crt))) return -1;
            if (draw && !draw()) { failed = YES; return 0; }
            if (draw) bitmapVersion++;
            if (!texture) return 0;
            BOOL schedule = !pending;
            pending = texture;
            pendingBackground = background;
            pendingSmear = smear ? *smear : (CursorSmear){0};
            pendingCrt = crt ? *crt : (CrtOptions){.color = -1};
            if (schedule) dispatch_async(presenter, ^{ submitLatest(); });
            return 1;
        }
    }
}

// Integration probes read pixels and benchmarks time GPU completion.
int waitForPresentation(void) {
    dispatch_sync(presenter, ^{});
    @synchronized (frameLock) { return finishRead(); }
}

// Borrowed until the next resize. Read only after presentation completes.
void *currentTexture(void) { return (__bridge void *)texture; }

// Opt-in readback of the actual drawable for integration probes.
void *capturePresentation(int enabled) {
    @synchronized (frameLock) {
        capture = nil;
        if (enabled) {
            MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
                texture.pixelFormat width:texture.width height:texture.height mipmapped:NO];
            desc.storageMode = MTLStorageModeShared;
            capture = [surface.device newTextureWithDescriptor:desc];
        }
        return (__bridge void *)capture;
    }
}
