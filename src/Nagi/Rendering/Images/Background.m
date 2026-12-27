#import "PreviewSequence.h"
#import "Rendering/Canvas.h"
#include <sys/stat.h>

// Owned by the RPC reader, like the canvas. Keep one decoded image and
// one opaque, grid-sized copy shared by all splits and dirty rows.
enum { Cover, Contain, Stretch, None, Tile };
static id source, backdrop;
static CGSize original;
static CGPoint anchor;
static CGFloat opacity;
static int fit, baseColor;

int setBackgroundImage(const char *path, double alpha, int mode, double x, double y) {
    @autoreleasepool {
        if (path && *path) {
            struct stat file;
            if (stat(path,&file) || !S_ISREG(file.st_mode)) return 0;
            CGSize size;
            id image = decodeImageFile([NSURL fileURLWithPath:@(path)], NO, &size);
            if (!image) return 0;
            source = image;
            original = size;
        } else if (path) source = nil; // NULL keeps the current file.
        fit = mode;
        opacity = alpha;
        anchor = CGPointMake(x,y);
        backdrop = nil;
        return 1;
    }
}

// Work in backing pixels, including unscaled images. Use the spare space
// (negative for a crop) to align the same edge of the image and the grid.
static CGRect placement(CGFloat width, CGFloat height) {
    if (fit == Stretch) return CGRectMake(0,0,width,height);
    CGFloat w = original.width, h = original.height;
    if (fit == Cover || fit == Contain) {
        CGFloat scale = fit == Cover ? MAX(width/w,height/h) : MIN(width/w,height/h);
        w = MAX(1,round(w*scale));
        h = MAX(1,round(h*scale));
    }
    return CGRectMake(round((width-w)*anchor.x), round((height-h)*(1-anchor.y)), w, h);
}

static void fillNormal(CGContextRef ctx, CGRect rect, int rgb) {
    CGContextSetRGBFillColor(ctx,((rgb>>16)&255)/255.,((rgb>>8)&255)/255.,(rgb&255)/255.,1);
    CGContextFillRect(ctx,rect);
}

static id rasterize(CGContextRef canvas, size_t width, size_t height, int rgb) {
    CGContextRef ctx = CGBitmapContextCreate(NULL,width,height,8,width*4,CGBitmapContextGetColorSpace(canvas),
        kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
    if (!ctx) return nil;
    fillNormal(ctx,CGRectMake(0,0,width,height),rgb);
    CGContextSetAlpha(ctx,opacity);
    CGContextSetInterpolationQuality(ctx,kCGInterpolationHigh);
    CGRect rect = placement(width,height);
    if (fit == Tile) CGContextDrawTiledImage(ctx,rect,(__bridge CGImageRef)source);
    else CGContextDrawImage(ctx,rect,(__bridge CGImageRef)source);
    id image = CFBridgingRelease(CGBitmapContextCreateImage(ctx));
    CGContextRelease(ctx);
    return image;
}

// The row cache holds transparent Normal cells. Composite underneath the
// finished band in screen coordinates, after every zoom and scroll transform.
void drawBackground(int first, int end, int rgb) {
    Canvas target = currentCanvas();
    CGContextRef ctx = target.context;
    size_t width = CGBitmapContextGetWidth(ctx), height = CGBitmapContextGetHeight(ctx);
    CGImageRef image = (__bridge CGImageRef)backdrop;
    if (!image || baseColor != rgb || CGImageGetWidth(image) != width || CGImageGetHeight(image) != height) {
        baseColor = rgb;
        backdrop = rasterize(ctx,width,height,rgb);
        image = (__bridge CGImageRef)backdrop;
    }
    CGRect bounds = CGRectMake(0,0,width/Scale,height/Scale);
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx,CGRectMake(0,(target.rows-end)*CellH,bounds.size.width,(end-first)*CellH));
    CGContextSetBlendMode(ctx,kCGBlendModeDestinationOver);
    if (image) CGContextDrawImage(ctx,bounds,image);
    else fillNormal(ctx,bounds,rgb);
    CGContextRestoreGState(ctx);
}
