/* Run under the packaged launcher. Build with cc on Linux, or NDK clang on
 * Android to exercise Bionic realpath's open/fstat/readlink/stat identity check.
 * /proc must be bound into the fixture. No library-path override is needed. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static int failures;

#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "%s:%d: %s (errno=%d)\n", __FILE__, __LINE__, #expr, errno); \
        failures++; \
    } \
} while (0)

static int same_file(const struct stat *a, const struct stat *b)
{
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino;
}

static void check_follow(int dirfd, const char *path, const struct stat *expected)
{
    struct stat st;
    CHECK(fstatat(dirfd, path, &st, 0) == 0 && same_file(&st, expected));
    int fd = openat(dirfd, path, O_PATH | O_CLOEXEC);
    CHECK(fd >= 0);
    if (fd >= 0) {
        CHECK(fstat(fd, &st) == 0 && same_file(&st, expected));
        char link[64], resolved[4096];
        snprintf(link, sizeof link, "/proc/self/fd/%d", fd);
        ssize_t n = readlink(link, resolved, sizeof resolved - 1);
        CHECK(n > 0);
        if (n > 0) {
            resolved[n] = 0;
            CHECK(stat(resolved, &st) == 0 && same_file(&st, expected));
        }
        close(fd);
    }
    fd = openat(dirfd, path, O_RDONLY | O_CLOEXEC);
    CHECK(fd >= 0);
    if (fd >= 0) {
        unsigned char magic[4];
        CHECK(read(fd, magic, sizeof magic) == sizeof magic && !memcmp(magic, "\177ELF", 4));
        CHECK(fstat(fd, &st) == 0 && same_file(&st, expected));
        close(fd);
    }
    printf("checked follow: %s\n", path);
}

static void check_nofollow(const struct stat *expected)
{
    struct stat link, opened;
    CHECK(lstat("/proc/self/exe", &link) == 0 && S_ISLNK(link.st_mode));
    CHECK(!same_file(&link, expected));
    int fd = open("/proc/self/exe", O_PATH | O_NOFOLLOW | O_CLOEXEC);
    CHECK(fd >= 0);
    if (fd >= 0) {
        CHECK(fstat(fd, &opened) == 0 && same_file(&link, &opened));
        close(fd);
    }
    errno = 0;
    fd = open("/proc/self/exe", O_RDONLY | O_NOFOLLOW);
    CHECK(fd == -1 && errno == ELOOP);
    if (fd >= 0) close(fd);
    errno = 0;
    fd = open("/proc/self/exe/", O_RDONLY);
    CHECK(fd == -1 && errno == ENOTDIR);
    if (fd >= 0) close(fd);
    errno = 0;
    fd = open("/proc/self/exe", O_RDONLY | O_CREAT | O_EXCL, 0600);
    CHECK(fd == -1 && errno == EEXIST);
    if (fd >= 0) close(fd);
}

int main(int argc, char **argv)
{
    struct stat expected, st;
    char target[4096];
    ssize_t n = readlink("/proc/self/exe", target, sizeof target - 1);
    CHECK(n > 0);
    if (n <= 0) return 1;
    target[n] = 0;
    CHECK(stat(target, &expected) == 0);
    char *canonical = realpath("/proc/self/exe", NULL);
    CHECK(canonical != NULL);
    if (canonical) {
        CHECK(stat(canonical, &st) == 0 && same_file(&st, &expected));
        printf("realpath: %s\n", canonical);
        free(canonical);
    }
    check_follow(AT_FDCWD, "/proc/self/exe", &expected);
    check_follow(AT_FDCWD, "/proc/thread-self/exe", &expected);
    check_follow(AT_FDCWD, "/proc//self/./exe", &expected);
    check_follow(AT_FDCWD, "/proc/self/../self/exe", &expected);
    check_follow(AT_FDCWD, "/proc/self/root/proc/self/exe", &expected);
    char path[96];
    snprintf(path, sizeof path, "/proc/%ld/exe", (long)getpid());
    check_follow(AT_FDCWD, path, &expected);
    snprintf(path, sizeof path, "/proc/self/task/%ld/exe", (long)syscall(SYS_gettid));
    check_follow(AT_FDCWD, path, &expected);
    int proc = open("/proc/self", O_PATH | O_DIRECTORY | O_CLOEXEC);
    CHECK(proc >= 0);
    if (proc >= 0) {
        check_follow(proc, "exe", &expected);
        close(proc);
    }
    check_nofollow(&expected);
    if (failures) return 1;

    if (argc == 1) {
        pid_t child = fork();
        CHECK(child >= 0);
        if (child == 0) {
            char *const args[] = {argv[0], "--reexec", NULL};
            execve("/proc/self/exe", args, environ);
            perror("execve /proc/self/exe");
            _exit(1);
        }
        if (child > 0) {
            int status = 0;
            CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
        }
    }
    printf("proc-exe-probe: %s\n", failures ? "FAIL" : "OK");
    return failures ? 1 : 0;
}
