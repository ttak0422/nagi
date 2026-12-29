#import "PdfView.h"
#import "Arrows.h"
#import "Rendering/Canvas.h"
#import <PDFKit/PDFKit.h>

// Newlines in PDFPage.string may occupy more than one character. Keep the
// original page offsets even though the Neovim buffer uses one LF per break.
typedef struct { int page, start, length; } PdfLine;

// PDFKit re-enables its scrollers during layout. Keep them installed with
// zero thickness so neither overlay nor legacy scrollers occupy any space.
@interface NagiHiddenScroller : NSScroller @end
@implementation NagiHiddenScroller
+ (BOOL)isCompatibleWithOverlayScrollers { return YES; }
+ (CGFloat)scrollerWidthForControlSize:(NSControlSize)size scrollerStyle:(NSScrollerStyle)style { return 0; }
@end

// Stop observing when the arrows are cleared. Stable page coordinates can
// be reused for other annotations until the document is unloaded.
@interface NagiPDFAnchorObserver : NSObject @end
@implementation NagiPDFAnchorObserver
- (void)arrowLayoutChanged:(NSNotification *)note {
    refreshArrows();
    // A scale notification can precede PDFKit's final scroll bounds.
    if ([note.name isEqual:PDFViewScaleChangedNotification])
        dispatch_async(dispatch_get_main_queue(), ^{ refreshArrows(); });
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
@end

@interface NagiPDFView : PDFView
@property int buffer;
@property PdfClick click;
@property NSRect cells;
@property NSProgress *load;
@property NSData *lines;
@property NSCache<NSString *, NSValue *> *arrowBounds;
@property NagiPDFAnchorObserver *arrowObserver;
@end

static NSMutableDictionary<NSNumber *, NagiPDFView *> *views;
static __weak NSView *host;
static NSRect grid;
static BOOL hideCursor, hideScrollbars;

@implementation NagiPDFView {
    NSPoint _dragPoint;
    BOOL _pickText;
    PDFSelection *_caret, *_match;
}
- (void)updateScrollbars {
    NSScrollView *scroll = self.documentView.enclosingScrollView;
    if (!scroll || [scroll.verticalScroller isKindOfClass:NagiHiddenScroller.class] == hideScrollbars) return;
    Class type = hideScrollbars ? NagiHiddenScroller.class : NSScroller.class;
    // NSScroller infers its orientation from the initial aspect ratio.
    scroll.verticalScroller = [[type alloc] initWithFrame:NSMakeRect(0, 0, 0, 1)];
    scroll.horizontalScroller = [[type alloc] initWithFrame:NSMakeRect(0, 0, 1, 0)];
    [scroll tile];
}

- (void)layoutPage {
    if (NSIsEmptyRect(self.cells)) {
        [self removeFromSuperview];
        refreshArrows();
        return;
    }
    NSRect cells = self.cells;
    self.frame = NSMakeRect(NSMinX(grid) + NSMinX(cells)*CellW, NSMaxY(grid) - NSMaxY(cells)*CellH,
                            cells.size.width*CellW, cells.size.height*CellH);
    if (!self.superview) [host addSubview:self];
    refreshArrows();
}

// Keep text input, motions, registers and selection in Neovim. Let the
// native scroll view continue to receive wheel and trackpad events.
- (BOOL)acceptsFirstResponder { return NO; }
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    if (!hit || [hit isKindOfClass:NSScroller.class]) return hit;
    return NSApp.currentEvent.type == NSEventTypeScrollWheel ? hit : self;
}

- (void)panFrom:(NSPoint)from to:(NSPoint)to {
    NSScrollView *scroll = self.documentView.enclosingScrollView;
    NSClipView *clip = scroll.contentView;
    NSPoint a = [clip convertPoint:from fromView:self], b = [clip convertPoint:to fromView:self];
    NSRect bounds = NSOffsetRect(clip.bounds, a.x - b.x, a.y - b.y);
    [clip scrollToPoint:[clip constrainBoundsRect:bounds].origin];
    [scroll reflectScrolledClipView:clip];
}

