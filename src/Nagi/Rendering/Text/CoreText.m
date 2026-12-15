#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import "Rendering/Canvas.h"

static NSCache<NSString *, id> *lines;

static void color(CGContextRef canvas, int rgb) {
    CGContextSetRGBFillColor(canvas, ((rgb>>16)&255)/255., ((rgb>>8)&255)/255., (rgb&255)/255., 1);
}
// Layout matches RowRenderer.DrawCell. The UTF-16 data is borrowed for this call only.
typedef struct { int width, fg, bg, flags, length; } DrawCell;

static id glyphLine(const unichar *chars, int length, int style) {
    static id ascii[4][128];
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
        NSString *font = (@[@"Menlo",@"Menlo-Bold",@"Menlo-Italic",@"Menlo-BoldItalic"])[style];
        NSDictionary *attrs = @{NSFontAttributeName:[NSFont fontWithName:font size:16],
            (__bridge NSString *)kCTForegroundColorFromContextAttributeName:@YES};
        NSAttributedString *s = [[NSAttributedString alloc] initWithString:text attributes:attrs];
        line = CFBridgingRelease(CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s));
        if (simple) ascii[style][chars[0]] = line;
        else [lines setObject:line forKey:key];
    }
    return line;
}

void drawRow(int y, const DrawCell *cells, int count, const unichar *text) {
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
        if (!c.length && !(c.flags & 4)) continue;
        if (c.fg != previous) { color(canvas, c.fg); previous = c.fg; }
        if (c.flags & 4) CGContextFillRect(canvas,CGRectMake(box.origin.x,bottom+2,box.size.width,1));
        if (!c.length) continue;
        CGContextSaveGState(canvas);
        CGContextClipToRect(canvas,box);
        CGContextSetTextPosition(canvas,box.origin.x,bottom+5);
        CTLineDraw((__bridge CTLineRef)glyphLine(text,c.length,c.flags & 3),canvas);
        CGContextRestoreGState(canvas);
        text += c.length;
    }
}
