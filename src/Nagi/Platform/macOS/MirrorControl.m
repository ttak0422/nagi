#import "MirrorControl.h"

// Browser window IDs and CGWindowIDs are in different namespaces. Check
// the selected ID's owner and bounds both before and after a distinct move.
static CGRect frame(CGWindowID window, pid_t pid) {
    NSArray *info = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, window));
    NSDictionary *entry = info.firstObject;
    if ([entry[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid) return CGRectNull;
    NSDictionary *bounds = entry[(__bridge NSString *)kCGWindowBounds];
    CGRect result;
    return bounds && CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bounds, &result)
        ? result : CGRectNull;
}

static BOOL matches(CGRect rect, NSDictionary *bounds) {
    if (CGRectIsEmpty(rect) || ![bounds isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *key in @[@"left", @"top", @"width", @"height"])
        if (![bounds[key] isKindOfClass:NSNumber.class]) return NO;
    return fabs(rect.origin.x - [bounds[@"left"] doubleValue]) <= 1 &&
           fabs(rect.origin.y - [bounds[@"top"] doubleValue]) <= 1 &&
           fabs(rect.size.width - [bounds[@"width"] doubleValue]) <= 1 &&
           fabs(rect.size.height - [bounds[@"height"] doubleValue]) <= 1;
}

@implementation NagiMirrorControl

// WindowServer can publish the new frame after windows.update resolves.
// Wait for the exact picker selection to move before permitting CDP attach.
- (void)verifyWindow:(CGWindowID)window browser:(pid_t)pid bounds:(NSDictionary *)bounds
             retries:(int)retries completion:(void (^)(BOOL))completion {
    BOOL found = matches(frame(window, pid), bounds);
    if (found || !retries) {
        completion(found);
        return;
    }
    __weak NagiMirrorControl *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [weak verifyWindow:window browser:pid bounds:bounds retries:retries-1 completion:completion];
    });
}

- (void)connectWindow:(CGWindowID)source browser:(pid_t)pid behind:(NSWindow *)editor
                ready:(void (^)(void))ready ended:(void (^)(NSString *))ended {
    __weak NagiMirrorControl *weak = self;
    __block NSDictionary *parked;
    __block enum { Waiting, Moving, Checking, Confirming, Connected } phase = Waiting;
    BOOL listening = [self listenForBrowser:pid receive:^(NSDictionary *message) {
        NagiMirrorControl *port = weak;
        if (!port) return;
        id type = message[@"type"];
        if (phase == Waiting && [type isEqual:@"hello"] && matches(frame(source, pid), message[@"bounds"])) {
            // Use a normal window entirely inside Nagi. Chromium rejects
            // window placements with most of the window outside all screens.
            CGRect host = frame((CGWindowID)editor.windowNumber, getpid());
            CGRect rect = CGRectInset(CGRectIntegral(host), 12, 12);
            if (CGRectIsEmpty(rect) || rect.size.width < 500 || rect.size.height < 300) {
                ended(@"Enlarge the Nagi window and try again.");
                return;
            }
            if (matches(rect, message[@"bounds"])) rect.size.height -= 16;
            parked = @{@"left":@(rect.origin.x), @"top":@(rect.origin.y),
                       @"width":@(rect.size.width), @"height":@(rect.size.height)};
            phase = Moving;
            [port send:@{@"type":@"park", @"bounds":parked}];
        } else if (phase == Moving && [type isEqual:@"moved"] &&
                   [parked isEqual:message[@"bounds"]]) {
            phase = Checking;
            [port verifyWindow:source browser:pid bounds:parked retries:20 completion:^(BOOL found) {
                if (!found) { ended(@"The shared window did not move. Check the selection."); return; }
                phase = Confirming;
                [weak send:@{@"type":@"confirm"}];
            }];
        } else if (phase == Confirming && [type isEqual:@"ready"] && matches(frame(source, pid), parked)) {
            phase = Connected;
            ready();
        } else {
            ended(@"Window mismatch. Select the same single-tab window in both apps.");
        }
    } disconnected:^{ ended(@"Control disconnected. View only."); }];
    if (!listening) {
        ended(@"Could not start control. Check other Nagi windows.");
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (weak && phase != Connected) ended(@"Timed out. Check the Nagi extension and native host.");
    });
}
@end
