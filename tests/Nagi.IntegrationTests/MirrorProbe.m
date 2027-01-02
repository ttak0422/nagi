#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

// Exercise the capture path after the picker, without prompting for permission
// or looking at any other application's windows.
@protocol MirrorTarget <NSTextInputClient>
- (void)startWindow:(SCContentFilter *)filter;
- (void)enableInput:(id)port;
- (void)showApp:(id)sender;
@end

@interface MirrorProbePort : NSObject
@property NSMutableArray<NSDictionary *> *messages;
@property BOOL closed;
@end
@implementation MirrorProbePort
- (void)send:(NSDictionary *)message { [_messages addObject:message]; }
- (void)close { _closed = YES; }
@end

@interface MirrorWheel : NSEvent
@property NSPoint point;
@end
@implementation MirrorWheel
- (NSPoint)locationInWindow { return _point; }
- (NSEventModifierFlags)modifierFlags { return 0; }
- (BOOL)hasPreciseScrollingDeltas { return YES; }
- (CGFloat)scrollingDeltaX { return 0; }
- (CGFloat)scrollingDeltaY { return -40; }
@end

static MirrorProbePort *port;
static NSWindow *source;
static SCWindow *destination;
static BOOL failed, pending, verified;

static void click(NSView *view, NSPoint location) {
    NSPoint point = [view convertPoint:location toView:nil];
    for (int i = 0; i < 2; i++) {
        NSEvent *event = [NSEvent mouseEventWithType:i ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
            location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:view.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
        if (i) [view mouseUp:event];
        else [view mouseDown:event];
    }
}

static void key(NSView *view, NSString *text, unsigned short code) {
    [view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil
        characters:text charactersIgnoringModifiers:text isARepeat:NO keyCode:code]];
}

// Exercise AppKit routing with a local sink. Never send test input outside the process.
static BOOL checkInput(NSView<MirrorTarget> *view, NSRect viewport) {
    NSPoint center = NSMakePoint(NSMidX(viewport), NSMidY(viewport));
    click(view, center);
    if (view.window.firstResponder == view) return NO;
    port = [MirrorProbePort new];
    port.messages = [NSMutableArray array];
    [view enableInput:port];
    [port.messages removeAllObjects];
    if (NSMinX(viewport) <= 1) return NO;
    click(view, NSMakePoint(1, center.y)); // Padding alongside the portrait frame.
    if (port.messages.count) return NO;
    click(view, center);
    if (view.window.firstResponder != view || port.messages.count != 2) return NO;
    if (![port.messages[0][@"type"] isEqual:@"mousePressed"] ||
        ![port.messages[1][@"type"] isEqual:@"mouseReleased"]) return NO;
    for (NSDictionary *message in port.messages)
        if (fabs([message[@"x"] doubleValue] - .5) > .01 || fabs([message[@"y"] doubleValue] - .5) > .01)
            return NO;
    MirrorWheel *wheel = [MirrorWheel new];
    wheel.point = [view convertPoint:center toView:nil];
    [view scrollWheel:wheel];
    NSDictionary *scroll = port.messages.lastObject;
    if (![scroll[@"type"] isEqual:@"mouseWheel"] || [scroll[@"deltaY"] doubleValue] != 40) return NO;
    key(view, @"a", 0);
    if (![port.messages.lastObject[@"type"] isEqual:@"text"] ||
        ![port.messages.lastObject[@"text"] isEqual:@"a"]) return NO;
    [port.messages removeAllObjects];
    NSRange none = NSMakeRange(NSNotFound, 0);
    [view setMarkedText:@"な" selectedRange:NSMakeRange(1, 0) replacementRange:none];
    if (port.messages.count || !view.hasMarkedText) return NO;
    [view insertText:@"凪" replacementRange:none];
    if (port.messages.count != 1 || ![port.messages[0][@"text"] isEqual:@"凪"]) return NO;
    key(view, @"\r", 36);
    if (![port.messages.lastObject[@"key"] isEqual:@"Enter"]) return NO;
    [port.messages removeAllObjects];
    // Simulate switching apps without bringing the hidden test window forward.
    NSNotification *resigned = [NSNotification notificationWithName:NSWindowDidResignKeyNotification object:view.window];
    [view.window.delegate windowDidResignKey:resigned];
    key(view, @"a", 0);
    if (view.window.firstResponder != view.window.contentView || port.messages.count || port.closed) return NO;
    click(view, center);
    key(view, @"a", 0);
    if (view.window.firstResponder != view || ![port.messages.lastObject[@"text"] isEqual:@"a"]) return NO;
    [port.messages removeAllObjects];
    key(view, @"\033", 53);
    key(view, @"a", 0);
    if (view.window.firstResponder != view.window.contentView || port.messages.count) return NO;

    click(view, center);
    [port.messages removeAllObjects];
    [view showApp:nil];
    key(view, @"a", 0);
    [view scrollWheel:wheel];
    return view.window.firstResponder == view.window.contentView && !port.closed &&
        port.messages.count == 1 && [port.messages[0][@"type"] isEqual:@"showWindow"];
}

