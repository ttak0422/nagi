#pragma once
#include <sys/socket.h>
#include <sys/un.h>
#include <string.h>
#include <unistd.h>

// The browser and Nagi can have different HOME and TMPDIR values.
static inline int mirrorAddress(struct sockaddr_un *address) {
    char *path = address->sun_path;
    size_t size = sizeof(address->sun_path);
    size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, path, size);
    if (n < 2 || n > size) return 0;
    if (path[n-2] == '/') path[n-2] = 0;
    if (strlcat(path, "/nagi-mirror.sock", size) >= size) return 0;
    address->sun_family = AF_UNIX;
    address->sun_len = SUN_LEN(address);
    return 1;
}

static inline int mirrorPeerIsLocal(int socket) {
    uid_t user;
    gid_t group;
    return !getpeereid(socket, &user, &group) && user == geteuid();
}

#ifdef __OBJC__
#import <Foundation/Foundation.h>

// Main queue only. The browser launches the native messaging relay.
@interface NagiMirrorPort : NSObject
- (BOOL)listenForBrowser:(pid_t)pid receive:(void (^)(NSDictionary *message))receive
            disconnected:(void (^)(void))disconnected;
- (void)send:(NSDictionary *)message;
- (void)close;
@end
#endif
