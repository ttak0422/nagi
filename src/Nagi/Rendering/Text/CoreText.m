#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import "Rendering/Canvas.h"
#import "BoxDrawing.h"

int CellW = 10, CellH = 21;
static CGFloat baseline = 5;
static NSCache<NSString *, id> *lines;
static id ascii[4][128];
static NSFont *fonts[4];

// Borrowed until the next guifont update.
void *currentFont(void) { return (__bridge void *)fonts[0]; }

int setGuiFont(const char *family, double size, int snapWindow) {
    __block BOOL applied = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        NSString *name = *family ? [NSString stringWithUTF8String:family] : @"Menlo";
        NSFontManager *manager = NSFontManager.sharedFontManager;
        NSFont *regular = [manager fontWithFamily:name traits:0 weight:5 size:size];
        if (!regular || [regular.familyName caseInsensitiveCompare:name] != NSOrderedSame) return;
        fonts[0] = regular;
        fonts[1] = [manager convertFont:regular toHaveTrait:NSBoldFontMask];
        fonts[2] = [manager convertFont:regular toHaveTrait:NSItalicFontMask];
        fonts[3] = [manager convertFont:fonts[1] toHaveTrait:NSItalicFontMask];
        int width = ceil([@"M" sizeWithAttributes:@{NSFontAttributeName:regular}].width);
        CGFloat ascent = regular.ascender;
        CGFloat descent = -regular.descender;
        int height = ceil(ascent + descent + MAX(0, regular.leading));
        BOOL useDefault = [regular.familyName isEqualToString:@"Menlo"] && size == 16;
        baseline = useDefault ? 5 : descent + (height - ascent - descent) / 2;
        updateCellSize(useDefault ? 10 : MAX(1, width), useDefault ? 21 : MAX(1, height), snapWindow);
        applied = YES;
    });
    if (applied) {
        [lines removeAllObjects];
        for (int i = 0; i < 4; i++)
            for (int j = 0; j < 128; j++) ascii[i][j] = nil;
    }
    return applied;
}

static void color(CGContextRef canvas, int rgb) {
    CGContextSetRGBFillColor(canvas, ((rgb>>16)&255)/255., ((rgb>>8)&255)/255., (rgb&255)/255., 1);
}
// Layout matches RowRenderer.DrawCell. The UTF-16 data is borrowed for this call only.
typedef struct { int width, fg, bg, flags, length, iconColumns; } DrawCell;

static id glyphLine(const unichar *chars, int length, int style) {
    BOOL simple = length == 1 && chars[0] < 128;
    if (simple && ascii[style][chars[0]]) return ascii[style][chars[0]];

    if (!simple && !lines) {
        lines = [NSCache new];
        lines.countLimit = 4096;
    }
    NSString *text = [[NSString alloc] initWithCharacters:chars length:length];
    NSString *key = simple ? nil : [NSString stringWithFormat:@"%d%@",style,text];
    id line = simple ? nil : [lines objectForKey:key];
    if (!line) {
        NSFont *font = fonts[style] ?: [NSFont fontWithName:
            (@[@"Menlo",@"Menlo-Bold",@"Menlo-Italic",@"Menlo-BoldItalic"])[style] size:16];
        NSDictionary *attrs = @{NSFontAttributeName:font,
            (__bridge NSString *)kCTForegroundColorFromContextAttributeName:@YES};
        NSAttributedString *s = [[NSAttributedString alloc] initWithString:text attributes:attrs];
        line = CFBridgingRelease(CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s));
        if (simple) ascii[style][chars[0]] = line;
        else [lines setObject:line forKey:key];
    }
    return line;
}

// Layout and shape values match RowRenderer.DrawCursor and CursorShape.
typedef struct { int index, fg, bg, shape, percentage; } DrawCursor;
enum { Block = 0, Vertical = 1, Horizontal = 2 };

