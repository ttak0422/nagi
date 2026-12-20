#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import "Rendering/Canvas.h"
#import "BoxDrawing.h"
#import "FontCache.h"

static void color(CGContextRef canvas, int rgb) {
    CGContextSetRGBFillColor(canvas, ((rgb>>16)&255)/255., ((rgb>>8)&255)/255., (rgb&255)/255., 1);
}
// Layout matches RowRenderer.DrawCell. The UTF-16 data is borrowed for this call only.
typedef struct { int width, fg, bg, flags, length, iconColumns, fill, selectionStart, selectionEnd; } DrawCell;

// Layout and shape values match RowRenderer.DrawCursor and CursorShape.
typedef struct { int index, fg, bg, shape, percentage, start, end; } DrawCursor;
enum { Block = 0, Vertical = 1, Horizontal = 2 };

// Initialized once before the first frame. Index by the Markdown heading level.
static CGFloat headingScales[7];

void setHeadingScales(double h1, double h2, double h3, double h4, double h5, double h6) {
    headingScales[1] = h1;
    headingScales[2] = h2;
    headingScales[3] = h3;
    headingScales[4] = h4;
    headingScales[5] = h5;
    headingScales[6] = h6;
}

// Render the same shaped line through two adjacent row clips. Each half can
// scroll offscreen or be repainted independently without an extra texture.
static void drawHeading(CGContextRef canvas, CGRect box, DrawCell c, const unichar *text, const uint8_t *styles, const DrawCursor *cursor) {
    int heading = c.flags >> 8;
    id line = headingLine(text,c.length,styles);
    CTLineRef title = (__bridge CTLineRef)line;
    CGRect ink = CTLineGetBoundsWithOptions(title,kCTLineBoundsUseGlyphPathBounds);
    if (CGRectIsEmpty(ink)) return;
    CGFloat scale = MIN(headingScales[heading & 7], MIN(box.size.width/ink.size.width, 2*CellH/ink.size.height));
    CGFloat center = (heading & 8) ? CGRectGetMaxY(box) : CGRectGetMinY(box);
    CGContextSaveGState(canvas);
    CGContextClipToRect(canvas,box);
    CGContextTranslateCTM(canvas,box.origin.x,center);
    CGContextScaleCTM(canvas,scale,scale);
    CGFloat left = -CGRectGetMinX(ink), baselineY = -CGRectGetMidY(ink);
    CGFloat height = MIN(2*CellH/scale,MAX(ink.size.height,CellH));
    if (c.selectionStart < c.length && c.selectionEnd > c.selectionStart) {
        CGFloat a = CTLineGetOffsetForStringIndex(title,c.selectionStart,NULL);
        CGFloat b = CTLineGetOffsetForStringIndex(title,MIN(c.length,c.selectionEnd),NULL);
        color(canvas,c.fill);
        CGContextFillRect(canvas,CGRectMake(left+MIN(a,b),-height/2,fabs(b-a),height));
        color(canvas,c.fg);
    }
    CGContextSetTextPosition(canvas,left,baselineY);
    CTLineDraw(title,canvas);
    for (int i=0; i<c.length;) {
        if (!(styles[i] & 8)) { i++; continue; }
        int start = i++;
        while (i < c.length && (styles[i] & 8)) i++;
        CGFloat a = CTLineGetOffsetForStringIndex(title,start,NULL);
        CGFloat b = CTLineGetOffsetForStringIndex(title,i,NULL);
        CGContextFillRect(canvas,CGRectMake(left+MIN(a,b),-0.5,fabs(b-a),1));
    }
    if (cursor) {
        // Use the shaped text's UTF-16 offsets, including wide and combined characters.
        CGFloat x = CTLineGetOffsetForStringIndex(title,MIN(c.length,cursor->start),NULL);
        CGFloat end = CTLineGetOffsetForStringIndex(title,MIN(c.length,cursor->end),NULL);
        CGFloat width = fabs(end-x);
        if (width == 0) width = CellW;
        CGRect caret = CGRectMake(MAX(0,left+MIN(x,end)), -height/2, width, height);
        CGFloat fraction = cursor->percentage/100.;
        if (cursor->end == 0 || cursor->shape == Vertical)
            caret.size.width = cursor->end == 0 ? 1 : MAX(1,width*fraction);
        else if (cursor->shape == Horizontal)
            caret.size.height = MAX(1,height*fraction);
        CGContextClipToRect(canvas,caret);
        color(canvas,cursor->bg);
        CGContextFillRect(canvas,caret);
        color(canvas,cursor->fg);
        CGContextSetTextPosition(canvas,left,baselineY);
        CTLineDraw(title,canvas);
    }
    CGContextRestoreGState(canvas);
}

