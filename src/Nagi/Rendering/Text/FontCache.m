#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import "Rendering/Canvas.h"
#import "FontCache.h"

int CellW = 10, CellH = 21;
void getCellSize(int *width, int *height) {
    *width = CellW;
    *height = CellH;
}
static CGFloat baseline = 5;
static NSCache<NSString *, id> *lines;
static NSCache<NSData *, id> *rows;
static id ascii[4][128];
static NSFont *fonts[4];

// Borrowed until the next guifont update.
void *currentFont(void) { return (__bridge void *)fonts[0]; }

int setGuiFont(const char *family, double size, int snapWindow) {
    __block BOOL applied = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        NSString *name = *family ? [NSString stringWithUTF8String:family] : @"Menlo";
        NSFontManager *manager = NSFontManager.sharedFontManager;
        NSFont *regular = [manager fontWithFamily:name traits:0 weight:5 size:size];
        if (!regular || [regular.familyName caseInsensitiveCompare:name] != NSOrderedSame) return;
        fonts[0] = regular;
        fonts[1] = [manager convertFont:regular toHaveTrait:NSBoldFontMask];
        fonts[2] = [manager convertFont:regular toHaveTrait:NSItalicFontMask];
        fonts[3] = [manager convertFont:fonts[1] toHaveTrait:NSItalicFontMask];
        int width = ceil([@"M" sizeWithAttributes:@{NSFontAttributeName:regular}].width);
        CGFloat ascent = regular.ascender;
        CGFloat descent = -regular.descender;
        int height = ceil(ascent + descent + MAX(0, regular.leading));
        BOOL useDefault = [regular.familyName isEqualToString:@"Menlo"] && size == 16;
        baseline = useDefault ? 5 : descent + (height - ascent - descent) / 2;
        updateCellSize(useDefault ? 10 : MAX(1, width), useDefault ? 21 : MAX(1, height), snapWindow);
        applied = YES;
    });
    if (applied) {
        [rows removeAllObjects];
        [lines removeAllObjects];
        for (int i = 0; i < 4; i++)
            for (int j = 0; j < 128; j++) ascii[i][j] = nil;
    }
    return applied;
}

CGFloat fontBaseline(void) { return baseline; }

NSCache<NSData *, id> *rowCache(CGContextRef canvas) {
    static size_t lastSize;
    size_t size = CGBitmapContextGetBytesPerRow(canvas)*CGBitmapContextGetHeight(canvas);
    if (size != lastSize) {
        lastSize = size;
        if (!rows) rows = [NSCache new];
        // Leave room for incoming and outgoing rows. A smaller cache can
        // evict the entire visible area on every pass through a dense file.
        rows.totalCostLimit = MIN(2*size,192*1024*1024);
        rows.countLimit = 4096;
    }
    return rows;
}

static NSFont *fontForStyle(int style) {
    return fonts[style] ?: [NSFont fontWithName:
        (@[@"Menlo",@"Menlo-Bold",@"Menlo-Italic",@"Menlo-BoldItalic"])[style] size:16];
}

// Inspect the actual fallback font, since a Latin italic face can still
// resolve to an upright CJK run. Synthesize only missing traits at shape time.
static id shape(NSAttributedString *value, int style, const uint8_t *styles) {
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)value);
    if (!style && !styles) return CFBridgingRelease(line);
    NSMutableAttributedString *adjusted = nil;
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    for (CFIndex i=0; i<CFArrayGetCount(runs); i++) {
        CTRunRef run = CFArrayGetValueAtIndex(runs,i);
        CFRange span = CTRunGetStringRange(run);
        int face = styles ? styles[span.location] : style;
        CTFontRef font = CFDictionaryGetValue(CTRunGetAttributes(run),kCTFontAttributeName);
        if (!font) continue;
        CTFontSymbolicTraits traits = CTFontGetSymbolicTraits(font);
        if (traits & kCTFontColorGlyphsTrait) continue;
        NSRange range = NSMakeRange(span.location,span.length);
        if ((face & 2) && !(traits & kCTFontItalicTrait)) {
            CGFloat shift = CTFontGetXHeight(font) * 0.09;
            CGAffineTransform shear = CGAffineTransformMake(1,0,0.18,1,-shift,0);
            id slanted = CFBridgingRelease(CTFontCreateCopyWithAttributes(font,0,&shear,NULL));
            if (slanted) {
                if (!adjusted) adjusted = [value mutableCopy];
                [adjusted addAttribute:NSFontAttributeName value:slanted range:range];
            }
        }
        if ((face & 1) && !(traits & kCTFontBoldTrait)) {
            if (!adjusted) adjusted = [value mutableCopy];
            [adjusted addAttribute:NSStrokeWidthAttributeName value:@(-2.5) range:range];
        }
    }
    if (adjusted) {
        CFRelease(line);
        line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)adjusted);
    }
    return CFBridgingRelease(line);
}

id glyphLine(const unichar *chars, int length, int style) {
    BOOL simple = length == 1 && chars[0] < 128;
    if (simple && ascii[style][chars[0]]) return ascii[style][chars[0]];

    if (!simple && !lines) {
        lines = [NSCache new];
        lines.countLimit = 4096;
    }
    NSString *text = [[NSString alloc] initWithCharacters:chars length:length];
    NSString *key = simple ? nil : [NSString stringWithFormat:@"%d%@",style,text];
    id line = simple ? nil : [lines objectForKey:key];
    if (!line) {
        NSFont *font = fontForStyle(style);
        NSDictionary *attrs = @{NSFontAttributeName:font,
            (__bridge NSString *)kCTForegroundColorFromContextAttributeName:@YES};
        NSAttributedString *s = [[NSAttributedString alloc] initWithString:text attributes:attrs];
        line = shape(s,style,NULL);
        if (simple) ascii[style][chars[0]] = line;
        else [lines setObject:line forKey:key];
    }
    return line;
}

// Offsets in styles and in the cursor are both UTF-16 offsets.
id headingLine(const unichar *text, int length, const uint8_t *styles) {
    int first = styles[0];
    int n = 1;
    while (n < length && styles[n] == first) n++;
    if (n == length) return glyphLine(text,length,first & 3);
    NSString *value = [[NSString alloc] initWithCharacters:text length:length];
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:value
        attributes:@{(__bridge NSString *)kCTForegroundColorFromContextAttributeName:@YES}];
    for (int start=0; start<length;) {
        int end = start+1;
        while (end < length && styles[end] == styles[start]) end++;
        [title addAttribute:NSFontAttributeName value:fontForStyle(styles[start] & 3)
            range:NSMakeRange(start,end-start)];
        start = end;
    }
    return shape(title,0,styles);
}
