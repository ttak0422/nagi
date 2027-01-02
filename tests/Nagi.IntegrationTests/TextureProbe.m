#import <AppKit/AppKit.h>
#import <PDFKit/PDFKit.h>
#import <WebKit/WebKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <QuartzCore/CAShapeLayer.h>
#import <QuartzCore/CATextLayer.h>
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

// Device-pixel offsets from a grid intersection, including just outside a window.
int edgePixel(id<MTLTexture> texture, int x, int y, int dx, int dy) {
    uint32_t pixel = 0;
    [texture getBytes:&pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(
        x*probeWidth*Scale+dx, y*probeHeight*Scale+dy, 1, 1) mipmapLevel:0];
    return pixel & 0xffffff;
}

int cellPixel(id<MTLTexture> texture, int x, int y) {
    return edgePixel(texture,x,y,probeWidth*Scale/2,probeHeight*Scale/2);
}

// Scan through several row boundaries, clear of the image edges and cursor.
int previewSeam(id<MTLTexture> texture) {
    uint32_t pixels[72*Scale];
    [texture getBytes:pixels bytesPerRow:4
        fromRegion:MTLRegionMake2D(30*Scale,24*Scale,1,72*Scale) mipmapLevel:0];
    for (int i = 0; i < 72*Scale; i++)
        if ((pixels[i] & 0xffffff) != 0xff0000) return i+24*Scale;
    return -1;
}

// Sample inside each half, away from the pixel-rounded center boundary.
int fencePixel(id<MTLTexture> texture, int x, int y, int lower) {
    int w = probeWidth * Scale, h = probeHeight * Scale;
    uint32_t pixel = 0;
    [texture getBytes:&pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(
        x*w+w/2, y*h+(lower ? 3 : 1)*h/4, 1, 1) mipmapLevel:0];
    return pixel & 0xffffff;
}

static BOOL checkInsets(NSView *view, BOOL padded) {
    CALayer *surface = view.layer.sublayers.firstObject;
    if (!surface || !view.layer.backgroundColor) return NO;
    CGRect rect = surface.frame;
    return CGRectGetMinX(rect)*Scale == (padded ? 5 : 0)
        && CGRectGetMinY(rect)*Scale == (padded ? 7 : 0)
        && (view.bounds.size.width-CGRectGetMaxX(rect))*Scale == (padded ? 9 : 0)
        && (view.bounds.size.height-CGRectGetMaxY(rect))*Scale == (padded ? 3 : 0);
}

int checkLivePadding(int padded) {
    __block BOOL matches = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows)
            if ([window.title isEqualToString:@"Nagi"])
                matches = checkInsets(window.contentView, padded);
    });
    return matches;
}

int blockWidth(id<MTLTexture> texture, int column) {
    int background = cellPixel(texture,column+3,0);
    for (int i=0; i<3; i++)
        if (cellPixel(texture,column+i,0) == background) return i;
    return 3;
}

// Adding a title bar triggers the same borderless frame rebuild as full screen
// without taking over the user's display during a background test.
static BOOL checkFrameRebuild(NSWindow *window) {
    NSWindowStyleMask style = window.styleMask;
    if (style & NSWindowStyleMaskTitled) return YES;
    NSResponder *focused = window.firstResponder;
    NSSize increments = window.contentResizeIncrements;
    window.styleMask = style | NSWindowStyleMaskTitled;
    BOOL keptFocus = window.firstResponder == focused;
    window.styleMask = style;
    return keptFocus && window.firstResponder == focused &&
        NSEqualSizes(window.contentResizeIncrements, increments);
}

