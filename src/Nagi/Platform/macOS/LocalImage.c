#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

// Only remove a marked temporary file belonging to this user. Hold the
// directory open and check the entry against the descriptor we actually read.
static void remove_temp(int fd, const char *name, struct stat file) {
    char path[PATH_MAX], dir[PATH_MAX];
    if (file.st_uid != geteuid() || fcntl(fd, F_GETPATH, path) < 0) return;
    const char *base = strrchr(name, '/');
    char *leaf = strrchr(path, '/');
    if (!leaf || !base || strcmp(base, leaf) || !strstr(leaf, "tty-graphics-protocol")) return;
    struct stat original;
    if (lstat(name, &original) || !S_ISREG(original.st_mode) ||
        original.st_dev != file.st_dev || original.st_ino != file.st_ino) return;
    *leaf++ = 0;
    int parent = open(path, O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if (parent < 0) return;
    if (fcntl(parent, F_GETPATH, dir) == 0) {
        const char *roots[] = { "/tmp", getenv("TMPDIR") };
        for (int i = 0; i < 2; i++) {
            char root[PATH_MAX];
            if (!roots[i] || !realpath(roots[i],root) || !strcmp(root,"/")) continue;
            size_t n = strlen(root);
            if (strncmp(dir,root,n) || (dir[n] && dir[n]!='/')) continue;
            struct stat entry;
            if (!fstatat(parent,leaf,&entry,AT_SYMLINK_NOFOLLOW) &&
                entry.st_dev == file.st_dev && entry.st_ino == file.st_ino)
                unlinkat(parent,leaf,0);
            break;
        }
    }
    close(parent);
}

// No writes to the source. Darwin POSIX SHM requires mmap rather than pread.
void *readLocalImage(int kind, const char *name, uint32_t offset, uint32_t size,
                     int limit, int *length) {
    struct stat st;
    int shared = kind == 's';
    if (!shared && (name[0] != '/' || stat(name,&st) || !S_ISREG(st.st_mode))) return NULL;
    int fd = shared ? shm_open(name,O_RDONLY,0) : open(name,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOCTTY);
    if (fd < 0) return NULL;
    void *result = NULL;
    if (fstat(fd,&st) || (!shared && !S_ISREG(st.st_mode)) ||
        (shared && st.st_uid != geteuid()) || st.st_size <= offset) goto done;
    off_t count = size ? (off_t)size : st.st_size - offset;
    if (count > limit || count > st.st_size - offset) goto done;
    result = malloc(count);
    if (!result) goto done;
    if (shared) {
        size_t delta = offset % getpagesize();
        void *addr = mmap(NULL,count+delta,PROT_READ,MAP_SHARED,fd,offset-delta);
        if (addr == MAP_FAILED) goto failed;
        memcpy(result,(char *)addr+delta,count);
        munmap(addr,count+delta);
        if (shm_unlink(name)) goto failed;
    } else {
        for (off_t pos = 0; pos < count;) {
            ssize_t n = pread(fd,(char *)result+pos,count-pos,offset+pos);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) goto failed;
            pos += n;
        }
        if (kind == 't') remove_temp(fd,name,st);
    }
    *length = (int)count;
    goto done;
failed:
    free(result);
    result = NULL;
done:
    close(fd);
    return result;
}