- (void)zoomBy:(CGFloat)factor at:(NSPoint)point {
    if (self.autoScales && factor <= 1) return;
    PDFPage *page = [self pageForPoint:point nearest:YES];
    CGFloat fit = self.scaleFactorForSizeToFit;
    if (!page || !(fit > 0)) return;
    // Preserve the page position under the pointer across PDFKit's relayout.
    NSPoint anchor = [self convertPoint:point toPage:page];
    CGFloat scale = MIN(16 * fit, self.scaleFactor * factor);
    self.autoScales = scale <= fit;
    if (!self.autoScales) self.scaleFactor = scale;
    [self panFrom:[self convertPoint:anchor fromPage:page] to:point];
}

- (void)magnifyWithEvent:(NSEvent *)event {
    [self zoomBy:1 + event.magnification at:[self convertPoint:event.locationInWindow fromView:nil]];
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:host];
    _dragPoint = [self convertPoint:event.locationInWindow fromView:nil];
    _pickText = event.clickCount == 1;
    if (event.clickCount == 2) [self zoomBy:self.autoScales ? 2 : 0 at:_dragPoint];
}

- (void)mouseDragged:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    _pickText = NO;
    [self panFrom:_dragPoint to:point];
    _dragPoint = point;
}

- (void)mouseUp:(NSEvent *)event {
    // Dragging across text should only pan, without moving the Neovim cursor.
    PDFPage *page = _pickText ? [self pageForPoint:_dragPoint nearest:NO] : nil;
    int row = -1, column = -1;
    if (page && self.document.allowsCopying) {
        // characterIndexAtPoint omits synthesized newlines in some PDFs.
        // A selection reports its index in the same string we extracted.
        NSPoint p = [self convertPoint:_dragPoint toPage:page];
        PDFSelection *glyph = [page selectionForRect:NSMakeRect(p.x - .1, p.y - .1, .2, .2)];
        NSRange hit = [glyph rangeAtIndex:0 onPage:page];
        int index = (int)[self.document indexForPage:page];
        int pos = (int)hit.location;
        const PdfLine *lines = self.lines.bytes;
        NSUInteger lo = 0, hi = self.lines.length / sizeof(PdfLine);
        while (lo < hi && hit.length) {
            NSUInteger mid = lo + (hi - lo) / 2;
            PdfLine line = lines[mid];
            if (line.page < index || (line.page == index && line.start + line.length <= pos)) lo = mid + 1;
            else if (line.page > index || line.start > pos) hi = mid;
            else { row = (int)mid; column = pos - line.start; break; }
        }
    }
    self.click(self.buffer, row, column);
}

// Changing visibility must not scroll a manually panned document or clear a match.
- (void)updateHighlights {
    if (_caret && !hideCursor) self.highlightedSelections = _match ? @[_caret, _match] : @[_caret];
    else self.highlightedSelections = _match ? @[_match] : nil;
}

- (void)moveToRow:(int)row column:(int)column
            first:(int)first start:(int)start last:(int)last end:(int)end matchEnd:(int)matchEnd {
    const PdfLine *lines = self.lines.bytes;
    int count = (int)(self.lines.length / sizeof(PdfLine));
    if (row < 0 || row >= count || column < 0) return;
    PDFDocument *doc = self.document;
    PDFSelection *selection = nil;
    if (first >= 0 && last >= first && last < count && start >= 0 && end >= 0) {
        // A span may start at EOL or end at column zero of the following line.
        while (first < last && start >= lines[first].length) { first++; start = 0; }
        while (last > first && (!end || !lines[last].length)) { last--; end = lines[last].length; }
        PdfLine a = lines[first], b = lines[last];
        end = MIN(end, b.length);
        if (start < a.length && end && (first < last || start < end)) {
            selection = [doc selectionFromPage:[doc pageAtIndex:a.page] atCharacterIndex:a.start + start
                                        toPage:[doc pageAtIndex:b.page] atCharacterIndex:b.start + end - 1];
        }
    }
    self.currentSelection = selection;
    PdfLine line = lines[row];
    PDFPage *page = [doc pageAtIndex:line.page];
    _caret = nil;
    if (line.length) {
        NSUInteger pos = line.start + MIN(column, line.length - 1);
        NSRange glyph = [page.string rangeOfComposedCharacterSequenceAtIndex:pos];
        _caret = [page selectionForRange:glyph];
        _caret.color = [NSColor.systemOrangeColor colorWithAlphaComponent:0.7];
    }
    _match = nil;
    if (matchEnd > column && matchEnd <= line.length) {
        _match = [page selectionForRange:NSMakeRange(line.start + column, matchEnd - column)];
        _match.color = [NSColor.systemYellowColor colorWithAlphaComponent:0.4];
    }
    [self updateHighlights];
    if (_caret) {
        NSRect rect = [_caret boundsForPage:page];
        [self goToRect:NSInsetRect(rect, -2, -4) onPage:page];
    } else if (![self.visiblePages containsObject:page]) [self goToPage:page];
}
@end

