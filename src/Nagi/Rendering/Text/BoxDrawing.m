#import <Foundation/Foundation.h>
#import "BoxDrawing.h"
#import "Rendering/Canvas.h"

// U+2500..257F, in code point order. Each arm is absent, light, heavy or double.
// Curves, dashes and diagonals are handled separately.
typedef struct { uint8_t left, right, up, down; } Arms;
static const Arms shapes[128] = {
    {1,1,0,0}, {2,2,0,0}, {0,0,1,1}, {0,0,2,2}, // ─━│┃
    {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, // ┄┅┆┇
    {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, // ┈┉┊┋
    {0,1,0,1}, {0,2,0,1}, {0,1,0,2}, {0,2,0,2}, // ┌┍┎┏
    {1,0,0,1}, {2,0,0,1}, {1,0,0,2}, {2,0,0,2}, // ┐┑┒┓
    {0,1,1,0}, {0,2,1,0}, {0,1,2,0}, {0,2,2,0}, // └┕┖┗
    {1,0,1,0}, {2,0,1,0}, {1,0,2,0}, {2,0,2,0}, // ┘┙┚┛
    {0,1,1,1}, {0,2,1,1}, {0,1,2,1}, {0,1,1,2}, // ├┝┞┟
    {0,1,2,2}, {0,2,2,1}, {0,2,1,2}, {0,2,2,2}, // ┠┡┢┣
    {1,0,1,1}, {2,0,1,1}, {1,0,2,1}, {1,0,1,2}, // ┤┥┦┧
    {1,0,2,2}, {2,0,2,1}, {2,0,1,2}, {2,0,2,2}, // ┨┩┪┫
    {1,1,0,1}, {2,1,0,1}, {1,2,0,1}, {2,2,0,1}, // ┬┭┮┯
    {1,1,0,2}, {2,1,0,2}, {1,2,0,2}, {2,2,0,2}, // ┰┱┲┳
    {1,1,1,0}, {2,1,1,0}, {1,2,1,0}, {2,2,1,0}, // ┴┵┶┷
    {1,1,2,0}, {2,1,2,0}, {1,2,2,0}, {2,2,2,0}, // ┸┹┺┻
    {1,1,1,1}, {2,1,1,1}, {1,2,1,1}, {2,2,1,1}, // ┼┽┾┿
    {1,1,2,1}, {1,1,1,2}, {1,1,2,2}, {2,1,2,1}, // ╀╁╂╃
    {1,2,2,1}, {2,1,1,2}, {1,2,1,2}, {2,2,2,1}, // ╄╅╆╇
    {2,2,1,2}, {2,1,2,2}, {1,2,2,2}, {2,2,2,2}, // ╈╉╊╋
    {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, // ╌╍╎╏
    {3,3,0,0}, {0,0,3,3}, {0,3,0,1}, {0,1,0,3}, // ═║╒╓
    {0,3,0,3}, {3,0,0,1}, {1,0,0,3}, {3,0,0,3}, // ╔╕╖╗
    {0,3,1,0}, {0,1,3,0}, {0,3,3,0}, {3,0,1,0}, // ╘╙╚╛
    {1,0,3,0}, {3,0,3,0}, {0,3,1,1}, {0,1,3,3}, // ╜╝╞╟
    {0,3,3,3}, {3,0,1,1}, {1,0,3,3}, {3,0,3,3}, // ╠╡╢╣
    {3,3,0,1}, {1,1,0,3}, {3,3,0,3}, {3,3,1,0}, // ╤╥╦╧
    {1,1,3,0}, {3,3,3,0}, {3,3,1,1}, {1,1,3,3}, // ╨╩╪╫
    {3,3,3,3}, {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, // ╬╭╮╯
    {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, {0,0,0,0}, // ╰╱╲╳
    {1,0,0,0}, {0,0,1,0}, {0,1,0,0}, {0,0,0,1}, // ╴╵╶╷
    {2,0,0,0}, {0,0,2,0}, {0,2,0,0}, {0,0,0,2}, // ╸╹╺╻
    {1,2,0,0}, {0,0,1,2}, {2,1,0,0}, {0,0,2,1}, // ╼╽╾╿
};

// Local coordinates start at the center. An arm runs along positive x;
// the caller mirrors/transposes the rectangle for the other directions.
static void arm(CGContextRef ctx, CGFloat end, CGFloat unit, int weight, int opposite,
                int above, int below, bool vertical, int sign) {
    if (!weight) return;
    // A straight stroke split in two would blend the center pixel twice
    // when the zoomed cell has an odd number of device pixels.
    bool straight = weight == opposite && !above && !below;
    if (straight && sign < 0) return;
    CGFloat thickness = weight == 2 ? 2*unit : unit;
    for (int lane = weight == 3 ? -1 : 0; lane <= 1; lane += 2) {
        CGFloat start = straight ? -end : 0;
        if (above || below) {
            if (weight == 3 && (above == 3 || below == 3)) {
                // Stop the inner rail at the near turn, extend the outer to the far turn.
                start = (lane > 0 ? above : below) ? unit/2 : opposite ? 0 : -1.5*unit;
            } else if (above == 3 || below == 3) {
                start = -unit;
            } else {
                start = (above == 2 || below == 2) ? -unit : -unit/2;
            }
        }
        CGFloat x = sign > 0 ? start : -end;
        CGFloat y = lane*unit - thickness/2;
        CGRect rect = vertical ? CGRectMake(y,x,thickness,end-start) : CGRectMake(x,y,end-start,thickness);
        CGContextFillRect(ctx,rect);
    }
}

static void block(CGContextRef ctx, int code, int w, int h) {
    if (code == 0) CGContextFillRect(ctx,CGRectMake(0,h/2,w,h-h/2));
    else if (code <= 8) CGContextFillRect(ctx,CGRectMake(0,0,w,(h*code+4)/8));
    else if (code <= 15) CGContextFillRect(ctx,CGRectMake(0,0,(w*(16-code)+4)/8,h));
    else if (code == 16) CGContextFillRect(ctx,CGRectMake(w/2,0,w-w/2,h));
    else if (code <= 19) {
        CGContextSetAlpha(ctx,(code-16)*0.25);
        CGContextFillRect(ctx,CGRectMake(0,0,w,h));
    } else if (code == 20) CGContextFillRect(ctx,CGRectMake(0,h-(h+4)/8,w,(h+4)/8));
    else if (code == 21) CGContextFillRect(ctx,CGRectMake(w-(w+4)/8,0,(w+4)/8,h));
    else {
        // Bits from bottom left to top right, in row order.
        static const uint8_t quadrants[] = {1,2,4,7,6,13,14,8,9,11};
        for (int i=0; i<4; i++)
            if (quadrants[code-22] & (1<<i))
                CGContextFillRect(ctx,CGRectMake((i&1)*w/2,(i>>1)*h/2,w/2,h/2));
    }
}

bool drawBoxCharacter(CGContextRef ctx, CGRect box, uint16_t ch) {
    bool branch = ch >= 0xf5d0 && ch <= 0xf60d;
    if (!branch && (ch < 0x2500 || ch > 0x259f)) return false;
    int w = box.size.width * Scale, h = box.size.height * Scale;
    CGAffineTransform t = CGContextGetCTM(ctx);
    alignCellSpan(&box.origin.x,&box.size.width,t.a,t.tx);
    alignCellSpan(&box.origin.y,&box.size.height,t.d,t.ty);
    if (CGRectIsEmpty(box)) return true;
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx,box);
    CGContextTranslateCTM(ctx,box.origin.x,box.origin.y);
    CGContextScaleCTM(ctx,box.size.width/w,box.size.height/h);
    if (!branch && ch >= 0x2580) {
        block(ctx,ch-0x2580,w,h);
        CGContextRestoreGState(ctx);
        return true;
    }

    // Even pixel widths keep both edges integral around the cell center.
    CGFloat unit = 2 * MAX(1,(h+18)/36);
    CGFloat x = w/2, y = h/2;
    CGContextTranslateCTM(ctx,x,y);
    if (branch) {
        drawBranchCharacter(ctx,ch,x,y,unit);
    } else if (ch >= 0x256d && ch <= 0x2573) {
        CGContextBeginPath(ctx);
        if (ch <= 0x2570) {
            CGFloat dx = ch == 0x256d || ch == 0x2570 ? x : -x;
            CGFloat dy = ch < 0x256f ? -y : y;
            CGContextMoveToPoint(ctx,dx,0);
            CGContextAddArcToPoint(ctx,0,0,0,dy,MIN(x,y)*0.8);
            CGContextAddLineToPoint(ctx,0,dy);
        } else {
            if (ch != 0x2572) {
                CGContextMoveToPoint(ctx,-x,-y);
                CGContextAddLineToPoint(ctx,x,y);
            }
            if (ch != 0x2571) {
                CGContextMoveToPoint(ctx,-x,y);
                CGContextAddLineToPoint(ctx,x,-y);
            }
        }
        CGContextSetLineWidth(ctx,unit);
        CGContextReplacePathWithStrokedPath(ctx);
        CGContextFillPath(ctx);
    } else if ((ch >= 0x2504 && ch <= 0x250b) || (ch >= 0x254c && ch <= 0x254f)) {
        int count = ch >= 0x254c ? 2 : ch >= 0x2508 ? 4 : 3;
        bool vertical = ch & 2;
        int length = vertical ? h : w;
        CGFloat thickness = ch & 1 ? 2*unit : unit;
        for (int i=0; i<count; i++) {
            int start = length*i/count - length/2;
            int size = MAX(1,length*(i+1)/count - length*i/count - MAX(1,length/(4*count)));
            CGContextFillRect(ctx,vertical ? CGRectMake(-thickness/2,start,thickness,size)
                                           : CGRectMake(start,-thickness/2,size,thickness));
        }
    } else {
        Arms a = shapes[ch-0x2500];
        arm(ctx,x,unit,a.left,a.right,a.up,a.down,false,-1);
        arm(ctx,x,unit,a.right,a.left,a.up,a.down,false,1);
        arm(ctx,y,unit,a.up,a.down,a.right,a.left,true,1);
        arm(ctx,y,unit,a.down,a.up,a.right,a.left,true,-1);
    }
    CGContextRestoreGState(ctx);
    return true;
}
