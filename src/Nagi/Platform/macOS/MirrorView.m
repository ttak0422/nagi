#import "MirrorView.h"
#import "BrowserSurface.h"
#import "MirrorControl.h"
#import "Rendering/Canvas.h"
#import <AVFoundation/AVFoundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

// The Nix SDK predates this public macOS 15.2 property.
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 150200
@interface SCContentFilter (WindowOwner)
@property (readonly) NSArray<SCWindow *> *includedWindows API_AVAILABLE(macos(15.2));
@end
#endif

@interface NagiMirror : NagiBrowserSurface <SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput>
@property NSRect cells;
@end

// The system picker is process-wide. Only one mirror can own it at a time.
static NagiMirror *mirror;
static __weak NSView *host;
static NSRect grid;
static NSString *const viewing = @"View only. Type in the original window.";

@implementation NagiMirror {
    NSButton *_choose, *_stop, *_show, *_control;
    CGWindowID _windowID;
    NagiMirrorPort *_port;
    NSTextField *_status;
    SCContentSharingPicker *_picker;
    SCStream *_stream;
    NSRunningApplication *_source;
    AVSampleBufferDisplayLayer *_video;
    CALayer *_viewport;
    CGRect _content;
    CGSize _image;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    _viewport = [CALayer layer];
    _viewport.masksToBounds = YES;
    [self.layer addSublayer:_viewport];
    _status = [NSTextField labelWithString:@"Share one window, including any tabs you switch to."];
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    _status.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _choose = [NSButton buttonWithTitle:@"Choose Window…" target:self action:@selector(choose:)];
    _stop = [NSButton buttonWithTitle:@"Stop" target:self action:@selector(stop:)];
    _show = [NSButton buttonWithTitle:@"Show App" target:self action:@selector(showApp:)];
    _control = [NSButton buttonWithTitle:@"Control" target:self action:@selector(toggleControl:)];
    _control.toolTip = @"Connect the Nagi Mirror extension in this single-tab browser window.";
    _stop.hidden = _show.hidden = _control.hidden = YES;
    for (NSView *view in @[_choose, _stop, _control, _show, _status]) [self addSubview:view];
    return self;
}

- (void)layoutPage {
    if (NSIsEmptyRect(_cells)) {
        [self removeFromSuperview];
        return;
    }
    self.frame = NSMakeRect(NSMinX(grid) + NSMinX(_cells)*CellW, NSMaxY(grid) - NSMaxY(_cells)*CellH,
                            NSWidth(_cells)*CellW, NSHeight(_cells)*CellH);
    self.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    if (!self.superview) [host addSubview:self];
}

- (void)layout {
    [super layout];
    CGFloat x = 6, y = NSHeight(self.bounds) - 18;
    for (NSButton *button in @[_choose, _stop, _control, _show]) {
        if (button.hidden) continue;
        [button sizeToFit];
        [button setFrameOrigin:NSMakePoint(x, y - NSHeight(button.frame)/2)];
        x += NSWidth(button.frame) + 4;
    }
    _status.toolTip = _status.stringValue;
    _status.frame = NSMakeRect(x, y - 8, MAX(0, NSWidth(self.bounds) - x - 6), 16);
    if (!_video || CGRectIsEmpty(_content)) return;
    // Single-window streams can leave padding on the right or bottom when
    // the source is resized. Fit just the live region into the split.
    NSRect box = self.bounds;
    box.size.height = MAX(0, NSHeight(box) - 36);
    CGFloat scale = MIN(NSWidth(box)/CGRectGetWidth(_content), NSHeight(box)/CGRectGetHeight(_content));
    CGFloat width = CGRectGetWidth(_content)*scale, height = CGRectGetHeight(_content)*scale;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _viewport.frame = CGRectMake(NSMidX(box) - width/2, NSMidY(box) - height/2, width, height);
    _video.frame = CGRectMake(-CGRectGetMinX(_content)*scale, (CGRectGetMaxY(_content)-_image.height)*scale,
                              _image.width*scale, _image.height*scale);
    [CATransaction commit];
}

