#import <WebKit/WebKit.h>
#import "PreviewSequence.h"
#import <QuartzCore/QuartzCore.h>
#import "Rendering/Canvas.h"
#import "Platform/macOS/PreviewZoom.h"

// One offscreen page, created lazily. Only immutable snapshots cross from
// AppKit to the RPC reader. The Lua side serializes and cancels requests.
typedef void (*Completion)(int, int, int);
static WKWebView *page;
static NSMutableDictionary<NSNumber *, id> *images;
static int active, previewType, requestedWidth;
static NSMutableDictionary<NSNumber *, NSNumber *> *imageWidths;
static NSMutableDictionary<NSNumber *, NSNumber *> *zoomWidths;
static void storeImage(int token, id image, CGFloat width) {
    @synchronized (images) {
        images[@(token)] = image;
        if (width > 0) imageWidths[@(token)] = @(width);
    }
}
// SVG slots are reusable. Ignore late completions from a previous occupant.
static uint64_t generation;
static __weak WKWebView *mathPage;
static Completion complete;

static NSUInteger sequenceBytes;
static NSArray *cacheKey;
static NSCache *snapshots;

// Only live diagrams and math retain their bounded source and theme. A zoom
// shares the sandboxed page, but never replaces an inline snapshot or its size.
static NSMutableDictionary<NSNumber *, NSArray *> *vectors;
static int pendingZoom;
static dispatch_block_t pendingPreview;
static void pumpZoom(void);

static void finish(int token, NSImage *snapshot) {
    if (token != active) return;
    active = 0;
    CGImageRef image = [snapshot CGImageForProposedRect:NULL context:nil hints:nil];
    if (image && complete) {
        if (previewType <= 2) vectors[@(token)] = cacheKey;
        CGFloat width = snapshot.size.width;
        storeImage(token, (__bridge id)image, previewType == 3 ? MIN(width, requestedWidth) : 0);
        if (cacheKey) [snapshots setObject:snapshot forKey:cacheKey
            cost:CGImageGetBytesPerRow(image)*CGImageGetHeight(image)];
    }
    cacheKey = nil;
    if (!images.count) page = nil;
    if (complete) complete(token, image ? (int)snapshot.size.width : 0, image ? (int)snapshot.size.height : 0);
    else if (image && vectors[@(token)]) sharpenPreviewZoom(token,image);
    if (pendingPreview) {
        dispatch_block_t next = pendingPreview;
        pendingPreview = nil;
        next();
    } else pumpZoom();
}

static NSString *renderScript;
static NSArray<NSString *> *darkStyles, *lightStyles;

void configureMermaid(const char *script, const char *defaults, const char *common,
                      const char *dark, const char *light) {
    renderScript = @(script);
    darkStyles = @[@(defaults), @(common), @(dark)];
    lightStyles = @[@(defaults), @(common), @(light)];
}

static void render(int token, NSString *source, BOOL dark, int background) {
    if (active != token) return;
    uint64_t request = generation;
    if ((previewType == 1 || previewType == 2) && mathPage != page) {
        NSString *path = NSProcessInfo.processInfo.environment[@"NAGI_MATHJAX_JS"];
        NSString *script = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
        if (!script) { finish(token,nil); return; }
        NSString *config = @"window.MathJax={startup:{typeset:false},svg:{fontCache:'none'},"
            "tex:{packages:['base','ams','newcommand','noundefined'],maxMacros:500,maxBuffer:8192}};";
        [page evaluateJavaScript:[config stringByAppendingString:script] completionHandler:^(id result,NSError *error) {
            if (active != token || request != generation) return;
            if (error) { finish(token,nil); return; }
            mathPage = page;
            render(token,source,dark,background);
        }];
        return;
    }
    NSString *bg = [NSString stringWithFormat:@"#%06x", background & 0xffffff];
    NSDictionary *arguments = @{
        @"kind": @(previewType), @"source": source, @"dark": @(dark), @"bg": bg, @"density": @(Scale),
        @"styles": dark ? darkStyles : lightStyles, @"zoom": @(!complete),
    };
    [page callAsyncJavaScript:renderScript arguments:arguments
        inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id result, NSError *error) {
        if (token != active || request != generation) return;
        if (!complete && token != zoomedPreview()) { finish(token,nil); return; }
        NSArray *natural = previewType == 3 && [result isKindOfClass:NSArray.class] ? result : nil;
        if (natural.count == 3) result = natural[0];
        if (error || ![result isKindOfClass:NSString.class]) { finish(token,nil); return; }
        NSData *png = [[NSData alloc] initWithBase64EncodedString:result options:0];
        NSImage *image = png ? [[NSImage alloc] initWithData:png] : nil;
        image.size = natural ? NSMakeSize([natural[1] doubleValue], [natural[2] doubleValue])
                             : NSMakeSize(image.size.width/Scale, image.size.height/Scale);
        finish(token,image);
    }];
}

