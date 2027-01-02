#import "InlineHtml.h"
#import <WebKit/WebKit.h>
#import "Rendering/Canvas.h"

// In root grid cells, with a top-left origin. Keep the full page stationary
// inside a clip view when the first visible cell is partway down a preview.
typedef struct {
    int token;
    double x, y, width, height, clipTop, clipBottom;
} HtmlPlacement;

static __weak NSView *host;
static NSRect grid;

NSString *withInlineRanges(NSString *script) {
    static const unsigned char bindings[] = {
#embed "InlineRanges.js"
    };
    NSString *prefix = [[NSString alloc] initWithBytes:bindings length:sizeof(bindings) encoding:NSUTF8StringEncoding];
    return [prefix stringByAppendingString:script];
}

@interface NagiInlinePage : WKWebView
@end
@implementation NagiInlinePage
@end

static NagiInlinePage *pageFor(NSResponder *responder) {
    for (NSResponder *view = responder; view; view = view.nextResponder)
        if ([view isKindOfClass:NagiInlinePage.class]) return (NagiInlinePage *)view;
    return nil;
}

@interface InlineDocument : NSObject <WKNavigationDelegate>
@property(copy) NSString *markup;
@property NSSize size;
@property CGFloat width, snapshotWidth;
@property HtmlPlacement cells;
@property NSView *clip;
@property NagiInlinePage *page;
@property BOOL failed, started;
@end

@implementation InlineDocument
- (void)hide {
    if (!_clip.superview) return;
    if (pageFor(host.window.firstResponder) == _page) [host.window makeFirstResponder:host];
    [_clip removeFromSuperview];
}

- (void)detach {
    if (!_page) return;
    [self hide];
    _page.navigationDelegate = nil;
    [_page stopLoading];
    _clip = nil;
    _page = nil;
}

- (void)show {
    HtmlPlacement p = _cells;
    CGFloat limit = _snapshotWidth > 0 ? _snapshotWidth : _size.width;
    CGFloat width = MIN(p.width * CellW, _width > 0 ? _width : limit);
    // Host snapshots are aspect-fitted by drawPreview. Match both axes so
    // the controls stay over the same pixels when the live view appears.
    if (_snapshotWidth) width = MIN(width, p.height * CellH * _size.width / _size.height);
    CGFloat zoom = width / _size.width;
    CGFloat height = MIN(p.height * CellH, ceil(_size.height * zoom));
    CGFloat top = NSMaxY(grid) - p.y * CellH - (p.height * CellH - height) / 2;
    NSRect rect = NSMakeRect(NSMinX(grid) + p.x * CellW, top - height, width, height);
    NSRect visible = NSIntersectionRect(grid, NSMakeRect(NSMinX(grid), NSMaxY(grid) - p.clipBottom * CellH,
        grid.size.width, (p.clipBottom - p.clipTop) * CellH));
    visible = NSIntersectionRect(rect, visible);
    if (NSIsEmptyRect(visible)) { [self hide]; return; }
    if (!_clip) {
        _clip = [[NSView alloc] initWithFrame:visible];
        _clip.wantsLayer = YES;
        _clip.layer.masksToBounds = YES;
        _clip.hidden = YES;
    }
    _clip.frame = visible;
    if (!_clip.superview) [host addSubview:_clip positioned:NSWindowBelow relativeTo:nil];
    NSRect frame = NSOffsetRect(rect, -NSMinX(visible), -NSMinY(visible));
    if (!_page) {
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        config.defaultWebpagePreferences.allowsContentJavaScript = NO;
        _page = [[NagiInlinePage alloc] initWithFrame:frame configuration:config];
        _page.navigationDelegate = self;
        _page.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        [_clip addSubview:_page];
        _started = NO;
        NSString *shell = @"<!doctype html><meta charset=utf-8>"
            "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; "
            "base-uri 'none'; form-action 'none'\"><body></body>";
        [_page loadHTMLString:shell baseURL:nil];
    }
    _page.frame = frame;
    if (_page.pageZoom != zoom) _page.pageZoom = zoom;
}

- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
 decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
    BOOL allowed = view == _page && !_started && action.navigationType == WKNavigationTypeOther &&
        action.targetFrame.isMainFrame && [action.request.URL.absoluteString isEqual:@"about:blank"];
    if (allowed) _started = YES;
    decision(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    if (view != _page) return;
    static const unsigned char script[] = {
#embed "InlineHtml.js"
    };
    static NSString *setup;
    if (!setup) setup = withInlineRanges([[NSString alloc] initWithBytes:script length:sizeof(script) encoding:NSUTF8StringEncoding]);
    [view callAsyncJavaScript:setup arguments:@{@"markup":_markup, @"figure":@(_snapshotWidth > 0)}
        inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id result, NSError *error) {
        if (view != self.page) return;
        if (error || ![result boolValue]) { [self fail:view]; return; }
        self.clip.hidden = NO;
    }];
}

