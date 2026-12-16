#pragma once
#import <CoreGraphics/CoreGraphics.h>
#include <stdbool.h>
#include <stdint.h>

// Draw with the current fill color. Return false for font fallback.
bool drawBoxCharacter(CGContextRef canvas, CGRect box, uint16_t ch);
