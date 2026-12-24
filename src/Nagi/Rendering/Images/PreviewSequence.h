#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

@interface PreviewSequence : NSObject
@property(nonatomic,copy) NSArray *frames;
@property(nonatomic,copy) NSArray<NSNumber *> *ends;
@property(nonatomic) double start;
@property(nonatomic) NSUInteger loops, bytes;
+ (instancetype)decode:(NSString *)url;
+ (instancetype)decodeSource:(CGImageSourceRef)source;
- (id)frameAt:(double)now delay:(int *)delay;
@end
