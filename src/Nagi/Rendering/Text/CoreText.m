#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import "Rendering/Canvas.h"
#import "BoxDrawing.h"
#import "FontCache.h"

static void color(CGContextRef canvas, int rgb) {
    CGContextSetRGBFillColor(canvas, ((rgb>>16)&255)/255., ((rgb>>8)&255)/255., (rgb&255)/255., 1);
}

enum { ShadowMargin = -1, Wallpaper = -2 };
static void fillBackground(CGContextRef ctx, CGRect rect, int bg) {
    if (bg == ShadowMargin) return;
    if (bg == Wallpaper) CGContextClearRect(ctx,rect);
    else {
        color(ctx,bg);
        CGContextFillRect(ctx,rect);
    }
}

// Layout matches RowRenderer.DrawCell. The UTF-16 data is borrowed for this call only.
typedef struct { int width, fg, bg, flags, length, iconColumns, fill, selectionStart, selectionEnd; } DrawCell;

// Layout matches RowRenderer.DrawCursor.
typedef struct { int index, fg, bg, shape, percentage, start, end; } DrawCursor;

// Layout matches RowRenderer.WordBox. A negative heading denotes grid columns.
typedef struct { int start, end, color, heading; } WordBox;
typedef struct { const WordBox *data; int count; } WordBoxes;

static void outlineWord(CGContextRef ctx, CGRect bounds, CGFloat x1, CGFloat x2, int rgb) {
    CGFloat left = MAX(CGRectGetMinX(bounds) + 0.75, MIN(x1,x2) - 1.25);
    CGFloat right = MIN(CGRectGetMaxX(bounds) - 0.75, MAX(x1,x2) + 1.25);
    CGRect rect = CGRectMake(left, CGRectGetMinY(bounds) + 1, right-left, CGRectGetHeight(bounds)-2);
    if (CGRectIsEmpty(rect)) return;
    CGFloat radius = MIN(3.5, MIN(rect.size.width, rect.size.height)/2);
    CGPathRef path = CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
    CGContextSetLineWidth(ctx, 1.5);
    CGContextSetRGBStrokeColor(ctx, ((rgb>>16)&255)/255., ((rgb>>8)&255)/255., (rgb&255)/255., 1);
    CGContextAddPath(ctx, path);
    CGContextStrokePath(ctx);
    CGPathRelease(path);
}

