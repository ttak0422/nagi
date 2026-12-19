#pragma once
#import <CoreGraphics/CoreGraphics.h>
#include <stdbool.h>
#include <stdint.h>

// Draw with the current fill color. Return false for font fallback.
bool drawBoxCharacter(CGContextRef canvas, CGRect box, uint16_t ch);

// Centered cell coordinates, with the same line weight as ordinary box drawing.
__private_extern__ void drawBranchCharacter(CGContextRef ctx, uint16_t ch, CGFloat x, CGFloat y, CGFloat unit);
