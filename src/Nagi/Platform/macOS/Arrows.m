#import "Arrows.h"
#import "ImageView.h"
#import "PdfView.h"
#import "PreviewZoom.h"
#import "Rendering/Canvas.h"
#import <QuartzCore/QuartzCore.h>

// Layout matches ArrowLayout.cs. Text uses a highlight slot and optional
// window handle, media a load token and image fractions or a PDF text range.
enum { AutoStart, TextAnchor, ImageAnchor, PdfAnchor };
typedef struct { int kind, token; double x, y; int end; } Anchor;
typedef struct { Anchor from, to; int color, length; } Arrow;
typedef struct { int slot, window; double x, y, width, height; } Span;

static __weak NSView *host;
static NSRect grid;
static CALayer *overlay;
static NSData *positions;
static int background;

static NSColor *rgb(int value) {
    return [NSColor colorWithSRGBRed:((value >> 16) & 255)/255.
                              green:((value >> 8) & 255)/255. blue:(value & 255)/255. alpha:1];
}

static NSRect box(Span s) {
    return NSMakeRect(NSMinX(grid) + s.x*CellW, NSMaxY(grid) - (s.y+s.height)*CellH,
                      s.width*CellW, s.height*CellH);
}

static BOOL resolve(Anchor a, NSRect *rect) {
    if (a.kind == ImageAnchor) return imageAnchor(a.token, a.x, a.y, rect);
    if (a.kind == PdfAnchor) return pdfAnchor(a.token, (int)a.x, (int)a.y, a.end, rect);
    const Span *spans = positions.bytes;
    int window = 0;
    for (NSUInteger i = 0; i < positions.length/sizeof(Span); i++) {
        Span s = spans[i];
        if (s.slot != a.token || (a.x && a.x != s.window)) continue;
        // Without an explicit window, never guess which copy to point at.
        if (window && s.window != window) return NO;
        NSRect r = box(s);
        if (!window || NSMaxY(r) > NSMaxY(*rect)) *rect = r;
        else if (NSMaxY(r) == NSMaxY(*rect)) *rect = NSUnionRect(*rect, r);
        window = s.window;
    }
    return window && NSIntersectsRect(grid, *rect);
}

// Draw the line and the label as siblings above the editor and media layers.
// No NSView is inserted, so mouse and scroll events reach the original view.
@interface NagiArrow : NSObject
@property Arrow spec;
@property CAShapeLayer *line;
@property CALayer *label;
@property NSString *text;
@property NSPoint middle;
@property NSSize clearance;
@property CGFloat side;
@property BOOL lateral;
@end
static NSArray<NagiArrow *> *arrows;

static NSPoint edge(NSRect r, CGFloat x, CGFloat y) {
    if (NSIsEmptyRect(r)) return r.origin;
    return NSMakePoint(NSMidX(r) + x*(NSWidth(r)/2 + 5), NSMidY(r) + y*(NSHeight(r)/2 + 4));
}

static BOOL overlaps(NSRect r, NSArray<NSValue *> *others) {
    for (NSValue *value in others) if (NSIntersectsRect(r, value.rectValue)) return YES;
    return NO;
}

// A diagonal connector's bounding box includes a lot of empty space. Test
// its open path only for captions that actually fall within those bounds.
static BOOL crossesAnotherLine(NagiArrow *owner, NSRect r) {
    r = NSInsetRect(r, -2, -2);
    for (NagiArrow *other in arrows) {
        if (other == owner || other.line.hidden) continue;
        CGPathRef path = other.line.path;
        if (!NSIntersectsRect(r, CGPathGetPathBoundingBox(path))) continue;
        if (@available(macOS 13.0, *)) {
            CGPathRef mask = CGPathCreateWithRect(r, NULL);
            CGPathRef part = CGPathCreateCopyOfLineByIntersectingPath(path, mask, false);
            BOOL hit = part && !CGPathIsEmpty(part);
            CGPathRelease(part);
            CGPathRelease(mask);
            if (!hit) continue;
        }
        return YES;
    }
    return NO;
}

@implementation NagiArrow
- (instancetype)initWithArrow:(Arrow)spec label:(NSString *)text {
    if (!(self = [super init])) return nil;
    _spec = spec;
    _text = text;
    _line = [CAShapeLayer layer];
    _line.contentsScale = Scale;
    _line.strokeColor = rgb(spec.color).CGColor;
    _line.fillColor = nil;
    _line.lineWidth = 1.9;
    _line.lineCap = kCALineCapRound;
    _line.lineJoin = kCALineJoinRound;
    [overlay addSublayer:_line];
    if (text.length) {
        _label = [CALayer layer];
        _label.cornerRadius = 4;
    }
    return self;
}

