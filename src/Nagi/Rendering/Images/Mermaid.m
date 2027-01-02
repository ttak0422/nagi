#import <WebKit/WebKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import "PreviewSequence.h"
#import <QuartzCore/QuartzCore.h>
#import "Rendering/Canvas.h"
#import "Platform/macOS/PreviewZoom.h"
#import "Platform/macOS/InlineHtml.h"

// One offscreen page, created lazily. Only immutable snapshots cross from
// AppKit to the RPC reader. The Lua side serializes and cancels requests.
typedef void (*Completion)(int token, double width, double height, double labelSize);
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

// Keep layout measurements with the bitmap, independent of its pixel density.
@interface PreviewSnapshot : NSObject
@property(nonatomic,strong) id bitmap;
@property(nonatomic) NSSize size;
@property(nonatomic) double labelSize;
@property(nonatomic,copy) NSString *markup;
@end
@implementation PreviewSnapshot
+ (instancetype)decode:(id)result type:(int)type measure:(BOOL)measure {
    // Images and HTML supply their natural dimensions. Measured diagrams also
    // supply the label size in the same coordinate system as those dimensions.
    NSArray *natural = [result isKindOfClass:NSArray.class] ? result : nil;
    if (natural) {
        if (type == 5) {
            if (natural.count != 4 || ![natural[3] isKindOfClass:NSString.class]) return nil;
        } else if (!((measure && natural.count == 4) || (type == 3 && natural.count == 3))) return nil;
        for (NSUInteger i = 1; i < (measure ? 4 : 3); i++) {
            NSNumber *value = natural[i];
            if (![value isKindOfClass:NSNumber.class] || !isfinite(value.doubleValue) || value.doubleValue <= 0)
                return nil;
        }
        result = natural[0];
    }
    if (![result isKindOfClass:NSString.class]) return nil;
    NSData *png = [[NSData alloc] initWithBase64EncodedString:result options:0];
    CGImageSourceRef source = png ? CGImageSourceCreateWithData((__bridge CFDataRef)png,NULL) : NULL;
    if (!source) return nil;
    CGImageRef bitmap = CGImageSourceCreateImageAtIndex(source,0,(__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES
    });
    CFRelease(source);
    if (!bitmap) return nil;
    PreviewSnapshot *snapshot = [self new];
    snapshot.size = natural ? NSMakeSize([natural[1] doubleValue], [natural[2] doubleValue])
                            : NSMakeSize(CGImageGetWidth(bitmap)/Scale, CGImageGetHeight(bitmap)/Scale);
    snapshot.bitmap = CFBridgingRelease(bitmap);
    if (type == 5) snapshot.markup = natural[3];
    if (measure && natural) snapshot.labelSize = [natural[3] doubleValue];
    return snapshot;
}
@end

static NSUInteger sequenceBytes;
static NSArray *cacheKey;
static NSCache<NSArray *, PreviewSnapshot *> *snapshots;

// Diagrams, math and HTML retain their bounded source and theme. A zoom
// shares the sandboxed page, but never replaces an inline snapshot or its size.
static NSMutableDictionary<NSNumber *, NSArray *> *vectors;
static int pendingZoom;
static dispatch_block_t pendingPreview;
static void pumpZoom(void);

// Keep the sandbox warm across a short visit to a text-only buffer. A newer
// idle period supersedes the old timer, including after a cache-only visit.
static void retirePageWhenIdle(void) {
    static uint64_t idle;
    if (!page || active || images.count) return;
    uint64_t ticket = ++idle;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (idle == ticket && !active && !images.count) page = nil;
    });
}

static NSArray *vectorKey(int type, NSString *source, int dark, int background) {
    return @[@(type),source,@(dark),@(background)];
}

// Called off both the UI and RPC threads. NSCache can be read concurrently.
// Install a hit on AppKit in the same order as releases and zoom requests.
int reusePreview(int token, int type, const char *text, int dark, int background,
                 double *width, double *height, double *labelSize) {
    @autoreleasepool {
        NSArray *key = vectorKey(type, @(text), dark, background);
        PreviewSnapshot *snapshot = [snapshots objectForKey:key];
        if (!snapshot) return 0;
        __block BOOL installed = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            if (images.count >= 64 || images[@(token)]) return;
            vectors[@(token)] = key;
            storeImage(token, snapshot.bitmap, 0);
            installed = YES;
        });
        *width = snapshot.size.width;
        *height = snapshot.size.height;
        *labelSize = snapshot.labelSize;
        return installed;
    }
}

