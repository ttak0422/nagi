#pragma once
#import <CoreGraphics/CoreGraphics.h>

enum { CellW = 10, CellH = 21, Scale = 2 };

// Borrowed by the text and image passes on the RPC reader thread.
typedef struct {
    CGContextRef context;
    int rows;
} Canvas;

Canvas currentCanvas(void);
