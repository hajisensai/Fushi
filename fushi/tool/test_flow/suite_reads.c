// What a test suite's process, and every process it starts, looks at on the
// file system: an LD_PRELOAD library (Linux, glibc) that writes one line per
// distinct path under the checkout. The per-suite result cache keys a green on
// it (test_flow/suite_inputs.dart). Built and switched on by
// test_flow/suite_reads.sh, for local and remote batches alike.
//
// Environment:
//   FUSHI_READS_DIR   where the logs go; without it this library does nothing.
//   FUSHI_READS_REPO  the checkout. Only paths under it are written.
//   FUSHI_READS_KIND  flutter: every flutter_tester is a suite of its own;
//                     dart: the first process is one, for the whole batch.
//   FUSHI_READS_LOG   set by the root process for all it starts.
//
// Lines, `<op>\t<path>\n` (a path with a tab or newline is op `!`):
//   T  the suite the log is of (the file:// URL of the test file)
//   R  a file opened (or a program started, a library loaded): its content
//      counts
//   A  a file asked about, not opened: its size and times come from its
//      content, so that counts as well
//   S  a directory asked about: that it is there counts
//   N  asked about and not there
//   D  a directory listed: the names in it count
//   W  made by the suite itself (nothing was there before)
//   G  a git that works on the checkout, with its arguments (what it reads
//      under .git is not written: the command says what it depends on)
//   !  something this library cannot follow (a static binary, a foreign libc,
//      a failed write of this log): no record may be made of the suite
//
// Whatever is not certain is `!`. A missing line would be a false green later;
// a superfluous one only a miss.
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <ftw.h>
#include <glob.h>
#include <limits.h>
#include <link.h>
#include <pthread.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#ifndef O_TMPFILE
#define O_TMPFILE 0
#endif

extern char **environ;

static char g_repo[PATH_MAX];
static size_t g_repo_len;
static char g_log[PATH_MAX];
static char g_self[PATH_MAX];
static char g_dir[PATH_MAX];
static char g_kind[16];
static int g_on;
static int g_git;
static char g_git_args[PATH_MAX];

// ------------------------------------------------------------- raw calls
//
// The library's own file work goes straight to the kernel: never through the
// functions it stands in for.

static long (*g_syscall)(long, ...);

static long (*the_syscall(void))(long, ...) {
  if (!g_syscall) g_syscall = dlsym(RTLD_NEXT, "syscall");
  return g_syscall;
}
#define RAW(...) the_syscall()(__VA_ARGS__)

static int raw_open(const char *p, int flags, int mode) {
  return (int)RAW(SYS_openat, AT_FDCWD, p, flags, mode);
}

static int raw_stat(int dirfd, const char *p, struct stat *st, int flags) {
  return (int)RAW(SYS_newfstatat, dirfd, p, st, flags);
}

// ---------------------------------------------------------- what was said
//
// An open-addressing set of 64-bit hashes; a lost race only says a line twice.

#define SEEN_MAX (1u << 20)
static uint64_t *g_seen;
static uint32_t g_seen_n;
static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;

static uint64_t hash_line(char op, const char *s) {
  uint64_t h = 1469598103934665603ull ^ (unsigned char)op;
  h *= 1099511628211ull;
  for (; *s; s++) {
    h ^= (unsigned char)*s;
    h *= 1099511628211ull;
  }
  return h ? h : 1;
}

static int seen_before(uint64_t h) {
  if (!g_seen) {
    g_seen = calloc(SEEN_MAX, sizeof *g_seen);
    if (!g_seen) return 0;
  }
  if (g_seen_n > SEEN_MAX / 2) return 0;
  uint32_t i = (uint32_t)(h ^ (h >> 32)) & (SEEN_MAX - 1);
  while (g_seen[i]) {
    if (g_seen[i] == h) return 1;
    i = (i + 1) & (SEEN_MAX - 1);
  }
  g_seen[i] = h;
  g_seen_n++;
  return 0;
}

