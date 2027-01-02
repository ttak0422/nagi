#import <AppKit/AppKit.h>

// All page ownership stays on AppKit's main thread. Markdown uses its
// rebuilt DOM. Hosts may attach a checked document to a decoded image.
NSString *withInlineRanges(NSString *script);
void registerInlineHtml(int token, NSString *markup, NSSize size, int background);
void registerInlineFigure(int token, NSString *html, NSSize bitmap, CGFloat maxWidth, int layoutWidth);
void resizeInlineHtml(int token, double width);
void releaseInlineHtml(int token);
void layoutInlineHtml(NSView *editor, NSRect surface);
BOOL handleInlineHtmlEvent(NSWindow *window, NSEvent *event);