- (NSRect)inputBounds {
    return (!_video || _video.hidden || CGRectIsEmpty(_content)) ? NSZeroRect : _viewport.frame;
}

- (void)forwardInput:(NSDictionary *)message {
    if (self.interactive && !NSIsEmptyRect(self.inputBounds)) [_port send:message];
}

- (void)mouseDown:(NSEvent *)event {
    if (self.interactive) {
        [super mouseDown:event];
        return;
    }
    [self.window makeFirstResponder:host];
    self.activate(self.token);
    if (event.clickCount == 2 && _source) [self showApp:nil];
}

- (void)endInput:(NSString *)message {
    [self leavePage];
    self.interactive = NO;
    [_port close];
    _port = nil;
    _control.title = @"Control";
    _show.title = @"Show App";
    _show.enabled = YES;
    _status.stringValue = message;
    self.needsLayout = YES;
}

- (void)enableInput:(NagiMirrorPort *)port {
    _port = port;
    self.interactive = YES;
    _control.title = @"Disconnect";
    _show.title = @"Show Window";
    _status.stringValue = @"Click the page to type. Esc returns to Nagi.";
    self.needsLayout = YES;
}

- (void)toggleControl:(id)sender {
    if (_port) { [self endInput:viewing]; return; }
    if (!_source || _source.terminated || !_windowID || !_stream) return;
    self.activate(self.token);
    NagiMirrorControl *connection = [NagiMirrorControl new];
    _port = connection;
    _control.title = @"Cancel";
    _status.stringValue = @"Click Nagi Mirror in the selected browser window.";
    self.needsLayout = YES;
    __weak NagiMirror *weak = self;
    __weak NagiMirrorControl *pending = connection;
    [connection connectWindow:_windowID browser:_source.processIdentifier behind:self.window ready:^{
        NagiMirror *view = weak;
        if (!view || !pending || view->_port != pending) return;
        [NSApp activate];
        [view.window makeKeyAndOrderFront:nil];
        if (!NSApp.active) [view.window orderFrontRegardless];
        [view enableInput:pending];
    } ended:^(NSString *reason) {
        NagiMirror *view = weak;
        if (view && pending && view->_port == pending) [view endInput:reason];
    }];
}

- (void)showApp:(id)sender {
    if (!_show.enabled) return;
    if (self.interactive) {
        // Only the paired extension knows the browser's exact window ID.
        [self leavePage];
        self.interactive = NO;
        _show.enabled = NO;
        _status.stringValue = @"Switching to the shared window…";
        if (_source && !_source.terminated) [NSApp yieldActivationToApplication:_source];
        __weak NagiMirror *weak = self;
        __weak NagiMirrorPort *pending = _port;
        [_port send:@{@"type":@"showWindow"}];
        // The extension closes its port on receipt. Older extensions ignore the request.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            NagiMirror *view = weak;
            if (view && pending && view->_port == pending)
                [view endInput:@"Switch manually and reload the Nagi Mirror extension."];
        });
        return;
    }
    if (_port) [self endInput:viewing];
    if (!_source || _source.terminated) return;
    [NSApp yieldActivationToApplication:_source];
    if (![_source activateFromApplication:NSRunningApplication.currentApplication options:0])
        _status.stringValue = @"Switch to the original window to interact.";
}

