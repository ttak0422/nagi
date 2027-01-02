#import "PreviewZoom.h"
#import "Arrows.h"
#import "Rendering/Images/PreviewSequence.h"
#import <QuartzCore/QuartzCore.h>

// Keep the Neovim window, cursor and scroll position intact while inspecting a preview.
@interface PreviewZoom : NSView
@property int token;
@property CALayer *panel, *viewport, *picture;
@property PreviewSequence *sequence;
@property NSTimer *timer;
@end

static PreviewZoom *overlay;

@implementation PreviewZoom {
    CGFloat _scale;
    NSPoint _offset;
}
- (BOOL)acceptsFirstResponder { return YES; }

- (void)addButton:(NSString *)symbol title:(NSString *)title action:(SEL)action offset:(CGFloat)x {
    NSImage *icon = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:title];
    NSButton *button = [NSButton buttonWithImage:icon target:self action:action];
    button.bordered = NO;
    button.toolTip = title;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:button];
    NSLayoutXAxisAnchor *anchor = action == @selector(dismiss:) ? self.rightAnchor : self.centerXAnchor;
    [NSLayoutConstraint activateConstraints:@[
        [button.centerXAnchor constraintEqualToAnchor:anchor constant:x],
        [button.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-19],
        [button.widthAnchor constraintEqualToConstant:32],
        [button.heightAnchor constraintEqualToConstant:28],
    ]];
}

- (instancetype)initWithEditor:(NSView *)editor {
    self = [super initWithFrame:editor.bounds];
    if (!self) return nil;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.52].CGColor;
    _panel = [CALayer layer];
    _panel.cornerRadius = 12;
    _panel.backgroundColor = editor.layer.backgroundColor;
    _panel.borderWidth = 1;
    _panel.borderColor = [NSColor colorWithWhite:0.5 alpha:0.28].CGColor;
    [self.layer addSublayer:_panel];
    _viewport = [CALayer layer];
    _viewport.masksToBounds = YES;
    [_panel addSublayer:_viewport];
    _picture = [CALayer layer];
    _picture.minificationFilter = kCAFilterTrilinear;
    [_viewport addSublayer:_picture];
    _scale = 1;

    NSColor *bg = [[NSColor colorWithCGColor:_panel.backgroundColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    self.appearance = [NSAppearance appearanceNamed:bg.brightnessComponent < 0.5 ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    [self addButton:@"minus" title:@"Zoom out (−)" action:@selector(smaller:) offset:-40];
    [self addButton:@"arrow.up.left.and.arrow.down.right" title:@"Fit (0)" action:@selector(fit:) offset:0];
    [self addButton:@"plus" title:@"Zoom in (+)" action:@selector(larger:) offset:40];
    [self addButton:@"xmark" title:@"Close (Esc)" action:@selector(dismiss:) offset:-38];
    return self;
}

- (void)displayFrame:(id)image {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _picture.contents = image;
    [CATransaction commit];
}

- (void)animate {
    int delay = 0;
    [self displayFrame:[self.sequence frameAt:CACurrentMediaTime() delay:&delay]];
    if (delay) {
        __weak PreviewZoom *view = self;
        self.timer = [NSTimer scheduledTimerWithTimeInterval:delay/1000. repeats:NO block:^(NSTimer *timer) {
            [view animate];
        }];
    }
}

- (void)layout {
    [super layout];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _panel.frame = NSInsetRect(self.bounds, 14, 14);
    _viewport.frame = NSMakeRect(10, 38, NSWidth(_panel.bounds)-20, NSHeight(_panel.bounds)-48);
    CGImageRef image = (__bridge CGImageRef)_picture.contents;
    if (image) {
        CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image);
        NSRect box = _viewport.bounds;
        CGFloat factor = MIN(NSWidth(box)/w, NSHeight(box)/h) * _scale;
        w *= factor;
        h *= factor;
        CGFloat dx = MAX(0, (w - NSWidth(box))/2), dy = MAX(0, (h - NSHeight(box))/2);
        _offset.x = MAX(-dx, MIN(dx, _offset.x));
        _offset.y = MAX(-dy, MIN(dy, _offset.y));
        _picture.frame = NSMakeRect(NSMidX(box) - w/2 + _offset.x, NSMidY(box) - h/2 + _offset.y, w, h);
    }
    [CATransaction commit];
}

- (void)zoomBy:(CGFloat)factor at:(NSPoint)anchor {
    CGFloat scale = MAX(0.25, MIN(16, _scale * factor));
    CGFloat ratio = scale / _scale;
    _offset.x = anchor.x + (_offset.x - anchor.x) * ratio;
    _offset.y = anchor.y + (_offset.y - anchor.y) * ratio;
    _scale = scale;
    self.needsLayout = YES;
}

- (void)larger:(id)sender { [self zoomBy:1.25 at:NSZeroPoint]; }
- (void)smaller:(id)sender { [self zoomBy:0.8 at:NSZeroPoint]; }
- (void)fit:(id)sender {
    _scale = 1;
    _offset = NSZeroPoint;
    self.needsLayout = YES;
}
- (void)dismiss:(id)sender { closePreviewZoom(self.token); }

- (void)panX:(CGFloat)x y:(CGFloat)y {
    _offset.x += x;
    _offset.y += y;
    self.needsLayout = YES;
}
- (void)magnifyWithEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSPoint center = [_viewport convertPoint:NSMakePoint(NSMidX(_viewport.bounds), NSMidY(_viewport.bounds)) toLayer:self.layer];
    [self zoomBy:1 + event.magnification at:NSMakePoint(p.x - center.x, p.y - center.y)];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p, _panel.frame)) [self dismiss:nil];
    else if (event.clickCount == 2) [self fit:nil];
}
- (void)mouseDragged:(NSEvent *)event { [self panX:event.deltaX y:-event.deltaY]; }
- (void)scrollWheel:(NSEvent *)event {
    CGFloat step = event.hasPreciseScrollingDeltas ? 1 : 32;
    [self panX:event.scrollingDeltaX * step y:-event.scrollingDeltaY * step];
}