static void drawGlyph(CGContextRef canvas, CGRect box, DrawCell c, const unichar *text) {
    CGFloat bottom = box.origin.y;
    if (c.flags & 4) CGContextFillRect(canvas,CGRectMake(box.origin.x,bottom+2,box.size.width,1));
    if (c.flags & 8) CGContextFillRect(canvas,CGRectMake(box.origin.x,round(CGRectGetMidY(box)),box.size.width,1));
    if (!c.length) return;
    if (c.length == 1 && text[0] >= 0x2500 && drawBoxCharacter(canvas,box,text[0])) return;
    CGContextSaveGState(canvas);
    id line = glyphLine(text,c.length,c.flags & 3);
    if (c.iconColumns) box.size.width = c.iconColumns * CellW;
    CGContextClipToRect(canvas,box);
    CGFloat left = box.origin.x, originY = bottom + fontBaseline();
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

static void drawTag(CGContextRef canvas, CGRect box, DrawCell c, const unichar *text) {
    int key = c.flags >> 8;
    BOOL outline = key & 32;
    CGRect rect = CGRectInset(box, 0.5, 1.5);
    CGFloat radius = MIN(key & 31, MIN(rect.size.width,rect.size.height)/2);
    CGContextSaveGState(canvas);
    CGPathRef path = CGPathCreateWithRoundedRect(rect,radius,radius,NULL);
    CGContextAddPath(canvas,path);
    CGPathRelease(path);
    if (outline) {
        CGContextSetRGBStrokeColor(canvas,((c.fg>>16)&255)/255.,((c.fg>>8)&255)/255.,(c.fg&255)/255.,1);
        CGContextSetLineWidth(canvas,1);
        CGContextStrokePath(canvas);
    } else {
        color(canvas,c.fill);
        CGContextFillPath(canvas);
        color(canvas,c.fg);
    }
    id shaped = glyphLine(text,c.length,1);
    CTLineRef line = (__bridge CTLineRef)shaped;
    CGRect ink = CTLineGetBoundsWithOptions(line,kCTLineBoundsUseGlyphPathBounds);
    if (!CGRectIsEmpty(ink)) {
        CGFloat scale = MIN(0.85,MIN((rect.size.width-2)/ink.size.width,(rect.size.height-3)/ink.size.height));
        CGContextClipToRect(canvas,rect);
        CGContextTranslateCTM(canvas,CGRectGetMidX(rect),CGRectGetMidY(rect));
        CGContextScaleCTM(canvas,scale,scale);
        CGContextSetTextPosition(canvas,-CGRectGetMidX(ink),-CGRectGetMidY(ink));
        CTLineDraw(line,canvas);
    }
    CGContextRestoreGState(canvas);
}

void drawPreview(CGContextRef, CGRect, const unichar *, int, BOOL, int, double, int *);

int drawRow(double now, int y, const DrawCell *cells, int count, const unichar *text, const uint8_t *styles, const DrawCursor *cursor) {
    int delay = 0;
    const unichar *base = text;
    Canvas target = currentCanvas();
    CGContextRef canvas = target.context;
    int bottom = (target.rows-y-1)*CellH;
    CGRect band = pixelAlignedRow(canvas, CGRectMake(0,bottom,0,CellH));
    // Fill each contiguous background in one operation before drawing the glyphs.
    for (int i=0, x=0; i<count;) {
        int bg = cells[i].bg, start = x;
        do { x += cells[i++].width; } while (i<count && cells[i].bg == bg);
        color(canvas, bg);
        CGContextFillRect(canvas,CGRectMake(start*CellW,band.origin.y,(x-start)*CellW,band.size.height));
    }
    // Paint rounded spans behind the existing shaped glyphs.
    for (int i=0, x=0; i<count;) {
        DrawCell c = cells[i++];
        int start = x;
        x += c.width;
        if ((c.flags >> 8) != 81) continue;
        while (i<count && (cells[i].flags >> 8)==81 && cells[i].fill==c.fill)
            x += cells[i++].width;
        CGRect rect = CGRectInset(CGRectMake(start*CellW,bottom,(x-start)*CellW,CellH),0.5,1);
        CGFloat radius = MIN(3,MIN(rect.size.width,rect.size.height)/2);
        CGPathRef path = CGPathCreateWithRoundedRect(rect,radius,radius,NULL);
        color(canvas,c.fill);
        CGContextAddPath(canvas,path);
        CGContextFillPath(canvas);
        CGPathRelease(path);
    }
    int previous = -1;
    for (int i=0, x=0; i<count; i++) {
        DrawCell c = cells[i];
        CGRect box = CGRectMake(x*CellW,bottom,c.width*CellW,CellH);
        x += c.width;
        BOOL selected = i == cursor->index;
        int decoration = c.flags >> 8;
        if (decoration == 82 || decoration == 83) {
            BOOL opening = decoration == 82;
            CGFloat half = CellH / 2.;
            CGFloat radius = MIN(4,MIN(half,box.size.width/2));
            if (opening) box.origin.y -= half;
            else box.origin.y += half;
            CGContextSaveGState(canvas);
            CGContextClipToRect(canvas,CGRectMake(box.origin.x,bottom,box.size.width,CellH));
            CGPathRef path = CGPathCreateWithRoundedRect(box,radius,radius,NULL);
            color(canvas,c.fg);
            CGContextAddPath(canvas,path);
            CGContextFillPath(canvas);
            CGPathRelease(path);
            CGContextRestoreGState(canvas);
            text += c.length;
            continue;
        }
        if (decoration > 16 && decoration <= 80) {
            drawPreview(canvas,box,NULL,0,selected,decoration-16,now,&delay);
            text += c.length;
            continue;
        }
        if (!selected && !c.length && !(c.flags & (4 | 8))) continue;
        if (c.fg != previous) { color(canvas, c.fg); previous = c.fg; }
        if (decoration && decoration != 81 && c.length) {
            if ((c.flags >> 8) >= 128) drawTag(canvas,box,c,text);
            else if ((c.flags >> 8) == 16) drawPreview(canvas,box,text,c.length,selected,0,now,&delay);
            else drawHeading(canvas,box,c,text,styles+(text-base),selected ? cursor : NULL);
            text += c.length;
            continue;
        }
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
    return delay;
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