int checkWindow(int borderless, NSFont *font) {
    __block int ok = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqualToString:@"Nagi"]) continue;
            BOOL hidden = [NSProcessInfo.processInfo.environment[@"NAGI_TEST_WINDOW"] isEqual:@"hidden"];
            if (window.isVisible == hidden || NSApp.activationPolicy != NSApplicationActivationPolicyAccessory) return;
            NSMenu *menu = NSApp.mainMenu.itemArray.firstObject.submenu;
            NSMenuItem *quit = [menu itemWithTitle:@"Quit Nagi"];
            if (!quit || quit.target != NSApp || quit.action != @selector(terminate:) ||
                ![quit.keyEquivalent isEqualToString:@"q"] ||
                quit.keyEquivalentModifierMask != NSEventModifierFlagCommand) return;
            BOOL titled = (window.styleMask & NSWindowStyleMaskTitled) != 0;
            if (titled == (BOOL)borderless || !window.canBecomeKeyWindow ||
                !window.canBecomeMainWindow || window.firstResponder != window.contentView ||
                !(window.styleMask & NSWindowStyleMaskResizable) ||
                !(window.collectionBehavior & NSWindowCollectionBehaviorFullScreenPrimary)) return;
            if (borderless && (window.hasShadow || !NSEqualSizes(window.frame.size, window.contentView.bounds.size))) return;
            if (!checkFrameRebuild(window)) return;
            probeWidth = window.contentResizeIncrements.width;
            probeHeight = window.contentResizeIncrements.height;
            if (borderless) {
                NSString *expected = [NSFontManager.sharedFontManager.availableFontFamilies
                    containsObject:@"PlemolJP Console NF"] ? @"PlemolJP Console NF" : @"Menlo";
                if (![font.familyName isEqualToString:expected] || font.pointSize != 15) return;
                if (probeWidth != ceil([@"M" sizeWithAttributes:@{NSFontAttributeName:font}].width)) return;
            }
            if (!checkInsets(window.contentView,borderless)) return;
            NSSize original = window.contentView.bounds.size;
            [window setContentSize:NSMakeSize(original.width + probeWidth, original.height + probeHeight)];
            ok = window.contentView.bounds.size.width > original.width && checkInsets(window.contentView,borderless);
            [window setContentSize:original];
            return;
        }
    });
    return ok;
}

// Read the three rows around a T junction, including both cell boundaries.
int continuousLines(id<MTLTexture> texture) {
    int w = probeWidth*Scale, h = probeHeight*Scale;
    uint32_t pixels[3*h][5*w];
    [texture getBytes:pixels bytesPerRow:5*w*4
        fromRegion:MTLRegionMake2D(0,0,5*w,3*h) mipmapLevel:0];
    uint32_t bg = pixels[0][0], fg = pixels[0][4*w];
    if (bg == fg) return 0;
    for (int y=0; y<3*h; y++) {
        if (pixels[y][2*w+w/2] != fg || pixels[y][3*w+w/2] != bg) return 0;
        int strokes = 0;
        for (int x=3*w; x<4*w; x++)
            if (pixels[y][x] == fg && pixels[y][x-1] != fg) strokes++;
        if (strokes != 2) return 0;
        for (int x=4*w; x<5*w; x++) if (pixels[y][x] != fg) return 0;
    }
    for (int x=0; x<=2*w+w/2; x++) if (pixels[h+h/2][x] != fg) return 0;
    return 1;
}

// A branch must reach the exact edge in its terminal foreground color.
int branchInk(id<MTLTexture> texture, int column, int foreground) {
    int w = probeWidth*Scale, h = probeHeight*Scale;
    uint32_t pixels[h][w];
    [texture getBytes:pixels bytesPerRow:w*4
        fromRegion:MTLRegionMake2D(column*w,0,w,h) mipmapLevel:0];
    uint32_t fg = (uint32_t)foreground;
    // An isolated hollow node has no ink at any edge or at its center.
    int count = 0;
    for (int y=0; y<h; y++)
        for (int x=0; x<w; x++) count += (pixels[y][x] & 0xffffff) == fg;
    if (!count) return -1;
    return ((pixels[h/2][0] & 0xffffff) == fg)
        | (((pixels[h/2][w-1] & 0xffffff) == fg) << 1)
        | (((pixels[0][w/2] & 0xffffff) == fg) << 2)
        | (((pixels[h-1][w/2] & 0xffffff) == fg) << 3)
        | (((pixels[h/2][w/2] & 0xffffff) == fg) << 4);
}

// Sample through both joins of a vertical and a horizontal three-cell line.
int branchJoins(id<MTLTexture> texture, int column, double scale) {
    double w = probeWidth*Scale*scale, h = probeHeight*Scale*scale;
    int width = ceil(3*w), height = ceil(6*h);
    uint32_t pixels[height][width];
    [texture getBytes:pixels bytesPerRow:width*4
        fromRegion:MTLRegionMake2D(column*probeWidth*Scale,0,width,height) mipmapLevel:0];
    uint32_t fg = pixels[0][0]; // full block
    if (fg == pixels[0][width-1]) return 0;
    for (int y = ceil(2*h); y < floor(5*h); y++)
        if (pixels[y][(int)(w/2)] != fg) return 0;
    for (int x = 0; x < floor(3*w); x++)
        if (pixels[(int)(5.5*h)][x] != fg) return 0;
    return 1;
}

