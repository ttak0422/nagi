#import <Metal/Metal.h>
#import "Rendering/Canvas.h"

int hasInk(id<MTLTexture> texture) {
    uint32_t pixels[CellW*2*Scale*CellH*Scale];
    [texture getBytes:pixels bytesPerRow:CellW*2*Scale*4
        fromRegion:MTLRegionMake2D(0,0,CellW*2*Scale,CellH*Scale) mipmapLevel:0];
    for (size_t i = 1; i < sizeof(pixels)/sizeof(*pixels); i++)
        if (pixels[i] != pixels[0]) return 1;
    return 0;
}

int cellPixel(id<MTLTexture> texture, int x, int y) {
    uint32_t pixel = 0;
    [texture getBytes:&pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(
        x*CellW*Scale+CellW*Scale/2, y*CellH*Scale+CellH*Scale/2, 1, 1) mipmapLevel:0];
    return pixel & 0xffffff;
}
