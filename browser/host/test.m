#import "../../src/Nagi/Platform/macOS/MirrorControl.h"
#include <assert.h>
#include <poll.h>

static void until(BOOL (^done)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!done()) {
        assert(deadline.timeIntervalSinceNow > 0);
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static NSTask *launch(NSString *path, NSString *origin) {
    NSTask *relay = [NSTask new];
    relay.executableURL = [NSURL fileURLWithPath:path];
    relay.arguments = @[origin];
    relay.standardInput = [NSPipe pipe];
    relay.standardOutput = [NSPipe pipe];
    assert([relay launchAndReturnError:nil]);
    return relay;
}

// Run the real pairing state machine with local, transparent windows and
// an in-memory browser endpoint. No browser, picker or capture permission.
@interface PairingProbe : NagiMirrorControl
@property (copy) void (^receive)(NSDictionary *);
@property NSDictionary *last;
@end
@implementation PairingProbe
- (BOOL)listenForBrowser:(pid_t)pid receive:(void (^)(NSDictionary *))receive
            disconnected:(void (^)(void))disconnected {
    self.receive = receive;
    return YES;
}
- (void)send:(NSDictionary *)message { self.last = message; }
@end

static NSWindow *fixture(NSRect frame) {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.ignoresMouseEvents = YES;
    window.alphaValue = 0;
    [window orderBack:nil];
    [window display];
    return window;
}

static void checkPairing(void) {
    [NSApplication sharedApplication];
    // Keep AppKit from shifting the fixtures below the menu bar. Browser
    // coordinates still start at the top of the entire screen.
    NSScreen *screen = NSScreen.screens.firstObject;
    CGFloat left = NSMinX(screen.visibleFrame), top = NSMaxY(screen.visibleFrame);
    CGFloat inset = NSMaxY(screen.frame) - top;
    NSWindow *editor = fixture(NSMakeRect(left + 50, top - 560, 700, 500));
    NSWindow *source = fixture(NSMakeRect(left + 70, top - 450, 600, 400));
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    NSDictionary *original = @{@"left":@(left + 70), @"top":@(inset + 50), @"width":@600, @"height":@400};
    for (int move = 0; move < 2; move++) {
        PairingProbe *probe = [PairingProbe new];
        __block BOOL ready = NO, failed = NO;
        [probe connectWindow:(CGWindowID)source.windowNumber browser:getpid() behind:editor
                       ready:^{ ready = YES; } ended:^(NSString *reason) { assert(reason.length); failed = YES; }];
        probe.receive(@{@"type":@"hello", @"bounds":original});
        assert([probe.last[@"type"] isEqual:@"park"]);
        NSDictionary *bounds = probe.last[@"bounds"];
        assert(([bounds isEqual:@{@"left":@(left + 62), @"top":@(inset + 72), @"width":@676, @"height":@476}]));
        probe.receive(@{@"type":@"moved", @"bounds":bounds});
        // Reported coordinates alone are insufficient. WindowServer must agree.
        if (move) [source setFrame:NSInsetRect(editor.frame, 12, 12) display:YES];
        until(^BOOL { return failed || [probe.last[@"type"] isEqual:@"confirm"]; });
        assert(!ready && failed == !move);
        if (move) {
            probe.receive(@{@"type":@"ready"});
            assert(ready && !failed);
        }
    }
    [source orderOut:nil];
    [editor orderOut:nil];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        NSString *path = @(argv[1]);
        NSString *origin = @"chrome-extension://banblhplmkkcacboiaolabcgdnecefeh/";
        NagiMirrorPort *port = [NagiMirrorPort new];
        __block int received = 0, disconnected = 0;
        void (^acceptMessage)(NSDictionary *) = ^(NSDictionary *message) {
            assert([message isEqual:@{@"mirror":@"画面"}]);
            received++;
            [port send:@{@"ok":@YES}];
        };
        void (^closed)(void) = ^{ disconnected++; };
        assert([port listenForBrowser:getpid() receive:acceptMessage disconnected:closed]);
        assert(![[NagiMirrorPort new] listenForBrowser:getpid() receive:acceptMessage disconnected:closed]);

        NSTask *bad = launch(path, @"chrome-extension://unexpected/");
        until(^BOOL { return !bad.running; });
        assert(bad.terminationStatus != 0);
        // A different process with the same uid cannot claim this listener.
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        struct sockaddr_un addr = {};
        assert(mirrorAddress(&addr) && !connect(fd, (struct sockaddr *)&addr, addr.sun_len));
        until(^BOOL { struct pollfd check = {fd, POLLIN, 0}; return poll(&check, 1, 0) == 1; });
        char ignored;
        assert(read(fd, &ignored, 1) == 0);
        close(fd);

        NSTask *host = launch(path, origin);
        NSFileHandle *writeEnd = [host.standardInput fileHandleForWriting];
        NSData *json = [@"{\"mirror\":\"画面\"}" dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t size = CFSwapInt32HostToLittle((uint32_t)json.length);
        NSMutableData *frame = [NSMutableData dataWithBytes:&size length:4];
        [frame appendData:json];
        [writeEnd writeData:[frame subdataWithRange:NSMakeRange(0, 2)]];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        assert(!received && !disconnected);
        [writeEnd writeData:[frame subdataWithRange:NSMakeRange(2, frame.length - 2)]];
        [writeEnd writeData:frame];
        until(^BOOL { return received == 2; });
        NSFileHandle *readEnd = [host.standardOutput fileHandleForReading];
        until(^BOOL { struct pollfd check = {readEnd.fileDescriptor, POLLIN, 0}; return poll(&check, 1, 0) == 1; });
        assert([[readEnd readDataOfLength:15] isEqual:[NSData dataWithBytes:"\013\0\0\0{\"ok\":true}" length:15]]);
        [writeEnd closeFile];
        until(^BOOL { return disconnected == 1 && !host.running; });

        for (NSData *invalid in @[[NSData dataWithBytes:"\xff\xff\xff\xff" length:4],
                                  [NSData dataWithBytes:"\002\0\0\0[]" length:6],
                                  [NSData dataWithBytes:"\001\0\0\0!" length:5]]) {
            assert([port listenForBrowser:getpid() receive:acceptMessage disconnected:closed]);
            NSTask *client = launch(path, origin);
            int previous = disconnected;
            [[client.standardInput fileHandleForWriting] writeData:invalid];
            until(^BOOL { return disconnected == previous + 1 && !client.running; });
            assert(received == 2);
        }

        assert([port listenForBrowser:getpid() receive:acceptMessage disconnected:closed]);
        NSTask *last = launch(path, origin);
        [[last.standardInput fileHandleForWriting] writeData:frame];
        until(^BOOL { return received == 3; });
        [port close];
        until(^BOOL { return !last.running; });
        assert(disconnected == 4 && access(addr.sun_path, F_OK) != 0);
        checkPairing();
        puts("Mirror port and window pairing checks passed");
    }
}
