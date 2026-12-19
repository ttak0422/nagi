#pragma once
#import <CoreGraphics/CoreGraphics.h>

enum { Scale = 2 };
extern int CellW, CellH;
void updateCellSize(int width, int height, int snapWindow);

// Snap shared edges, never the row height. Adjacent slices and background
// fills must agree on which device pixel belongs to the next row.
static inline CGRect pixelAlignedRow(CGContextRef ctx, CGRect row) {
    CGAffineTransform t = CGContextGetCTM(ctx);
    if (t.d == Scale) return row;
    CGFloat first = round(CGRectGetMinY(row) * t.d + t.ty);
    CGFloat last = round(CGRectGetMaxY(row) * t.d + t.ty);
    row.origin.y = (first - t.ty) / t.d;
    row.size.height = (last - first) / t.d;
    return row;
}

// Borrowed by the text and image passes on the RPC reader thread.
typedef struct {
    CGContextRef context;
    int rows;
} Canvas;

Canvas currentCanvas(void);