void layoutPdfViews(NSView *editor, NSRect surface) {
    host = editor;
    grid = surface;
    for (NagiPDFView *view in views.objectEnumerator) [view layoutPage];
}

void stopObservingPdfAnchors(void) {
    for (NagiPDFView *view in views.objectEnumerator) view.arrowObserver = nil;
}

static NSRect textBounds(PDFPage *page, NSRange range) {
    PDFSelection *text = [page selectionForRange:range];
    NSRect r = [text boundsForPage:page];
    if (!CGRectIsNull(r) || !text.string.length) return r;
    // A displayed PDFKit page can return the correct string but a null rect.
    // Resolve that same range on an isolated copy of the already-loaded page.
    NSData *data = page.dataRepresentation;
    if (!data) return NSZeroRect;
    PDFDocument *document = [[PDFDocument alloc] initWithData:data];
    PDFPage *copy = [document pageAtIndex:0];
    PDFSelection *selection = [copy selectionForRange:range];
    return [selection.string isEqual:text.string] ? [selection boundsForPage:copy] : NSZeroRect;
}

BOOL pdfAnchor(int token, int row, int start, int end, NSRect *rect) {
    NagiPDFView *view = views[@(token)];
    if (!view.superview || row < 0 || row >= view.lines.length / sizeof(PdfLine)) return NO;
    PdfLine line = ((const PdfLine *)view.lines.bytes)[row];
    if (start < 0 || end <= start || end > line.length) return NO;
    PDFPage *page = [view.document pageAtIndex:line.page];
    NSClipView *clip = view.documentView.enclosingScrollView.contentView;
    if (!page || !clip) return NO;
    if (!view.arrowObserver) {
        view.arrowObserver = [NagiPDFAnchorObserver new];
        clip.postsBoundsChangedNotifications = YES;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:view.arrowObserver selector:@selector(arrowLayoutChanged:)
                      name:NSViewBoundsDidChangeNotification object:clip];
        [center addObserver:view.arrowObserver selector:@selector(arrowLayoutChanged:)
                      name:PDFViewScaleChangedNotification object:view];
    }
    // Cache page coordinates only. Reproject and clip after every scroll or zoom.
    if (!view.arrowBounds) {
        view.arrowBounds = [NSCache new];
        view.arrowBounds.countLimit = 128;
    }
    NSString *key = [NSString stringWithFormat:@"%d/%d/%d", row, start, end];
    NSValue *bounds = [view.arrowBounds objectForKey:key];
    if (!bounds) {
        NSRect r = textBounds(page, NSMakeRange(line.start + start, end - start));
        bounds = [NSValue valueWithRect:r];
        [view.arrowBounds setObject:bounds forKey:key];
    }
    if (NSIsEmptyRect(bounds.rectValue)) return NO;
    NSRect box = [view convertRect:bounds.rectValue fromPage:page];
    NSRect visible = NSIntersectionRect(view.visibleRect, [clip convertRect:clip.bounds toView:view]);
    if (!NSPointInRect(NSMakePoint(NSMidX(box), NSMidY(box)), visible)) return NO;
    *rect = [view convertRect:NSIntersectionRect(visible, box) toView:host];
    return YES;
}

void setPdfCursor(int visible) {
    dispatch_async(dispatch_get_main_queue(), ^{
        hideCursor = !visible;
        for (NagiPDFView *view in views.objectEnumerator) [view updateHighlights];
    });
}

