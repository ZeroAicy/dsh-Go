/* Build with Termux clang so the thread stack comes from Bionic. */
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <unistd.h>

static uintptr_t startstack(const char *path) {
    char line[4096];
    FILE *f = fopen(path, "r");
    assert(f && fgets(line, sizeof(line), f));
    fclose(f);
    char *field = strrchr(line, ')');
    assert(field);
    for (int i = 3; i <= 28; ++i) {
        field = strchr(field, ' ');
        assert(field);
        ++field;
    }
    return strtoul(field, NULL, 10);
}

int main(void) {
    assert(prctl(PR_SET_NAME, "dsh ) probe") == 0);
    uintptr_t initial = startstack("/proc/self/stat");
    assert(initial == startstack("/proc/thread-self/stat"));
    char line[4096];
    snprintf(line, sizeof(line), "/proc/%d/stat", getpid());
    assert(initial == startstack(line));
    /* A task ID under the wrong process must not resolve to our own stat. */
    snprintf(line, sizeof(line), "/proc/%d/task/%d/stat", getppid(), getpid());
    assert(fopen(line, "r") == NULL);
    uintptr_t local = (uintptr_t)&line;
    FILE *maps = fopen("/proc/self/maps", "r");
    assert(maps);
    unsigned labels = 0;
    while (fgets(line, sizeof(line), maps)) {
        if (!strstr(line, "[stack]")) continue;
        unsigned long lo, hi;
        assert(sscanf(line, "%lx-%lx", &lo, &hi) == 2);
        assert(lo <= initial && initial < hi);
        assert(lo <= local && local < hi);
        ++labels;
    }
    fclose(maps);
    assert(labels == 1);
    pthread_attr_t attr;
    void *base;
    size_t size;
    assert(pthread_getattr_np(pthread_self(), &attr) == 0);
    assert(pthread_attr_getstack(&attr, &base, &size) == 0);
    assert(local - (uintptr_t)base < size);
    pthread_attr_destroy(&attr);
    puts("Bionic stack OK");
}
