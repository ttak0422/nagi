#import "Crt.h"
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <QuartzCore/CABase.h>

static id<MTLComputePipelineState> pipeline, lightPipeline;
static MPSImageGaussianBlur *blur;
static id<MTLTexture> composite, highlights, glow;
static uint64_t glowVersion;
static id<MTLBuffer> history;
static CFTimeInterval lastFade;

static void createPipelines(id<MTLDevice> device) {
    static const unsigned char shader[] = {
#embed "Crt.metal"
    };
    NSString *source = [[NSString alloc] initWithBytes:shader length:sizeof(shader)
                                             encoding:NSUTF8StringEncoding];
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    id<MTLFunction> kernel = [library newFunctionWithName:@"crt"];
    if (kernel) pipeline = [device newComputePipelineStateWithFunction:kernel error:&error];
    if (!pipeline) { NSLog(@"Nagi: CRT unavailable: %@",error); return; }
    kernel = [library newFunctionWithName:@"highlights"];
    if (kernel) lightPipeline = [device newComputePipelineStateWithFunction:kernel error:&error];
    if (!lightPipeline) NSLog(@"Nagi: diffuse CRT glow unavailable: %@",error);
}

// Blur in source coordinates at quarter resolution. The same two textures
// serve every frame until the grid changes size or bloom is turned off.
static void prepareGlow(id<MTLDevice> device, NSUInteger width, NSUInteger height) {
    if (!lightPipeline || glow) return;
    if (!blur) {
        blur = [[MPSImageGaussianBlur alloc] initWithDevice:device sigma:2.5f];
        if (!blur) return;
        blur.edgeMode = MPSImageEdgeModeClamp;
    }
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
        MTLPixelFormatR16Float width:(width+3)/4 height:(height+3)/4 mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    highlights = [device newTextureWithDescriptor:desc];
    if (highlights) glow = [device newTextureWithDescriptor:desc];
    if (!glow) highlights = nil;
    glowVersion = 0;
}

// Return the input to the final pass. Only an animated cursor needs a
// separate composition target. Never paint over the shared Core Graphics bitmap.
id<MTLTexture> prepareCrt(id<MTLTexture> source, CrtOptions options, BOOL smear) {
    static NSUInteger width, height;
    static float curvature;
    if (options.color < 0 || width != source.width || height != source.height) {
        highlights = nil;
        glow = nil;
        composite = nil;
        history = nil;
        if (options.color < 0) return nil;
        width = source.width;
        height = source.height;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{ createPipelines(source.device); });
    if (!pipeline) return nil;
    if (options.bloom) prepareGlow(source.device,width,height);
    else if (glow) {
        highlights = nil;
        glow = nil;
    }
    if (curvature != options.curvature) lastFade = -1;
    curvature = options.curvature;
    // Metal requires a writable buffer binding even when the shader skips
    // persistence. Keep just one element bound in that case.
    NSUInteger length = (options.burnIn ? width*height : 1) * sizeof(__fp16);
    if (history.length != length) {
        history = [source.device newBufferWithLength:length options:MTLResourceStorageModePrivate];
        if (!history) return nil;
        lastFade = -1;
    }
    if (!smear) return source;
    if (!composite) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
            source.pixelFormat width:width height:height mipmapped:NO];
        desc.storageMode = MTLStorageModePrivate;
        desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        composite = [source.device newTextureWithDescriptor:desc];
    }
    return composite;
}

static vector_float4 rgb(int value) {
    return (vector_float4){(value>>16)&255, (value>>8)&255, value&255, 255}/255.f;
}

BOOL drawCrt(id<MTLCommandBuffer> command, id<MTLTexture> source, id<MTLTexture> output,
             CrtOptions options, vector_float2 warp, int background, uint64_t bitmapVersion) {
    // Afterglow and noise ticks reuse the last blur. Cursor smears change
    // the composite independently of the bitmap, including when they end.
    if (glow && (source == composite || glowVersion != bitmapVersion)) {
        id<MTLComputeCommandEncoder> extract = [command computeCommandEncoder];
        if (!extract) return NO;
        vector_float4 bg = rgb(background);
        [extract setComputePipelineState:lightPipeline];
        [extract setTexture:source atIndex:0];
        [extract setTexture:highlights atIndex:1];
        [extract setBytes:&bg length:sizeof(bg) atIndex:0];
        [extract dispatchThreads:MTLSizeMake(highlights.width,highlights.height,1)
           threadsPerThreadgroup:MTLSizeMake(lightPipeline.threadExecutionWidth,4,1)];
        [extract endEncoding];
        [blur encodeToCommandBuffer:command sourceTexture:highlights destinationTexture:glow];
        glowVersion = source == composite ? 0 : bitmapVersion;
    }
    id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
    if (!encoder) return NO;
    CFTimeInterval now = CACurrentMediaTime();
    // Decay over eight half-lives. -1 means no previous image, 0 means
    // a steady image that kept exciting the phosphor while the editor slept.
    float decay = 0;
    if (options.fadeMs && lastFade >= 0)
        decay = lastFade == 0 ? 1 : exp2(-8000 * (now-lastFade) / options.fadeMs);
    lastFade = options.fadeMs ? now : 0;
    struct {
        vector_float4 tint, glass, normal;
        float bloom, burnIn;
        vector_float2 warp;
        float scanlines, noise, flickering, jitter, decay, vignette, rgbShift, diffuse;
        uint32_t frame;
    } screen = {rgb(options.color), rgb(options.background), rgb(background),
        options.bloom, options.burnIn, warp,
        options.scanlines, options.noise, options.flickering, options.jitter,
        decay, options.vignette, options.rgbShift, glow ? 1.f : 0.f,
        (uint32_t)(uint64_t)(now * 1000) * 2654435761u};
    [encoder setComputePipelineState:pipeline];
    [encoder setTexture:source atIndex:0];
    [encoder setTexture:output atIndex:1];
    [encoder setTexture:glow ?: source atIndex:2];
    [encoder setBytes:&screen length:sizeof(screen) atIndex:0];
    [encoder setBuffer:history offset:0 atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(output.width,output.height,1)
       threadsPerThreadgroup:MTLSizeMake(pipeline.threadExecutionWidth, 4, 1)];
    [encoder endEncoding];
    return YES;
}
