#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import "Rendering/Canvas.h"

int hasInk(id<MTLTexture> texture) {
    uint32_t pixels[CellW*2*Scale*CellH*Scale];
    [texture getBytes:pixels bytesPerRow:CellW*2*Scale*4
        fromRegion:MTLRegionMake2D(0,0,CellW*2*Scale,CellH*Scale) mipmapLevel:0];
    for (size_t i = 1; i < sizeof(pixels)/sizeof(*pixels); i++)
        if (pixels[i] != pixels[0]) return 1;
    return 0;
}

int cellPixel(id<MTLTexture> texture, int x, int y) {
    uint32_t pixel = 0;
    [texture getBytes:&pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(
        x*CellW*Scale+CellW*Scale/2, y*CellH*Scale+CellH*Scale/2, 1, 1) mipmapLevel:0];
    return pixel & 0xffffff;
}

int checkWindow(int borderless) {
    __block int ok = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqualToString:@"Nagi"]) continue;
            BOOL titled = (window.styleMask & NSWindowStyleMaskTitled) != 0;
            if (titled == (BOOL)borderless || !window.canBecomeKeyWindow ||
                !window.canBecomeMainWindow || window.firstResponder != window.contentView ||
                !(window.styleMask & NSWindowStyleMaskResizable)) return;
            if (borderless && (window.hasShadow || !NSEqualSizes(window.frame.size, window.contentView.bounds.size))) return;
            NSSize original = window.contentView.bounds.size;
            [window setContentSize:NSMakeSize(original.width + CellW, original.height + CellH)];
            ok = window.contentView.bounds.size.width > original.width;
            [window setContentSize:original];
            return;
        }
    });
    return ok;
}
