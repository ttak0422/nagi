#import <AppKit/AppKit.h>

// All page ownership stays on AppKit's main thread. Markup comes from the
// same allowlisted DOM used by the offscreen HTML renderer.
void registerInlineHtml(int token, NSString *markup, NSSize size, int background);
void resizeInlineHtml(int token, double width);
void releaseInlineHtml(int token);
void layoutInlineHtml(NSView *editor, NSRect surface);
BOOL handleInlineHtmlEvent(NSWindow *window, NSEvent *event);
