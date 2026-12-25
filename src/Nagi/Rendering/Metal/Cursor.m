#import "Cursor.h"
#import "Rendering/Canvas.h"
#import <simd/simd.h>

// The ordinary caret, including its clipped and recolored glyph, is already
// in the copied frame. Leave those pixels alone even on diagonal approaches.
id<MTLRenderPipelineState> createCursorPipeline(id<MTLDevice> device, MTLPixelFormat format) {
    NSString *source =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"vertex float4 corner(constant float2 *points [[buffer(0)]], uint i [[vertex_id]]) {\n"
        @"    return float4(points[i], 0, 1);\n"
        @"}\n"
        @"fragment float4 fill(float4 p [[position]], constant float4 &caret [[buffer(0)]],\n"
        @"                     constant float4 &color [[buffer(1)]],\n"
        @"                     constant float3x4 &edges [[buffer(2)]]) {\n"
        @"    if (all(p.xy >= caret.xy) && all(p.xy < caret.zw)) discard_fragment();\n"
        @"    float4 d = edges * float3(p.xy, 1);\n"
        @"    float2 nearest = min(d.xy, d.zw);\n"
        @"    return color * saturate(min(nearest.x, nearest.y) + 0.5f);\n"
        @"}\n";
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [library newFunctionWithName:@"corner"];
    desc.fragmentFunction = [library newFunctionWithName:@"fill"];
    desc.colorAttachments[0].pixelFormat = format;
    desc.colorAttachments[0].blendingEnabled = YES;
    desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    id<MTLRenderPipelineState> pipeline = library ? [device newRenderPipelineStateWithDescriptor:desc error:&error] : nil;
    if (!pipeline) NSLog(@"Nagi: cursor animation unavailable: %@", error);
    return pipeline;
}

// Convert the bottom-aligned Core Graphics caret to top-down device pixels.
static vector_float4 caretRect(double x, double y, double width, CursorSmear cursor) {
    CGSize size = cursorSize(CGSizeMake(width*CellW,CellH),cursor.shape,cursor.percentage);
    float left = x*CellW*Scale, bottom = (y+1)*CellH*Scale;
    return (vector_float4){left, bottom-size.height*Scale, left+size.width*Scale, bottom};
}

void drawCursorSmear(id<MTLCommandBuffer> command, id<MTLTexture> destination,
                     id<MTLRenderPipelineState> pipeline, CursorSmear cursor) {
    vector_float4 head = caretRect(cursor.targetX,cursor.targetY,cursor.targetWidth,cursor);
    vector_float4 tail = caretRect(cursor.x,cursor.y,cursor.width,cursor);
    vector_float2 a = (tail.xy+tail.zw)/2, b = (head.xy+head.zw)/2;
    vector_float2 from = (tail.zw-tail.xy)/2, to = (head.zw-head.xy)/2;

    // Work in caret-sized units. The perpendicular through the head touches
    // opposite sides, rotating smoothly through the corners on a diagonal.
    vector_float2 delta = (b-a)/(from+to);
    float distance = simd_reduce_max(simd_abs(delta));
    if (distance == 0) return;
    vector_float2 direction = delta/distance;
    vector_float2 across = {-direction.y,direction.x};
    // Narrow the trailing edge on long jumps, keeping at least one pixel.
    float taper = fmaxf(1 - 0.6f*fminf(1,distance/4), 0.5f/simd_reduce_min(from));
    vector_float2 edge = across*taper;
    a -= direction*from*(1-simd_abs(edge));
    vector_float2 outline[] = {a-from*edge, a+from*edge, b+to*across, b-to*across};

    // Signed distances to the four edges let the fragment shader smooth only
    // the outermost pixel. Expand the rasterized quad to include that fringe.
    vector_float2 normals[4], corners[4];
    simd_float3x4 edges;
    for (int i = 0; i < 4; i++) {
        vector_float2 v = outline[(i+1)%4] - outline[i];
        if (simd_length_squared(v) < 0.0001f) return;
        normals[i] = simd_normalize((vector_float2){v.y,-v.x});
        edges.columns[0][i] = normals[i].x;
        edges.columns[1][i] = normals[i].y;
        edges.columns[2][i] = -simd_dot(normals[i],outline[i]);
    }
    vector_float2 scale = {2.f/destination.width,-2.f/destination.height};
    const int stripIndex[] = {0,1,3,2};
    for (int i = 0; i < 4; i++) {
        vector_float2 previous = normals[(i+3)%4], next = normals[i];
        vector_float2 offset = (previous+next) * (0.5f/fmaxf(0.01f,1+simd_dot(previous,next)));
        corners[stripIndex[i]] = (outline[i]-offset)*scale + (vector_float2){-1,1};
    }

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = destination;
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
    int rgb = cursor.background;
    vector_float4 color = (vector_float4){(rgb>>16)&255,(rgb>>8)&255,rgb&255,255}/255.f;
    [encoder setRenderPipelineState:pipeline];
    [encoder setVertexBytes:corners length:sizeof(corners) atIndex:0];
    [encoder setFragmentBytes:&head length:sizeof(head) atIndex:0];
    [encoder setFragmentBytes:&color length:sizeof(color) atIndex:1];
    [encoder setFragmentBytes:&edges length:sizeof(edges) atIndex:2];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [encoder endEncoding];
}
