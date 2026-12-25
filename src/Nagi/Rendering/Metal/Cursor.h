#pragma once
#import <Metal/Metal.h>

// Layout matches FrameRenderer.CursorSmear. All lengths are in grid cells.
typedef struct {
    double x, y, width;
    int targetX, targetY, targetWidth, shape, percentage, background;
} CursorSmear;

id<MTLRenderPipelineState> createCursorPipeline(id<MTLDevice> device, MTLPixelFormat format);
void drawCursorSmear(id<MTLCommandBuffer> command, id<MTLTexture> destination,
                     id<MTLRenderPipelineState> pipeline, CursorSmear cursor);
