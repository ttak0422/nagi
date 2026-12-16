#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import "Rendering/Canvas.h"

static int probeWidth, probeHeight;

int hasInk(id<MTLTexture> texture) {
    uint32_t pixels[probeWidth*2*Scale*probeHeight*Scale];
    [texture getBytes:pixels bytesPerRow:probeWidth*2*Scale*4
        fromRegion:MTLRegionMake2D(0,0,probeWidth*2*Scale,probeHeight*Scale) mipmapLevel:0];
    for (size_t i = 1; i < sizeof(pixels)/sizeof(*pixels); i++)
        if (pixels[i] != pixels[0]) return 1;
    return 0;
}

int cellPixel(id<MTLTexture> texture, int x, int y) {
    uint32_t pixel = 0;
    [texture getBytes:&pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(
        x*probeWidth*Scale+probeWidth*Scale/2, y*probeHeight*Scale+probeHeight*Scale/2, 1, 1) mipmapLevel:0];
    return pixel & 0xffffff;
}

int checkWindow(int borderless, NSFont *font) {
    __block int ok = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqualToString:@"Nagi"]) continue;
            BOOL titled = (window.styleMask & NSWindowStyleMaskTitled) != 0;
            if (titled == (BOOL)borderless || !window.canBecomeKeyWindow ||
                !window.canBecomeMainWindow || window.firstResponder != window.contentView ||
                !(window.styleMask & NSWindowStyleMaskResizable)) return;
            if (borderless && (window.hasShadow || !NSEqualSizes(window.frame.size, window.contentView.bounds.size))) return;
            probeWidth = window.contentResizeIncrements.width;
            probeHeight = window.contentResizeIncrements.height;
            if (borderless) {
                NSString *expected = [NSFontManager.sharedFontManager.availableFontFamilies
                    containsObject:@"PlemolJP Console NF"] ? @"PlemolJP Console NF" : @"Menlo";
                if (![font.familyName isEqualToString:expected] || font.pointSize != 15) return;
                if (probeWidth != ceil([@"M" sizeWithAttributes:@{NSFontAttributeName:font}].width)) return;
            }
            NSSize original = window.contentView.bounds.size;
            [window setContentSize:NSMakeSize(original.width + probeWidth, original.height + probeHeight)];
            ok = window.contentView.bounds.size.width > original.width;
            [window setContentSize:original];
            return;
        }
    });
    return ok;
}
