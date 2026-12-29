#import <AppKit/AppKit.h>

typedef void (*PdfReady)(int buffer, const char *text, const char *error);
typedef void (*PdfClick)(int buffer, int row, int column);

void layoutPdfViews(NSView *editor, NSRect surface);
void openPdf(int buffer, const char *path, PdfReady ready, PdfClick click);
void placePdf(int buffer, int left, int top, int width, int height);
void setPdfCursor(int visible);
void setPdfScrollbars(int visible);
void zoomPdf(int buffer, double factor);
void closePdf(int buffer);
BOOL pdfAnchor(int token, int row, int start, int end, NSRect *rect);
void stopObservingPdfAnchors(void);
// Zero-based rows and UTF-16 columns. The Visual end is exclusive.
void selectPdf(int buffer, int row, int column, int firstRow, int firstColumn, int lastRow, int lastColumn, int matchEnd);
