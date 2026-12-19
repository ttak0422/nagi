#pragma once
#import <CoreGraphics/CoreGraphics.h>

enum { Scale = 2 };
extern int CellW, CellH;
void updateCellSize(int width, int height, int snapWindow);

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
