#import <AppKit/AppKit.h>

// Owned by the editor window on the main thread.
NSView *editorView(void);
int zoomedPreview(void);
BOOL showPreviewZoom(int token, id snapshot);
void sharpenPreviewZoom(int token, CGImageRef image);
void closePreviewZoom(int token);
