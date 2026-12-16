#import <AppKit/AppKit.h>
#import "Rendering/Canvas.h"
#import "Rendering/Metal/Surface.h"

static void (*input)(const char *, int, int);
static NSWindow *window;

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
    NSSize size = self.bounds.size;
    input(NULL, MAX(1, (int)size.width / CellW), MAX(1, (int)size.height / CellH));
}
- (void)mouseDown:(NSEvent *)event {
    if (!(self.window.styleMask & NSWindowStyleMaskTitled) &&
        (event.modifierFlags & NSEventModifierFlagCommand)) {
        [self.window performWindowDragWithEvent:event];
        return;
    }
    [super mouseDown:event];
}
- (void)keyDown:(NSEvent *)event {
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
    if (key || ctrl) {
        text = [NSString stringWithFormat:@"<%@%@%@>", ctrl ? @"C-" : @"",
                mods & NSEventModifierFlagShift ? @"S-" : @"", key ?: raw];
    } else {
        text = [event.characters stringByReplacingOccurrencesOfString:@"<" withString:@"<LT>"];
    }
    if (text.length) input(text.UTF8String, 0, 0);
}
@end

int openView(void (*callback)(const char *, int, int), int width, int height, int background, int borderless) {
    [NSApplication sharedApplication];
    input = callback;
    CAMetalLayer *surface = createMetalSurface();
    if (!surface) return 0;
    [NSApp setActivationPolicy:background ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular];
    NSRect frame = NSMakeRect(0,0,width*CellW,height*CellH);
    NSWindowStyleMask style = NSWindowStyleMaskResizable;
    if (!borderless)
        style |= NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
    window = [[EditorWindow alloc] initWithContentRect:frame styleMask:style
        backing:NSBackingStoreBuffered defer:NO];
    if (borderless) window.hasShadow = NO;
    Editor *view = [[Editor alloc] initWithFrame:frame];
    view.layer = surface;
    view.wantsLayer = YES;
    window.title = @"Nagi";
    window.contentView = view;
    window.contentMinSize = NSMakeSize(300,168);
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
void updateCellSize(int width, int height) {
    if (width == CellW && height == CellH) return;
    CellW = width;
    CellH = height;
    window.contentResizeIncrements = NSMakeSize(width, height);
    NSSize size = window.contentView.bounds.size;
    input(NULL, MAX(1, (int)size.width / width), MAX(1, (int)size.height / height));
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