- (void)choose:(id)sender {
    if (_picker || _stream || !self.window) return;
    self.activate(self.token);
    SCContentSharingPickerConfiguration *config = [SCContentSharingPickerConfiguration new];
    config.allowedPickerModes = SCContentSharingPickerModeSingleWindow;
    config.excludedWindowIDs = @[@(self.window.windowNumber)];
    config.allowsChangingSelectedContent = NO;
    _picker = SCContentSharingPicker.sharedPicker;
    _picker.defaultConfiguration = config;
    _picker.maximumStreamCount = @1;
    [_picker addObserver:self];
    _picker.active = YES;
    _choose.hidden = YES;
    _stop.hidden = NO;
    _status.stringValue = @"Select one window in the macOS picker.";
    self.needsLayout = YES;
    [_picker presentPickerUsingContentStyle:SCShareableContentStyleWindow];
}

- (void)finish:(NSString *)message {
    [self endInput:message];
    [_picker removeObserver:self];
    _picker.active = NO;
    _picker = nil;
    SCStream *stream = _stream;
    _stream = nil;
    [stream removeStreamOutput:self type:SCStreamOutputTypeScreen error:nil];
    [stream stopCaptureWithCompletionHandler:nil];
    [_video removeFromSuperlayer];
    [_video.sampleBufferRenderer flushWithRemovalOfDisplayedImage:YES completionHandler:nil];
    _video = nil;
    _content = CGRectZero;
    _source = nil;
    _windowID = 0;
    _stop.hidden = _show.hidden = _control.hidden = YES;
    _choose.hidden = NO;
    _show.toolTip = nil;
    self.needsLayout = YES;
}

- (void)stop:(id)sender {
    [self finish:@"Sharing stopped."];
}

- (void)contentSharingPicker:(SCContentSharingPicker *)picker didCancelForStream:(SCStream *)stream {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (picker == self->_picker && !self->_stream) [self finish:@"No window selected."];
    });
}

- (void)contentSharingPickerStartDidFailWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_picker && !self->_stream) [self finish:error.localizedDescription];
    });
}

- (void)contentSharingPicker:(SCContentSharingPicker *)picker didUpdateWithFilter:(SCContentFilter *)filter
                   forStream:(SCStream *)stream {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (picker == self->_picker && !stream && !self->_stream) [self startWindow:filter];
    });
}

- (void)startWindow:(SCContentFilter *)filter {
    if (filter.style != SCShareableContentStyleWindow) {
        [self finish:@"Select a single window."];
        return;
    }
    if (@available(macOS 15.2, *)) {
        SCWindow *window = filter.includedWindows.firstObject;
        _windowID = window.windowID;
        pid_t pid = window.owningApplication.processID;
        if (pid > 0 && pid != NSRunningApplication.currentApplication.processIdentifier)
            _source = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    }
    _choose.hidden = YES;
    _stop.hidden = NO;
    _show.hidden = !_source;
    _control.hidden = !_windowID || !([_source.bundleIdentifier isEqual:@"com.google.Chrome"] ||
                                     [_source.bundleIdentifier isEqual:@"com.microsoft.edgemac"]);
    _show.toolTip = _source.localizedName;
    _status.stringValue = viewing;
    self.needsLayout = YES;

    // Use the split's backing size if the source geometry is redacted.
    CGSize size = filter.contentRect.size;
    CGFloat factor = MAX(filter.pointPixelScale, 1);
    if (size.width <= 0 || size.height <= 0) {
        size = [self convertSizeToBacking:self.bounds.size];
        factor = 1;
    }
    // Cap the IOSurface pool for large Retina windows. Keep it fixed across resizes.
    factor = MIN(factor, 2560 / MAX(1, MAX(size.width, size.height)));
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.width = MAX(2, ceil(size.width * factor));
    config.height = MAX(2, ceil(size.height * factor));
    config.pixelFormat = kCVPixelFormatType_32BGRA;
    config.queueDepth = 3;
    config.minimumFrameInterval = CMTimeMake(1, 30);
    config.showsCursor = NO;
    config.capturesAudio = NO;
    config.ignoreShadowsSingleWindow = YES;
    if (@available(macOS 14.2, *)) config.includeChildWindows = NO;
    config.streamName = @"Nagi Window Mirror";
    SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:self];
    NSError *error = nil;
    if (![stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:dispatch_get_main_queue()
                           error:&error]) {
        [self finish:error.localizedDescription ?: @"Could not attach window capture."];
        return;
    }
    _stream = stream;
    _video = [AVSampleBufferDisplayLayer layer];
    _video.videoGravity = AVLayerVideoGravityResize;
    [_viewport addSublayer:_video];
    [stream startCaptureWithCompletionHandler:^(NSError *failure) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_stream != stream) {
                if (!failure) [stream stopCaptureWithCompletionHandler:nil];
            } else if (failure) [self finish:failure.localizedDescription];
        });
    }];
}