static void finish(int token, PreviewSnapshot *snapshot) {
    if (token != active) return;
    active = 0;
    CGImageRef image = (__bridge CGImageRef)snapshot.bitmap;
    NSSize size = snapshot ? snapshot.size : NSZeroSize;
    if (image && complete) {
        if (previewType <= 2 || previewType == 5) vectors[@(token)] = cacheKey;
        CGFloat width = previewType == 3 ? MIN(size.width, requestedWidth) : previewType == 5 ? size.width : 0;
        storeImage(token, (__bridge id)image, width);
        if (snapshot.markup) registerInlineHtml(token, snapshot.markup, size, [cacheKey[3] intValue]);
        if (cacheKey) [snapshots setObject:snapshot forKey:cacheKey
            cost:CGImageGetBytesPerRow(image)*CGImageGetHeight(image) + snapshot.markup.length * sizeof(unichar)];
    }
    cacheKey = nil;
    retirePageWhenIdle();
    if (complete) complete(token, size.width, size.height, snapshot.labelSize);
    else if (image && vectors[@(token)]) sharpenPreviewZoom(token,image);
    if (pendingPreview) {
        dispatch_block_t next = pendingPreview;
        pendingPreview = nil;
        next();
    } else pumpZoom();
}

static NSString *renderScript;
static NSArray<NSString *> *darkStyles, *lightStyles;
static BOOL optimizeDiagramSize;

void configureMermaid(const char *script, const char *defaults, const char *common,
                      const char *dark, const char *light, int optimizeSize) {
    renderScript = withInlineRanges(@(script));
    optimizeDiagramSize = optimizeSize != 0;
    snapshots = [NSCache new];
    snapshots.countLimit = 128;
    snapshots.totalCostLimit = 128*1024*1024;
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
    BOOL measure = optimizeDiagramSize && previewType == 0 && complete != NULL;
    NSDictionary *arguments = @{
        @"kind": @(previewType), @"source": source, @"dark": @(dark), @"bg": bg, @"density": @(Scale),
        @"styles": dark ? darkStyles : lightStyles, @"zoom": @(!complete),
        @"optimizeSize": @(measure), @"htmlWidth": previewType == 5 ? cacheKey[4] : @0,
    };
    [page callAsyncJavaScript:renderScript arguments:arguments
        inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id result, NSError *error) {
        if (token != active || request != generation) return;
        if (!complete && token != zoomedPreview()) { finish(token,nil); return; }
        if (error) { finish(token,nil); return; }
        int type = previewType;
        // Decode the PNG once off the main thread, before the first paint.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
            PreviewSnapshot *snapshot = [PreviewSnapshot decode:result type:type measure:measure];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (request == generation) finish(token,snapshot);
            });
        });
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
static void startPreview(int token, int type, NSString *source, int dark, int background, Completion callback, NSArray *key) {
    static DiagramPage *delegate;
    uint64_t request = ++generation;
    active = token;
    previewType = type;
    complete = callback;
    cacheKey = key;
    PreviewSnapshot *cached = callback && cacheKey ? [snapshots objectForKey:cacheKey] : nil;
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
        startPreview(token,[key[0] intValue],key[1],[key[2] intValue],[key[3] intValue],NULL,key);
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
        dispatch_async(dispatch_get_main_queue(), ^{ resizeInlineHtml(token, width); });
        return 1;
    }
}

void renderPreview(int token, int type, const char *text, int dark, int background, int limit, Completion callback) {
    NSString *source = [NSString stringWithUTF8String:text];
    PreviewSequence *sequence = nil;
    NSArray *key = nil;
    if (type == 3) {
        @autoreleasepool { sequence = [PreviewSequence decode:source]; }
        // Image data URLs can be several MiB. Key by content without keeping
        // their base64 payload alive or trusting a path that may have changed.
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(text,(CC_LONG)strlen(text),digest);
        key = @[@(type),[NSData dataWithBytes:digest length:sizeof(digest)]];
    } else if (source && source.length <= 32768) {
        key = vectorKey(type,source,dark,background);
        // Wrapping changes both the bitmap and its aspect ratio. Keep the
        // layout width in the cache key and reuse it when sharpening a zoom.
        if (type == 5) key = [key arrayByAddingObject:@(limit > 0 ? MAX(64,MIN(1024,limit)) : 800)];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if ((active && complete) || pendingPreview || !source || token <= 0 || (type != 3 && source.length > 32768)) {
            callback(token,0,0,0);
            return;
        }
        if (!images) {
            images = [NSMutableDictionary new];
            vectors = [NSMutableDictionary new];
            imageWidths = [NSMutableDictionary new];
            zoomWidths = [NSMutableDictionary new];
        }
        requestedWidth = limit > 0 ? limit : INT_MAX;
        if (images.count >= 64) { callback(token,0,0,0); return; }
        if (sequence && sequenceBytes + sequence.bytes <= 96*1024*1024) {
            sequence.start = CACurrentMediaTime();
            sequenceBytes += sequence.bytes;

            CGImageRef first = (__bridge CGImageRef)sequence.frames.firstObject;
            storeImage(token, sequence, MIN((CGFloat)CGImageGetWidth(first), requestedWidth));
            callback(token,CGImageGetWidth(first),CGImageGetHeight(first),0);
            return;
        }
        // Lua serializes inline requests. At most one can arrive during a zoom.
        if (active) pendingPreview = ^{ startPreview(token,type,source,dark,background,callback,key); };
        else startPreview(token,type,source,dark,background,callback,key);
    });
}

