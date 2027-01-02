#import <AppKit/AppKit.h>
#import "MirrorPort.h"

// Pair the extension's tab with the macOS picker selection before accepting input.
@interface NagiMirrorControl : NagiMirrorPort
- (void)connectWindow:(CGWindowID)source browser:(pid_t)pid behind:(NSWindow *)editor
                ready:(void (^)(void))ready ended:(void (^)(NSString *reason))ended;
@end
