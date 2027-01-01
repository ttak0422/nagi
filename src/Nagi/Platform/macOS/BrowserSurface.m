#import "BrowserSurface.h"

// The editor normally keeps first responder when handling grid clicks.
void releaseBrowserFocus(NSWindow *window, NSEvent *event) {
    if (event.type != NSEventTypeLeftMouseDown ||
        ![window.firstResponder isKindOfClass:NagiBrowserSurface.class]) return;
    NagiBrowserSurface *page = (id)window.firstResponder;
    if ([window.contentView hitTest:event.locationInWindow] != page) [page leavePage];
}

static int modifiers(NSEvent *event) {
    NSEventModifierFlags flags = event.modifierFlags;
    return (flags & NSEventModifierFlagOption ? 1 : 0) |
           (flags & NSEventModifierFlagControl ? 2 : 0) |
           (flags & NSEventModifierFlagCommand ? 4 : 0) |
           (flags & NSEventModifierFlagShift ? 8 : 0);
}

@implementation NagiBrowserSurface {
    BOOL _pressed;
    NSString *_marked;
    NSPoint _insertion;
}

- (NSRect)inputBounds { return self.bounds; }
- (void)forwardInput:(NSDictionary *)message {}
- (BOOL)acceptsFirstResponder { return _interactive; }

- (void)leavePage {
    if (self.window.firstResponder == self) [self.window makeFirstResponder:self.window.contentView];
}

- (BOOL)resignFirstResponder {
    _pressed = NO;
    _marked = nil;
    [self.inputContext discardMarkedText];
    return YES;
}

- (void)viewWillMoveToSuperview:(NSView *)view {
    if (!view) [self leavePage];
    [super viewWillMoveToSuperview:view];
}

- (void)mouse:(NSEvent *)event type:(NSString *)type {
    if (!_interactive) return;
    NSRect box = [self inputBounds];
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSIsEmptyRect(box) || (!_pressed && !NSPointInRect(p, box))) {
        if ([type isEqual:@"mousePressed"]) [self leavePage];
        return;
    }
    CGFloat x = (p.x - NSMinX(box))/NSWidth(box);
    CGFloat y = (NSMaxY(box) - p.y)/NSHeight(box);
    NSMutableDictionary *message = [@{@"type":type, @"x":@(x), @"y":@(y), @"modifiers":@(modifiers(event))} mutableCopy];
    if ([type isEqual:@"mouseWheel"]) {
        CGFloat step = event.hasPreciseScrollingDeltas ? 1 : 32;
        message[@"deltaX"] = @(-step*event.scrollingDeltaX);
        message[@"deltaY"] = @(-step*event.scrollingDeltaY);
    } else if ([type isEqual:@"mousePressed"]) {
        if (![self.window makeFirstResponder:self]) return;
        _insertion = p;
        _pressed = YES;
        message[@"clickCount"] = @(event.clickCount);
    } else if ([type isEqual:@"mouseReleased"]) {
        _pressed = NO;
        message[@"clickCount"] = @(event.clickCount);
    }
    [self forwardInput:message];
}

- (void)mouseDown:(NSEvent *)event {
    _activate(_token);
    [self mouse:event type:@"mousePressed"];
}
- (void)mouseDragged:(NSEvent *)event { if (_pressed) [self mouse:event type:@"mouseMoved"]; }
- (void)mouseUp:(NSEvent *)event { if (_pressed) [self mouse:event type:@"mouseReleased"]; }
- (void)scrollWheel:(NSEvent *)event { [self mouse:event type:@"mouseWheel"]; }

- (void)keyDown:(NSEvent *)event {
    if (!_interactive || self.window.firstResponder != self) return;
    if (event.keyCode == 53 && !self.hasMarkedText) { [self leavePage]; return; }
    if (event.modifierFlags & NSEventModifierFlagCommand) return;
    if (event.modifierFlags & NSEventModifierFlagControl) {
        if ([event.charactersIgnoringModifiers.lowercaseString isEqual:@"w"]) {
            [self leavePage];
            [self.window.contentView keyDown:event];
        }
        return;
    }
    NSString *key = nil;
    if (!self.hasMarkedText) switch (event.keyCode) {
        case 36: case 76: key = @"Enter"; break;
        case 51: key = @"Backspace"; break;
        case 117: key = @"Delete"; break;
        case 48: key = @"Tab"; break;
        case 123: key = @"ArrowLeft"; break;
        case 124: key = @"ArrowRight"; break;
        case 125: key = @"ArrowDown"; break;
        case 126: key = @"ArrowUp"; break;
        case 115: key = @"Home"; break;
        case 119: key = @"End"; break;
        case 116: key = @"PageUp"; break;
        case 121: key = @"PageDown"; break;
    }
    if (key) [self forwardInput:@{@"type":@"key", @"key":key, @"modifiers":@(modifiers(event))}];
    else [self interpretKeyEvents:@[event]];
}

// Keep the IME composition local. Only committed text goes to the selected tab.
- (void)insertText:(id)value replacementRange:(NSRange)range {
    _marked = nil;
    NSString *text = [value isKindOfClass:NSAttributedString.class] ? [value string] : value;
    if (_interactive && self.window.firstResponder == self && text.length && text.length <= 4096)
        [self forwardInput:@{@"type":@"text", @"text":text}];
}
- (void)setMarkedText:(id)value selectedRange:(NSRange)selection replacementRange:(NSRange)range {
    _marked = [value isKindOfClass:NSAttributedString.class] ? [value string] : [value copy];
}
- (void)unmarkText { _marked = nil; }
- (BOOL)hasMarkedText { return _marked.length > 0; }
- (NSRange)markedRange { return NSMakeRange(_marked.length ? 0 : NSNotFound, _marked.length); }
- (NSRange)selectedRange { return NSMakeRange(_marked.length, 0); }
- (NSArray *)validAttributesForMarkedText { return @[]; }
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual { return nil; }
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
    return [self.window convertRectToScreen:[self convertRect:NSMakeRect(_insertion.x, _insertion.y, 1, 16) toView:nil]];
}
- (void)doCommandBySelector:(SEL)selector {}
@end
