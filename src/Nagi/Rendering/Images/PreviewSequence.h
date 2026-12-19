#import <Foundation/Foundation.h>

@interface PreviewSequence : NSObject
@property(nonatomic,copy) NSArray *frames;
@property(nonatomic,copy) NSArray<NSNumber *> *ends;
@property(nonatomic) double start;
@property(nonatomic) NSUInteger loops, bytes;
+ (instancetype)decode:(NSString *)url;
- (id)frameAt:(double)now delay:(int *)delay;
@end
