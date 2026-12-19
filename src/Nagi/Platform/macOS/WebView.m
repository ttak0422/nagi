#import <WebKit/WebKit.h>
#import "WebView.h"
#import "Rendering/Canvas.h"

typedef void (*Activate)(int);
@interface WebPage : WKWebView <WKNavigationDelegate>
@property int buffer;
@property Activate activate;
@property NSRect cells;
@property NSURL *initialURL;
@property NSURL *localFile;
@property NSURLRequest *failedRequest;
@end

static NSMutableDictionary<NSNumber *, WebPage *> *pages;
static __weak NSView *host;
static NSRect grid;
static unsigned historyButtons;

// Keep a stable profile across web buffers and launches, including CLI launches.
static WKWebsiteDataStore *webProfile(void) {
    static WKWebsiteDataStore *profile;
    if (!profile) {
        if (@available(macOS 14.0, *)) {
            NSUUID *identifier = [[NSUUID alloc] initWithUUIDString:@"F6A52909-E9BC-47ED-95C8-E2E0759B13B2"];
            profile = [WKWebsiteDataStore dataStoreForIdentifier:identifier];
        } else profile = WKWebsiteDataStore.defaultDataStore;
    }
    return profile;
}

@implementation WebPage
- (void)layoutPage {
    if (NSIsEmptyRect(self.cells)) {
        NSResponder *responder = host.window.firstResponder;
        if ([responder isKindOfClass:NSView.class] && [(NSView *)responder isDescendantOf:self])
            [host.window makeFirstResponder:host];
        [self removeFromSuperview];
        return;
    }
    NSRect cells = self.cells;
    self.frame = NSMakeRect(NSMinX(grid) + NSMinX(cells)*CellW, NSMaxY(grid) - NSMaxY(cells)*CellH,
                            cells.size.width*CellW, cells.size.height*CellH);
    if (!self.superview) [host addSubview:self];
    // Only start a load once the editor has successfully opened the split.
    NSURL *url = self.initialURL;
    if (url) {
        self.initialURL = nil;
        if (url.isFileURL) {
            self.localFile = url;
            [self loadFileURL:url allowingReadAccessToURL:url];
        } else [self loadRequest:[NSURLRequest requestWithURL:url]];
    }
}

- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
 decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
    NSURL *url = action.request.URL;
    NSString *scheme = url.scheme.lowercaseString;
    BOOL allowed = [scheme isEqual:@"https"] || [scheme isEqual:@"http"] ||
        [url.absoluteString isEqual:@"about:blank"] ||
        (url.isFileURL && [url.path isEqual:self.localFile.path]);
    decision(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) return;
    NSURL *url = error.userInfo[NSURLErrorFailingURLErrorKey];
    self.failedRequest = url ? [NSURLRequest requestWithURL:url] : nil;
    [view loadHTMLString:@"<meta name=viewport content='width=device-width'><style>html{color-scheme:light dark}body{font:16px system-ui;margin:3em}</style><h2>Page unavailable</h2>" baseURL:nil];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    if (![view.URL.absoluteString isEqual:@"about:blank"]) self.failedRequest = nil;
}
@end

void layoutWebViews(NSView *editor, NSRect surface) {
    host = editor;
    grid = surface;
    for (WebPage *page in pages.objectEnumerator) [page layoutPage];
}

static WebPage *pageFor(NSResponder *responder) {
    for (NSResponder *view = responder; view; view = view.nextResponder)
        if ([view isKindOfClass:WebPage.class]) return (WebPage *)view;
    return nil;
}

BOOL handleWebEvent(NSWindow *window, NSEvent *event) {
    if (!pages.count && !historyButtons) return NO;
    // Own the whole press even if the pointer leaves the split before release.
    if (event.type == NSEventTypeOtherMouseDown || event.type == NSEventTypeOtherMouseDragged ||
        event.type == NSEventTypeOtherMouseUp) {
        NSInteger button = event.buttonNumber;
        if (button != 3 && button != 4) return NO;
        unsigned bit = 1u << button;
        if (event.type == NSEventTypeOtherMouseDown) {
            WebPage *page = pageFor([host hitTest:event.locationInWindow]);
            historyButtons &= ~bit;
            if (!page) return NO;
            historyButtons |= bit;
            if (button == 3 && page.canGoBack) [page goBack];
            if (button == 4 && page.canGoForward) [page goForward];
        } else {
            if (!(historyButtons & bit)) return NO;
            if (event.type == NSEventTypeOtherMouseUp) historyButtons &= ~bit;
        }
        return YES;
    }
    if (event.type == NSEventTypeLeftMouseDown) {
        WebPage *page = pageFor([host hitTest:event.locationInWindow]);
        if (page) page.activate(page.buffer);
        else if (pageFor(window.firstResponder)) [window makeFirstResponder:host];
    } else if (event.type == NSEventTypeKeyDown && pageFor(window.firstResponder)) {
        if (event.keyCode == 53) {
            [window makeFirstResponder:host];
            return YES;
        }
        if ((event.modifierFlags & NSEventModifierFlagControl) &&
            [event.charactersIgnoringModifiers.lowercaseString isEqual:@"w"]) {
            [window makeFirstResponder:host];
            [host keyDown:event];
            return YES;
        }
    }
    return NO;
}

int openWeb(int buffer, const char *source, int persistent, Activate activate) {
    NSURL *url = [[NSURL alloc] initWithString:[[NSString alloc] initWithUTF8String:source]];
    if (!url) return 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!pages) pages = [NSMutableDictionary new];
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = persistent ? webProfile() : WKWebsiteDataStore.nonPersistentDataStore;
        WebPage *page = [[WebPage alloc] initWithFrame:NSZeroRect configuration:config];
        page.buffer = buffer;
        page.activate = activate;
        page.navigationDelegate = page;
        page.allowsBackForwardNavigationGestures = YES;
        page.initialURL = url;
        pages[@(buffer)] = page;
    });
    return 1;
}

void placeWeb(int buffer, int left, int top, int width, int height) {
    dispatch_async(dispatch_get_main_queue(), ^{
        WebPage *page = pages[@(buffer)];
        page.cells = NSMakeRect(left, top, width, height);
        [page layoutPage];
    });
}

void closeWeb(int buffer) {
    dispatch_async(dispatch_get_main_queue(), ^{
        WebPage *page = pages[@(buffer)];
        page.cells = NSZeroRect;
        [page layoutPage];
        [page stopLoading];
        [pages removeObjectForKey:@(buffer)];
    });
}

void reloadWeb(int buffer) {
    dispatch_async(dispatch_get_main_queue(), ^{
        WebPage *page = pages[@(buffer)];
        NSURLRequest *request = page.failedRequest;
        page.failedRequest = nil;
        if (request) [page loadRequest:request];
        else [page reload];
    });
}
