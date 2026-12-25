#pragma once
#import <CoreGraphics/CoreGraphics.h>

enum { Scale = 2 };
extern int CellW, CellH;
void updateCellSize(int width, int height, int snapWindow);

// Core Text and the Metal overlay must meet on the same device pixel.
// Shape values match CursorShape.
enum { Block = 0, Vertical = 1, Horizontal = 2 };
static inline CGSize cursorSize(CGSize size, int shape, int percentage) {
    CGFloat fraction = percentage / 100.;
    if (shape == Vertical)
        size.width = MAX(1,round(CellW * Scale * fraction)) / (CGFloat)Scale;
    if (shape == Horizontal)
        size.height = MAX(1,round(CellH * Scale * fraction)) / (CGFloat)Scale;
    return size;
}

// Snap shared edges so strokes, image slices and background fills agree
// on which device pixel belongs to the next cell at fractional zoom.
static inline void alignCellSpan(CGFloat *origin, CGFloat *length, CGFloat scale, CGFloat offset) {
    if (scale == Scale) return;
    CGFloat first = round(*origin * scale + offset);
    CGFloat last = round((*origin + *length) * scale + offset);
    *origin = (first - offset) / scale;
    *length = (last - first) / scale;
}

static inline CGRect pixelAlignedRow(CGContextRef ctx, CGRect row) {
    CGAffineTransform t = CGContextGetCTM(ctx);
    alignCellSpan(&row.origin.y,&row.size.height,t.d,t.ty);
    return row;
}

// Borrowed by the text and image passes on the RPC reader thread.
typedef struct {
    CGContextRef context;
    int rows;
} Canvas;

Canvas currentCanvas(void);