// A blank cell isolates the cursor from glyph antialiasing.
int cursorMatches(id<MTLTexture> texture, int col, int row, int widthPercent, int heightPercent, int rgb) {
    int w = probeWidth*Scale, h = probeHeight*Scale;
    uint32_t pixels[h][w];
    [texture getBytes:pixels bytesPerRow:w*4
        fromRegion:MTLRegionMake2D(col*w,row*h,w,h) mipmapLevel:0];
    int width = (w*widthPercent+50)/100, height = (h*heightPercent+50)/100;
    for (int y=0; y<h; y++)
        for (int x=0; x<w; x++)
            if (((pixels[y][x] & 0xffffff) == rgb) != (x < width && y >= h-height)) return 0;
    return 1;
}

// Check the whole destination, including antialiased ink on wide glyphs.
int cursorInkMatches(id<MTLTexture> image, id<MTLTexture> bitmap, int x, int y, int width, int rgb) {
    int w = probeWidth*Scale*width, h = probeHeight*Scale;
    uint32_t actual[w*h], expected[w*h];
    MTLRegion box = MTLRegionMake2D(x*probeWidth*Scale,y*h,w,h);
    [image getBytes:actual bytesPerRow:w*4 fromRegion:box mipmapLevel:0];
    [bitmap getBytes:expected bytesPerRow:w*4 fromRegion:box mipmapLevel:0];
    if (memcmp(actual,expected,sizeof(actual))) return 0;
    int fill = 0;
    for (int i = 0; i < w*h; i++) fill += (actual[i] & 0xffffff) == rgb;
    return fill > 0 && fill < w*h;
}

@interface ProbeGesture : NSEvent
@property NSPoint point;
@end
@implementation ProbeGesture
- (NSPoint)locationInWindow { return self.point; }
- (NSEventModifierFlags)modifierFlags { return 0; }
- (NSEventPhase)phase { return NSEventPhaseNone; }
- (BOOL)hasPreciseScrollingDeltas { return YES; }
- (CGFloat)scrollingDeltaX { return 0; }
- (CGFloat)scrollingDeltaY { return -probeHeight / 2.0; }
- (CGFloat)magnification { return 0.5; }
@end

void pointerEvent(int action, double col, double row) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqualToString:@"Nagi"]) continue;
            NSView *view = window.contentView;
            CGRect frame = view.layer.sublayers.firstObject.frame;
            NSPoint point = NSMakePoint(CGRectGetMinX(frame)+col*probeWidth,
                                        CGRectGetMaxY(frame)-row*probeHeight);
            if (action == 3) {
                ProbeGesture *event = [ProbeGesture new];
                event.point = point;
                [view scrollWheel:event];
                return;
            }
            NSEventType types[] = {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseDragged, NSEventTypeLeftMouseUp};
            BOOL twice = action == 4;
            NSEvent *event = [NSEvent mouseEventWithType:types[twice ? 0 : action] location:point modifierFlags:0
                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                context:nil eventNumber:1 clickCount:twice ? 2 : 1 pressure:1];
            if (action == 0 || twice) [view mouseDown:event];
            if (action == 1) [view mouseDragged:event];
            if (action == 2) [view mouseUp:event];
            return;
        }
    });
}

// Inspect the live AppKit overlay independently of the editor's Metal texture.
int checkPreviewZoom(int token, int exercise) {
    __block int state = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqual:@"Nagi"]) continue;
            for (NSView *view in window.contentView.subviews) {
                if (![view isKindOfClass:NSClassFromString(@"PreviewZoom")]) continue;
                if (window.firstResponder != view || [[view valueForKey:@"token"] intValue] != token ||
                    !NSEqualRects(view.frame,window.contentView.bounds)) { state = -1; return; }
                [view layoutSubtreeIfNeeded];
                CALayer *picture = [view valueForKey:@"picture"];
                CGFloat w = NSWidth(picture.frame), fit = NSWidth(picture.superlayer.bounds);
                if (!picture.contents || fit <= 0) { state = -2; return; }
                state = 1;
                if (!exercise || CGImageGetWidth((__bridge CGImageRef)picture.contents) < 2048) return;
                if (!checkFrameRebuild(window)) { state = -9; return; }
                // This wide diagram was opened once and enlarged a second time via Lua.
                if (w <= fit) { state = -3; return; }
                void (^key)(NSString *, unsigned short) = ^(NSString *text, unsigned short code) {
                    [window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                        modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                        context:nil characters:text charactersIgnoringModifiers:text isARepeat:NO keyCode:code]];
                    [view layoutSubtreeIfNeeded];
                };
                CGFloat x = NSMinX(picture.frame);
                key(@"l",37);
                if (NSMinX(picture.frame) >= x) { state = -4; return; }
                key(@"0",29);
                if (fabs(NSWidth(picture.frame)-fit) > 1 || fabs(NSMinX(picture.frame)) > 1) { state = -5; return; }
                key(@"+",24);
                if (fabs(NSWidth(picture.frame)-w) > 1) { state = -6; return; }
                key(@"-",27);
                if (fabs(NSWidth(picture.frame)-fit) > 1) { state = -7; return; }
                key(@"\033",53);
                state = !view.superview && window.firstResponder == window.contentView ? 2 : -8;
                return;
            }
        }
    });
    return state;
}

