#import <QuartzCore/CATransaction.h>
#import <AppKit/AppKit.h>
#import "PreviewZoom.h"
#import "WebView.h"
#import "InlineHtml.h"
#import "MirrorView.h"
#import "BrowserSurface.h"
#import "PdfView.h"
#import "ImageView.h"
#import "Arrows.h"
#import "Rendering/Canvas.h"
#import "Rendering/Metal/Surface.h"

static void (*input)(const char *, int, int);
typedef void (*MouseInput)(int, int, int, double, double);
static MouseInput mouseInput;
typedef void (*TrackpadInput)(double, double, int, double);
static TrackpadInput trackpadInput;
enum { Press, Drag, Release, WheelUp, WheelDown, WheelLeft, WheelRight, Move };
enum { WheelButton = 5, MoveButton = 6 };

static int modifiers(NSEvent *event) {
    NSEventModifierFlags flags = event.modifierFlags;
    return (flags & NSEventModifierFlagShift ? 1 : 0) |
           (flags & NSEventModifierFlagControl ? 2 : 0) |
           (flags & NSEventModifierFlagOption ? 4 : 0) |
           (flags & NSEventModifierFlagCommand ? 8 : 0);
}

static NSWindow *window;
static CAMetalLayer *surface;
static NSEdgeInsets requestedPadding, padding;

NSView *editorView(void) { return window.contentView; }

static void requestQuit(void) {
    // Neovim may need to prompt for unsaved buffers.
    closePreviewZoom(zoomedPreview());
    input(NULL, 0, 0);
}

static NSEdgeInsets pixelInsets(int top, int bottom, int right, int left) {
    return NSEdgeInsetsMake(top/(CGFloat)Scale, left/(CGFloat)Scale,
                            bottom/(CGFloat)Scale, right/(CGFloat)Scale);
}

static NSSize paddedSize(CGFloat width, CGFloat height) {
    return NSMakeSize(width + padding.left + padding.right, height + padding.top + padding.bottom);
}

// A live change must not enlarge the window or hide the entire grid. Restore
// the requested proportions as space becomes available, including in full screen.
static CGFloat fitInsets(CGFloat size, CGFloat minimum, CGFloat *first, CGFloat *last) {
    CGFloat total = *first + *last;
    CGFloat available = floor(MAX(0, size - minimum) * Scale) / Scale;
    if (total <= available) return minimum + total;
    *first = round((*first / total) * available * Scale) / Scale;
    *last = available - *first;
    // A clamped inset must not ratchet the minimum up on every resize.
    return minimum;
}

// The view uses a bottom-left origin. Keep the grid texture in its own coordinates.
static void layoutSurface(NSSize size) {
    padding = requestedPadding;
    NSSize minimum = NSMakeSize(fitInsets(size.width, 300, &padding.left, &padding.right),
                                fitInsets(size.height, 168, &padding.top, &padding.bottom));
    // Don't let a full-screen layout constrain the restored window frame.
    if (!(window.styleMask & NSWindowStyleMaskFullScreen) && !NSEqualSizes(window.contentMinSize, minimum))
        window.contentMinSize = minimum;
    CGFloat w = MAX(0, size.width - padding.left - padding.right);
    CGFloat h = MAX(0, size.height - padding.top - padding.bottom);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    surface.frame = CGRectMake(padding.left, padding.bottom, w, h);
    [CATransaction commit];
    layoutInlineHtml(window.contentView, surface.frame);
    layoutWebViews(window.contentView, surface.frame);
    layoutMirror(window.contentView, surface.frame);
    layoutPdfViews(window.contentView, surface.frame);
    layoutImageViews(window.contentView, surface.frame);
    layoutArrows(window.contentView, surface.frame);
}

static void resizeGrid(void) {
    layoutSurface(window.contentView.bounds.size);
    NSSize size = surface.bounds.size;
    input(NULL, MAX(1, (int)size.width / CellW), MAX(1, (int)size.height / CellH));
}

void setWindowPadding(int top, int bottom, int right, int left) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSEdgeInsets insets = pixelInsets(top, bottom, right, left);
        if (NSEdgeInsetsEqual(requestedPadding, insets)) return;
        requestedPadding = insets;
        resizeGrid();
    });
}

