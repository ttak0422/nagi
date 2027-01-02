#import "MirrorPort.h"
#import <fcntl.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/uio.h>

// Only the relay launched by the owner of the selected window can connect.
static BOOL fromBrowser(int fd, pid_t browser) {
    pid_t pid;
    socklen_t size = sizeof(pid);
    if (!mirrorPeerIsLocal(fd) || getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) || pid <= 1)
        return NO;
    int query[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    struct kinfo_proc info = {};
    size_t length = sizeof(info);
    return !sysctl(query, 4, &info, &length, NULL, 0) && length == sizeof(info)
        && info.kp_eproc.e_ppid == browser;
}

@implementation NagiMirrorPort {
    struct sockaddr_un _address;
    int _lock, _socket;
    pid_t _browser;
    dispatch_source_t _reader;
    void (^_receive)(NSDictionary *);
    dispatch_block_t _disconnected;
    // Native Messaging frames have a little-endian 32-bit byte count.
    uint32_t _size;
    char _payload[16384];
    size_t _used;
}

- (instancetype)init {
    if ((self = [super init])) _lock = _socket = -1;
    return self;
}

- (void)close {
    if (_reader) dispatch_source_cancel(_reader);
    _reader = nil;
    _socket = -1;
    if (_lock >= 0) {
        unlink(_address.sun_path);
        close(_lock);
        _lock = -1;
    }
    _receive = nil;
    _disconnected = nil;
    _used = 0;
}

- (void)dealloc { [self close]; }

- (void)disconnect {
    dispatch_block_t callback = _disconnected;
    [self close];
    if (callback) callback();
}

// The listener is replaced by one nonblocking, exclusively owned connection.
- (BOOL)watch:(int)fd {
    int yes = 1;
    if (fcntl(fd, F_SETFL, O_NONBLOCK) || fcntl(fd, F_SETFD, FD_CLOEXEC) ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes))) {
        close(fd);
        return NO;
    }
    if (_reader) dispatch_source_cancel(_reader);
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    __weak NagiMirrorPort *weak = self;
    dispatch_source_set_event_handler(_reader, ^{ [weak readFrom:fd]; });
    dispatch_source_set_cancel_handler(_reader, ^{ close(fd); });
    dispatch_resume(_reader);
    return YES;
}

- (BOOL)listenForBrowser:(pid_t)pid receive:(void (^)(NSDictionary *))receive
            disconnected:(void (^)(void))disconnected {
    if (pid <= 1 || _reader || !mirrorAddress(&_address)) return NO;
    // Only the lock holder may remove a socket left behind after a crash.
    char path[sizeof(_address.sun_path) + 5];
    strlcpy(path, _address.sun_path, sizeof(path));
    strlcat(path, ".lock", sizeof(path));
    int lock = open(path, O_RDWR|O_CREAT|O_CLOEXEC|O_NOFOLLOW, 0600);
    if (lock < 0) return NO;
    struct stat entry;
    if (flock(lock, LOCK_EX|LOCK_NB) || (lstat(_address.sun_path, &entry)
        ? errno != ENOENT : !S_ISSOCK(entry.st_mode) || entry.st_uid != geteuid())) {
        close(lock);
        return NO;
    }
    _lock = lock;
    unlink(_address.sun_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0 || bind(fd, (struct sockaddr *)&_address, _address.sun_len) ||
        chmod(_address.sun_path, 0600) || listen(fd, 1)) {
        if (fd >= 0) close(fd);
        [self close];
        return NO;
    }
    if (![self watch:fd]) { [self close]; return NO; }
    _browser = pid;
    _receive = [receive copy];
    _disconnected = [disconnected copy];
    return YES;
}

- (void)readFrom:(int)fd {
    if (_socket < 0) {
        int client = accept(fd, NULL, NULL);
        if (client < 0) {
            if (errno != EAGAIN && errno != EINTR) [self disconnect];
        } else if (!fromBrowser(client, _browser)) close(client);
        else if (![self watch:client]) [self disconnect];
        else _socket = client;
        return;
    }
    if (fd != _socket) return;
    // Read no further than the current header or body. Dispatch will wake
    // us again if a partial frame completes or another message follows.
    BOOL header = _used < sizeof(_size);
    size_t offset = header ? _used : _used - sizeof(_size);
    char *bytes = header ? (char *)&_size : _payload;
    size_t remaining = (header ? sizeof(_size) : _size) - offset;
    ssize_t n = read(fd, bytes + offset, remaining);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
    if (n <= 0) { [self disconnect]; return; }
    _used += n;
    if ((size_t)n != remaining) return;
    if (header) {
        _size = CFSwapInt32LittleToHost(_size);
        if (!_size || _size > sizeof(_payload)) [self disconnect];
        return;
    }
    _used = 0;
    if (memchr(_payload, 0, _size)) { [self disconnect]; return; } // Reject UTF-16/32.
    NSData *data = [NSData dataWithBytes:_payload length:_size];
    id message = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![message isKindOfClass:NSDictionary.class]) { [self disconnect]; return; }
    void (^receive)(NSDictionary *) = _receive;
    receive(message);
}

- (void)send:(NSDictionary *)message {
    if (_socket < 0) return;
    if (![NSJSONSerialization isValidJSONObject:message]) { [self disconnect]; return; }
    NSData *data = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    if (!data.length || data.length > sizeof(_payload)) { [self disconnect]; return; }
    uint32_t size = CFSwapInt32HostToLittle((uint32_t)data.length);
    struct iovec parts[] = {{&size, sizeof(size)}, {(void *)data.bytes, data.length}};
    // A slow consumer must never block the editor or accumulate stale input.
    if (writev(_socket, parts, 2) != (ssize_t)(sizeof(size) + data.length)) [self disconnect];
}
@end