// Measure the same label at each level, including both halves of the text.
int headingWidth(id<MTLTexture> texture, int row) {
    int w = probeWidth*Scale*35, h = probeHeight*Scale*2;
    uint32_t pixels[h][w];
    [texture getBytes:pixels bytesPerRow:w*4
        fromRegion:MTLRegionMake2D(0,row*h/2,w,h) mipmapLevel:0];
    int right = 0, halves = 0;
    for (int y=0; y<h; y++)
        for (int x=0; x<w; x++)
            if (pixels[y][x] != pixels[y][w-1]) {
                right = MAX(right, x);
                halves |= y < h/2 ? 1 : 2;
            }
    return halves == 3 ? right : 0;
}

// Compare the two row clips independently to detect a stale cursor in either half.
uint64_t headingRowHash(id<MTLTexture> texture, int row) {
    int w = MIN(texture.width, probeWidth*Scale*80), h = probeHeight*Scale;
    uint32_t pixels[h][w];
    [texture getBytes:pixels bytesPerRow:w*4
        fromRegion:MTLRegionMake2D(0,row*h,w,h) mipmapLevel:0];
    uint64_t hash = 14695981039346656037ULL;
    for (int y=0; y<h; y++)
        for (int x=0; x<w; x++)
            hash = (hash ^ pixels[y][x]) * 1099511628211ULL;
    return hash;
}

// Arrow layers sit above the Metal texture. Sample the live caption itself
// so a correctly positioned but blank CATextLayer cannot pass the check.
static BOOL captionInk(CALayer *label, int rgb) {
    size_t w = NSWidth(label.bounds)*Scale, h = NSHeight(label.bounds)*Scale;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL,w,h,8,w*4,space,kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    if (!ctx) return NO;
    CGContextScaleCTM(ctx, Scale, Scale);
    for (CALayer *line in label.sublayers) [line displayIfNeeded];
    [label renderInContext:ctx];
    const uint32_t *pixels = CGBitmapContextGetData(ctx);
    int ink = 0;
    for (size_t i = 0; i < w*h; i++)
        if ((pixels[i] & 0xffffff) == rgb) ink++;
    CGContextRelease(ctx);
    return ink > 10;
}

int checkArrows(int lines, int labels, const char *text, int rgb, double *centerY) {
    __block int ok = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqual:@"Nagi"]) continue;
            int strokes = 0, captions = 0;
            BOOL found = !*text;
            NSView *host = window.contentView;
            [host layoutSubtreeIfNeeded];
            for (CALayer *overlay in host.layer.sublayers) {
                if (overlay.hidden || ![overlay.name isEqual:@"NagiArrows"]) continue;
                for (CALayer *layer in overlay.sublayers) {
                    if (layer.hidden) continue;
                    if ([layer isKindOfClass:CAShapeLayer.class]) {
                        // All shafts must be below every label, even in an export.
                        if (captions || !((CAShapeLayer *)layer).path) return;
                        strokes++;
                        continue;
                    }
                    captions++;
                    if (!NSContainsRect(host.layer.sublayers.firstObject.frame, layer.frame)) return;
                    NSMutableArray *parts = [NSMutableArray new];
                    for (CATextLayer *line in layer.sublayers)
                        [parts addObject:[line.string string]];
                    if (![[parts componentsJoinedByString:@"\n"] isEqual:@(text)]) continue;
                    *centerY = NSMidY(layer.frame);
                    found = captionInk(layer, rgb);
                }
            }
            ok = found && strokes == lines && captions == labels;
        }
    });
    return ok;
}

