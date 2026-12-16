#import <QuartzCore/CATransaction.h>
#import "Surface.h"
#import "Rendering/Canvas.h"
#import <Metal/Metal.h>

static CAMetalLayer *surface;
static id<MTLCommandQueue> queue;
static id<MTLTexture> texture;
static CGContextRef canvas;
static int cols, rows;

CAMetalLayer *createMetalSurface(void) {
    surface = [CAMetalLayer layer];
    surface.device = MTLCreateSystemDefaultDevice();
    queue = [surface.device newCommandQueue];
    if (!queue) return nil;
    surface.framebufferOnly = NO;
    surface.pixelFormat = MTLPixelFormatBGRA8Unorm;
    surface.magnificationFilter = kCAFilterNearest;
    surface.contentsGravity = kCAGravityTopLeft;
    surface.contentsScale = Scale;
    return surface;
}

Canvas currentCanvas(void) { return (Canvas){canvas, rows}; }

// The RPC reader owns the bitmap. Only presentation crosses to the main thread.
int beginFrame(int width, int height) {
    int w = width*CellW*Scale, h = height*CellH*Scale;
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

void upload(int row) {
    size_t stride = CGBitmapContextGetBytesPerRow(canvas);
    int y = row*CellH*Scale;
    [texture replaceRegion:MTLRegionMake2D(0,y,texture.width,CellH*Scale) mipmapLevel:0
        withBytes:(char *)CGBitmapContextGetData(canvas)+stride*y bytesPerRow:stride];
}

int present(int background) {
    static int lastBackground = -1;
    __block id<MTLCommandBuffer> cmd;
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
        surface.drawableSize = CGSizeMake(texture.width,texture.height);
        id<CAMetalDrawable> drawable = [surface nextDrawable];
        if (!drawable) return;
        cmd = [queue commandBuffer];
        id<MTLBlitCommandEncoder> encoder = [cmd blitCommandEncoder];
        [encoder copyFromTexture:texture toTexture:drawable.texture];
        [encoder endEncoding];
        [cmd presentDrawable:drawable];
        [cmd commit];
    });
    [cmd waitUntilCompleted];
    return cmd.status == MTLCommandBufferStatusCompleted;
}
void frame(void (*draw)(void)) { @autoreleasepool { draw(); } }

// Borrowed until the next resize. Read only after presentation completes.
void *currentTexture(void) { return (__bridge void *)texture; }