// Keep text horizontal even on a steep connector. The first line is the
// action, the rest is supporting text. Only re-shape on a size change.
- (void)sizeLabel {
    if (!_label) return;
    CGFloat size = MAX(11, MIN(17, round(CellH*.64)));
    CGFloat limit = MAX(1, MIN(360, NSWidth(grid) - 20));
    _label.sublayers = nil;
    CGFloat width = 0, height = 3;
    for (NSString *part in [_text componentsSeparatedByString:@"\n"]) {
        // A taller caption cannot be placed until the editor is resized.
        if (height > NSHeight(grid)) break;
        BOOL first = !_label.sublayers.count;
        NSFont *font = [NSFont systemFontOfSize:first ? size : size - 1
                                        weight:first ? NSFontWeightSemibold : NSFontWeightRegular];
        NSAttributedString *string = [[NSAttributedString alloc] initWithString:part attributes:@{
            NSFontAttributeName:font, NSForegroundColorAttributeName:rgb(_spec.color)
        }];
        CATextLayer *line = [CATextLayer layer];
        line.contentsScale = Scale;
        line.string = string;
        line.truncationMode = kCATruncationEnd;
        CGFloat h = ceil(MAX(font.ascender - font.descender, string.size.height)) + 1;
        width = MAX(width, ceil(string.size.width) + 2);
        line.frame = NSMakeRect(5, height, 0, h);
        [_label addSublayer:line];
        height += h;
    }
    width = MIN(width, limit);
    height += 3;
    for (CALayer *line in _label.sublayers) {
        NSRect r = line.frame;
        line.frame = NSMakeRect(5, height - NSMaxY(r), width, NSHeight(r));
    }
    _label.bounds = NSMakeRect(0, 0, width + 10, height);
}