int writePdfFixture(void) {
    __block int ok = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        NSString *path = NSProcessInfo.processInfo.environment[@"NAGI_PDF_FIXTURE"];
        if (!path) return;
        NSURL *url = [NSURL fileURLWithPath:path];
        CGRect bounds = CGRectMake(0,0,420,800);
        CGContextRef pdf = CGPDFContextCreateWithURL((__bridge CFURLRef)url,&bounds,NULL);
        if (!pdf) return;
        NSDictionary *attrs = @{NSFontAttributeName:[NSFont systemFontOfSize:18],
                                NSForegroundColorAttributeName:NSColor.blackColor};
        for (NSString *prefix in @[@"最初", @"次の資料"]) {
            CGPDFContextBeginPage(pdf,NULL);
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:pdf flipped:NO];
            [@"Alpha" drawAtPoint:NSMakePoint(24,744) withAttributes:attrs];
            [@"Beta" drawAtPoint:NSMakePoint(24,704) withAttributes:attrs];
            [[prefix stringByAppendingString:@" 検索語 here"] drawAtPoint:NSMakePoint(24,664) withAttributes:attrs];
            [NSGraphicsContext restoreGraphicsState];
            CGPDFContextEndPage(pdf);
        }
        CGPDFContextClose(pdf);
        CGContextRelease(pdf);
        ok = 1;
    });
    return ok;
}

static __weak PDFView *pdfView;
static CGFloat pdfWheelOrigin;

static BOOL pdfBars(PDFView *pdf, BOOL shown) {
    NSScrollView *scroll = pdf.documentView.enclosingScrollView;
    if (!scroll) return NO;
    NSScroller *v = scroll.verticalScroller, *h = scroll.horizontalScroller;
    if (shown) return scroll.hasVerticalScroller && scroll.hasHorizontalScroller &&
        NSWidth(v.frame) > 0 && NSHeight(h.frame) > 0;
    return (!scroll.hasVerticalScroller || v.hidden || !NSWidth(v.frame)) &&
           (!scroll.hasHorizontalScroller || h.hidden || !NSHeight(h.frame));
}

int pdfZoomMatches(double zoom, int bars) {
    __block BOOL ok = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        PDFView *pdf = pdfView;
        [pdf layoutSubtreeIfNeeded];
        ok = pdfBars(pdf,bars) && fabs(pdf.scaleFactor / pdf.scaleFactorForSizeToFit - zoom) < 0.1;
    });
    return ok;
}

void pdfWheel(void) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        NSScrollView *scroll = pdfView.documentView.enclosingScrollView;
        pdfWheelOrigin = scroll.contentView.bounds.origin.y;
        CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,1,-48);
        [scroll scrollWheel:[NSEvent eventWithCGEvent:wheel]];
        CFRelease(wheel);
    });
}

static NSEvent *pdfMouse(PDFView *pdf, NSEventType type, NSPoint point, int count) {
    return [NSEvent mouseEventWithType:type location:point modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:pdf.window.windowNumber
        context:nil eventNumber:1 clickCount:count pressure:1];
}

static NSPoint pdfSecondLine(PDFView *pdf) {
    PDFPage *page = [pdf.document pageAtIndex:0];
    NSRange word = [page.string rangeOfString:@"Beta"];
    PDFSelection *letter = [page selectionForRange:NSMakeRange(word.location, 1)];
    NSRect rect = [pdf convertRect:[letter boundsForPage:page] fromPage:page];
    return [pdf convertPoint:NSMakePoint(NSMidX(rect), NSMidY(rect)) toView:nil];
}

