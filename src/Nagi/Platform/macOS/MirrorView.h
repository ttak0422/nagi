#import <AppKit/AppKit.h>

typedef void (*MirrorActivate)(int token);

void layoutMirror(NSView *editor, NSRect surface);
void openMirror(int token, MirrorActivate activate);
void placeMirror(int token, int left, int top, int width, int height, int attached);
void closeMirror(int token);
void shutdownMirror(void);