@interface DiagramPage : NSObject <WKNavigationDelegate>
@property(nonatomic,copy) NSString *source;
@property(nonatomic) BOOL dark;
@property(nonatomic) int background;
@end
@implementation DiagramPage
- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    if (view == page && active && self.source) {
        render(active,self.source,self.dark,self.background);
        self.source = nil;
    }
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    if (view != page) return;
    page = nil;
    if (active) finish(active,nil);
}
@end

// A NULL completion requests a sharper copy for the overlay.
static void startPreview(int token, int type, NSString *source, int dark, int background, Completion callback) {
    static DiagramPage *delegate;
    uint64_t request = ++generation;
    active = token;
    previewType = type;
    complete = callback;
    if (!snapshots) {
        snapshots = [NSCache new];
        snapshots.countLimit = 32;
        snapshots.totalCostLimit = 32*1024*1024;
    }
    cacheKey = callback && source.length <= 131072 ? @[@(type),source,@(dark),@(background)] : nil;
    NSImage *cached = cacheKey ? [snapshots objectForKey:cacheKey] : nil;
    if (cached) { finish(token,cached); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
        if (active != token || request != generation) return;
        page = nil;
        finish(token,nil);
    });
    if (page) { render(token,source,dark,background); return; }
    NSString *path = NSProcessInfo.processInfo.environment[@"NAGI_PELE_JS"];
    NSString *bundle = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
    if (!bundle) bundle = @"";
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:bundle
        injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES]];
    page = [[WKWebView alloc] initWithFrame:NSMakeRect(0,0,800,640) configuration:config];
    page.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    delegate = [DiagramPage new];
    delegate.source = source;
    delegate.dark = dark;
    delegate.background = background;
    page.navigationDelegate = delegate;
    [page loadHTMLString:@"<!doctype html><meta http-equiv=\"Content-Security-Policy\" "
        "content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'\"><body></body>"
        baseURL:nil];
}

static void pumpZoom(void) {
    if (active || !pendingZoom) return;
    int token = pendingZoom;
    pendingZoom = 0;
    NSArray *key = vectors[@(token)];
    if (key && token == zoomedPreview())
        startPreview(token,[key[0] intValue],key[1],[key[2] intValue],[key[3] intValue],NULL);
}

void zoomPreview(int token) {
    dispatch_async(dispatch_get_main_queue(), ^{
        id snapshot = images[@(token)];
        if (!snapshot || !showPreviewZoom(token,snapshot)) return;
        pendingZoom = token == active ? 0 : token;
        pumpZoom();
    });
}

// Apply fractional point widths synchronously on the RPC reader, before its
// next frame. Keep the document's original image width intact for reset.
int setPreviewWidth(int token, double width) {
    @synchronized (images) {
        NSNumber *key = @(token);
        if (!images[key] || [zoomWidths[key] doubleValue] == width) return 0;
        if (width > 0) zoomWidths[key] = @(width);
        else [zoomWidths removeObjectForKey:key];
        return 1;
    }
}