- (BOOL)route:(NSArray<NSValue *> *)popups occupied:(NSMutableArray<NSValue *> *)occupied {
    NSRect a = NSZeroRect, b = NSZeroRect;
    if (!resolve(_spec.to, &b)) return NO;
    NSPoint start, tip;
    _side = 0;
    CGFloat bend = 0, arch = 0;
    _lateral = NO;
    if (_spec.from.kind == AutoStart) {
        CGFloat left = NSMinX(b) - NSMinX(grid), right = NSMaxX(grid) - NSMaxX(b);
        if (MAX(left, right) < 25) {
            CGFloat top = NSMaxY(grid) - NSMaxY(b), bottom = NSMinY(b) - NSMinY(grid);
            _side = top > bottom ? 1 : -1;
            tip = edge(b, 0, _side);
            start = NSMakePoint(tip.x, tip.y + _side*MIN(42, MAX(top, bottom)-10));
        } else {
            CGFloat need = 66 + NSWidth(_label.bounds);
            BOOL preferRight = _spec.to.kind == TextAnchor;
            _side = preferRight && right >= need ? 1 : left >= need ? -1 : right > left ? 1 : -1;
            tip = edge(b, _side, 0);
            start = NSMakePoint(tip.x + _side*MIN(52, (_side > 0 ? right : left) - 12), tip.y);
            _lateral = YES;
        }
    } else {
        if (!resolve(_spec.from, &a)) return NO;
        CGFloat sign = NSMidX(a) < NSMidX(b) ? 1 : -1;
        start = edge(a, sign, 0);
        tip = edge(b, -sign, 0);
        if ((tip.x - start.x)*sign < 18 && (NSWidth(a) || NSWidth(b))) {
            // Adjacent words need an arch, stacked ranges a turn at the side.
            if (fabs(tip.y - start.y) < 12) {
                CGFloat top = NSMaxY(grid) - MAX(NSMaxY(a), NSMaxY(b));
                CGFloat bottom = MIN(NSMinY(a), NSMinY(b)) - NSMinY(grid);
                _side = top >= 40 + NSHeight(_label.bounds) || top > bottom ? 1 : -1;
                start = edge(a, 0, _side);
                tip = edge(b, 0, _side);
                arch = (_side > 0 ? MAX(start.y, tip.y) : MIN(start.y, tip.y)) + _side*32;
            } else {
                CGFloat right = NSMaxX(grid) - MAX(NSMaxX(a), NSMaxX(b));
                CGFloat left = MIN(NSMinX(a), NSMinX(b)) - NSMinX(grid);
                _side = right >= 70 || right >= left ? 1 : -1;
                if (MAX(right, left) < 24) return NO;
                start = edge(a, _side, 0);
                tip = edge(b, _side, 0);
                bend = (_side > 0 ? MAX(start.x, tip.x) : MIN(start.x, tip.x))
                     + _side*MIN(62, MAX(right, left) - 10);
                _lateral = YES;
            }
        } else {
            _lateral = fabs(tip.y - start.y) > fabs(tip.x - start.x);
            // Prefer the side away from nearby lines of PDF text.
            if (_lateral && (_spec.from.kind == PdfAnchor) != (_spec.to.kind == PdfAnchor))
                _side = _spec.from.kind == PdfAnchor ? sign : -sign;
        }
    }
    CGFloat dx = tip.x - start.x, dy = tip.y - start.y, length = hypot(dx, dy);
    // Adjacent single-cell ranges can be less than one arrowhead apart,
    // but the curved shaft still has room for the head on its return leg.
    if (length == 0 || (!arch && !bend && length < 12)) return NO;
    _middle = NSMakePoint((start.x + tip.x)/2, (start.y + tip.y)/2);
    _clearance = NSZeroSize;
    CGFloat ux = dx/length, uy = dy/length;
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, start.x, start.y);
    if (arch) {
        CGPathAddCurveToPoint(path, NULL, start.x, arch, tip.x, arch, tip.x, tip.y);
        _middle.y = .25*_middle.y + .75*arch;
        ux = 0;
        uy = -_side;
    } else if (bend || (fabs(dx) > 30 && fabs(dy) > 2)) {
        CGFloat control = bend ?: _middle.x;
        CGPathAddCurveToPoint(path, NULL, control, start.y, control, tip.y, tip.x, tip.y);
        _middle.x = .25*_middle.x + .75*control;
        ux = copysign(1, tip.x - control);
        uy = 0;
    } else CGPathAddLineToPoint(path, NULL, tip.x, tip.y);
    if (!bend && !arch && _spec.from.kind != AutoStart) {
        // The S curve is steepest at the midpoint (twice the chord slope).
        // Keep the near corner of a horizontal label clear of that segment.
        CGFloat rise = fabs(dy), run = fabs(dx);
        _clearance.height = ceil(rise * MIN(.5, NSWidth(_label.bounds)/MAX(1, run)));
        _clearance.width = ceil(run * MIN(.5, NSHeight(_label.bounds)/(2*MAX(1, rise))));
    }
    CGPathMoveToPoint(path, NULL, tip.x - 8*ux - 4.5*uy, tip.y - 8*uy + 4.5*ux);
    CGPathAddLineToPoint(path, NULL, tip.x, tip.y);
    CGPathAddLineToPoint(path, NULL, tip.x - 8*ux + 4.5*uy, tip.y - 8*uy - 4.5*ux);
    BOOL visible = !overlaps(NSInsetRect(CGPathGetPathBoundingBox(path), -2, -2), popups);
    if (visible) {
        _line.path = path;
        if (_spec.from.kind == AutoStart) _middle = start;
        else [occupied addObject:[NSValue valueWithRect:NSInsetRect(a, -4, -3)]];
        [occupied addObject:[NSValue valueWithRect:NSInsetRect(b, -4, -3)]];
        [occupied addObject:[NSValue valueWithRect:NSMakeRect(tip.x-9, tip.y-8, 18, 16)]];
    }
    CGPathRelease(path);
    return visible;
}

