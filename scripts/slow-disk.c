// A slow disk for a self-test (scripts/test-slow-disk.sh): a library that is
// loaded into Kiri (DYLD_INSERT_LIBRARIES) and holds up each call that asks
// the disk about a file in a folder named "kiri-slow-disk-…", or about the
// scripts of the Markdown preview in the app. It counts the
// calls of the main thread, and those that Kiri's own code asked for (the
// nearest code of an app in the stack is Kiri's, not AppKit's). With KIRI_SLOW_DISK_LOG=1 it prints where each of
// them came from.
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

static atomic_int delay = 0;
static atomic_int calls = 0;
static atomic_int own = 0;

// Called by the self-test, which finds them by name.
__attribute__((visibility("default"))) void kiri_slow_disk_set(int milliseconds) {
  atomic_store(&delay, milliseconds);
  atomic_store(&calls, 0);
  atomic_store(&own, 0);
}
__attribute__((visibility("default"))) int kiri_slow_disk_main_calls(void) { return atomic_load(&calls); }

__attribute__((visibility("default"))) int kiri_slow_disk_own_calls(void) { return atomic_load(&own); }

// Whether Kiri asked, and not AppKit for itself.
static int is_own(void *const *stack, int count) {
  for (int i = 0; i < count; i++) {
    Dl_info info;
    if (dladdr(stack[i], &info) == 0 || info.dli_fname == NULL) continue;
    if (strstr(info.dli_fname, "/AppKit.framework/") != NULL) return 0;
    if (strstr(info.dli_fname, "/Kiri.app/") != NULL) return 1;
  }
  return 0;
}

static int is_slow(const char *path) {
  return strstr(path, "kiri-slow-disk-") != NULL || strstr(path, "/KiriKit_KiriMarkdown.bundle") != NULL;
}

static void hold(const char *name, const char *path) {
  int ms = atomic_load(&delay);
  if (ms == 0 || path == NULL || !is_slow(path)) return;
  if (pthread_main_np()) {
    atomic_fetch_add(&calls, 1);
    void *stack[40];
    int count = backtrace(stack, 40), kiri = is_own(stack + 2, count - 2);
    if (kiri) atomic_fetch_add(&own, 1);
    if (getenv("KIRI_SLOW_DISK_LOG")) {
      fprintf(stderr, "SLOWDISK main %s %s%s\n", name, strrchr(path, '/'), kiri ? " (Kiri)" : "");
      backtrace_symbols_fd(stack + 2, count - 2, STDERR_FILENO);
    }
  }
  usleep(ms * 1000);
}

static void hold_fd(const char *name, int fd) {
  char path[PATH_MAX];
  if (atomic_load(&delay) != 0 && fcntl(fd, F_GETPATH, path) == 0) hold(name, path);
}

#define INTERPOSE(new, old) \
  __attribute__((used)) static struct { const void *a, *b; } pair_##old __attribute__((section("__DATA,__interpose"))) = { \
      (const void *)(unsigned long)&new, (const void *)(unsigned long)&old}

static int my_access(const char *p, int m) { hold("access", p); return access(p, m); }
INTERPOSE(my_access, access);
static int my_faccessat(int d, const char *p, int m, int f) { hold("faccessat", p); return faccessat(d, p, m, f); }
INTERPOSE(my_faccessat, faccessat);
static int my_stat(const char *p, struct stat *s) { hold("stat", p); return stat(p, s); }
INTERPOSE(my_stat, stat);
static int my_lstat(const char *p, struct stat *s) { hold("lstat", p); return lstat(p, s); }
INTERPOSE(my_lstat, lstat);
static int my_fstatat(int d, const char *p, struct stat *s, int f) { hold("fstatat", p); return fstatat(d, p, s, f); }
INTERPOSE(my_fstatat, fstatat);
static int my_statfs(const char *p, struct statfs *s) { hold("statfs", p); return statfs(p, s); }
INTERPOSE(my_statfs, statfs);
static int my_getattrlist(const char *p, void *l, void *b, size_t n, unsigned int o) { hold("getattrlist", p); return getattrlist(p, l, b, n, o); }
INTERPOSE(my_getattrlist, getattrlist);
static int my_setattrlist(const char *p, void *l, void *b, size_t n, unsigned int o) { hold("setattrlist", p); return setattrlist(p, l, b, n, o); }
INTERPOSE(my_setattrlist, setattrlist);
static ssize_t my_listxattr(const char *p, char *b, size_t n, int o) { hold("listxattr", p); return listxattr(p, b, n, o); }
INTERPOSE(my_listxattr, listxattr);
static ssize_t my_getxattr(const char *p, const char *k, void *b, size_t n, u_int32_t s, int o) { hold("getxattr", p); return getxattr(p, k, b, n, s, o); }
INTERPOSE(my_getxattr, getxattr);
static int my_mkdir(const char *p, mode_t m) { hold("mkdir", p); return mkdir(p, m); }
INTERPOSE(my_mkdir, mkdir);
static int my_rmdir(const char *p) { hold("rmdir", p); return rmdir(p); }
INTERPOSE(my_rmdir, rmdir);
static int my_rename(const char *a, const char *b) { hold("rename", b); return rename(a, b); }
INTERPOSE(my_rename, rename);
static int my_renamex_np(const char *a, const char *b, unsigned int f) { hold("renamex_np", b); return renamex_np(a, b, f); }
INTERPOSE(my_renamex_np, renamex_np);
static int my_fsync(int fd) { hold_fd("fsync", fd); return fsync(fd); }
INTERPOSE(my_fsync, fsync);
static int my_open(const char *p, int f, ...) {
  va_list more;
  va_start(more, f);
  int mode = (f & O_CREAT) ? va_arg(more, int) : 0;
  va_end(more);
  hold("open", p);
  return open(p, f, mode);
}
INTERPOSE(my_open, open);