- (void)keyDown:(NSEvent *)event {
    NSString *key = event.charactersIgnoringModifiers;
    if (event.keyCode == 53 || [key isEqual:@"q"] ||
        ((event.modifierFlags & NSEventModifierFlagCommand) && [key isEqual:@"w"])) [self dismiss:nil];
    else if ([key isEqual:@"+"] || [key isEqual:@"="]) [self larger:nil];
    else if ([key isEqual:@"-"]) [self smaller:nil];
    else if ([key isEqual:@"0"]) [self fit:nil];
    else if (event.keyCode == 123 || [key isEqual:@"h"]) [self panX:64 y:0];
    else if (event.keyCode == 124 || [key isEqual:@"l"]) [self panX:-64 y:0];
    else if (event.keyCode == 125 || [key isEqual:@"j"]) [self panX:0 y:64];
    else if (event.keyCode == 126 || [key isEqual:@"k"]) [self panX:0 y:-64];
}
@end

int zoomedPreview(void) { return overlay.token; }

BOOL showPreviewZoom(int token, id snapshot) {
    if (overlay.token == token) {
        [overlay larger:nil];
        return NO;
    }
    if (overlay) closePreviewZoom(overlay.token);
    NSView *editor = editorView();
    overlay = [[PreviewZoom alloc] initWithEditor:editor];
    overlay.token = token;
    if ([snapshot isKindOfClass:PreviewSequence.class]) {
        overlay.sequence = snapshot;
        [overlay animate];
    } else [overlay displayFrame:snapshot];
    [editor addSubview:overlay];
    refreshArrows();
    overlay.needsLayout = YES;
    [editor.window makeFirstResponder:overlay];
    return YES;
}

void sharpenPreviewZoom(int token, CGImageRef image) {
    if (overlay.token == token) [overlay displayFrame:(__bridge id)image];
}

void closePreviewZoom(int token) {
    if (!overlay || overlay.token != token) return;
    [overlay.timer invalidate];
    [overlay.window makeFirstResponder:overlay.superview];
    [overlay removeFromSuperview];
    overlay = nil;
    refreshArrows();
}