// Initialized before the first frame, then owned by the rendering thread.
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
static void drawHeading(CGContextRef canvas, CGRect box, DrawCell c, const unichar *text, const uint8_t *styles,
                        const DrawCursor *cursor, WordBoxes marks, int index) {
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
    // Use the same shaped offsets in both clips. Draw in unscaled coordinates
    // so a large heading keeps the same stroke weight as the surrounding text.
    for (int i = 0; i < marks.count; i++) {
        WordBox b = marks.data[i];
        if (b.heading != index || b.start >= c.length) continue;
        CGFloat x1 = CTLineGetOffsetForStringIndex(title,b.start,NULL);
        CGFloat x2 = CTLineGetOffsetForStringIndex(title,MIN(b.end,c.length),NULL);
        CGFloat h = MIN(2*CellH,ink.size.height*scale + 9);
        CGRect bounds = CGRectMake(box.origin.x,center-h/2,box.size.width,h);
        CGContextSaveGState(canvas);
        CGContextClipToRect(canvas,box);
        outlineWord(canvas,bounds,box.origin.x+(left+x1)*scale,box.origin.x+(left+x2)*scale,b.color);
        CGContextRestoreGState(canvas);
    }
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

static int paintRow(CGContextRef canvas, int column, int bottom, double now, const DrawCell *cells, int count,
                    const unichar *text, const uint8_t *styles, const DrawCursor *cursor, WordBoxes marks) {
    int delay = 0;
    const unichar *base = text;
    CGRect band = pixelAlignedRow(canvas, CGRectMake(0,bottom,0,CellH));
    // Fill each contiguous background in one operation before drawing the glyphs.
    for (int i=0, x=column; i<count;) {
        int bg = cells[i].bg, start = x;
        do { x += cells[i++].width; } while (i<count && cells[i].bg == bg);
        fillBackground(canvas,CGRectMake(start*CellW,band.origin.y,(x-start)*CellW,band.size.height),bg);
    }
    // Paint rounded spans behind the existing shaped glyphs.
    for (int i=0, x=column; i<count;) {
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
    for (int i=0, x=column; i<count; i++) {
        DrawCell c = cells[i];
        CGRect box = CGRectMake(x*CellW,bottom,c.width*CellW,CellH);
        x += c.width;
        BOOL selected = cursor && i == cursor->index;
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
            else drawHeading(canvas,box,c,text,styles+(text-base),selected ? cursor : NULL,marks,i);
            text += c.length;
            continue;
        }
        if (!selected || cursor->shape != Block) drawGlyph(canvas,box,c,text);
        if (selected) {
            // Repaint only the covered part of the glyph in the cursor colors.
            CGContextSaveGState(canvas);
            CGRect caret = {box.origin, cursorSize(box.size,cursor->shape,cursor->percentage)};
            CGContextClipToRect(canvas,caret);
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

// Reuse the ink at any integral pixel offset, before drawing images and
// overlays. The key owns a copy of the resolved cells and their UTF-16 text.
static BOOL drawStrip(CGContextRef canvas, CGRect rect, const DrawCell *cells, int count,
                      const unichar *text, int length, BOOL populate, BOOL transparent) {
    NSCache *cache = rowCache(canvas);
    // Only the rendering thread uses this scratch key. Copy it on insertion.
    static NSMutableData *key;
    if (!key) key = [NSMutableData new];
    key.length = 0;
    [key appendBytes:&count length:sizeof(count)];
    [key appendBytes:text length:length*sizeof(*text)];
    [key appendBytes:cells length:count*sizeof(*cells)];
    id image = [cache objectForKey:key];
    if (!image) {
        if (!populate) return NO;
        size_t w = rect.size.width*Scale, h = CellH*Scale;
        CGContextRef buffer = CGBitmapContextCreate(NULL,w,h,8,w*4,CGBitmapContextGetColorSpace(canvas),
            kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
        if (!buffer) return NO;
        CGContextScaleCTM(buffer,Scale,Scale);
        paintRow(buffer,0,0,0,cells,count,text,NULL,NULL,(WordBoxes){0});
        image = CFBridgingRelease(CGBitmapContextCreateImage(buffer));
        CGContextRelease(buffer);
        if (!image) return NO;
        [cache setObject:image forKey:[key copy] cost:w*h*4 + key.length];
    }
    // Replace the previous row's ink even where the cached strip is clear.
    if (transparent) CGContextSetBlendMode(canvas,kCGBlendModeCopy);
    CGContextDrawImage(canvas,rect,(__bridge CGImageRef)image);
    if (transparent) CGContextSetBlendMode(canvas,kCGBlendModeNormal);
    return YES;
}

static BOOL drawCachedRow(CGContextRef canvas, int bottom, const DrawCell *cells, int count,
                          const unichar *text, const DrawCursor *cursor) {
    enum { StripColumns = 32 };
    if (!count || CGContextGetCTM(canvas).a != Scale) return NO;
    int total = count, columns = 0;
    BOOL transparent = NO;
    for (int i = 0; i < count; i++) {
        if (cells[i].bg == ShadowMargin || cells[i].flags >> 8) return NO;
        if (cells[i].bg == Wallpaper) transparent = YES;
        columns += cells[i].width;
    }
    // Keep the uniform empty tail out of the bitmap, especially on wide screens.
    int bg = cells[count-1].bg;
    while (count && cells[count-1].bg == bg && !cells[count-1].length &&
           !(cells[count-1].flags & (4 | 8)) && (count == 1 || cells[count-2].iconColumns != 2))
        count--;
    if (cursor->index >= 0) {
        if (count <= StripColumns) return NO;
        count = MAX(count,cursor->index+1);
    }

    // A changing line number should invalidate only the first strip. Keep
    // wide glyphs and icons that borrow an adjacent space in one piece.
    int x = 0;
    for (int i = 0; i < count;) {
        int start = i, width = 0, length = 0;
        do {
            width += cells[i].width;
            length += cells[i++].length;
        } while (i < count && (width < StripColumns || cells[i-1].iconColumns == 2));
        CGRect rect = CGRectMake(x*CellW,bottom,width*CellW,CellH);
        // Keep the caret out of the cache. Typing shifts the suffix on every
        // edit, so reuse existing strips there without caching new ones.
        BOOL selected = cursor->index >= start && cursor->index < i;
        BOOL populate = cursor->index < 0 || cursor->index >= i;
        if (selected || !drawStrip(canvas,rect,cells+start,i-start,text,length,populate,transparent)) {
            // On a cache miss draw the remaining text in a single pass.
            DrawCursor local = *cursor;
            local.index -= start;
            int end = selected ? i : total;
            paintRow(canvas,x,bottom,0,cells+start,end-start,text,NULL,&local,(WordBoxes){0});
            if (!selected) return YES;
        }
        text += length;
        x += width;
    }
    if (columns > x) {
        fillBackground(canvas,CGRectMake(x*CellW,bottom,(columns-x)*CellW,CellH),bg);
    }
    return YES;
}

int drawRow(double now, int y, const DrawCell *cells, int count, const unichar *text, const uint8_t *styles,
            const DrawCursor *cursor, const WordBox *boxes, int boxCount, int columns) {
    Canvas target = currentCanvas();
    int bottom = (target.rows-y-1)*CellH;
    CGContextRef ctx = target.context;
    int delay = 0;
    if (!drawCachedRow(ctx,bottom,cells,count,text,cursor))
        delay = paintRow(ctx,0,bottom,now,cells,count,text,styles,cursor,(WordBoxes){boxes,boxCount});
    if (!boxCount) return delay;
    // Use the same clip and fractional scroll offset as the painted text.
    CGRect row = pixelAlignedRow(ctx, CGRectMake(0,bottom,columns*CellW,CellH));
    CGContextSaveGState(ctx);
    for (int i = 0; i < boxCount; i++) {
        WordBox b = boxes[i];
        if (b.heading < 0) outlineWord(ctx,row,b.start*CellW,b.end*CellW,b.color);
    }
    CGContextRestoreGState(ctx);
    return delay;
}

static const CGFloat shadowExtent = 10;

// Layout and values match FrameRenderer.WindowPaint and FrameKind.
typedef struct { int width, height, kind, fg, bg, blend; } WindowPaint;
enum { Cells, Single, Rounded, Bold, Double, Solid, Shadow };

// Use the same path on every dirty band, including bands that intersect only
// the shadow. Work in screen points so zoom never changes the stroke width.
static void beginFloatFrame(CGContextRef ctx, CGRect bounds, const WindowPaint *paint) {
    CGFloat pixel = 1.0 / Scale;
    CGFloat radius = paint->kind == Rounded ? MIN(8, MIN(bounds.size.width, bounds.size.height) / 2) : 0;
    CGFloat inset = pixel;
    if (paint->kind == Bold) inset = 2*pixel;
    if (paint->kind == Double) inset = 4*pixel;
    if (paint->kind == Solid || paint->kind == Shadow) inset = 0;
    // At extreme zoom-out keep the strokes inside the available border cells.
    if (inset > MIN(bounds.size.width/paint->width,bounds.size.height/paint->height)) inset = pixel;
    CGPathRef outer = radius ? CGPathCreateWithRoundedRect(bounds,radius,radius,NULL)
                             : CGPathCreateWithRect(bounds,NULL);
    CGContextSaveGState(ctx);
    BOOL shadowOnly = paint->kind == Shadow;
    int rgb = shadowOnly ? paint->bg : 0;
    CGFloat alpha = shadowOnly ? 1 - paint->blend / 100.0 : 0.22;
    CGColorRef shadow = CGColorCreateSRGB(((rgb>>16)&255)/255.,((rgb>>8)&255)/255.,(rgb&255)/255.,alpha);
    CGContextSetShadowWithColor(ctx,CGSizeMake(shadowOnly ? 2*Scale : 0,-2*Scale),5*Scale,shadow);
    CGColorRelease(shadow);
    color(ctx,inset ? paint->fg : paint->bg);
    // Quartz blurs the whole clip, even where opaque window content will cover
    // it. Restrict the shadow to four non-overlapping strips around the rim.
    CGRect clip = CGContextGetClipBoundingBox(ctx);
    CGRect remaining = CGRectInset(bounds,-shadowExtent,-shadowExtent);
    CGFloat rim = shadowExtent + MAX(ceil(radius),MAX(inset,pixel));
    const CGRectEdge edges[] = { CGRectMinYEdge, CGRectMaxYEdge, CGRectMinXEdge, CGRectMaxXEdge };
    for (int i=0; i<4; i++) {
        CGRect strip;
        CGRectDivide(remaining,&strip,&remaining,rim,edges[i]);
        if (!CGRectIntersectsRect(strip,clip)) continue;
        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx,strip);
        CGContextAddPath(ctx,outer);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);
    }
    CGPathRelease(outer);
    CGContextRestoreGState(ctx);

    if (shadowOnly) return; // The reserved bottom row can also contain a footer.
    if (paint->kind == Double && inset == 4*pixel) {
        // Two one-pixel strokes separated by the actual border background.
        color(ctx,paint->bg);
        CGContextAddRect(ctx,CGRectInset(bounds,pixel,pixel));
        CGContextAddRect(ctx,CGRectInset(bounds,3*pixel,3*pixel));
        CGContextEOFillPath(ctx);
    }
    CGRect inside = CGRectInset(bounds,inset,inset);
    if (radius > inset) {
        CGPathRef inner = CGPathCreateWithRoundedRect(inside,radius-inset,radius-inset,NULL);
        CGContextAddPath(ctx,inner);
        CGContextClip(ctx);
        CGPathRelease(inner);
    } else CGContextClipToRect(ctx,inside);
}

// Transform vector text before rasterization. Keep the global font and window
// resize increments unchanged. Clip to the dirty band and the split boundary.
void beginWindow(int left, int top, int columns, double scale,
                 int first, int end, const WindowPaint *paint) {
    Canvas target = currentCanvas();
    CGContextRef ctx = target.context;
    CGContextSaveGState(ctx);
    CGRect clip = CGRectMake(left*CellW, (target.rows-end)*CellH,
                             columns*CellW, (end-first)*CellH);
    if (paint->kind != Cells) {
        // 'shadow' uses the last column and row for the effect, with no top or left padding.
        BOOL reserved = paint->kind == Shadow;
        CGFloat w = round((paint->width-reserved)*CellW*scale*Scale)/Scale;
        CGFloat h = round((paint->height-reserved)*CellH*scale*Scale)/Scale;
        if (reserved) {
            CGFloat width = round(paint->width*CellW*scale*Scale)/Scale;
            CGFloat height = round(paint->height*CellH*scale*Scale)/Scale;
            CGRect grid = CGRectMake(left*CellW,(target.rows-top)*CellH-height,width,height);
            CGContextClipToRect(ctx,CGRectIntersection(clip,grid));
        } else CGContextClipToRect(ctx,CGRectInset(clip,-shadowExtent,0));
        beginFloatFrame(ctx,CGRectMake(left*CellW,(target.rows-top)*CellH-h,w,h),paint);
    } else {
        CGContextClipToRect(ctx,clip);
        // Ordinary rows already replace the entire clip.
        if (scale != 1 || columns > paint->width || end > top + paint->height) {
            fillBackground(ctx,clip,paint->bg);
        }
    }
    CGContextTranslateCTM(ctx,left*CellW,(target.rows-top)*CellH);
    CGContextScaleCTM(ctx,scale,scale);
    CGContextTranslateCTM(ctx,0,-target.rows*CellH);
}

void endWindow(void) { CGContextRestoreGState(currentCanvas().context); }

// Apply the same pixel-aligned translation to text, images and cursor. Clip
// first so neither incoming nor outgoing rows move the winbar or float frame.
void beginViewport(int left, int top, int right, int bottom, double offset) {
    Canvas target = currentCanvas();
    CGContextRef ctx = target.context;
    CGContextSaveGState(ctx);
    CGAffineTransform t = CGContextGetCTM(ctx);
    CGRect body = CGRectMake(left*CellW,(target.rows-bottom)*CellH,
                             (right-left)*CellW,(bottom-top)*CellH);
    alignCellSpan(&body.origin.x,&body.size.width,t.a,t.tx);
    CGContextClipToRect(ctx,pixelAlignedRow(ctx,body));
    CGContextTranslateCTM(ctx,0,-round(offset*CellH*t.d)/t.d);
}
