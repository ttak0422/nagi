// Chrome/Edge Native Messaging pipes already use the framing Nagi expects.
// Relay the byte stream without interpreting, logging or storing input.
#include "../../src/Nagi/Platform/macOS/MirrorPort.h"
#include <errno.h>
#include <poll.h>
#include <signal.h>

int main(int argc, char **argv) {
    if (argc < 2 || strcmp(argv[1], "chrome-extension://banblhplmkkcacboiaolabcgdnecefeh/")) return 1;
    struct sockaddr_un address = {};
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0 || !mirrorAddress(&address) ||
        connect(fd, (struct sockaddr *)&address, address.sun_len) || !mirrorPeerIsLocal(fd)) return 1;
    signal(SIGPIPE, SIG_IGN);
    struct pollfd inputs[] = {{STDIN_FILENO, POLLIN, 0}, {fd, POLLIN, 0}};
    for (;;) {
        if (poll(inputs, 2, -1) < 0) {
            if (errno == EINTR) continue;
            return 1;
        }
        for (int i = 0; i < 2; i++) {
            if (!inputs[i].revents) continue;
            char chunk[4096];
            ssize_t count = read(inputs[i].fd, chunk, sizeof(chunk));
            if (!count) return 0;
            if (count < 0) return 1;
            int out = i ? STDOUT_FILENO : fd;
            for (ssize_t pos = 0; pos < count;) {
                ssize_t n = write(out, chunk + pos, count - pos);
                if (n <= 0) return 1;
                pos += n;
            }
        }
    }
}
