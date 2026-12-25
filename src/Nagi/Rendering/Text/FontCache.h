#pragma once
#import <Foundation/Foundation.h>

__private_extern__ CGFloat fontBaseline(void);
__private_extern__ NSCache<NSData *, id> *rowCache(CGContextRef canvas);

// ARC owns the shaped lines. The drawing pass borrows them as CTLineRef.
__private_extern__ id glyphLine(const unichar *chars, int length, int style);
__private_extern__ id headingLine(const unichar *text, int length, const uint8_t *styles);