// An untitled NSWindow must explicitly opt into keyboard focus.
@interface EditorWindow : NSWindow
@end
@implementation EditorWindow
- (void)setStyleMask:(NSWindowStyleMask)style {
    // Rebuilding a borderless frame for full screen can reset both the
    // first responder and the grid's resize increments.
    NSResponder *focused = self.firstResponder;
    NSSize increments = self.contentResizeIncrements;
    [super setStyleMask:style];
    if (!NSEqualSizes(self.contentResizeIncrements, increments))
        self.contentResizeIncrements = increments;
    if (self.firstResponder == self && [focused isKindOfClass:NSView.class] &&
        ((NSView *)focused).window == self)
        [self makeFirstResponder:focused];
}
- (void)sendEvent:(NSEvent *)event {
    releaseBrowserFocus(self, event);
    if (zoomedPreview() || (!handleInlineHtmlEvent(self, event) && !handleWebEvent(self, event)))
        [super sendEvent:event];
}
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface Editor : NSView <NSWindowDelegate, NSApplicationDelegate>
@end
@implementation Editor {
    unsigned pressed;
    CGFloat scrollX, scrollY;
    BOOL changingFullScreen, pendingToggle;
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)windowShouldClose:(NSWindow *)sender { requestQuit(); return NO; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    requestQuit();
    return NSTerminateCancel;
}
- (void)windowDidResize:(NSNotification *)note {
    resizeGrid();
}
- (void)windowDidResignKey:(NSNotification *)note {
    // Returning from the source browser should require a fresh click to type there.
    NSResponder *focused = self.window.firstResponder;
    if ([focused isKindOfClass:NagiBrowserSurface.class]) [(NagiBrowserSurface *)focused leavePage];
}
// AppKit ignores toggles during the animation. Two pending presses cancel out.
- (void)requestFullScreenToggle {
    if (changingFullScreen) pendingToggle = !pendingToggle;
    else [self.window toggleFullScreen:nil];
}
- (void)windowWillEnterFullScreen:(NSNotification *)note { changingFullScreen = YES; }
- (void)windowWillExitFullScreen:(NSNotification *)note { changingFullScreen = YES; }
- (void)windowDidFailToEnterFullScreen:(NSWindow *)sender { changingFullScreen = pendingToggle = NO; }
- (void)windowDidFailToExitFullScreen:(NSWindow *)sender { changingFullScreen = pendingToggle = NO; }
- (void)windowDidEnterFullScreen:(NSNotification *)note { [self finishFullScreen]; }
- (void)windowDidExitFullScreen:(NSNotification *)note {
    resizeGrid();
    [self finishFullScreen];
}
- (void)finishFullScreen {
    changingFullScreen = NO;
    if (!pendingToggle) return;
    pendingToggle = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ [self requestFullScreenToggle]; });
}
// Preserve fractional cells until the target window's zoom is known.
- (NSPoint)gridPoint:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSPoint cell = NSMakePoint((p.x - CGRectGetMinX(surface.frame)) / CellW,
                               (CGRectGetMaxY(surface.frame) - p.y) / CellH);
    return gridPointForSurface(cell);
}
- (BOOL)insideGrid:(NSPoint)p {
    return p.x >= 0 && p.y >= 0 && p.x < floor(surface.bounds.size.width / CellW)
        && p.y < floor(surface.bounds.size.height / CellH);
}
- (void)button:(NSEvent *)event action:(int)action {
    // Other mouse buttons can bubble up from the overlay. Finish a press
    // that began in the editor, but don't start another one behind the image.
    if (zoomedPreview() && action != Release) return;
    NSInteger button = event.buttonNumber;
    if (button < 0 || button > 4) return;
    NSPoint p = [self gridPoint:event];
    unsigned bit = 1u << button;
    if (action == Press) {
        if (![self insideGrid:p]) return;
        pressed |= bit;
    } else {
        if (!(pressed & bit)) return;
        if (action == Release) pressed &= ~bit;
        p.x = MAX(0, MIN(p.x, nextafter(floor(surface.bounds.size.width / CellW), 0)));
        p.y = MAX(0, MIN(p.y, nextafter(floor(surface.bounds.size.height / CellH), 0)));
    }
    mouseInput((int)button, action, modifiers(event), p.x, p.y);
}
- (void)mouseDown:(NSEvent *)event {
    if (!(self.window.styleMask & NSWindowStyleMaskTitled) &&
        (event.modifierFlags & NSEventModifierFlagCommand)) {
        [self.window performWindowDragWithEvent:event];
        return;
    }
    [self button:event action:Press];
}
- (void)mouseDragged:(NSEvent *)event { [self button:event action:Drag]; }
- (void)mouseUp:(NSEvent *)event { [self button:event action:Release]; }
- (void)rightMouseDown:(NSEvent *)event { [self button:event action:Press]; }
- (void)rightMouseDragged:(NSEvent *)event { [self button:event action:Drag]; }
- (void)rightMouseUp:(NSEvent *)event { [self button:event action:Release]; }
- (void)otherMouseDown:(NSEvent *)event { [self button:event action:Press]; }
- (void)otherMouseDragged:(NSEvent *)event { [self button:event action:Drag]; }
- (void)otherMouseUp:(NSEvent *)event { [self button:event action:Release]; }