- (void)placeLabel:(NSMutableArray<NSValue *> *)occupied {
    if (!_label || _line.hidden) return;
    CGFloat w = NSWidth(_label.bounds), h = NSHeight(_label.bounds);
    CGFloat x = round(_middle.x - w/2), y = round(_middle.y - h/2);
    CGFloat side = _side ?: 1;
    CGFloat dx = w/2 + 5 + _clearance.width, dy = h/2 + 2 + _clearance.height;
    NSRect safe = NSInsetRect(grid, 4, 4);
    NSRect choice = NSZeroRect;
    for (int i = 0; i < 5; i++) {
        BOOL lateral = i < 2 ? _lateral : !_lateral;
        CGFloat sign = i % 2 ? -side : side;
        NSRect r = NSMakeRect(x, y, w, h);
        if (i == 4) {
            // In a cluster of connectors, leave a gap in our own shaft
            // before covering a different arrow with this caption.
            if (_spec.from.kind == AutoStart || overlaps(r, occupied)) break;
        } else if (lateral) {
            r.origin.x += sign*dx;
            r.origin.y = MAX(NSMinY(safe), MIN(NSMaxY(safe)-h, y));
        } else {
            r.origin.y += sign*dy;
            r.origin.x = MAX(NSMinX(safe), MIN(NSMaxX(safe)-w, x));
        }
        // A caption wider than a short shaft can touch both words. Nudge
        // it just past them, but don't detach it from its arrow.
        NSRect initial = r;
        for (NSValue *value in occupied) {
            NSRect obstacle = value.rectValue;
            if (!NSIntersectsRect(r, obstacle)) continue;
            if (lateral) r.origin.x = sign > 0 ? NSMaxX(obstacle)+1 : NSMinX(obstacle)-w-1;
            else r.origin.y = sign > 0 ? NSMaxY(obstacle)+1 : NSMinY(obstacle)-h-1;
        }
        if (fabs(r.origin.x-initial.origin.x) + fabs(r.origin.y-initial.origin.y) > CellH ||
            !NSContainsRect(safe, r) || overlaps(r, occupied)) continue;
        if (NSIsEmptyRect(choice)) choice = r;
        if (crossesAnotherLine(self, r)) continue;
        choice = r;
        break;
    }
    if (!NSIsEmptyRect(choice)) {
        _label.hidden = NO;
        _label.frame = choice;
        _label.backgroundColor = rgb(background).CGColor;
        [occupied addObject:[NSValue valueWithRect:NSInsetRect(choice, -2, -2)]];
    }
}
@end

void refreshArrows(void) {
    if (!overlay || !host) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    overlay.frame = host.bounds;
    overlay.hidden = zoomedPreview() != 0;
    NSMutableArray *popups = [NSMutableArray new];
    const Span *spans = positions.bytes;
    for (NSUInteger i = 0; i < positions.length/sizeof(Span); i++)
        if (!spans[i].slot) [popups addObject:[NSValue valueWithRect:box(spans[i])]];
    NSMutableArray *occupied = [popups mutableCopy];
    for (NagiArrow *arrow in arrows) {
        arrow.line.frame = host.bounds;
        arrow.label.hidden = YES;
        arrow.line.hidden = ![arrow route:popups occupied:occupied];
    }
    for (NagiArrow *arrow in arrows) [arrow placeLabel:occupied];
    [CATransaction commit];
}

void layoutArrows(NSView *editor, NSRect surface) {
    host = editor;
    grid = surface;
    if (!overlay) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NagiArrow *arrow in arrows) [arrow sizeLabel];
    refreshArrows();
    [CATransaction commit];
}

// Copy the borrowed buffers before returning to the RPC reader. A complete
// replacement (including removal of old captions) is one AppKit transaction.
void replaceArrows(const Arrow *data, int count, const unichar *labels, int color) {
    @autoreleasepool {
        NSData *specs = [NSData dataWithBytes:data length:count*sizeof(Arrow)];
        NSMutableArray *strings = [NSMutableArray arrayWithCapacity:count];
        for (int i = 0; i < count; i++) {
            [strings addObject:[NSString stringWithCharacters:labels length:data[i].length]];
            labels += data[i].length;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            [overlay removeFromSuperlayer];
            stopObservingPdfAnchors();
            arrows = nil;
            overlay = nil;
            background = color;
            if (count) {
                overlay = [CALayer layer];
                overlay.name = @"NagiArrows";
                overlay.zPosition = 1;
                [host.layer addSublayer:overlay];
                const Arrow *items = specs.bytes;
                NSMutableArray *next = [NSMutableArray arrayWithCapacity:count];
                for (int i = 0; i < count; i++) {
                    NagiArrow *arrow = [[NagiArrow alloc] initWithArrow:items[i] label:strings[i]];
                    [arrow sizeLabel];
                    [next addObject:arrow];
                }
                arrows = next;
                // A later connector must never overprint an earlier caption.
                for (NagiArrow *arrow in arrows)
                    if (arrow.label) [overlay addSublayer:arrow.label];
                refreshArrows();
            } else positions = nil;
            [CATransaction commit];
        });
    }
}

void positionArrows(const Span *spans, int count, int color) {
    @autoreleasepool {
        NSData *copy = [NSData dataWithBytes:spans length:count*sizeof(Span)];
        dispatch_async(dispatch_get_main_queue(), ^{
            positions = copy;
            background = color;
            refreshArrows();
        });
    }
}
