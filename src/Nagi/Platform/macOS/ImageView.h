#import <AppKit/AppKit.h>

typedef void (*ImageReady)(int token, const char *text, const char *error);
typedef void (*ImageActivate)(int token);

void layoutImageViews(NSView *editor, NSRect surface);
void openImage(int token, const char *path, ImageReady ready, ImageActivate activate);
void placeImage(int token, int left, int top, int width, int height);
void closeImage(int token);
BOOL imageAnchor(int token, double u, double v, NSRect *rect);
