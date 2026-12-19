#import "BoxDrawing.h"

// U+F5D0..F5ED. A junction is a union of paths between pairs of edges.
// In particular, two curves sharing one edge need not have a straight stem.
enum { Horizontal = 1, Vertical = 2, NE = 4, NW = 8, SE = 16, SW = 32 };
static const uint8_t paths[] = {
    Horizontal, Vertical, 0, 0, 0, 0, // 4 fading ends
    SE, SW, NE, NW,
    Vertical|NE, Vertical|SE, NE|SE, Vertical|NW, Vertical|SW, NW|SW,
    Horizontal|SW, Horizontal|SE, SW|SE, Horizontal|NW, Horizontal|NE, NW|NE,
    Vertical|NW|NE, Vertical|SW|SE, Horizontal|NW|SW, Horizontal|NE|SE,
    Vertical|NW|SE, Vertical|NE|SW, Horizontal|NW|SE, Horizontal|NE|SW,
};

// U+F5EE..F60D. Each set of connections has a filled and a hollow node.
enum { East = 1, West = 2, South = 4, North = 8 };
static const uint8_t connections[] = {
    0, East, West, East|West, South, North, North|South,
    South|East, South|West, North|East, North|West,
    North|South|East, North|South|West, East|West|South, East|West|North,
    East|West|North|South,
};

static void node(CGContextRef ctx, int index, CGFloat x, CGFloat y, CGFloat unit) {
    int edges = connections[index/2];
    CGFloat radius = 0.8*fmin(x,y);
    CGFloat inner = fmax(radius-unit,radius*0.4);
    CGFloat start = (inner+radius)/2;
    if (edges & North) CGContextFillRect(ctx,CGRectMake(-unit/2,start,unit,y-start));
    if (edges & South) CGContextFillRect(ctx,CGRectMake(-unit/2,-y,unit,y-start));
    if (edges & East) CGContextFillRect(ctx,CGRectMake(start,-unit/2,x-start,unit));
    if (edges & West) CGContextFillRect(ctx,CGRectMake(-x,-unit/2,x-start,unit));
    CGContextBeginPath(ctx);
    CGContextAddEllipseInRect(ctx,CGRectMake(-radius,-radius,2*radius,2*radius));
    if (index & 1) CGContextAddEllipseInRect(ctx,CGRectMake(-inner,-inner,2*inner,2*inner));
    CGContextEOFillPath(ctx);
}

// Progressively shorter dashes. The first touches its neighbor, the last
// leaves a gap. Mirror the same integer boundaries for the opposite direction.
static void fade(CGContextRef ctx, int direction, CGFloat x, CGFloat y, CGFloat unit) {
    bool vertical = direction >= 2;
    int count = vertical ? 5 : 4;
    CGFloat half = vertical ? y : x;
    CGFloat step = 2*half/count;
    for (int i = 0; i < count; i++) {
        CGFloat a = round(i*step)-half;
        CGFloat b = round((i+(count-i)/(count+1.0))*step)-half;
        CGFloat start = (direction == 1 || direction == 2) ? -b : a;
        CGContextFillRect(ctx, vertical ? CGRectMake(-unit/2,start,unit,b-a)
                                        : CGRectMake(start,-unit/2,b-a,unit));
    }
}

static void bend(CGContextRef ctx, CGFloat x, CGFloat y) {
    CGContextMoveToPoint(ctx,x,0);
    CGContextAddArcToPoint(ctx,0,0,0,y,0.9*fmin(fabs(x),fabs(y)));
    CGContextAddLineToPoint(ctx,0,y);
}

void drawBranchCharacter(CGContextRef ctx, uint16_t ch, CGFloat x, CGFloat y, CGFloat unit) {
    if (ch >= 0xf5ee) {
        node(ctx,ch-0xf5ee,x,y,unit);
        return;
    }
    int path = paths[ch-0xf5d0];
    if (!path) {
        fade(ctx,ch-0xf5d2,x,y,unit);
        return;
    }
    if (path & Horizontal) CGContextFillRect(ctx,CGRectMake(-x,-unit/2,2*x,unit));
    if (path & Vertical) CGContextFillRect(ctx,CGRectMake(-unit/2,-y,unit,2*y));
    if (path == Horizontal || path == Vertical) return;
    CGContextBeginPath(ctx);
    if (path & NE) bend(ctx,x,y);
    if (path & NW) bend(ctx,-x,y);
    if (path & SE) bend(ctx,x,-y);
    if (path & SW) bend(ctx,-x,-y);
    CGContextSetLineWidth(ctx,unit);
    CGContextReplacePathWithStrokedPath(ctx);
    CGContextFillPath(ctx);
}
