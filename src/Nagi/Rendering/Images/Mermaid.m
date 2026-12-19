#import <WebKit/WebKit.h>
#import "Rendering/Canvas.h"

// One offscreen page, created lazily. Only immutable snapshots cross from
// AppKit to the RPC reader. The Lua side serializes and cancels requests.
typedef void (*Completion)(int, int, int);
static WKWebView *page;
static NSMutableDictionary<NSNumber *, id> *images;
static int active;
static Completion complete;

static void finish(int token, NSImage *snapshot) {
    if (token != active) return;
    active = 0;
    CGImageRef image = [snapshot CGImageForProposedRect:NULL context:nil hints:nil];
    if (image) {
        @synchronized (images) { images[@(token)] = (__bridge id)image; }
    }
    if (!images.count) page = nil;
    complete(token, image ? (int)snapshot.size.width : 0, image ? (int)snapshot.size.height : 0);
}

static void render(int token, NSString *source, BOOL dark) {
    if (active != token) return;
    // Source is an argument, never interpolated into executable JavaScript.
    NSString *script =
        @"document.documentElement.style.colorScheme='only light';"
         "document.body.style.background=dark?'#202530':'#ffffff';"
         "document.body.style.color='#1f2328';"
         "mermaid.initialize({startOnLoad:false,securityLevel:'strict',"
         "theme:'default',htmlLabels:false,suppressErrorRendering:true});"
         "document.body.replaceChildren();"
         "const {svg}=await mermaid.render('diagram',source);"
         "document.body.innerHTML=svg;"
         "const el=document.querySelector('svg');"
         "el.style.display='block';el.style.maxWidth='none';el.style.maxHeight='none';"
         "await document.fonts.ready;"
         "const b=el.getBBox();"
         "if (!(b.width>0 && b.height>0)) throw new Error('Empty diagram');"
         "const scale=Math.min(1,776/b.width,616/b.height);"
         "el.setAttribute('viewBox',[b.x,b.y,b.width,b.height].join(' '));"
         "el.style.overflow='visible';document.body.style.margin='12px';"
         "const w=Math.ceil(b.width*scale), h=Math.ceil(b.height*scale);"
         "el.style.width=w+'px';el.style.height=h+'px';"
         // Transform explicit fills and inherited label colors together.
         "if(dark) el.style.filter='invert(100%) hue-rotate(180deg) saturate(1.25)';"
         "return [w+24,h+24];";
    [page callAsyncJavaScript:script arguments:@{@"source":source,@"dark":@(dark)}
        inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id result, NSError *error) {
        if (token != active) return;
        if (error || ![result isKindOfClass:NSArray.class] || [result count] != 2) {
            finish(token,nil);
            return;
        }
        WKSnapshotConfiguration *config = [WKSnapshotConfiguration new];
        config.rect = CGRectMake(0,0,[result[0] doubleValue],[result[1] doubleValue]);
        [page takeSnapshotWithConfiguration:config completionHandler:^(NSImage *image, NSError *failure) {
            finish(token, failure ? nil : image);
        }];
    }];
}

@interface DiagramPage : NSObject <WKNavigationDelegate>
@property(nonatomic,copy) NSString *source;
@property(nonatomic) BOOL dark;
@end
@implementation DiagramPage
- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    if (view == page && active && self.source) {
        render(active,self.source,self.dark);
        self.source = nil;
    }
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    if (view != page) return;
    page = nil;
    if (active) finish(active,nil);
}
@end

void renderMermaid(int token, const char *text, int dark, Completion callback) {
    NSString *source = [NSString stringWithUTF8String:text];
    dispatch_async(dispatch_get_main_queue(), ^{
        static DiagramPage *delegate;
        if (active || !source || token <= 0 || source.length > 32768) { callback(token,0,0); return; }
        if (!images) images = [NSMutableDictionary new];
        if (images.count >= 16) { callback(token,0,0); return; }
        active = token;
        complete = callback;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
            if (active != token) return;
            page = nil;
            finish(token,nil);
        });
        if (page) { render(token,source,dark); return; }
        NSString *path = NSProcessInfo.processInfo.environment[@"NAGI_MERMAID_JS"];
        NSString *bundle = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
        if (!bundle) { finish(token,nil); return; }
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:bundle
            injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES]];
        page = [[WKWebView alloc] initWithFrame:NSMakeRect(0,0,800,640) configuration:config];
        page.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        delegate = [DiagramPage new];
        delegate.source = source;
        delegate.dark = dark;
        page.navigationDelegate = delegate;
        [page loadHTMLString:@"<!doctype html><meta http-equiv=\"Content-Security-Policy\" "
            "content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'\"><body></body>"
            baseURL:nil];
    });
}

void releaseMermaid(int token) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized (images) { [images removeObjectForKey:@(token)]; }
        if (!images.count && !active) page = nil;
    });
}

// A row of the overlay carries an ASCII token, slice number and slice count.
void drawMermaid(CGContextRef ctx, CGRect box, const unichar *text, int length, BOOL selected) {
    int fields[3] = {0}, field = 0;
    for (int i=0; i<length; i++) {
        if (text[i] == ':' && field < 2) { field++; continue; }
        if (text[i] < '0' || text[i] > '9' || fields[field] > 10000000) return;
        fields[field] = fields[field]*10 + text[i]-'0';
    }
    if (field != 2 || fields[1] >= fields[2] || fields[2] > 256) return;
    id snapshot;
    @synchronized (images) { snapshot = images[@(fields[0])]; }
    if (!snapshot) return;
    CGImageRef image = (__bridge CGImageRef)snapshot;
    CGFloat height = fields[2]*CellH;
    CGFloat scale = MIN(box.size.width/CGImageGetWidth(image),height/CGImageGetHeight(image));
    CGFloat w = CGImageGetWidth(image)*scale, h = CGImageGetHeight(image)*scale;
    CGFloat top = CGRectGetMaxY(box) + fields[1]*CellH;
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx,box);
    CGContextDrawImage(ctx,CGRectMake(box.origin.x,top-(height+h)/2,w,h),image);
    if (selected) {
        CGContextSetRGBFillColor(ctx,0.35,0.68,1,1);
        CGContextFillRect(ctx,CGRectMake(box.origin.x,box.origin.y,2,CellH));
    }
    CGContextRestoreGState(ctx);
}