// The wheel may scroll asynchronously. Exercise the other gestures once it moved.
int pdfGestures(void) {
    __block int result = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        PDFView *pdf = pdfView;
        NSClipView *clip = pdf.documentView.enclosingScrollView.contentView;
        if (fabs(clip.bounds.origin.y - pdfWheelOrigin) < 1) return;
        if (!pdfBars(pdf,NO)) { result = -1; return; }
        NSPoint point = pdfSecondLine(pdf);
        CGFloat fit = pdf.scaleFactor;
        void (^twice)(void) = ^{
            [pdf mouseDown:pdfMouse(pdf,NSEventTypeLeftMouseDown,point,2)];
            [pdf mouseUp:pdfMouse(pdf,NSEventTypeLeftMouseUp,point,2)];
            [pdf layoutSubtreeIfNeeded];
        };
        twice();
        if (fabs(pdf.scaleFactor/fit - 2) > 0.1 || !pdfBars(pdf,NO)) { result = -2; return; }
        NSPoint origin = clip.bounds.origin;
        NSPoint start = pdfSecondLine(pdf);
        NSPoint end = NSMakePoint(start.x - 30,start.y + 24);
        [pdf mouseDown:pdfMouse(pdf,NSEventTypeLeftMouseDown,start,1)];
        [pdf mouseDragged:pdfMouse(pdf,NSEventTypeLeftMouseDragged,end,1)];
        [pdf mouseUp:pdfMouse(pdf,NSEventTypeLeftMouseUp,end,1)];
        if (clip.bounds.origin.x <= origin.x || !pdfBars(pdf,NO)) { result = -3; return; }
        twice();
        if (fabs(pdf.scaleFactor/fit - 1) > 0.1 || !pdfBars(pdf,NO)) { result = -4; return; }
        ProbeGesture *pinch = [ProbeGesture new];
        NSPoint focus = NSMakePoint(NSWidth(pdf.bounds) * 0.3, NSHeight(pdf.bounds) * 0.65);
        PDFPage *page = [pdf pageForPoint:focus nearest:YES];
        NSPoint anchor = [pdf convertPoint:focus toPage:page];
        pinch.point = [pdf convertPoint:focus toView:nil];
        [pdf magnifyWithEvent:pinch];
        [pdf layoutSubtreeIfNeeded];
        NSPoint after = [pdf convertPoint:anchor fromPage:page];
        if (fabs(pdf.scaleFactor/fit - 1.5) > 0.01 || !pdfBars(pdf,NO)) { result = -5; return; }
        if (hypot(after.x - focus.x, after.y - focus.y) > 2) { result = -7; return; }
        result = pdf.window.firstResponder == pdf.window.contentView ? 1 : -6;
    });
    return result;
}

void pdfClickSecondLine(void) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        PDFView *pdf = pdfView;
        NSPoint point = pdfSecondLine(pdf);
        [pdf mouseDown:pdfMouse(pdf,NSEventTypeLeftMouseDown,point,1)];
        [pdf mouseUp:pdfMouse(pdf,NSEventTypeLeftMouseUp,point,1)];
    });
}

// Test the actual on-page glyph and selection, not just the backing buffer.
int pdfState(void) {
    __block int state = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqual:@"Nagi"]) continue;
            for (NSView *view in window.contentView.subviews) {
                if (![view isKindOfClass:PDFView.class]) continue;
                PDFView *pdf = (PDFView *)view;
                pdfView = pdf;
                if (window.firstResponder != window.contentView || NSMinX(view.frame) <= 0 ||
                    !NSContainsRect(window.contentView.bounds,view.frame)) { state = -1; return; }
                state = 1;
                PDFSelection *selection = pdf.currentSelection;
                BOOL visual = selection.string.length > 0;
                if (!visual) selection = pdf.highlightedSelections.firstObject;
                if (pdf.document && !selection) { state = 7; return; }
                PDFPage *page = selection.pages.firstObject;
                if (!page) return;
                NSRect rect = [pdf convertRect:[selection boundsForPage:page] fromPage:page];
                if (!NSIntersectsRect(rect, pdf.visibleRect)) return;
                NSUInteger index = [pdf.document indexForPage:page];
                NSString *text = selection.string;
                if (visual) {
                    if (index == 1 && [text isEqual:@"検索語"] && !pdf.highlightedSelections.count) state = 6;
                    if (index == 1 && [text isEqual:@"検索"] && !pdf.highlightedSelections.count) state = 10;
                } else if ([text isEqual:@"検索語"] && pdf.highlightedSelections.count == 1) {
                    // With the caret hidden, only the complete search match remains.
                    state = index == 0 ? 8 : 9;
                } else if ([text isEqual:@"検"]) {
                    // The focused PDF highlights the whole search match as well as the caret.
                    if (index == 0 && ![pdf.highlightedSelections.lastObject.string isEqual:@"検索語"]) return;
                    state = index == 0 ? 4 : 5;
                }
                else if (index == 0 && [text isEqual:@"A"]) state = 2;
                else if (index == 0 && [text isEqual:@"B"]) state = 3;
                return;
            }
        }
    });
    return state;
}