- (void)mouseMoved:(NSEvent *)event {
    if (zoomedPreview()) return;
    NSPoint p = [self gridPoint:event];
    if ([self insideGrid:p]) mouseInput(MoveButton, Move, modifiers(event), p.x, p.y);
}

- (void)scrollWheel:(NSEvent *)event {
    if (zoomedPreview()) return;
    NSPoint p = [self gridPoint:event];
    if (![self insideGrid:p]) return;
    CGFloat dx = event.scrollingDeltaX, dy = event.scrollingDeltaY;
    if (event.phase & NSEventPhaseBegan) scrollX = scrollY = 0;
    if (event.hasPreciseScrollingDeltas) {
        // Accumulate trackpad points. Neovim applies 'mousescroll' per notch.
        scrollX += dx / CellW;
        scrollY += dy / CellH;
        dx = trunc(scrollX); dy = trunc(scrollY);
        scrollX -= dx; scrollY -= dy;
        if (event.scrollingDeltaY != 0)
            trackpadInput(p.x, p.y, (int)fmax(-32, fmin(32, -dy)), -scrollY);
    } else {
        dx = copysign(ceil(fabs(dx)), dx);
        dy = copysign(ceil(fabs(dy)), dy);
    }
    int mods = modifiers(event);
    for (int i = 0; i < MIN(32, fabs(dy)); i++)
        mouseInput(WheelButton, dy > 0 ? WheelUp : WheelDown, mods, p.x, p.y);
    for (int i = 0; i < MIN(32, fabs(dx)); i++)
        mouseInput(WheelButton, dx > 0 ? WheelLeft : WheelRight, mods, p.x, p.y);
}
// Let the editor resolve buffer-local mappings before the global paste mapping.
- (BOOL)handlePasteKey:(NSEvent *)event {
    if (zoomedPreview()) return NO;
    NSEventModifierFlags mask = NSEventModifierFlagCommand | NSEventModifierFlagControl |
        NSEventModifierFlagOption | NSEventModifierFlagShift;
    if ((event.modifierFlags & mask) != NSEventModifierFlagCommand ||
        ![event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"v"]) return NO;
    if ([self.window.firstResponder isKindOfClass:NagiBrowserSurface.class]) {
        NagiBrowserSurface *page = (id)self.window.firstResponder;
        NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
        if (text.length) [page insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
        return YES;
    }
    input("<D-v>", 0, 0);
    return YES;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    return [self handlePasteKey:event] || [super performKeyEquivalent:event];
}
- (void)keyDown:(NSEvent *)event {
    if ([self handlePasteKey:event]) return;
    NSString *key = nil;
    switch (event.keyCode) {
        case 53: key = @"Esc"; break;
        case 36: case 76: key = @"CR"; break;
        case 51: key = @"BS"; break;
        case 117: key = @"Del"; break;
        case 48: key = @"Tab"; break;
        case 123: key = @"Left"; break;
        case 124: key = @"Right"; break;
        case 125: key = @"Down"; break;
        case 126: key = @"Up"; break;
        case 115: key = @"Home"; break;
        case 119: key = @"End"; break;
        case 116: key = @"PageUp"; break;
        case 121: key = @"PageDown"; break;
    }
    NSUInteger mods = event.modifierFlags;
    NSString *raw = event.charactersIgnoringModifiers;
    if (mods & NSEventModifierFlagCommand) {
        if ([raw isEqual:@"w"]) requestQuit();
        return;
    }
    BOOL ctrl = mods & NSEventModifierFlagControl;
    NSString *text;
    // Shift may already be encoded in a printable symbol, e.g. Ctrl+Shift+=.
    if (ctrl && ([raw isEqual:@"+"] || [raw isEqual:@"="] || [raw isEqual:@"-"])) {
        text = [NSString stringWithFormat:@"<C-%@>",raw];
    } else if (key || ctrl) {
        text = [NSString stringWithFormat:@"<%@%@%@>", ctrl ? @"C-" : @"",
                mods & NSEventModifierFlagShift ? @"S-" : @"", key ?: raw];
    } else {
        text = [event.characters stringByReplacingOccurrencesOfString:@"<" withString:@"<LT>"];
    }
    if (text.length) input(text.UTF8String, 0, 0);
}
@end

static void installMainMenu(void) {
    NSMenu *bar = [NSMenu new];
    NSMenuItem *app = [bar addItemWithTitle:@"Nagi" action:NULL keyEquivalent:@""];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Nagi"];
    NSMenuItem *quit = [menu addItemWithTitle:@"Quit Nagi" action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target = NSApp;
    app.submenu = menu;
    NSApp.mainMenu = bar;
}

int openView(void (*callback)(const char *, int, int), MouseInput mouse, TrackpadInput trackpad,
             int width, int height, int background, int borderless,
             int top, int bottom, int right, int left) {
    [NSApplication sharedApplication];
    input = callback;
    mouseInput = mouse;
    trackpadInput = trackpad;
    surface = createMetalSurface();
    if (!surface) return 0;
    BOOL hidden = [NSProcessInfo.processInfo.environment[@"NAGI_TEST_WINDOW"] isEqual:@"hidden"];
    [NSApp setActivationPolicy:(background || hidden)
        ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular];
    padding = requestedPadding = pixelInsets(top, bottom, right, left);
    NSRect frame = {NSZeroPoint, paddedSize(width*CellW,height*CellH)};
    NSWindowStyleMask style = NSWindowStyleMaskResizable;
    if (!borderless)
        style |= NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
    window = [[EditorWindow alloc] initWithContentRect:frame styleMask:style
        backing:NSBackingStoreBuffered defer:NO];
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    if (borderless) window.hasShadow = NO;
    Editor *view = [[Editor alloc] initWithFrame:frame];
    view.layer = [CALayer layer];
    [view.layer addSublayer:surface];
    view.wantsLayer = YES;
    window.title = @"Nagi";
    window.contentView = view;
    layoutSurface(frame.size);
    window.contentResizeIncrements = NSMakeSize(CellW,CellH);
    [window center];
    [window makeFirstResponder:view];
    window.delegate = view;
    NSApp.delegate = view;
    installMainMenu();
    if (background || hidden) {
        // Background probes inject their own events. Don't intercept the
        // user's clicks or momentum scrolling during a measurement.
        window.ignoresMouseEvents = YES;
        // Even orderBack: puts a window on the desktop. Metal can still
        // present to the real layer while the window stays off screen.
        if (!hidden) [window orderBack:nil];
    }
    else { [window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; }
    return 1;
}

// Called synchronously on the main thread between frames.
void updateCellSize(int width, int height, int snapWindow) {
    if (width == CellW && height == CellH) return;
    CellW = width;
    CellH = height;
    window.contentResizeIncrements = NSMakeSize(width, height);
    // Keep fractional cells from appearing as extra right/bottom padding.
    if (snapWindow && !NSEdgeInsetsEqual(padding, NSEdgeInsetsZero) && !window.isZoomed &&
        !(window.styleMask & NSWindowStyleMaskFullScreen)) {
        NSSize size = surface.bounds.size;
        NSSize snapped = paddedSize(floor(size.width/width)*width, floor(size.height/height)*height);
        if (snapped.width >= window.contentMinSize.width && snapped.height >= window.contentMinSize.height &&
            !NSEqualSizes(snapped, window.contentView.bounds.size))
            [window setContentSize:snapped];
    }
    resizeGrid();
}

void trackMouseMoves(int enabled) {
    dispatch_async(dispatch_get_main_queue(), ^{ window.acceptsMouseMovedEvents = enabled != 0; });
}

void toggleFullScreen(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [(Editor *)window.delegate requestFullScreenToggle]; });
}

void runView(void) { @autoreleasepool { [NSApp run]; } }
void stopView(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        shutdownMirror();
        [NSApp stop:nil];
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
            location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil
            subtype:0 data1:0 data2:0] atStart:NO];
    });
}
