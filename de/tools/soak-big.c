// For tools/soak.sh: preloaded into the nested compositor, writes a backtrace of
// every block of 2 MB or more to $BIG_LOG, and a line when it is freed.
#define _GNU_SOURCE
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>
extern void *__libc_malloc(size_t), *__libc_calloc(size_t, size_t), *__libc_realloc(void *, size_t), __libc_free(void *), *__libc_memalign(size_t, size_t);
#define BIG (2u << 20)
#define N 8192
static __thread int in;
static void *seen[N];
static int fd = -1;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static double now(void) { struct timespec t; clock_gettime(CLOCK_REALTIME, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static int ready(void) {
    if (fd >= 0) return 1;
    const char *p = getenv("BIG_LOG");
    if (!p || strcmp(program_invocation_short_name, "hearth-comp")) return 0;
    fd = open(p, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    return fd >= 0;
}
static void note(const char *what, void *p, size_t n) {
    if (in || !p) return;
    in = 1;
    if (ready()) {
        void *b[48];
        int k = backtrace(b, 48);
        pthread_mutex_lock(&lock);
        dprintf(fd, "BIG %s %p %zu %.3f %ld\n", what, p, n, now(), (long)syscall(SYS_gettid));
        backtrace_symbols_fd(b, k, fd);
        dprintf(fd, "BIGEND\n");
        for (int i = 0; i < N; i++)
            if (__sync_bool_compare_and_swap(&seen[i], NULL, p)) break;
        pthread_mutex_unlock(&lock);
    }
    in = 0;
}
static void gone(void *p) {
    if (!p || fd < 0) return;
    for (int i = 0; i < N; i++)
        if (seen[i] == p && __sync_bool_compare_and_swap(&seen[i], p, NULL)) {
            pthread_mutex_lock(&lock);
            dprintf(fd, "BIGFREE %p %.3f\n", p, now());
            pthread_mutex_unlock(&lock);
            return;
        }
}
void *malloc(size_t n) { void *p = __libc_malloc(n); if (n >= BIG) note("malloc", p, n); return p; }
void *calloc(size_t a, size_t b) { void *p = __libc_calloc(a, b); if (a * b >= BIG) note("calloc", p, a * b); return p; }
void *realloc(void *o, size_t n) { gone(o); void *p = __libc_realloc(o, n); if (n >= BIG) note("realloc", p, n); return p; }
void free(void *p) { gone(p); __libc_free(p); }
void *memalign(size_t al, size_t n) { void *p = __libc_memalign(al, n); if (n >= BIG) note("memalign", p, n); return p; }
void *aligned_alloc(size_t al, size_t n) { void *p = __libc_memalign(al, n); if (n >= BIG) note("aligned_alloc", p, n); return p; }
int posix_memalign(void **out, size_t al, size_t n) {
    void *p = __libc_memalign(al, n);
    if (!p) return ENOMEM;
    *out = p;
    if (n >= BIG) note("posix_memalign", p, n);
    return 0;
}
void *mmap(void *a, size_t n, int prot, int flags, int f, off_t off) {
    void *p = (void *)syscall(SYS_mmap, a, n, prot, flags, f, off);
    if (n >= BIG && p != MAP_FAILED && (flags & MAP_ANONYMOUS) && (prot & PROT_WRITE)) note("mmap", p, n);
    return p;
}
int munmap(void *a, size_t n) { gone(a); return syscall(SYS_munmap, a, n); }