void setPdfScrollbars(int visible) {
    dispatch_async(dispatch_get_main_queue(), ^{
        hideScrollbars = !visible;
        for (NagiPDFView *view in views.objectEnumerator) [view updateScrollbars];
    });
}

void zoomPdf(int buffer, double factor) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NagiPDFView *view = views[@(buffer)];
        [view zoomBy:factor at:NSMakePoint(NSMidX(view.bounds), NSMidY(view.bounds))];
    });
}

// Extract off the AppKit and RPC threads, then transfer ownership of the
// document to the main thread. Even a page without text gets a navigable row.
static NSString *extract(PDFDocument *doc, NSMutableData *lines, NSProgress *load) {
    const NSUInteger limit = 16*1024*1024;
    NSMutableString *text = [NSMutableString string];
    BOOL copy = doc.allowsCopying;
    for (NSUInteger i = 0; i < doc.pageCount; i++) @autoreleasepool {
        if (load.cancelled) return nil;
        NSString *s = copy ? [doc pageAtIndex:i].string : nil;
        s = s ?: @"";
        if (s.length > limit - text.length) return nil;
        NSUInteger pos = 0;
        do {
            NSUInteger next = 0, end = 0;
            [s getLineStart:NULL end:&next contentsEnd:&end forRange:NSMakeRange(pos, 0)];
            if (lines.length >= 1000000 * sizeof(PdfLine)) return nil;
            PdfLine line = { (int)i, (int)pos, (int)(end - pos) };
            if (lines.length) [text appendString:@"\n"];
            [lines appendBytes:&line length:sizeof(line)];
            [text appendString:[s substringWithRange:NSMakeRange(pos, line.length)]];
            pos = next;
        } while (pos < s.length);
        if (text.length > limit) return nil;
    }
    [text replaceOccurrencesOfString:@"\0" withString:@"\uFFFD" options:NSLiteralSearch range:NSMakeRange(0,text.length)];
    return [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= limit ? text : nil;
}

void openPdf(int buffer, const char *path, PdfReady ready, PdfClick click) {
    NSURL *url = [NSURL fileURLWithPath:@(path)];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!views) views = [NSMutableDictionary new];
        NagiPDFView *view = [[NagiPDFView alloc] initWithFrame:NSMakeRect(0, 0, 600, 800)];
        view.buffer = buffer;
        view.click = click;
        view.displayMode = kPDFDisplaySinglePageContinuous;
        view.autoScales = YES;
        NSProgress *load = [NSProgress discreteProgressWithTotalUnitCount:-1];
        view.load = load;
        views[@(buffer)] = view;
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        dispatch_async(queue, ^{
            PDFDocument *doc = [[PDFDocument alloc] initWithURL:url];
            NSMutableData *lines = [NSMutableData data];
            NSString *text = nil, *error = nil;
            if (doc.isLocked) error = @"Password-protected PDF";
            else if (!doc.pageCount) error = @"Invalid or empty PDF";
            else if (!(text = extract(doc, lines, load))) error = @"PDF text exceeds the preview limit";
            if (load.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                NagiPDFView *target = views[@(buffer)];
                if (target.load != load) return;
                if (text) {
                    target.lines = lines;
                    target.document = doc;
                    [target updateScrollbars];
                    [target moveToRow:0 column:0 first:-1 start:0 last:0 end:0 matchEnd:0];
                    refreshArrows();
                }
                dispatch_async(queue, ^{
                    if (!load.cancelled) ready(buffer, text.UTF8String, error.UTF8String);
                });
            });
        });
    });
}

void placePdf(int buffer, int left, int top, int width, int height) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NagiPDFView *view = views[@(buffer)];
        view.cells = NSMakeRect(left, top, width, height);
        [view layoutPage];
    });
}

void selectPdf(int buffer, int row, int column, int firstRow, int firstColumn, int lastRow, int lastColumn, int matchEnd) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [views[@(buffer)] moveToRow:row column:column first:firstRow start:firstColumn last:lastRow end:lastColumn matchEnd:matchEnd];
    });
}

void closePdf(int buffer) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NagiPDFView *view = views[@(buffer)];
        [view.load cancel];
        [view removeFromSuperview];
        [views removeObjectForKey:@(buffer)];
        refreshArrows();
    });
}