// Leave the original grid snapshot visible after a failed load or process exit.
- (void)fail:(WKWebView *)view {
    if (view != _page) return;
    _failed = YES;
    [self detach];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view { [self fail:view]; }
- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self fail:view];
}
- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self fail:view];
}
@end

static NSMutableDictionary<NSNumber *, InlineDocument *> *documents;
static NSData *positions;

static void updatePages(void) {
    if (!documents.count) return;
    for (InlineDocument *doc in documents.objectEnumerator) doc.cells = (HtmlPlacement){0};
    // Limit the number of WebKit processes even in a transcript full of
    // tiny snippets. Other previews retain their ordinary grid image.
    const HtmlPlacement *items = positions.bytes;
    NSUInteger count = positions.length / sizeof(HtmlPlacement);
    int remaining = 4;
    for (NSUInteger i = 0; i < count && remaining; i++) {
        InlineDocument *doc = documents[@(items[i].token)];
        if (!doc || doc.failed) continue;
        doc.cells = items[i];
        remaining--;
    }
    // A float or a smooth scroll only interrupts the grid briefly. Reuse
    // the page and its scroll position unless another preview needs its slot.
    for (InlineDocument *doc in documents.objectEnumerator) {
        if (doc.cells.token || !doc.page) continue;
        if (remaining > 0) { [doc hide]; remaining--; }
        else [doc detach];
    }
    for (InlineDocument *doc in documents.objectEnumerator)
        if (doc.cells.token) [doc show];
}

void layoutInlineHtml(NSView *editor, NSRect surface) {
    host = editor;
    grid = surface;
    updatePages();
}

// The reader owns the grid and reuses its placement buffer after this call.
void placeInlineHtml(const HtmlPlacement *items, int count) {
    NSData *copy = [[NSData alloc] initWithBytes:items length:sizeof(*items) * count];
    dispatch_async(dispatch_get_main_queue(), ^{
        positions = copy;
        updatePages();
    });
}

void registerInlineHtml(int token, NSString *markup, NSSize size, int background) {
    if (!documents) documents = [NSMutableDictionary new];
    InlineDocument *doc = [InlineDocument new];
    doc.size = size;
    doc.markup = [NSString stringWithFormat:@"<style>body{margin:0;background:#%06x}</style><body>%@</body>",
        background & 0xffffff, markup];
    documents[@(token)] = doc;
}

void registerInlineFigure(int token, NSString *html, NSSize bitmap, CGFloat maxWidth, int layoutWidth) {
    if (!documents) documents = [NSMutableDictionary new];
    if (documents[@(token)] || maxWidth <= 0) return;
    InlineDocument *doc = [InlineDocument new];
    doc.size = NSMakeSize(layoutWidth, layoutWidth * bitmap.height / bitmap.width);
    doc.snapshotWidth = maxWidth;
    doc.markup = html;
    documents[@(token)] = doc;
    // Nothing in the grid changes when an existing image gains a page.
    updatePages();
}

void resizeInlineHtml(int token, double width) {
    InlineDocument *doc = documents[@(token)];
    doc.width = width;
    if (doc.page) [doc show];
}

void releaseInlineHtml(int token) {
    [documents[@(token)] detach];
    [documents removeObjectForKey:@(token)];
}

BOOL handleInlineHtmlEvent(NSWindow *window, NSEvent *event) {
    if (!documents.count) return NO;
    NagiInlinePage *focused = pageFor(window.firstResponder);
    if (event.type == NSEventTypeScrollWheel || event.type == NSEventTypeLeftMouseDown) {
        NagiInlinePage *target = pageFor([host hitTest:event.locationInWindow]);
        if (event.type == NSEventTypeScrollWheel) {
            // A pointer crossing the page must not steal a chat scroll.
            if (target && focused != target) { [host scrollWheel:event]; return YES; }
        } else if (focused != target) {
            [window makeFirstResponder:target ?: host];
        }
    } else if (focused && event.type == NSEventTypeKeyDown) {
        NSString *key = event.charactersIgnoringModifiers.lowercaseString;
        BOOL split = (event.modifierFlags & NSEventModifierFlagControl) && [key isEqual:@"w"];
        if (event.keyCode == 53 || split) {
            [window makeFirstResponder:host];
            if (split) [host keyDown:event];
            return YES;
        }
        if (event.modifierFlags & NSEventModifierFlagCommand) {
            if ([key isEqual:@"c"]) return [NSApp sendAction:@selector(copy:) to:focused from:window];
            if ([key isEqual:@"a"]) return [NSApp sendAction:@selector(selectAll:) to:focused from:window];
        }
    }
    return NO;
}
