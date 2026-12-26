#import "Crt.h"
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <QuartzCore/CABase.h>

static id<MTLComputePipelineState> pipelines[2], lightPipelines[2];
static MPSImageGaussianBlur *blur;
static id<MTLTexture> composite, highlights, glow, history;
static uint64_t glowVersion;
static CFTimeInterval lastFade;

// Specialize on whether RGB is needed, never on the blend amount.
static void createPipelines(id<MTLDevice> device, bool colored) {
    static const unsigned char shader[] = {
#embed "Crt.metal"
    };
    static id<MTLLibrary> library;
    NSError *error = nil;
    if (!library) {
        NSString *source = [[NSString alloc] initWithBytes:shader length:sizeof(shader)
                                                 encoding:NSUTF8StringEncoding];
        library = [device newLibraryWithSource:source options:nil error:&error];
    }
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    [values setConstantValue:&colored type:MTLDataTypeBool atIndex:0];
    id<MTLFunction> kernel = [library newFunctionWithName:@"crt" constantValues:values error:&error];
    if (kernel) pipelines[colored] = [device newComputePipelineStateWithFunction:kernel error:&error];
    if (!pipelines[colored]) { NSLog(@"Nagi: CRT unavailable: %@",error); return; }
    kernel = [library newFunctionWithName:@"highlights" constantValues:values error:&error];
    if (kernel) lightPipelines[colored] = [device newComputePipelineStateWithFunction:kernel error:&error];
    if (!lightPipelines[colored]) NSLog(@"Nagi: diffuse CRT glow unavailable: %@",error);
}

static id<MTLTexture> lightTexture(id<MTLDevice> device, MTLPixelFormat format, NSUInteger width, NSUInteger height) {
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
        format width:width height:height mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    return [device newTextureWithDescriptor:desc];
}

// Blur in source coordinates at quarter resolution.
static void prepareGlow(id<MTLDevice> device, MTLPixelFormat format, NSUInteger width, NSUInteger height) {
    if (glow) return;
    if (!blur) {
        blur = [[MPSImageGaussianBlur alloc] initWithDevice:device sigma:2.5f];
        if (!blur) return;
        blur.edgeMode = MPSImageEdgeModeClamp;
    }
    highlights = lightTexture(device,format,(width+3)/4,(height+3)/4);
    if (highlights) glow = lightTexture(device,format,(width+3)/4,(height+3)/4);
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
    static dispatch_once_t once[2];
    bool colored = options.chroma > 0;
    dispatch_once(&once[colored], ^{ createPipelines(source.device,colored); });
    if (!pipelines[colored]) return nil;
    // The first channel is the monochrome beam. Only color needs three more.
    MTLPixelFormat format = colored ? MTLPixelFormatRGBA16Float : MTLPixelFormatR16Float;
    if (!options.bloom || glow.pixelFormat != format) {
        highlights = nil;
        glow = nil;
    }
    if (options.bloom && lightPipelines[colored]) prepareGlow(source.device,format,width,height);
    if (curvature != options.curvature) lastFade = -1;
    curvature = options.curvature;
    // Metal still requires a binding when the shader skips persistence.
    NSUInteger w = options.burnIn ? width : 1, h = options.burnIn ? height : 1;
    if (history.width != w || history.height != h || history.pixelFormat != format) {
        history = lightTexture(source.device,format,w,h);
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
    bool colored = options.chroma > 0;
    id<MTLComputePipelineState> pipeline = pipelines[colored];
    // Afterglow and noise ticks reuse the last blur. Cursor smears change
    // the composite independently of the bitmap, including when they end.
    if (glow && (source == composite || glowVersion != bitmapVersion)) {
        id<MTLComputePipelineState> lightPipeline = lightPipelines[colored];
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
        float chroma;
    } screen = {rgb(options.color), rgb(options.background), rgb(background),
        options.bloom, options.burnIn, warp,
        options.scanlines, options.noise, options.flickering, options.jitter,
        decay, options.vignette, options.rgbShift, glow ? 1.f : 0.f,
        (uint32_t)(uint64_t)(now * 1000) * 2654435761u, options.chroma};
    [encoder setComputePipelineState:pipeline];
    [encoder setTexture:source atIndex:0];
    [encoder setTexture:output atIndex:1];
    [encoder setTexture:glow ?: source atIndex:2];
    [encoder setTexture:history atIndex:3];
    [encoder setBytes:&screen length:sizeof(screen) atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(output.width,output.height,1)
       threadsPerThreadgroup:MTLSizeMake(pipeline.threadExecutionWidth, 4, 1)];
    [encoder endEncoding];
    return YES;
}
