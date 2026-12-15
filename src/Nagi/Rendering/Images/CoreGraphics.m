#import <Foundation/Foundation.h>
#import "Rendering/Canvas.h"

// Images belong to the RPC reader, just like the backing bitmap. Copy managed
// bytes before returning because Core Graphics may defer decoding.
CGImageRef decodeImage(const uint8_t *data, int length, int format, int width, int height) {
    CFDataRef copy = CFDataCreate(NULL, data, length);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(copy);
    CFRelease(copy);
    CGImageRef image;
    if (format == 100) {
        image = CGImageCreateWithPNGDataProvider(provider, NULL, true, kCGRenderingIntentDefault);
    } else {
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        image = CGImageCreate(width, height, 8, format, width*(format/8), rgb,
            (CGBitmapInfo)(format == 32 ? kCGImageAlphaLast : kCGImageAlphaNone),
            provider, NULL, true, kCGRenderingIntentDefault);
        CGColorSpaceRelease(rgb);
    }
    CGDataProviderRelease(provider);
    if (image && (CGImageGetWidth(image) != width || CGImageGetHeight(image) != height)) {
        CGImageRelease(image);
        return NULL;
    }
    return image;
}
void releaseImage(CGImageRef image) { CGImageRelease(image); }

// Clip to the updated row or placeholder run. Unchanged rows stay in the texture.
void drawImage(CGImageRef image, int x, int y, int c, int r, int left, int row, int count) {
    Canvas target = currentCanvas();
    CGContextRef canvas = target.context;
    int rows = target.rows;
    CGFloat w = CGImageGetWidth(image)/(CGFloat)Scale, h = CGImageGetHeight(image)/(CGFloat)Scale;
    CGFloat factor = c && r ? MIN(c*CellW/w, r*CellH/h) : c ? c*CellW/w : r ? r*CellH/h : 1;
    w *= factor; h *= factor;
    CGFloat dx = c ? (c*CellW - w)/2 : 0, dy = r ? (r*CellH - h)/2 : 0;
    CGRect dst = CGRectMake(x*CellW+dx, (rows-y)*CellH-h-dy, w, h);
    CGRect clip = CGRectMake(left*CellW, (rows-row-1)*CellH, count*CellW, CellH);
    if (!CGRectIntersectsRect(dst,clip)) return;
    CGContextSaveGState(canvas);
    CGContextClipToRect(canvas,clip);
    CGContextDrawImage(canvas,dst,image);
    CGContextRestoreGState(canvas);
}

// Kitty rectangles are measured from the top left, Core Graphics from the bottom.
CGImageRef composeFrame(CGImageRef base, CGImageRef source, int width, int height,
                        int sx, int sy, int w, int h, int x, int y, int copy, uint32_t rgba) {
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL,width,height,8,width*4,rgb,kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!ctx) return NULL;
    CGRect bounds = CGRectMake(0,0,width,height);
    if (base) CGContextDrawImage(ctx,bounds,base);
    else {
        CGContextSetRGBFillColor(ctx,(rgba>>24)/255.,((rgba>>16)&255)/255.,((rgba>>8)&255)/255.,(rgba&255)/255.);
        CGContextFillRect(ctx,bounds);
    }
    if (copy) CGContextSetBlendMode(ctx,kCGBlendModeCopy);
    CGContextClipToRect(ctx,CGRectMake(x,height-y-h,w,h));
    CGContextDrawImage(ctx,CGRectMake(x-sx,height-y+sy-(int)CGImageGetHeight(source),
                                      CGImageGetWidth(source),CGImageGetHeight(source)),source);
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return image;
}
