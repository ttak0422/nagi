#pragma once
#import <Metal/Metal.h>
#import <simd/simd.h>

// Layout matches FrameRenderer.CrtOptions. Color -1 selects the normal blit.
typedef struct {
    int color, background, fadeMs;
    float bloom, burnIn, curvature, scanlines, noise, flickering, jitter, vignette, rgbShift, chroma;
} CrtOptions;

// Only the serial presenter accesses the pipeline and its working images.
id<MTLTexture> prepareCrt(id<MTLTexture> source, CrtOptions options, BOOL smear);
BOOL drawCrt(id<MTLCommandBuffer> command, id<MTLTexture> source, id<MTLTexture> output,
             CrtOptions options, vector_float2 warp, int background, uint64_t bitmapVersion);