static void write_line(char op, const char *text) {
  size_t n = strlen(text);
  char buf[PATH_MAX + 64];
  if (n > sizeof buf - 4) {
    op = '!';
    text = "a line too long";
    n = strlen(text);
  }
  buf[0] = op;
  buf[1] = '\t';
  memcpy(buf + 2, text, n);
  buf[n + 2] = '\n';
  int fd = raw_open(g_log, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
  if (fd < 0) goto lost;
  ssize_t w = RAW(SYS_write, fd, buf, n + 3);
  RAW(SYS_close, fd);
  if (w == (ssize_t)(n + 3)) return;
lost:
  // The log cannot say it is not whole: the marker beside it does.
  {
    char m[PATH_MAX + 8];
    snprintf(m, sizeof m, "%s.lost", g_log);
    int mf = raw_open(m, O_WRONLY | O_CREAT | O_CLOEXEC, 0600);
    if (mf >= 0) RAW(SYS_close, mf);
  }
}

static void say(char op, const char *text) {
  int e = errno;
  char flat[PATH_MAX];
  if (strpbrk(text, "\t\n\r")) {
    op = '!';
    snprintf(flat, sizeof flat, "a path with a control character");
    text = flat;
  }
  uint64_t h = hash_line(op, text);
  pthread_mutex_lock(&g_mu);
  if (!seen_before(h)) write_line(op, text);
  pthread_mutex_unlock(&g_mu);
  errno = e;
}

// ----------------------------------------------------------------- paths

// `.` and `..` folded without asking the file system.
static void fold(char *p) {
  char *out = p, *in = p;
  while (*in) {
    while (*in == '/') in++;
    if (!*in) break;
    char *end = in;
    while (*end && *end != '/') end++;
    size_t n = (size_t)(end - in);
    if (n == 1 && in[0] == '.') {
      in = end;
      continue;
    }
    if (n == 2 && in[0] == '.' && in[1] == '.') {
      while (out > p && *--out != '/') {
      }
      in = end;
      continue;
    }
    *out++ = '/';
    memmove(out, in, n);
    out += n;
    in = end;
  }
  if (out == p) *out++ = '/';
  *out = 0;
}

static int in_repo(const char *p) {
  return !strncmp(p, g_repo, g_repo_len) &&
         (p[g_repo_len] == '/' || p[g_repo_len] == 0);
}

// The absolute form of [p] (relative to [dirfd]); 0 when there is none.
static int absolute(int dirfd, const char *p, char *out) {
  if (!p) return 0;
  if (p[0] == '/') {
    if (strlen(p) >= PATH_MAX) return 0;
    strcpy(out, p);
  } else {
    ssize_t n;
    if (dirfd == AT_FDCWD) {
      n = RAW(SYS_getcwd, out, PATH_MAX);
      if (n > 0) n--;
    } else {
      char fd[64];
      snprintf(fd, sizeof fd, "/proc/self/fd/%d", dirfd);
      n = RAW(SYS_readlinkat, AT_FDCWD, fd, out, PATH_MAX - 1);
    }
    if (n <= 0 || out[0] != '/') return 0;
    if ((size_t)n + strlen(p) + 2 >= PATH_MAX) return 0;
    out[n] = '/';
    strcpy(out + n + 1, p);
  }
  fold(out);
  return 1;
}

static void say_git(void) { say('G', g_git_args); }

static int under_git(const char *abs) {
  const char *rest = abs + g_repo_len;
  return !strncmp(rest, "/.git", 5) && (rest[5] == 0 || rest[5] == '/');
}

// One line about an absolute path of the checkout.
static void say_in(char op, const char *abs) {
  if (!in_repo(abs)) return;
  if (g_git && under_git(abs))
    say_git();
  else
    say(op, abs);
}

// One line about [p] as it was named, and one about where it leads when a
// link takes it elsewhere.
static void say_path(char op, int dirfd, const char *p) {
  if (!g_on || !p) return;
  int e = errno;
  char abs[PATH_MAX];
  if (absolute(dirfd, p, abs)) {
    say_in(op, abs);
    if (op != 'N') {
      int fd = raw_open(abs, O_PATH | O_CLOEXEC, 0);
      if (fd >= 0) {
        char ln[64], real[PATH_MAX];
        snprintf(ln, sizeof ln, "/proc/self/fd/%d", fd);
        ssize_t n =
            RAW(SYS_readlinkat, AT_FDCWD, ln, real, sizeof real - 1);
        RAW(SYS_close, fd);
        if (n > 0) {
          real[n] = 0;
          if (strcmp(real, abs)) say_in(op, real);
        }
      }
    }
  }
  errno = e;
}

static int missing(int e) { return e == ENOENT || e == ENOTDIR; }

// After a look at [p] that came to [r] (0: there).
static void looked(int dirfd, const char *p, int r, int flags) {
  if (!g_on || !p || !*p) return;
  int e = errno;
  if (r == 0) {
    struct stat st;
    if (raw_stat(dirfd, p, &st, flags & AT_SYMLINK_NOFOLLOW) == 0)
      say_path(S_ISDIR(st.st_mode) ? 'S' : 'A', dirfd, p);
  } else if (missing(e)) {
    say_path('N', dirfd, p);
  } else {
    say_path('R', dirfd, p);
  }
  errno = e;
}

// Whether something is at [p]; asked before a call that may make it.
static int there(int dirfd, const char *p) {
  struct stat st;
  int e = errno;
  int r = raw_stat(dirfd, p, &st, AT_SYMLINK_NOFOLLOW) == 0;
  errno = e;
  return r;
}

static void opened(int dirfd, const char *p, int flags, int before, int fd) {
  if (!g_on) return;
  int e = errno;
  if ((flags & O_TMPFILE) == O_TMPFILE && O_TMPFILE) return;
  if (fd < 0) {
    say_path(missing(e) ? 'N' : 'R', dirfd, p);
  } else if ((flags & O_CREAT) && !before) {
    say_path('W', dirfd, p);
  } else {
    struct stat st;
    int dir = (flags & O_DIRECTORY) ||
              (RAW(SYS_fstat, fd, &st) == 0 && S_ISDIR(st.st_mode));
    say_path(dir ? 'S' : 'R', dirfd, p);
  }
  errno = e;
}

#define REAL(ret, name, ...)                              \
  static ret (*real_##name)(__VA_ARGS__);                 \
  if (!real_##name) real_##name = dlsym(RTLD_NEXT, #name)

// ------------------------------------------------------------------ open

#define MODE_ARG(mode, flags)                                      \
  mode_t mode = 0;                                                 \
  if ((flags) & (O_CREAT | O_TMPFILE)) {                           \
    va_list ap;                                                    \
    va_start(ap, flags);                                           \
    mode = va_arg(ap, mode_t);                                     \
    va_end(ap);                                                    \
  }

#define OPEN(name)                                                 \
  int name(const char *p, int flags, ...) {                        \
    REAL(int, name, const char *, int, ...);                       \
    MODE_ARG(mode, flags)                                          \
    int before = g_on && (flags & O_CREAT) ? there(AT_FDCWD, p) : 1; \
    int fd = real_##name(p, flags, mode);                          \
    opened(AT_FDCWD, p, flags, before, fd);                        \
    return fd;                                                     \
  }
OPEN(open)
OPEN(open64)

#define OPENAT(name)                                               \
  int name(int d, const char *p, int flags, ...) {                 \
    REAL(int, name, int, const char *, int, ...);                  \
    MODE_ARG(mode, flags)                                          \
    int before = g_on && (flags & O_CREAT) ? there(d, p) : 1;      \
    int fd = real_##name(d, p, flags, mode);                       \
    opened(d, p, flags, before, fd);                               \
    return fd;                                                     \
  }
OPENAT(openat)
OPENAT(openat64)

int __open_2(const char *p, int flags) { return open(p, flags); }
int __open64_2(const char *p, int flags) { return open64(p, flags); }
int __openat_2(int d, const char *p, int flags) { return openat(d, p, flags); }
int __openat64_2(int d, const char *p, int flags) {
  return openat64(d, p, flags);
}

#define CREAT(name)                                                \
  int name(const char *p, mode_t mode) {                           \
    REAL(int, name, const char *, mode_t);                         \
    int before = g_on ? there(AT_FDCWD, p) : 1;                    \
    int fd = real_##name(p, mode);                                 \
    opened(AT_FDCWD, p, O_CREAT | O_WRONLY, before, fd);           \
    return fd;                                                     \
  }
CREAT(creat)
CREAT(creat64)

static void fopened(const char *p, const char *mode, int before, FILE *f) {
  if (!g_on || !p) return;
  int e = errno;
  if (!f)
    say_path(missing(e) ? 'N' : 'R', AT_FDCWD, p);
  else
    say_path(mode[0] != 'r' && !before ? 'W' : 'R', AT_FDCWD, p);
  errno = e;
}

#define FOPEN(name)                                                \
  FILE *name(const char *p, const char *mode) {                    \
    REAL(FILE *, name, const char *, const char *);                \
    int before = g_on ? there(AT_FDCWD, p) : 1;                    \
    FILE *f = real_##name(p, mode);                                \
    fopened(p, mode, before, f);                                   \
    return f;                                                      \
  }
FOPEN(fopen)
FOPEN(fopen64)

#define FREOPEN(name)                                              \
  FILE *name(const char *p, const char *mode, FILE *s) {           \
    REAL(FILE *, name, const char *, const char *, FILE *);        \
    int before = g_on && p ? there(AT_FDCWD, p) : 1;               \
    FILE *f = real_##name(p, mode, s);                             \
    fopened(p, mode, before, f);                                   \
    return f;                                                      \
  }
FREOPEN(freopen)
FREOPEN(freopen64)

// ------------------------------------------------------------------ stat

#define XSTAT(name, type, flags)                                   \
  int name(int v, const char *p, struct type *st) {                \
    REAL(int, name, int, const char *, struct type *);             \
    int r = real_##name(v, p, st);                                 \
    looked(AT_FDCWD, p, r, flags);                                 \
    return r;                                                      \
  }
XSTAT(__xstat, stat, 0)
XSTAT(__xstat64, stat64, 0)
XSTAT(__lxstat, stat, AT_SYMLINK_NOFOLLOW)
XSTAT(__lxstat64, stat64, AT_SYMLINK_NOFOLLOW)

#define XSTATAT(name, type)                                        \
  int name(int v, int d, const char *p, struct type *st, int f) {  \
    REAL(int, name, int, int, const char *, struct type *, int);   \
    int r = real_##name(v, d, p, st, f);                           \
    looked(d, p, r, f);                                            \
    return r;                                                      \
  }
XSTATAT(__fxstatat, stat)
XSTATAT(__fxstatat64, stat64)

#define STAT(name, type, flags)                                    \
  int name(const char *p, struct type *st) {                       \
    REAL(int, name, const char *, struct type *);                  \
    int r = real_##name(p, st);                                    \
    looked(AT_FDCWD, p, r, flags);                                 \
    return r;                                                      \
  }
STAT(stat, stat, 0)
STAT(stat64, stat64, 0)
STAT(lstat, stat, AT_SYMLINK_NOFOLLOW)
STAT(lstat64, stat64, AT_SYMLINK_NOFOLLOW)

#define STATAT(name, type)                                         \
  int name(int d, const char *p, struct type *st, int f) {         \
    REAL(int, name, int, const char *, struct type *, int);        \
    int r = real_##name(d, p, st, f);                              \
    looked(d, p, r, f);                                            \
    return r;                                                      \
  }
STATAT(fstatat, stat)
STATAT(fstatat64, stat64)

int statx(int d, const char *restrict p, int f, unsigned m,
          struct statx *restrict st) {
  REAL(int, statx, int, const char *, int, unsigned, struct statx *);
  int r = real_statx(d, p, f, m, st);
  looked(d, p, r, f);
  return r;
}

int access(const char *p, int mode) {
  REAL(int, access, const char *, int);
  int r = real_access(p, mode);
  looked(AT_FDCWD, p, r, 0);
  return r;
}
int eaccess(const char *p, int mode) {
  REAL(int, eaccess, const char *, int);
  int r = real_eaccess(p, mode);
  looked(AT_FDCWD, p, r, 0);
  return r;
}
int euidaccess(const char *p, int mode) {
  REAL(int, euidaccess, const char *, int);
  int r = real_euidaccess(p, mode);
  looked(AT_FDCWD, p, r, 0);
  return r;
}
int faccessat(int d, const char *p, int mode, int f) {
  REAL(int, faccessat, int, const char *, int, int);
  int r = real_faccessat(d, p, mode, f);
  looked(d, p, r, f);
  return r;
}

ssize_t readlink(const char *restrict p, char *restrict b, size_t n) {
  REAL(ssize_t, readlink, const char *, char *, size_t);
  ssize_t r = real_readlink(p, b, n);
  looked(AT_FDCWD, p, r < 0 ? -1 : 0, AT_SYMLINK_NOFOLLOW);
  return r;
}
ssize_t readlinkat(int d, const char *restrict p, char *restrict b, size_t n) {
  REAL(ssize_t, readlinkat, int, const char *, char *, size_t);
  ssize_t r = real_readlinkat(d, p, b, n);
  looked(d, p, r < 0 ? -1 : 0, AT_SYMLINK_NOFOLLOW);
  return r;
}
char *realpath(const char *restrict p, char *restrict out) {
  REAL(char *, realpath, const char *, char *);
  char *r = real_realpath(p, out);
  looked(AT_FDCWD, p, r ? 0 : -1, 0);
  return r;
}
char *canonicalize_file_name(const char *p) { return realpath(p, NULL); }

// ----------------------------------------------------------- directories

static void listed_fd(int fd) {
  if (!g_on) return;
  int e = errno;
  char ln[64], real[PATH_MAX];
  snprintf(ln, sizeof ln, "/proc/self/fd/%d", fd);
  ssize_t n = RAW(SYS_readlinkat, AT_FDCWD, ln, real, sizeof real - 1);
  if (n > 0) {
    real[n] = 0;
    say_in('D', real);
  }
  errno = e;
}

DIR *opendir(const char *p) {
  REAL(DIR *, opendir, const char *);
  DIR *d = real_opendir(p);
  if (g_on) {
    if (d)
      say_path('D', AT_FDCWD, p);
    else
      looked(AT_FDCWD, p, -1, 0);
  }
  return d;
}
DIR *fdopendir(int fd) {
  REAL(DIR *, fdopendir, int);
  DIR *d = real_fdopendir(fd);
  if (d) listed_fd(fd);
  return d;
}
int scandir(const char *restrict p, struct dirent ***restrict l,
            int (*f)(const struct dirent *),
            int (*c)(const struct dirent **, const struct dirent **)) {
  REAL(int, scandir, const char *, struct dirent ***,
       int (*)(const struct dirent *),
       int (*)(const struct dirent **, const struct dirent **));
  int r = real_scandir(p, l, f, c);
  if (r >= 0)
    say_path('D', AT_FDCWD, p);
  else
    looked(AT_FDCWD, p, -1, 0);
  return r;
}
int scandir64(const char *restrict p, struct dirent64 ***restrict l,
              int (*f)(const struct dirent64 *),
              int (*c)(const struct dirent64 **, const struct dirent64 **)) {
  REAL(int, scandir64, const char *, struct dirent64 ***,
       int (*)(const struct dirent64 *),
       int (*)(const struct dirent64 **, const struct dirent64 **));
  int r = real_scandir64(p, l, f, c);
  if (r >= 0)
    say_path('D', AT_FDCWD, p);
  else
    looked(AT_FDCWD, p, -1, 0);
  return r;
}
int inotify_add_watch(int fd, const char *p, uint32_t mask) {
  REAL(int, inotify_add_watch, int, const char *, uint32_t);
  int r = real_inotify_add_watch(fd, p, mask);
  struct stat st;
  if (g_on && r >= 0 && raw_stat(AT_FDCWD, p, &st, 0) == 0 &&
      S_ISDIR(st.st_mode))
    say_path('D', AT_FDCWD, p);
  else
    looked(AT_FDCWD, p, r < 0 ? -1 : 0, 0);
  return r;
}

// Walks of the C library itself: its inner calls do not come through here.
static void walks(const char *what) {
  if (g_on) say('!', what);
}
int ftw(const char *p, __ftw_func_t f, int n) {
  REAL(int, ftw, const char *, __ftw_func_t, int);
  walks("ftw");
  return real_ftw(p, f, n);
}
int ftw64(const char *p, __ftw64_func_t f, int n) {
  REAL(int, ftw64, const char *, __ftw64_func_t, int);
  walks("ftw64");
  return real_ftw64(p, f, n);
}
int nftw(const char *p, __nftw_func_t f, int n, int g) {
  REAL(int, nftw, const char *, __nftw_func_t, int, int);
  walks("nftw");
  return real_nftw(p, f, n, g);
}
int nftw64(const char *p, __nftw64_func_t f, int n, int g) {
  REAL(int, nftw64, const char *, __nftw64_func_t, int, int);
  walks("nftw64");
  return real_nftw64(p, f, n, g);
}
FTS *fts_open(char *const *p, int o,
              int (*c)(const FTSENT **, const FTSENT **)) {
  REAL(FTS *, fts_open, char *const *, int,
       int (*)(const FTSENT **, const FTSENT **));
  walks("fts");
  return real_fts_open(p, o, c);
}
int glob(const char *restrict p, int f, int (*e)(const char *, int),
         glob_t *restrict g) {
  REAL(int, glob, const char *, int, int (*)(const char *, int), glob_t *);
  walks("glob");
  return real_glob(p, f, e, g);
}
int glob64(const char *restrict p, int f, int (*e)(const char *, int),
           glob64_t *restrict g) {
  REAL(int, glob64, const char *, int, int (*)(const char *, int), glob64_t *);
  walks("glob64");
  return real_glob64(p, f, e, g);
}

// ----------------------------------------------------- made by the suite

static void made(int dirfd, const char *p, int before, int r) {
  if (!g_on) return;
  if (r == 0 && !before)
    say_path('W', dirfd, p);
  else
    looked(dirfd, p, before ? 0 : r, AT_SYMLINK_NOFOLLOW);
}
int mkdir(const char *p, mode_t m) {
  REAL(int, mkdir, const char *, mode_t);
  int b = g_on ? there(AT_FDCWD, p) : 1, r = real_mkdir(p, m);
  made(AT_FDCWD, p, b, r);
  return r;
}
int mkdirat(int d, const char *p, mode_t m) {
  REAL(int, mkdirat, int, const char *, mode_t);
  int b = g_on ? there(d, p) : 1, r = real_mkdirat(d, p, m);
  made(d, p, b, r);
  return r;
}
int symlink(const char *t, const char *p) {
  REAL(int, symlink, const char *, const char *);
  int b = g_on ? there(AT_FDCWD, p) : 1, r = real_symlink(t, p);
  made(AT_FDCWD, p, b, r);
  return r;
}
int symlinkat(const char *t, int d, const char *p) {
  REAL(int, symlinkat, const char *, int, const char *);
  int b = g_on ? there(d, p) : 1, r = real_symlinkat(t, d, p);
  made(d, p, b, r);
  return r;
}
int link(const char *f, const char *p) {
  REAL(int, link, const char *, const char *);
  looked(AT_FDCWD, f, there(AT_FDCWD, f) ? 0 : -1, 0);
  int b = g_on ? there(AT_FDCWD, p) : 1, r = real_link(f, p);
  made(AT_FDCWD, p, b, r);
  return r;
}

// Of a directory taken elsewhere, what is inside is not looked at here.
static void moved(int fd, const char *f, int td, const char *t, int b, int r) {
  if (!g_on) return;
  int e = errno;
  struct stat st;
  if (r == 0) {
    char abs[PATH_MAX];
    if (absolute(fd, f, abs)) say_in('R', abs);
    if (raw_stat(td, t, &st, AT_SYMLINK_NOFOLLOW) == 0 && b)
      say_path('R', td, t);
    else
      say_path('W', td, t);
  }
  errno = e;
}
int rename(const char *f, const char *t) {
  REAL(int, rename, const char *, const char *);
  int b = g_on ? there(AT_FDCWD, t) : 1, r = real_rename(f, t);
  moved(AT_FDCWD, f, AT_FDCWD, t, b, r);
  return r;
}
int renameat(int fd, const char *f, int td, const char *t) {
  REAL(int, renameat, int, const char *, int, const char *);
  int b = g_on ? there(td, t) : 1, r = real_renameat(fd, f, td, t);
  moved(fd, f, td, t, b, r);
  return r;
}
int renameat2(int fd, const char *f, int td, const char *t, unsigned fl) {
  REAL(int, renameat2, int, const char *, int, const char *, unsigned);
  int b = g_on ? there(td, t) : 1, r = real_renameat2(fd, f, td, t, fl);
  moved(fd, f, td, t, b, r);
  return r;
}

// ------------------------------------------------------------- libraries

static int loaded_one(struct dl_phdr_info *i, size_t n, void *data) {
  (void)n;
  (void)data;
  if (i->dlpi_name && i->dlpi_name[0] == '/')
    say_path('R', AT_FDCWD, i->dlpi_name);
  return 0;
}
static void loaded(void) {
  if (g_on) dl_iterate_phdr(loaded_one, NULL);
}
void *dlopen(const char *p, int flags) {
  REAL(void *, dlopen, const char *, int);
  void *h = real_dlopen(p, flags);
  if (g_on && p && strchr(p, '/')) {
    if (h)
      say_path('R', AT_FDCWD, p);
    else
      looked(AT_FDCWD, p, there(AT_FDCWD, p) ? 0 : -1, 0);
  }
  if (h) loaded();
  return h;
}

// ------------------------------------------------------- straight calls
//
// libuv (node) and others ask the kernel by number.

long syscall(long n, ...) {
  va_list ap;
  va_start(ap, n);
  long a = va_arg(ap, long), b = va_arg(ap, long), c = va_arg(ap, long),
       d = va_arg(ap, long), e = va_arg(ap, long), f = va_arg(ap, long);
  va_end(ap);
  char what[64];
  int before = 1;
#ifdef SYS_io_uring_setup
  // Files read through a ring are read by no call: a kernel without rings,
  // which every user of them can do without (libuv: its thread pool).
  if (g_on && n == SYS_io_uring_setup) {
    errno = ENOSYS;
    return -1;
  }
#endif
  if (g_on && n == SYS_openat && ((int)c & O_CREAT))
    before = there((int)a, (const char *)b);
#ifdef SYS_open
  if (g_on && n == SYS_open && ((int)b & O_CREAT))
    before = there(AT_FDCWD, (const char *)a);
#endif
  long r = RAW(n, a, b, c, d, e, f);
  if (!g_on) return r;
  int err = errno;
  switch (n) {
    case SYS_openat:
      opened((int)a, (const char *)b, (int)c, before, (int)r);
      break;
    case SYS_newfstatat:
      looked((int)a, (const char *)b, (int)r, (int)d);
      break;
    case SYS_statx:
      looked((int)a, (const char *)b, (int)r, (int)c);
      break;
    case SYS_faccessat:
#ifdef SYS_faccessat2
    case SYS_faccessat2:
#endif
    case SYS_readlinkat:
      looked((int)a, (const char *)b, r < 0 ? -1 : 0, AT_SYMLINK_NOFOLLOW);
      break;
    case SYS_getdents64:
      if (r >= 0) listed_fd((int)a);
      break;
#ifdef SYS_openat2
    case SYS_openat2:
#endif
#ifdef SYS_open
    case SYS_open:
      opened(AT_FDCWD, (const char *)a, (int)b, before, (int)r);
      break;
    case SYS_stat:
    case SYS_lstat:
    case SYS_access:
    case SYS_readlink:
      looked(AT_FDCWD, (const char *)a, r < 0 ? -1 : 0,
             n == SYS_lstat || n == SYS_readlink ? AT_SYMLINK_NOFOLLOW : 0);
      break;
    case SYS_getdents:
      if (r >= 0) listed_fd((int)a);
      break;
    case SYS_execve:
#endif
    case SYS_execveat:
      snprintf(what, sizeof what, "file call %ld by number", n);
      say('!', what);
      break;
    default:
      break;
  }
  errno = err;
  return r;
}

// ------------------------------------------------------ what it starts

// Whether [path] can be followed once it runs: this library is loaded into
// it (dynamically linked against glibc), or it is a script of such a one.
static void starts(const char *path, int depth) {
  char abs[PATH_MAX];
  if (!absolute(AT_FDCWD, path, abs)) return;
  say_path('R', AT_FDCWD, abs);
  int fd = raw_open(abs, O_RDONLY | O_CLOEXEC, 0);
  if (fd < 0) {
    // Nothing starts, or something this process may run but not read.
    if (!missing(errno)) say('!', "a program that cannot be read");
    return;
  }
  union {
    char b[4096];
    ElfW(Ehdr) h;
  } u;
  memset(&u, 0, sizeof u);
  ssize_t n = RAW(SYS_read, fd, u.b, sizeof u.b - 1);
  struct stat st;
  if (RAW(SYS_fstat, fd, &st) == 0 && (st.st_mode & (S_ISUID | S_ISGID)))
    say('!', "a set-uid program");
  if (n > 2 && u.b[0] == '#' && u.b[1] == '!') {
    char *p = u.b + 2;
    while (*p == ' ' || *p == '\t') p++;
    p[strcspn(p, " \t\r\n")] = 0;
    if (*p && depth < 4) starts(p, depth + 1);
  } else if (n > (ssize_t)sizeof(ElfW(Ehdr)) && !memcmp(u.b, ELFMAG, SELFMAG)) {
    int ok = 0;
    if (u.h.e_ident[EI_CLASS] == ELFCLASS64 &&
        u.h.e_phentsize == sizeof(ElfW(Phdr))) {
      for (int i = 0; i < u.h.e_phnum; i++) {
        ElfW(Phdr) ph;
        if (RAW(SYS_pread64, fd, &ph, sizeof ph,
                (long)(u.h.e_phoff + (size_t)i * sizeof ph)) != sizeof ph)
          break;
        if (ph.p_type != PT_INTERP) continue;
        char in[256];
        size_t want = ph.p_filesz < sizeof in - 1 ? ph.p_filesz : sizeof in - 1;
        ssize_t got = RAW(SYS_pread64, fd, in, want, (long)ph.p_offset);
        if (got > 0) {
          in[got] = 0;
          ok = strstr(in, "/ld-linux") != NULL;
        }
      }
    }
    if (!ok) {
      char m[PATH_MAX];
      snprintf(m, sizeof m, "%.3000s cannot be followed", abs);
      say('!', m);
    }
  }
  RAW(SYS_close, fd);
}

static void starting(const char *file, int search) {
  if (!g_on || !file) return;
  int e = errno;
  if (!search || strchr(file, '/')) {
    starts(file, 0);
  } else {
    const char *path = getenv("PATH");
    if (!path) path = "/bin:/usr/bin";
    for (const char *p = path;; p++) {
      size_t n = strcspn(p, ":");
      char cand[PATH_MAX];
      if (n + strlen(file) + 2 < sizeof cand) {
        snprintf(cand, sizeof cand, "%.*s/%s", (int)(n ? n : 1), n ? p : ".",
                 file);
        if (RAW(SYS_faccessat, AT_FDCWD, cand, X_OK) == 0) {
          starts(cand, 0);
          break;
        }
        say_path('N', AT_FDCWD, cand);
      }
      p += n;
      if (!*p) break;
    }
  }
  errno = e;
}

static int ours(const char *kv) {
  return !strncmp(kv, "LD_PRELOAD=", 11) || !strncmp(kv, "FUSHI_READS_", 12);
}

// [env] with this library in it, whatever the caller left out: a process
// started with an environment of its own is followed too.
static char **carried(char *const env[]) {
  if (!g_dir[0]) return (char **)env;
  size_t n = 0;
  const char *theirs = NULL;
  for (char *const *e = env; e && *e; e++) {
    n++;
    // The recorder's own tests start one of their own: this one steps aside,
    // and says that it did.
    if (!strncmp(*e, "FUSHI_READS_DIR=", 16) && strcmp(*e + 16, g_dir)) {
      if (g_on) say('!', "a recorder of its own");
      return (char **)env;
    }
    if (!strncmp(*e, "LD_PRELOAD=", 11)) theirs = *e + 11;
  }
  char **out = malloc((n + 7) * sizeof *out);
  if (!out) return (char **)env;
  size_t k = 0;
  for (char *const *e = env; e && *e; e++)
    if (!ours(*e)) out[k++] = *e;
  char *v = NULL;
  if (theirs && *theirs && !strstr(theirs, g_self)) {
    if (asprintf(&v, "LD_PRELOAD=%s:%s", g_self, theirs) > 0) out[k++] = v;
  } else if (asprintf(&v, "LD_PRELOAD=%s", g_self) > 0) {
    out[k++] = v;
  }
  if (asprintf(&v, "FUSHI_READS_DIR=%s", g_dir) > 0) out[k++] = v;
  if (asprintf(&v, "FUSHI_READS_REPO=%s", g_repo) > 0) out[k++] = v;
  if (asprintf(&v, "FUSHI_READS_KIND=%s", g_kind) > 0) out[k++] = v;
  const char *root = getenv("FUSHI_READS_ROOT");
  if (root && asprintf(&v, "FUSHI_READS_ROOT=%s", root) > 0) out[k++] = v;
  if (g_log[0] && asprintf(&v, "FUSHI_READS_LOG=%s", g_log) > 0) out[k++] = v;
  out[k] = NULL;
  return out;
}

int execve(const char *p, char *const argv[], char *const env[]) {
  REAL(int, execve, const char *, char *const[], char *const[]);
  starting(p, 0);
  return real_execve(p, argv, carried(env));
}
int execv(const char *p, char *const argv[]) { return execve(p, argv, environ); }
int execvpe(const char *p, char *const argv[], char *const env[]) {
  REAL(int, execvpe, const char *, char *const[], char *const[]);
  starting(p, 1);
  return real_execvpe(p, argv, carried(env));
}
int execvp(const char *p, char *const argv[]) {
  return execvpe(p, argv, environ);
}
int fexecve(int fd, char *const argv[], char *const env[]) {
  REAL(int, fexecve, int, char *const[], char *const[]);
  char ln[64];
  snprintf(ln, sizeof ln, "/proc/self/fd/%d", fd);
  starting(ln, 0);
  return real_fexecve(fd, argv, carried(env));
}

#define ARGV(first)                                                \
  size_t argc = 1;                                                 \
  va_list ap;                                                      \
  va_start(ap, first);                                             \
  while (va_arg(ap, char *)) argc++;                               \
  va_end(ap);                                                      \
  char *argv[argc + 1];                                            \
  argv[0] = (char *)first;                                         \
  va_start(ap, first);                                             \
  for (size_t i = 1; i <= argc; i++) argv[i] = va_arg(ap, char *);

int execl(const char *p, const char *a0, ...) {
  ARGV(a0)
  va_end(ap);
  return execve(p, argv, environ);
}
int execlp(const char *p, const char *a0, ...) {
  ARGV(a0)
  va_end(ap);
  return execvpe(p, argv, environ);
}
int execle(const char *p, const char *a0, ...) {
  ARGV(a0)
  char *const *env = va_arg(ap, char *const *);
  va_end(ap);
  return execve(p, argv, env);
}

int posix_spawn(pid_t *restrict pid, const char *restrict p,
                const posix_spawn_file_actions_t *restrict fa,
                const posix_spawnattr_t *restrict at, char *const argv[restrict],
                char *const env[restrict]) {
  REAL(int, posix_spawn, pid_t *, const char *,
       const posix_spawn_file_actions_t *, const posix_spawnattr_t *,
       char *const[], char *const[]);
  starting(p, 0);
  return real_posix_spawn(pid, p, fa, at, argv, carried(env));
}
int posix_spawnp(pid_t *restrict pid, const char *restrict p,
                 const posix_spawn_file_actions_t *restrict fa,
                 const posix_spawnattr_t *restrict at,
                 char *const argv[restrict], char *const env[restrict]) {
  REAL(int, posix_spawnp, pid_t *, const char *,
       const posix_spawn_file_actions_t *, const posix_spawnattr_t *,
       char *const[], char *const[]);
  starting(p, 1);
  return real_posix_spawnp(pid, p, fa, at, argv, carried(env));
}

// ----------------------------------------------------------------- start

static void before_fork(void) { pthread_mutex_lock(&g_mu); }
static void after_fork(void) { pthread_mutex_unlock(&g_mu); }

// The whole of a small file, NUL-terminated; its length, or -1.
static ssize_t slurp(const char *p, char *buf, size_t cap) {
  int fd = raw_open(p, O_RDONLY | O_CLOEXEC, 0);
  if (fd < 0) return -1;
  size_t at = 0;
  for (;;) {
    ssize_t n = RAW(SYS_read, fd, buf + at, cap - 1 - at);
    if (n <= 0) break;
    at += (size_t)n;
    if (at >= cap - 1) break;
  }
  RAW(SYS_close, fd);
  buf[at] = 0;
  return (ssize_t)at;
}

// Which suite a flutter_tester runs: the listener flutter_tools wrote next to
// the kernel it was given imports the test file by its file:// URL.
static void name_suite(char *cmdline, ssize_t n) {
  static char src[256 * 1024];
  for (char *a = cmdline; a < cmdline + n; a += strlen(a) + 1) {
    size_t len = strlen(a);
    if (len < 11 || strcmp(a + len - 10, ".dart.dill")) continue;
    char listener[PATH_MAX];
    if (len >= sizeof listener) continue;
    memcpy(listener, a, len - 5);
    listener[len - 5] = 0;
    if (slurp(listener, src, sizeof src) <= 0) continue;
    char *at = src;
    while ((at = strstr(at, "import 'file://")) != NULL) {
      at += 8;
      size_t e = strcspn(at, "'\n");
      if (at[e] == '\'' && !strncmp(at + e, "' as test;", 10)) {
        at[e] = 0;
        say('T', at);
        return;
      }
      at += e;
    }
  }
  say('!', "a flutter_tester of no known suite");
}

// The arguments of a git, on one line, in case it turns out to work on the
// checkout (its first look at the checkout's .git says so). Told where its
// repository is, it need not look there: said at once.
static void name_git(char *cmdline, ssize_t n) {
  g_git = 1;
  size_t at = 0;
  int told = getenv("GIT_DIR") != NULL;
  char *a = cmdline + strlen(cmdline) + 1;
  for (; a < cmdline + n; a += strlen(a) + 1) {
    if (!strncmp(a, "--git-dir", 9)) told = 1;
    size_t len = strlen(a);
    if (at + len + 2 >= sizeof g_git_args) {
      at = (size_t)snprintf(g_git_args, sizeof g_git_args, "too-long");
      break;
    }
    if (at) g_git_args[at++] = ' ';
    for (size_t k = 0; k < len; k++)
      g_git_args[at++] = (unsigned char)a[k] <= ' ' ? '?' : a[k];
  }
  g_git_args[at] = 0;
  if (told) say_git();
}

__attribute__((constructor)) static void start(void) {
  const char *dir = getenv("FUSHI_READS_DIR");
  const char *repo = getenv("FUSHI_READS_REPO");
  const char *kind = getenv("FUSHI_READS_KIND");
  if (!dir || !*dir || !repo || !*repo || !kind) return;
  Dl_info me;
  if (!dladdr((void *)start, &me) || !me.dli_fname) return;
  the_syscall();
  snprintf(g_dir, sizeof g_dir, "%s", dir);
  snprintf(g_repo, sizeof g_repo, "%s", repo);
  g_repo_len = strlen(g_repo);
  snprintf(g_kind, sizeof g_kind, "%s", kind);
  snprintf(g_self, sizeof g_self, "%s", me.dli_fname);

  static char cmd[128 * 1024];
  ssize_t n = slurp("/proc/self/cmdline", cmd, sizeof cmd);
  if (n < 0) n = 0;
  char exe[PATH_MAX];
  ssize_t x = RAW(SYS_readlinkat, AT_FDCWD, "/proc/self/exe", exe,
                  sizeof exe - 1);
  exe[x > 0 ? x : 0] = 0;
  const char *base = strrchr(exe, '/');
  base = base ? base + 1 : exe;

  const char *log = getenv("FUSHI_READS_LOG");
  int root = 0;
  if (log && *log) {
    snprintf(g_log, sizeof g_log, "%s", log);
    // `dart test` compiles its suites with a frontend_server of its own: what
    // that reads is the import closure, which the key holds as such.
    const char *parent = getenv("FUSHI_READS_ROOT");
    if (!strcmp(kind, "dart") && parent && atoi(parent) == getppid()) {
      for (char *a = cmd; a < cmd + n; a += strlen(a) + 1)
        if (strstr(a, "frontend_server")) return;
    }
  } else {
    root = !strcmp(kind, "dart") ? !strncmp(base, "dart", 4)
                                 : !strncmp(base, "flutter_tester", 14);
    if (!root) return;
    struct timespec now;
    clock_gettime(CLOCK_REALTIME, &now);
    snprintf(g_log, sizeof g_log, "%.3000s/%s-%d-%lld%09ld.reads", dir, kind,
             (int)getpid(), (long long)now.tv_sec, now.tv_nsec);
    char me_pid[32];
    snprintf(me_pid, sizeof me_pid, "%d", (int)getpid());
    setenv("FUSHI_READS_LOG", g_log, 1);
    setenv("FUSHI_READS_ROOT", me_pid, 1);
  }
  pthread_atfork(before_fork, after_fork, after_fork);
  g_on = 1;
  if (root && !strcmp(kind, "flutter")) name_suite(cmd, n);
  if (!strcmp(base, "git")) name_git(cmd, n);
  loaded();
}
