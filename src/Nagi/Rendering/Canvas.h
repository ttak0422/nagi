#pragma once
#import <CoreGraphics/CoreGraphics.h>

enum { Scale = 2 };
extern int CellW, CellH;
void updateCellSize(int width, int height, int snapWindow);

// Borrowed by the text and image passes on the RPC reader thread.
typedef struct {
    CGContextRef context;
    int rows;
} Canvas;

Canvas currentCanvas(void);