static void verifyFrame(NSWindow *window) {
    // Verify the composited split, including the crop of the padded video.
    if (pending || verified) return;
    pending = YES;
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.width = NSWidth(window.frame);
    config.height = NSHeight(window.frame);
    config.ignoreShadowsSingleWindow = YES;
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:destination];
    [SCScreenshotManager captureImageWithFilter:filter configuration:config completionHandler:^(CGImageRef image, NSError *error) {
        if (image) CGImageRetain(image);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (image) {
                NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithCGImage:image];
                NSColor *pixel = [bitmap colorAtX:bitmap.pixelsWide*3/4 y:bitmap.pixelsHigh/2];
                NSColor *color = [pixel colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                verified = color.redComponent > .65 && color.greenComponent < .4 && color.blueComponent < .4;
                CGImageRelease(image);
            } else {
                NSLog(@"Cannot inspect mirror output: %@", error);
                failed = YES;
            }
            pending = NO;
        });
    }];
}

static void captureFixture(NSView<MirrorTarget> *target) API_AVAILABLE(macos(14.4)) {
    NSRect frame = NSMakeRect(floor(NSMidX(target.window.frame))-160, floor(NSMidY(target.window.frame))-90, 320, 180);
    source = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    source.ignoresMouseEvents = YES;
    source.hasShadow = NO;
    source.backgroundColor = NSColor.blueColor;
    if (!target.window.isVisible) {
        // ScreenCaptureKit needs ordered, opaque windows. Keep both behind the desktop.
        target.window.level = source.level = CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1;
        [target.window orderBack:nil];
    }
    [source orderWindow:NSWindowBelow relativeTo:target.window.windowNumber];
    [source display];
    [SCShareableContent getCurrentProcessShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SCWindow *fixture = nil;
            for (SCWindow *window in content.windows) {
                if (window.windowID == target.window.windowNumber) destination = window;
                if (window.windowID == source.windowNumber) fixture = window;
            }
            if (fixture && destination) {
                [target startWindow:[[SCContentFilter alloc] initWithDesktopIndependentWindow:fixture]];
            } else {
                NSLog(@"Missing mirror fixture: %@", error);
                failed = YES;
            }
        });
    }];
}

// 0 detached, 1 waiting for selection, 2 both orientations displayed, 3 capturing.
int mirrorState(int start) {
    __block int state = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqual:@"Nagi"]) continue;
            for (NSView<MirrorTarget> *view in window.contentView.subviews) {
                if (![view respondsToSelector:@selector(startWindow:)]) continue;
                if (failed || NSMinX(view.frame) <= 0 || NSIsEmptyRect(view.frame)) { state = -1; return; }
                state = 1;
                if (@available(macOS 14.4, *)) {
                    if (start) captureFixture(view);
                    for (CALayer *layer in view.layer.sublayers) {
                        AVSampleBufferDisplayLayer *video = (id)layer.sublayers.firstObject;
                        if (![video isKindOfClass:AVSampleBufferDisplayLayer.class]) continue;
                        state = 3;
                        if (!video.readyForDisplay || NSIsEmptyRect(layer.frame)) return;
                        CGFloat aspect = NSWidth(layer.frame)/NSHeight(layer.frame);
                        if (NSWidth(source.frame) > NSHeight(source.frame) && fabs(aspect - 320.0/180) < .02) {
                            // Keep the fixture fully behind the editor, like the parked browser.
                            source.backgroundColor = NSColor.redColor;
                            [source setContentSize:NSMakeSize(180, 320)];
                            [source display];
                        } else if (NSWidth(source.frame) < NSHeight(source.frame) && fabs(aspect - 180.0/320) < .02) {
                            if (!NSContainsRect(window.frame, source.frame)) { state = -2; return; }
                            verifyFrame(window);
                            if (verified) state = (port || checkInput(view, layer.frame)) ? 2 : -3;
                        }
                        return;
                    }
                } else if (start) state = 2;
                return;
            }
        }
        if (port && !port.closed) state = -4;
        [source orderOut:nil];
        source = nil;
    });
    return state;
}