- (void)userDidStopStream:(SCStream *)stream {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (stream == self->_stream) [self stop:nil];
    });
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (stream == self->_stream) [self finish:error.localizedDescription ?: @"Sharing ended."];
    });
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    if (stream != _stream || type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sample)) return;
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    NSMutableDictionary *info = attachments.firstObject;
    NSNumber *status = info[SCStreamFrameInfoStatus];
    if (!status || status.intValue == SCFrameStatusIdle) return;
    if (status.intValue == SCFrameStatusStopped) {
        [self finish:@"Sharing ended."];
        return;
    }
    if (status.intValue == SCFrameStatusSuspended || status.intValue == SCFrameStatusBlank) {
        if (_port) [self endInput:viewing];
        _video.hidden = YES;
        _status.stringValue = @"Paused. Restore the original window.";
        return;
    }
    CVImageBufferRef image = CMSampleBufferGetImageBuffer(sample);
    if (!image) return;
    AVSampleBufferVideoRenderer *renderer = _video.sampleBufferRenderer;
    if (renderer.status == AVQueuedSampleBufferRenderingStatusFailed) [renderer flush];
    if (!renderer.readyForMoreMediaData) return;
    CGSize size = CGSizeMake(CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image));
    CGRect pixels = {CGPointZero, size}, rect = pixels;
    NSDictionary *content = info[SCStreamFrameInfoContentRect];
    CGFloat scale = [info[SCStreamFrameInfoScaleFactor] doubleValue];
    CGRect points;
    if (scale > 0 && [content isKindOfClass:NSDictionary.class] &&
        CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)content, &points))
        rect = CGRectIntersection(pixels, CGRectApplyAffineTransform(points, CGAffineTransformMakeScale(scale, scale)));
    if (CGRectIsEmpty(rect)) return;
    if (!CGRectEqualToRect(_content, rect) || !CGSizeEqualToSize(_image, size)) {
        _content = rect;
        _image = size;
        self.needsLayout = YES;
    }
    if (_video.hidden) {
        _video.hidden = NO;
        _status.stringValue = viewing;
    }
    // Keep the IOSurface-backed sample in AVFoundation, off the RPC and image-codec paths.
    info[(__bridge NSString *)kCMSampleAttachmentKey_DisplayImmediately] = @YES;
    [renderer enqueueSampleBuffer:sample];
}
@end

void layoutMirror(NSView *editor, NSRect surface) {
    host = editor;
    grid = surface;
    [mirror layoutPage];
}

void openMirror(int token, MirrorActivate activate) {
    dispatch_async(dispatch_get_main_queue(), ^{
        mirror = [[NagiMirror alloc] initWithFrame:NSZeroRect];
        mirror.token = token;
        mirror.activate = activate;
    });
}

void placeMirror(int token, int left, int top, int width, int height, int attached) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (mirror.token != token) return;
        if (!attached) [mirror stop:nil];
        mirror.cells = NSMakeRect(left, top, width, height);
        [mirror layoutPage];
    });
}

void shutdownMirror(void) {
    [mirror stop:nil];
    [mirror removeFromSuperview];
    mirror = nil;
}

void closeMirror(int token) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (mirror.token == token) shutdownMirror();
    });
}
