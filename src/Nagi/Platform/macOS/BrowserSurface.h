#import <AppKit/AppKit.h>

// Only an explicit click in the live page gives it keyboard focus.
@interface NagiBrowserSurface : NSView <NSTextInputClient>
@property int token;
@property void (*activate)(int token);
@property BOOL interactive;
- (NSRect)inputBounds;
- (void)forwardInput:(NSDictionary *)message;
- (void)leavePage;
@end

void releaseBrowserFocus(NSWindow *window, NSEvent *event);
