#import <QuartzCore/CATransaction.h>
#import <AppKit/AppKit.h>
#import "Rendering/Canvas.h"
#import "Rendering/Metal/Surface.h"

static void (*input)(const char *, int, int);
static NSWindow *window;
static CAMetalLayer *surface;
static NSEdgeInsets padding;

static NSSize paddedSize(CGFloat width, CGFloat height) {
    return NSMakeSize(width + padding.left + padding.right, height + padding.top + padding.bottom);
}

// The view uses a bottom-left origin. Keep the grid texture in its own coordinates.
static void layoutSurface(NSSize size) {
    CGFloat w = MAX(0, size.width - padding.left - padding.right);
    CGFloat h = MAX(0, size.height - padding.top - padding.bottom);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    surface.frame = CGRectMake(padding.left, padding.bottom, w, h);
    [CATransaction commit];
}

static void resizeGrid(void) {
    layoutSurface(window.contentView.bounds.size);
    NSSize size = surface.bounds.size;
    input(NULL, MAX(1, (int)size.width / CellW), MAX(1, (int)size.height / CellH));
}

// An untitled NSWindow must explicitly opt into keyboard focus.
@interface EditorWindow : NSWindow
@end
@implementation EditorWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface Editor : NSView <NSWindowDelegate, NSApplicationDelegate>
@end
@implementation Editor
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)windowShouldClose:(NSWindow *)sender { input(NULL, 0, 0); return NO; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    input(NULL, 0, 0);
    return NSTerminateCancel;
}
- (void)windowDidResize:(NSNotification *)note {
    resizeGrid();
}
- (void)mouseDown:(NSEvent *)event {
    if (!(self.window.styleMask & NSWindowStyleMaskTitled) &&
        (event.modifierFlags & NSEventModifierFlagCommand)) {
        [self.window performWindowDragWithEvent:event];
        return;
    }
    [super mouseDown:event];
}
// Let the editor resolve buffer-local mappings before the global paste mapping.
- (BOOL)handlePasteKey:(NSEvent *)event {
    NSEventModifierFlags mask = NSEventModifierFlagCommand | NSEventModifierFlagControl |
        NSEventModifierFlagOption | NSEventModifierFlagShift;
    if ((event.modifierFlags & mask) != NSEventModifierFlagCommand ||
        ![event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"v"]) return NO;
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
        if ([raw isEqual:@"q"] || [raw isEqual:@"w"]) input(NULL, 0, 0);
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

int openView(void (*callback)(const char *, int, int), int width, int height, int background, int borderless,
             int top, int bottom, int right, int left) {
    [NSApplication sharedApplication];
    input = callback;
    surface = createMetalSurface();
    if (!surface) return 0;
    [NSApp setActivationPolicy:background ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular];
    padding = NSEdgeInsetsMake(top/(CGFloat)Scale, left/(CGFloat)Scale,
                               bottom/(CGFloat)Scale, right/(CGFloat)Scale);
    NSRect frame = {NSZeroPoint, paddedSize(width*CellW,height*CellH)};
    NSWindowStyleMask style = NSWindowStyleMaskResizable;
    if (!borderless)
        style |= NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
    window = [[EditorWindow alloc] initWithContentRect:frame styleMask:style
        backing:NSBackingStoreBuffered defer:NO];
    if (borderless) window.hasShadow = NO;
    Editor *view = [[Editor alloc] initWithFrame:frame];
    view.layer = [CALayer layer];
    [view.layer addSublayer:surface];
    layoutSurface(frame.size);
    view.wantsLayer = YES;
    window.title = @"Nagi";
    window.contentView = view;
    window.contentMinSize = paddedSize(300,168);
    window.contentResizeIncrements = NSMakeSize(CellW,CellH);
    [window center];
    [window makeFirstResponder:view];
    window.delegate = view;
    NSApp.delegate = view;
    if (background) [window orderBack:nil];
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

void runView(void) { @autoreleasepool { [NSApp run]; } }
void stopView(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp stop:nil];
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
            location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil
            subtype:0 data1:0 data2:0] atStart:NO];
    });
}