// Observe actual media subviews independently of the buffer filetype.
int mediaState(uintptr_t *frame) {
    __block int state = 0;
    *frame = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqual:@"Nagi"]) continue;
            for (NSView *view in window.contentView.subviews) {
                if ([view isKindOfClass:PDFView.class]) {
                    state |= ((PDFView *)view).document ? 1 : 4;
                } else if ([view isKindOfClass:NSClassFromString(@"NagiImageView")]) {
                    CGImageRef image = (__bridge CGImageRef)view.layer.sublayers.firstObject.contents;
                    if (!image) state |= 4;
                    else if (CGImageGetWidth(image) == 20 && CGImageGetHeight(image) == 14) state |= 2;
                    else if (CGImageGetWidth(image) == 12 && CGImageGetHeight(image) == 12) {
                        // The sequence retains both CGImages for the lifetime of the view.
                        // Report the one currently assigned to its picture layer.
                        *frame = (uintptr_t)image;
                        state |= 8;
                    } else { state = -1; return; }
                } else continue;
                if (window.firstResponder != window.contentView || NSIsEmptyRect(view.frame) ||
                    !NSContainsRect(window.contentView.bounds,view.frame)) { state = -2; return; }
            }
        }
    });
    return state;
}

// Check the live WebKit view independently of the underlying Metal grid.
static __weak WKWebView *original;

int webState(int persistent) {
    __block int state = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqualToString:@"Nagi"]) continue;
            for (NSView *view in window.contentView.subviews) {
                if (![view isKindOfClass:WKWebView.class]) continue;
                WKWebView *page = (WKWebView *)view;
                if (NSIsEmptyRect(view.frame) || !NSContainsRect(window.contentView.bounds, view.frame) ||
                    NSWidth(view.frame) > NSWidth(window.contentView.bounds) * 0.65) { state = -1; return; }
                if (original && original != page) { state = -2; return; }
                WKWebsiteDataStore *store = page.configuration.websiteDataStore;
                if (store.isPersistent != persistent) { state = -3; return; }
                if (@available(macOS 14.0, *)) {
                    if (persistent && !store.identifier) { state = -3; return; }
                }
                original = page;
                state = 1;
                if (page.isLoading) return;
                if ([page.title isEqual:@"Unexpected click"]) { state = -4; return; }
                if ([page.title isEqual:@"Web ready"]) state = 2;
                if ([page.title isEqual:@"Web reloaded"]) {
                    if ([page.URL.fragment isEqual:@"second"] && page.canGoBack) state = 4;
                    else state = page.canGoForward ? 5 : 3;
                }
                if ([page.title isEqual:@"No click"]) state = 6;
            }
        }
    });
    return state;
}

// WebKit can suppress the first DOM click in a background window. Create
// history independently of focus and exercise the side buttons via AppKit.
void webNavigate(void) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        [original evaluateJavaScript:@"location.hash = 'second'" completionHandler:nil];
    });
}

void webClick(int button) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        WKWebView *page = original;
        BOOL atEnd = button == 4 && !page.canGoForward;
        NSPoint point = [page convertPoint:NSMakePoint(NSMidX(page.bounds), NSMidY(page.bounds)) toView:nil];
        NSEventType types[] = {button ? NSEventTypeOtherMouseDown : NSEventTypeLeftMouseDown,
                               button ? NSEventTypeOtherMouseUp : NSEventTypeLeftMouseUp};
        for (int i = 0; i < 2; i++) {
            NSEvent *event = [NSEvent mouseEventWithType:types[i] location:point modifierFlags:0
                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:page.window.windowNumber
                context:nil eventNumber:1 clickCount:1 pressure:1];
            if (button) {
                CGEventRef mouse = event.CGEvent;
                CGEventSetIntegerValueField(mouse, kCGMouseEventButtonNumber, button);
                event = [NSEvent eventWithCGEvent:mouse];
            }
            [page.window sendEvent:event];
        }
        if (atEnd) {
            [page evaluateJavaScript:@"if (document.title === 'Web reloaded' && "
                "document.elementFromPoint(innerWidth/2, innerHeight/2).tagName === 'BUTTON') "
                "document.title = 'No click'" completionHandler:nil];
        }
    });
}

static void inlineKey(NSWindow *window, NSString *text, unsigned short code, NSEventModifierFlags flags) {
    [window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:text charactersIgnoringModifiers:text isARepeat:NO keyCode:code]];
}

static void inlineMouse(WKWebView *page, NSEventType type, CGFloat x, BOOL direct) {
    NSRect rect = page.visibleRect;
    NSPoint point = [page convertPoint:NSMakePoint(NSMinX(rect) + x * NSWidth(rect), NSMidY(rect)) toView:nil];
    NSEvent *event = [NSEvent mouseEventWithType:type location:point modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:page.window.windowNumber
        context:nil eventNumber:1 clickCount:1 pressure:1];
    if (!direct) { [page.window sendEvent:event]; return; }
    // The hidden window suppresses DOM mouse events. After checking focus
    // through sendEvent:, dispatch the drag to AppKit's hit-tested view.
    NSView *target = [page.window.contentView hitTest:point];
    if (type == NSEventTypeLeftMouseDown) [target mouseDown:event];
    else if (type == NSEventTypeLeftMouseDragged) [target mouseDragged:event];
    else [target mouseUp:event];
}