// The document can arrive after the snapshot was painted or released.
// Bind it to this particular image, never to a cached copy of its pixels.
void attachPreviewHtml(int token, const char *source, int layoutWidth) {
    NSString *html = @(source);
    dispatch_async(dispatch_get_main_queue(), ^{
        id image = images[@(token)];
        if (!image || vectors[@(token)] || [image isKindOfClass:PreviewSequence.class]) return;
        CGImageRef bitmap = (__bridge CGImageRef)image;
        NSSize size = NSMakeSize(CGImageGetWidth(bitmap), CGImageGetHeight(bitmap));
        registerInlineFigure(token, html, size, [imageWidths[@(token)] doubleValue], layoutWidth);
    });
}

void releasePreview(int token) {
    dispatch_async(dispatch_get_main_queue(), ^{
        closePreviewZoom(token);
        releaseInlineHtml(token);
        [vectors removeObjectForKey:@(token)];
        @synchronized (images) {
            id entry = images[@(token)];
            if ([entry isKindOfClass:PreviewSequence.class]) sequenceBytes -= ((PreviewSequence *)entry).bytes;
            [images removeObjectForKey:@(token)];
            [imageWidths removeObjectForKey:@(token)];
            [zoomWidths removeObjectForKey:@(token)];
        }
        retirePageWhenIdle();
    });
}

// The reader thread samples only the visible rows of a static preview. Cache
// each resampled strip in device pixels so scrolling can reuse it at a new y.
static void drawStaticPreview(CGContextRef ctx, CGRect rect, CGImageRef image, CGRect row) {
    CGAffineTransform transform = CGContextGetCTM(ctx);
    CGRect target = CGRectApplyAffineTransform(rect,transform);
    CGRect pixels = CGRectIntegral(target);
    if (target.size.width == CGImageGetWidth(image) && target.size.height == CGImageGetHeight(image)
        && CGRectEqualToRect(target,pixels)) {
        CGContextDrawImage(ctx,rect,image);
        return;
    }

    // The row clip already lands on physical scanlines. Keep any fractional
    // offset of the image itself inside the bitmap, making its final draw 1:1.
    CGRect band = CGRectApplyAffineTransform(row,transform);
    CGFloat first = MAX(round(CGRectGetMinY(band)),CGRectGetMinY(pixels));
    CGFloat last = MIN(round(CGRectGetMaxY(band)),CGRectGetMaxY(pixels));
    if (last <= first) return;
    pixels.origin.y = first;
    pixels.size.height = last - first;
    if (pixels.size.width * pixels.size.height > 1024*1024) {
        CGContextDrawImage(ctx,rect,image);
        return;
    }

    // Both SVG slots and pointer addresses can be reused. Assign each
    // immutable bitmap an identity without keeping the source alive.
    static NSMapTable<id, NSNumber *> *sources;
    static uint64_t serial;
    static NSCache<NSData *, id> *rows;
    if (!sources) {
        sources = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory|NSPointerFunctionsObjectPointerPersonality
                                        valueOptions:NSPointerFunctionsStrongMemory];
        rows = [NSCache new];
        rows.totalCostLimit = 96*1024*1024;
        rows.countLimit = 1024;
    }
    NSNumber *source = [sources objectForKey:(__bridge id)image];
    if (!source) {
        source = @(++serial);
        [sources setObject:source forKey:(__bridge id)image];
    }
    CGRect local = CGRectOffset(target,-pixels.origin.x,-pixels.origin.y);
    struct { uint64_t source; CGRect image; CGSize size; } region = {
        source.unsignedLongLongValue, local, pixels.size
    };
    NSData *key = [NSData dataWithBytes:&region length:sizeof(region)];
    id strip = [rows objectForKey:key];
    if (!strip) {
        size_t w = pixels.size.width, h = pixels.size.height;
        CGContextRef buffer = CGBitmapContextCreate(NULL,w,h,8,w*4,CGBitmapContextGetColorSpace(ctx),
            kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
        if (buffer) {
            CGContextDrawImage(buffer,local,image);
            strip = CFBridgingRelease(CGBitmapContextCreateImage(buffer));
            CGContextRelease(buffer);
        }
        if (!strip) {
            CGContextDrawImage(ctx,rect,image);
            return;
        }
        [rows setObject:strip forKey:key cost:w*h*4];
    }
    CGRect dst = CGRectApplyAffineTransform(pixels,CGAffineTransformInvert(transform));
    CGContextDrawImage(ctx,dst,(__bridge CGImageRef)strip);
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
    BOOL animated = [snapshot isKindOfClass:PreviewSequence.class];
    if (animated)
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
    CGRect rect = CGRectMake(box.origin.x,top-(height+h)/2,w,h);
    CGRect row = pixelAlignedRow(ctx,box);
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx,row);
    if (animated) CGContextDrawImage(ctx,rect,image);
    else drawStaticPreview(ctx,rect,image,row);
    if (selected) {
        CGContextSetRGBFillColor(ctx,0.35,0.68,1,1);
        CGContextFillRect(ctx,CGRectMake(box.origin.x,box.origin.y,2,CellH));
    }
    CGContextRestoreGState(ctx);
}
