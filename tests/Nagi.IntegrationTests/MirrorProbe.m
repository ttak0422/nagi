#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

// Exercise the capture path after the picker, without prompting for permission
// or looking at any other application's windows.
@protocol MirrorTarget
- (void)startWindow:(SCContentFilter *)filter;
@end

static NSWindow *source;
static SCWindow *destination;
static BOOL failed, pending, verified;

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
                            source.backgroundColor = NSColor.redColor;
                            [source setContentSize:NSMakeSize(180, 320)];
                            [source display];
                        } else if (NSWidth(source.frame) < NSHeight(source.frame) && fabs(aspect - 180.0/320) < .02) {
                            verifyFrame(window);
                            if (verified) state = 2;
                        }
                        return;
                    }
                } else if (start) state = 2;
                return;
            }
        }
        [source orderOut:nil];
        source = nil;
    });
    return state;
}