static void scrollInlineHtml(WKWebView *page) {
    CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,1,-96);
    [page scrollWheel:[NSEvent eventWithCGEvent:wheel]];
    CFRelease(wheel);
}

// 0 released, 1 pending, 2 interacted. Keep only a weak reference
// so removing the clip view without releasing its document cannot pass.
int inlineHtmlState(int figure) {
    static __weak WKWebView *checked;
    static BOOL reading;
    static int status;
    __block int state = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (checked) state = 1;
        WKWebView *page = nil;
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqual:@"Nagi"]) continue;
            for (NSView *clip in window.contentView.subviews) {
                for (NSView *view in clip.subviews) {
                    if (![view isKindOfClass:NSClassFromString(@"NagiInlinePage")]) continue;
                    if (page) { state = -1; return; }
                    page = (WKWebView *)view;
                }
            }
        }
        if (!page) return;
        state = 1;
        if (page.isLoading || page.isHiddenOrHasHiddenAncestor || NSIsEmptyRect(page.visibleRect)) return;
        if (page.configuration.websiteDataStore.isPersistent ||
            page.configuration.defaultWebpagePreferences.allowsContentJavaScript) { state = -2; return; }
        if (page != checked) {
            if (checked) { state = -8; return; }
            checked = page;
            status = 0;
            inlineMouse(page, NSEventTypeLeftMouseDown, 0.5, NO);
            inlineMouse(page, NSEventTypeLeftMouseUp, 0.5, NO);
            if (page.window.firstResponder != page) { state = -6; return; }
            // Allow WebKit to process the focus click before sending another gesture.
            return;
        }
        if (status == 0) {
            status = 1;
            if (figure) {
                inlineMouse(page, NSEventTypeLeftMouseDown, 0.5, YES);
                inlineMouse(page, NSEventTypeLeftMouseDragged, 0.7, YES);
                inlineMouse(page, NSEventTypeLeftMouseUp, 0.7, YES);
            } else inlineKey(page.window, @"a", 0, NSEventModifierFlagCommand);
        }
        if (status == 2) {
            inlineKey(page.window, @"\e", 53, 0);
            if (page.window.firstResponder != page.window.contentView) { state = -7; return; }
        }
        state = status;
        if (reading || status != 1) return;
        reading = YES;
        NSString *check = figure ? @"(() => {"
            "const value = document.querySelector('input').valueAsNumber;"
            "if (value <= 60) return 1;"
            "return Number(document.querySelector('output').textContent) === value * 2 && "
            "document.querySelector('[data-bar]').style.width === value + '%' ? 2 : -9; })()"
            : @"(() => {"
            "const body = document.body;"
            "if (!body.innerText.includes('Native preview') || document.title || "
            "body.querySelector('script,img,[src],[href],[onclick],[onerror],[oninput],input:not([type=range])')) return -3;"
            "if (body.querySelector('output')?.textContent !== '60' || "
            "body.querySelector('[data-bar]')?.style.width !== '30%') return -11;"
            "if (document.scrollingElement.scrollHeight <= innerHeight) return -4;"
            "if (!getSelection().toString().includes('Native preview')) return 1;"
            "return scrollY > 0 ? 2 : 3; })()";
        [page evaluateJavaScript:check completionHandler:^(id result, NSError *error) {
            if (!figure && [result intValue] == 3) { reading = NO; scrollInlineHtml(page); return; }
            if (!figure || error || [result intValue] != 2) {
                reading = NO;
                status = error ? -5 : [result intValue];
                return;
            }
            // A live DOM can still have blank pixels. Check the cyan page above the red grid image.
            WKSnapshotConfiguration *config = [WKSnapshotConfiguration new];
            config.rect = NSMakeRect(0, 0, 4, 4);
            [page takeSnapshotWithConfiguration:config completionHandler:^(NSImage *image, NSError *error) {
                NSBitmapImageRep *bitmap = image ? [NSBitmapImageRep imageRepWithData:image.TIFFRepresentation] : nil;
                NSColor *color = [[bitmap colorAtX:1 y:1] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                status = !error && color.redComponent < 0.1 && color.greenComponent > 0.9 &&
                    color.blueComponent > 0.9 ? 2 : -10;
                reading = NO;
            }];
        }];
    });
    return state;
}