static void drawGlyph(CGContextRef canvas, CGRect box, DrawCell c, const unichar *text) {
    CGFloat bottom = box.origin.y;
    if (c.flags & 4) CGContextFillRect(canvas,CGRectMake(box.origin.x,bottom+2,box.size.width,1));
    if (!c.length) return;
    if (c.length == 1 && text[0] >= 0x2500 && drawBoxCharacter(canvas,box,text[0])) return;
    CGContextSaveGState(canvas);
    id line = glyphLine(text,c.length,c.flags & 3);
    if (c.iconColumns) box.size.width = c.iconColumns * CellW;
    CGContextClipToRect(canvas,box);
    CGFloat left = box.origin.x, originY = bottom + baseline;
    if (c.iconColumns) {
        CGRect ink = CTLineGetBoundsWithOptions((__bridge CTLineRef)line, kCTLineBoundsUseGlyphPathBounds);
        if (!CGRectIsEmpty(ink)) {
            if (ink.size.width > box.size.width) {
                CGFloat scale = box.size.width / ink.size.width;
                CGContextTranslateCTM(canvas,left,CGRectGetMidY(box));
                CGContextScaleCTM(canvas,scale,scale);
                left = -CGRectGetMinX(ink);
                originY = -CGRectGetMidY(ink);
            } else {
                left -= MIN(0, CGRectGetMinX(ink)) + MAX(0, CGRectGetMaxX(ink) - box.size.width);
            }
        }
    }
    CGContextSetTextPosition(canvas,left,originY);
    CTLineDraw((__bridge CTLineRef)line,canvas);
    CGContextRestoreGState(canvas);
}

static CGRect cursorRect(CGRect box, const DrawCursor *cursor) {
    CGFloat fraction = cursor->percentage / 100.;
    if (cursor->shape == Vertical)
        box.size.width = MAX(1,round(CellW * Scale * fraction)) / (CGFloat)Scale;
    if (cursor->shape == Horizontal)
        box.size.height = MAX(1,round(CellH * Scale * fraction)) / (CGFloat)Scale;
    return box;
}

void drawRow(int y, const DrawCell *cells, int count, const unichar *text, const DrawCursor *cursor) {
    Canvas target = currentCanvas();
    CGContextRef canvas = target.context;
    int bottom = (target.rows-y-1)*CellH;
    // Fill each contiguous background in one operation before drawing the glyphs.
    for (int i=0, x=0; i<count;) {
        int bg = cells[i].bg, start = x;
        do { x += cells[i++].width; } while (i<count && cells[i].bg == bg);
        color(canvas, bg);
        CGContextFillRect(canvas,CGRectMake(start*CellW,bottom,(x-start)*CellW,CellH));
    }
    int previous = -1;
    for (int i=0, x=0; i<count; i++) {
        DrawCell c = cells[i];
        CGRect box = CGRectMake(x*CellW,bottom,c.width*CellW,CellH);
        x += c.width;
        BOOL selected = i == cursor->index;
        if (!selected && !c.length && !(c.flags & 4)) continue;
        if (c.fg != previous) { color(canvas, c.fg); previous = c.fg; }
        if (!selected || cursor->shape != Block) drawGlyph(canvas,box,c,text);
        if (selected) {
            // Repaint only the covered part of the glyph in the cursor colors.
            CGContextSaveGState(canvas);
            CGContextClipToRect(canvas,cursorRect(box,cursor));
            color(canvas,cursor->bg);
            CGContextFillRect(canvas,box);
            color(canvas,cursor->fg);
            drawGlyph(canvas,box,c,text);
            CGContextRestoreGState(canvas);
        }
        text += c.length;
    }
}

// Transform vector text before rasterization. Keep the global font and window
// resize increments unchanged. Clip to the dirty band and the split boundary.
void beginWindow(int left, int top, int columns, double scale,
                 int first, int end, int background) {
    Canvas target = currentCanvas();
    CGContextRef ctx = target.context;
    CGContextSaveGState(ctx);
    CGRect clip = CGRectMake(left*CellW, (target.rows-end)*CellH,
                             columns*CellW, (end-first)*CellH);
    CGContextClipToRect(ctx,clip);
    color(ctx,background);
    CGContextFillRect(ctx,clip);
    CGContextTranslateCTM(ctx,left*CellW,(target.rows-top)*CellH);
    CGContextScaleCTM(ctx,scale,scale);
    CGContextTranslateCTM(ctx,0,-target.rows*CellH);
}

void endWindow(void) { CGContextRestoreGState(currentCanvas().context); }