void renderPreview(int token, int type, const char *text, int dark, int background, int limit, Completion callback) {
    NSString *source = [NSString stringWithUTF8String:text];
    PreviewSequence *sequence = nil;
    if (type == 3) {
        @autoreleasepool { sequence = [PreviewSequence decode:source]; }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if ((active && complete) || pendingPreview || !source || token <= 0 || (type != 3 && source.length > 32768)) {
            callback(token,0,0);
            return;
        }
        if (!images) {
            images = [NSMutableDictionary new];
            vectors = [NSMutableDictionary new];
            imageWidths = [NSMutableDictionary new];
            zoomWidths = [NSMutableDictionary new];
        }
        requestedWidth = limit > 0 ? limit : INT_MAX;
        if (images.count >= 64) { callback(token,0,0); return; }
        if (sequence && sequenceBytes + sequence.bytes <= 96*1024*1024) {
            sequence.start = CACurrentMediaTime();
            sequenceBytes += sequence.bytes;

            CGImageRef first = (__bridge CGImageRef)sequence.frames.firstObject;
            storeImage(token, sequence, MIN((CGFloat)CGImageGetWidth(first), requestedWidth));
            callback(token,(int)CGImageGetWidth(first),(int)CGImageGetHeight(first));
            return;
        }
        // Lua serializes inline requests. At most one can arrive during a zoom.
        if (active) pendingPreview = ^{ startPreview(token,type,source,dark,background,callback); };
        else startPreview(token,type,source,dark,background,callback);
    });
}

void releasePreview(int token) {
    dispatch_async(dispatch_get_main_queue(), ^{
        closePreviewZoom(token);
        [vectors removeObjectForKey:@(token)];
        @synchronized (images) {
            id entry = images[@(token)];
            if ([entry isKindOfClass:PreviewSequence.class]) sequenceBytes -= ((PreviewSequence *)entry).bytes;
            [images removeObjectForKey:@(token)];
            [imageWidths removeObjectForKey:@(token)];
            [zoomWidths removeObjectForKey:@(token)];
        }
        if (!images.count && !active) page = nil;
    });
}

// A row of the overlay carries an ASCII token, slice number and slice count.
void drawPreview(CGContextRef ctx, CGRect box, const unichar *text, int length, BOOL selected, int slot, double now, int *delay) {
    int fields[3] = {slot ? 100000000 + slot : 0}, field = 0;
    for (int i=0; i<length; i++) {
        if (text[i] == ':' && field < 2) { field++; continue; }
        if (text[i] < '0' || text[i] > '9' || fields[field] > 10000000) return;
        fields[field] = fields[field]*10 + text[i]-'0';
    }
    // Single-row inline content only needs the token, preserving tight spacing.
    if (field == 0) fields[2] = 1;
    else if (field != 2 || fields[1] >= fields[2] || fields[2] > 65535) return;
    id snapshot;
    CGFloat maxWidth;
    @synchronized (images) {
        NSNumber *key = @(fields[0]);
        snapshot = images[key];
        maxWidth = [(zoomWidths[key] ?: imageWidths[key]) doubleValue];
    }
    if (!snapshot) return;
    if ([snapshot isKindOfClass:PreviewSequence.class])
        snapshot = [(PreviewSequence *)snapshot frameAt:now delay:delay];
    CGImageRef image = (__bridge CGImageRef)snapshot;
    CGFloat height = fields[2]*CellH;
    CGFloat scale = MIN(box.size.width/CGImageGetWidth(image),height/CGImageGetHeight(image));
    if (maxWidth > 0) {
        CGFloat zoom = CGContextGetCTM(ctx).a / Scale;
        scale = MIN(scale, maxWidth / (zoom * CGImageGetWidth(image)));
    }
    CGFloat w = CGImageGetWidth(image)*scale, h = CGImageGetHeight(image)*scale;
    CGFloat top = CGRectGetMaxY(box) + fields[1]*CellH;
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx,pixelAlignedRow(ctx,box));
    CGContextDrawImage(ctx,CGRectMake(box.origin.x,top-(height+h)/2,w,h),image);
    if (selected) {
        CGContextSetRGBFillColor(ctx,0.35,0.68,1,1);
        CGContextFillRect(ctx,CGRectMake(box.origin.x,box.origin.y,2,CellH));
    }
    CGContextRestoreGState(ctx);
}
