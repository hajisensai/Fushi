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
//   FUSHI_READS_LOG   set by the root process for all it starts, with
//   FUSHI_READS_ROOT  its pid and
//   FUSHI_READS_SDK   the Dart SDK it is of.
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
//   M  a directory moved elsewhere: everything in it counts
//   W  made by the suite itself (nothing was there before)
//   G  a git that works on the checkout, with its arguments (what it reads
//      under .git is not written: the command says what it depends on)
//   !  something this library cannot follow (a static binary, a foreign libc,
//      a failed write of this log): no record may be made of the suite
//
// The lines of a log are in the order things happened, which tells what was there
// before the suite made it from what it made (suite_reads.sh `collect`, op F).
//
// Paths are real ones: links are followed as the kernel follows them, and each
// link of the checkout on the way has a line of its own.
//
// Whatever is not certain is `!`. A missing line would be a false green later;
// a superfluous one only a miss. Every function of the C library that takes a
// path is here or in the list of those that need not be
// (test/tools/suite_reads_test.dart goes through its headers). What makes its
// system calls itself is seen by none of this: static programs and Go's are
// told by their files.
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
#include <libintl.h>
#include <link.h>
#include <mntent.h>
#include <nl_types.h>
#include <pthread.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/fanotify.h>
#include <sys/inotify.h>
#include <sys/ipc.h>
#include <sys/mount.h>
#include <sys/quota.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/statvfs.h>
#include <sys/swap.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/xattr.h>
#include <time.h>
#include <unistd.h>
#include <utime.h>
#include <utmp.h>
#include <utmpx.h>
#include <wordexp.h>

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
//
// A path is taken apart the way the kernel does it: one name after another,
// every link followed where it stands, `..` from where that led. Folding the
// text instead names another file as soon as a link is before a `..`.

static const char *unix_path(const struct sockaddr *a, socklen_t n) {
  static __thread char p[sizeof ((struct sockaddr_un *)0)->sun_path + 1];
  if (!g_on || !a || n <= sizeof(sa_family_t) || a->sa_family != AF_UNIX)
    return NULL;
  size_t k = n - sizeof(sa_family_t);
  if (k > sizeof p - 1) k = sizeof p - 1;
  memcpy(p, ((const struct sockaddr_un *)a)->sun_path, k);
  p[k] = 0;
  return p[0] ? p : NULL;
}

static int in_repo(const char *p) {
  return !strncmp(p, g_repo, g_repo_len) &&
         (p[g_repo_len] == '/' || p[g_repo_len] == 0);
}

static void say_git(void) { say('G', g_git_args); }

static int under_git(const char *abs) {
  const char *rest = abs + g_repo_len;
  return !strncmp(rest, "/.git", 5) && (rest[5] == 0 || rest[5] == '/');
}

// One line about a real path (no link in it) when it is of the checkout.
static void say_in(char op, const char *real) {
  if (!in_repo(real)) return;
  if (g_git && under_git(real))
    say_git();
  else
    say(op, real);
}

static void unsure(const char *what, const char *p) {
  char m[PATH_MAX + 64];
  snprintf(m, sizeof m, "%s: %.3000s", what, p ? p : "(none)");
  for (char *c = m; *c; c++)
    if (*c == '\t' || *c == '\n' || *c == '\r') *c = '?';
  say('!', m);
}

static int ends_deleted(const char *p) {
  size_t n = strlen(p);
  return n > 10 && !strcmp(p + n - 10, " (deleted)");
}

// Where [fd] is; 0 when that is no path (a pipe, a socket).
static int fd_path(int fd, char *out) {
  char ln[64];
  snprintf(ln, sizeof ln, "/proc/self/fd/%d", fd);
  ssize_t n = RAW(SYS_readlinkat, AT_FDCWD, ln, out, PATH_MAX - 1);
  if (n <= 0 || n >= PATH_MAX - 1) return 0;
  out[n] = 0;
  return out[0] == '/';
}

enum found {
  THERE,      // [at]'s path is what the name leads to, [at]'s mode what it is
  GONE,       // nothing is there: [at]'s path is the first name that is not
  ELSEWHERE,  // nothing of the checkout, or all of it said already
  LOST        // this library cannot tell
};
struct at {
  char path[PATH_MAX];
  mode_t mode;
};

enum last {
  FOLLOW,    // the last name is followed when it is a link
  NOFOLLOW,  // it is what is asked about
  UNSEEN     // it is not looked at: only where it is
};

// Where [p] (relative to [dirfd]) leads, saying each link of the checkout on
// the way: what it holds is an input as well.
static enum found resolve(int dirfd, const char *p, enum last last,
                          struct at *at) {
  char *cur = at->path;
  size_t n = 0;
  at->mode = 0;
  size_t len = strlen(p);
  if (len >= PATH_MAX) return ELSEWHERE;  // ENAMETOOLONG, whatever is there
  if (p[0] != '/') {
    if (dirfd == AT_FDCWD) {
      long g = RAW(SYS_getcwd, cur, PATH_MAX);
      if (g <= 1 || cur[0] != '/') return LOST;  // a working directory deleted
      n = (size_t)g - 1;
    } else {
      if (!fd_path(dirfd, cur)) return ELSEWHERE;  // no directory
      if (ends_deleted(cur)) return LOST;
      n = strlen(cur);
    }
    if (n == 1) n = 0;
  }
  cur[n] = 0;
  struct stat st;

  // No `..`, and what opens under this very name: no link was in it.
  if (last != UNSEEN && (p[0] == '/' || n)) {
    char name[2 * PATH_MAX];
    memcpy(name, cur, n);
    size_t k = n;
    int plain = 1, slash = 0;
    for (const char *s = p; *s && plain;) {
      while (*s == '/') s++;
      size_t c = strcspn(s, "/");
      if (!c) break;
      slash = s[c] == '/';
      if (c == 2 && s[0] == '.' && s[1] == '.') plain = 0;
      if (!(c == 1 && s[0] == '.')) {
        name[k++] = '/';
        memcpy(name + k, s, c);
        k += c;
      }
      s += c;
    }
    name[k] = 0;
    if (plain && k && k < PATH_MAX && !slash) {
      int fd = raw_open(name, O_PATH | O_CLOEXEC |
                                  (last == NOFOLLOW ? O_NOFOLLOW : 0), 0);
      if (fd >= 0) {
        char real[PATH_MAX];
        int same = fd_path(fd, real) && !strcmp(real, name) &&
                   RAW(SYS_fstat, fd, &st) == 0;
        RAW(SYS_close, fd);
        if (same) {
          strcpy(cur, name);
          at->mode = st.st_mode;
          return THERE;
        }
      }
    }
  }

  char rest[2 * PATH_MAX + 2];
  memcpy(rest, p, len + 1);
  size_t i = 0;
  int links = 0;
  at->mode = S_IFDIR;
  for (;;) {
    while (rest[i] == '/') i++;
    if (!rest[i]) break;
    size_t c = strcspn(rest + i, "/");
    char *name = rest + i;
    i += c;
    int slash = rest[i] == '/';
    size_t j = i;
    while (rest[j] == '/') j++;
    int final = !rest[j];
    if (c == 1 && name[0] == '.') continue;
    if (c == 2 && name[0] == '.' && name[1] == '.') {
      while (n && cur[n - 1] != '/') n--;
      if (n) n--;
      cur[n] = 0;
      at->mode = S_IFDIR;
      continue;
    }
    if (n + c + 2 >= PATH_MAX) return LOST;
    size_t up = n;
    cur[n++] = '/';
    memcpy(cur + n, name, c);
    n += c;
    cur[n] = 0;
    if (final && last == UNSEEN) return THERE;
    if (raw_stat(AT_FDCWD, cur, &st, AT_SYMLINK_NOFOLLOW) != 0) {
      if (errno == ENAMETOOLONG) return ELSEWHERE;
      if (errno != ENOENT && errno != ENOTDIR) return LOST;
      // A process that ended.
      if (!strncmp(cur, "/proc/", 6)) return ELSEWHERE;
      // The rest as well, when it says where in what is not there.
      int up_again = 0;
      for (size_t s = j; rest[s];) {
        size_t e = strcspn(rest + s, "/");
        if (e == 2 && rest[s] == '.' && rest[s + 1] == '.') up_again = 1;
        s += e;
        while (rest[s] == '/') s++;
      }
      for (size_t s = j; rest[s] && !up_again;) {
        size_t e = strcspn(rest + s, "/");
        if (!(e == 1 && rest[s] == '.')) {
          if (n + e + 2 >= PATH_MAX) return LOST;
          cur[n++] = '/';
          memcpy(cur + n, rest + s, e);
          n += e;
          cur[n] = 0;
        }
        s += e;
        while (rest[s] == '/') s++;
      }
      return GONE;
    }
    if (S_ISLNK(st.st_mode)) {
      if (final && last == NOFOLLOW && !slash) {
        at->mode = st.st_mode;
        return THERE;
      }
      if (++links > 40) return LOST;
      say_in('A', cur);
      char to[2 * PATH_MAX + 2];
      ssize_t t = RAW(SYS_readlinkat, AT_FDCWD, cur, to, PATH_MAX - 1);
      if (t <= 0 || t >= PATH_MAX - 1) return LOST;
      to[t] = 0;
      if (!strncmp(cur, "/proc/", 6)) {
        // Of the kernel's own making: a pipe, a file that is deleted.
        if (to[0] != '/' && strchr(to, ':')) return ELSEWHERE;
        if (ends_deleted(to)) return in_repo(to) ? LOST : ELSEWHERE;
      }
      size_t left = strlen(rest + i);
      if ((size_t)t + left + 1 >= sizeof rest) return LOST;
      memcpy(to + t, rest + i, left + 1);
      memcpy(rest, to, (size_t)t + left + 1);
      i = 0;
      n = to[0] == '/' ? 0 : up;
      cur[n] = 0;
      at->mode = S_IFDIR;
      continue;
    }
    at->mode = st.st_mode;
    if (!S_ISDIR(st.st_mode) && (!final || slash)) {
      // A file where a directory was asked for: that is the answer.
      say_in('A', cur);
      return ELSEWHERE;
    }
  }
  if (!n) strcpy(cur, "/");
  return THERE;
}

static int missing(int e) { return e == ENOENT || e == ENOTDIR; }

// The call said nothing about any path: a wrong pointer, a wrong descriptor.
static int void_call(int e) { return e == EFAULT || e == EBADF; }

static void say_there(const struct at *at) {
  say_in(S_ISDIR(at->mode) ? 'S' : 'A', at->path);
}

// A look at [p] as it is now.
static void ask(int dirfd, const char *p, enum last last) {
  if (!g_on || !p || !*p) return;
  int e = errno;
  struct at at;
  switch (resolve(dirfd, p, last, &at)) {
    case THERE: say_there(&at); break;
    case GONE: say_in('N', at.path); break;
    case LOST: unsure("a path that cannot be told", p); break;
    case ELSEWHERE: break;
  }
  errno = e;
}

// After a look at [p] that came to [r] (0: there).
static void looked(int dirfd, const char *p, int r, int flags) {
  if (!g_on || !p || !*p) return;
  int e = errno;
  if (r != 0 && void_call(e)) return;
  int gone = r != 0 && missing(e);
  struct at at;
  switch (resolve(dirfd, p, flags & AT_SYMLINK_NOFOLLOW ? NOFOLLOW : FOLLOW,
                  &at)) {
    case THERE:
      // ENOTDIR is a file where the call wanted a directory. Otherwise it
      // came between the call and this look.
      if (gone && e == ENOENT && in_repo(at.path))
        unsure("a path that came meanwhile", at.path);
      else
        say_there(&at);
      break;
    case GONE:
      if (gone)
        say_in('N', at.path);
      else
        unsure("a path that went meanwhile", at.path);
      break;
    case LOST: unsure("a path that cannot be told", p); break;
    case ELSEWHERE: break;
  }
  errno = e;
}

// `op` of what [p] leads to, which is there.
static void say_path(char op, int dirfd, const char *p, enum last last) {
  if (!g_on || !p || !*p) return;
  int e = errno;
  struct at at;
  switch (resolve(dirfd, p, last, &at)) {
    case THERE: say_in(op, at.path); break;
    case GONE: unsure("a path that went meanwhile", at.path); break;
    case LOST: unsure("a path that cannot be told", p); break;
    case ELSEWHERE: break;
  }
  errno = e;
}

// Something this library does not follow, at [p]: elsewhere it is no matter.
static void not_here(const char *what, int dirfd, const char *p) {
  if (!g_on || !p || !*p) return;
  int e = errno;
  struct at at;
  enum found f = resolve(dirfd, p, FOLLOW, &at);
  if (f == LOST || (f != ELSEWHERE && in_repo(at.path))) unsure(what, p);
  errno = e;
}

// Something no path tells the reach of.
static void never(const char *what) {
  if (g_on) say('!', what);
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
  if (!g_on || !p) return;
  int e = errno;
  enum last last = flags & O_NOFOLLOW ? NOFOLLOW : FOLLOW;
  if ((flags & O_TMPFILE) == O_TMPFILE && O_TMPFILE) {
    ask(dirfd, p, last);
  } else if (fd < 0) {
    looked(dirfd, p, -1, last == NOFOLLOW ? AT_SYMLINK_NOFOLLOW : 0);
  } else {
    // The descriptor says what was opened, whatever became of the name; the
    // name says over which links.
    char real[PATH_MAX];
    struct stat st;
    int known = fd_path(fd, real);
    struct at at;
    enum found f = resolve(dirfd, p, last, &at);
    if (known && ends_deleted(real) && in_repo(real)) f = LOST;
    if (f == LOST || (f == GONE && in_repo(at.path)))
      unsure("a file that went meanwhile", p);
    else if (known && RAW(SYS_fstat, fd, &st) == 0)
      say_in(S_ISDIR(st.st_mode)            ? 'S'
             : (flags & O_CREAT) && !before ? 'W'
                                            : 'R',
             real);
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

#ifdef SYS_openat2
// In the C library since 2.43. Named by its symbol: whether the headers here
// declare it and its struct is their business, not ours.
int reads_openat2(int d, const char *p, const void *how, size_t size)
    __asm__("openat2");
int reads_openat2(int d, const char *p, const void *how, size_t size) {
  struct {
    uint64_t flags, mode, resolve;
  } h;
  int told = g_on && how && size >= sizeof h;
  if (told) memcpy(&h, how, sizeof h);
  int before = told && (h.flags & O_CREAT) ? there(d, p) : 1;
  int fd = (int)RAW(SYS_openat2, d, p, how, size);
  int e = errno;
  // A lookup held to a root, or kept from links, is not the one followed here.
  if (told && !h.resolve)
    opened(d, p, (int)h.flags, before, fd);
  else if (fd >= 0 || told)
    never("openat2 with a lookup of its own");
  errno = e;
  return fd;
}
#endif

int __open(const char *p, int flags, ...) {
  MODE_ARG(mode, flags)
  return open(p, flags, mode);
}
int __open64(const char *p, int flags, ...) {
  MODE_ARG(mode, flags)
  return open64(p, flags, mode);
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
  opened(AT_FDCWD, p, mode[0] != 'r' ? O_CREAT : 0, before, f ? fileno(f) : -1);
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
FOPEN(_IO_fopen)
FOPEN(setmntent)
FOPEN(__setmntent)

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
STAT(statfs, statfs, 0)
STAT(__statfs, statfs, 0)
STAT(statfs64, statfs64, 0)
STAT(statvfs, statvfs, 0)
STAT(statvfs64, statvfs64, 0)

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
// The same, of a program built with _FORTIFY_SOURCE.
ssize_t __readlink_chk(const char *restrict p, char *restrict b, size_t n,
                       size_t room) {
  REAL(ssize_t, __readlink_chk, const char *, char *, size_t, size_t);
  ssize_t r = real___readlink_chk(p, b, n, room);
  looked(AT_FDCWD, p, r < 0 ? -1 : 0, AT_SYMLINK_NOFOLLOW);
  return r;
}
ssize_t __readlinkat_chk(int d, const char *restrict p, char *restrict b,
                         size_t n, size_t room) {
  REAL(ssize_t, __readlinkat_chk, int, const char *, char *, size_t, size_t);
  ssize_t r = real___readlinkat_chk(d, p, b, n, room);
  looked(d, p, r < 0 ? -1 : 0, AT_SYMLINK_NOFOLLOW);
  return r;
}
char *__realpath_chk(const char *restrict p, char *restrict out, size_t room) {
  REAL(char *, __realpath_chk, const char *, char *, size_t);
  char *r = real___realpath_chk(p, out, room);
  looked(AT_FDCWD, p, r ? 0 : -1, 0);
  return r;
}
key_t ftok(const char *p, int id) {
  REAL(key_t, ftok, const char *, int);
  ask(AT_FDCWD, p, FOLLOW);
  return real_ftok(p, id);
}
long pathconf(const char *p, int name) {
  REAL(long, pathconf, const char *, int);
  ask(AT_FDCWD, p, FOLLOW);
  return real_pathconf(p, name);
}
int chdir(const char *p) {
  REAL(int, chdir, const char *);
  ask(AT_FDCWD, p, FOLLOW);
  return real_chdir(p);
}

#define XATTR(name, ret, last, params, args)                       \
  ret name params {                                                \
    REAL(ret, name, ATTR_TYPES params);                            \
    ask(AT_FDCWD, p, last);                                        \
    return real_##name args;                                       \
  }
#define ATTR_TYPES(...) __VA_ARGS__
XATTR(getxattr, ssize_t, FOLLOW,
      (const char *p, const char *k, void *v, size_t n), (p, k, v, n))
XATTR(lgetxattr, ssize_t, NOFOLLOW,
      (const char *p, const char *k, void *v, size_t n), (p, k, v, n))
XATTR(listxattr, ssize_t, FOLLOW, (const char *p, char *l, size_t n), (p, l, n))
XATTR(llistxattr, ssize_t, NOFOLLOW, (const char *p, char *l, size_t n),
      (p, l, n))
XATTR(setxattr, int, FOLLOW,
      (const char *p, const char *k, const void *v, size_t n, int f),
      (p, k, v, n, f))
XATTR(lsetxattr, int, NOFOLLOW,
      (const char *p, const char *k, const void *v, size_t n, int f),
      (p, k, v, n, f))
XATTR(removexattr, int, FOLLOW, (const char *p, const char *k), (p, k))
XATTR(lremovexattr, int, NOFOLLOW, (const char *p, const char *k), (p, k))

// ----------------------------------------------------------- directories

static void listed_fd(int fd) {
  if (!g_on) return;
  int e = errno;
  char real[PATH_MAX];
  if (fd_path(fd, real)) {
    if (ends_deleted(real) && in_repo(real))
      unsure("a directory that went meanwhile", real);
    else
      say_in('D', real);
  }
  errno = e;
}

DIR *opendir(const char *p) {
  REAL(DIR *, opendir, const char *);
  DIR *d = real_opendir(p);
  looked(AT_FDCWD, p, d ? 0 : -1, 0);
  if (d) listed_fd(dirfd(d));
  return d;
}
DIR *fdopendir(int fd) {
  REAL(DIR *, fdopendir, int);
  DIR *d = real_fdopendir(fd);
  if (d) listed_fd(fd);
  return d;
}
ssize_t getdents64(int fd, void *b, size_t n) {
  REAL(ssize_t, getdents64, int, void *, size_t);
  ssize_t r = real_getdents64(fd, b, n);
  if (r >= 0) listed_fd(fd);
  return r;
}
#define DIRENTRIES(name, off)                                      \
  ssize_t name(int fd, char *restrict b, size_t n, off *restrict at) { \
    REAL(ssize_t, name, int, char *, size_t, off *);               \
    ssize_t r = real_##name(fd, b, n, at);                         \
    if (r >= 0) listed_fd(fd);                                     \
    return r;                                                      \
  }
DIRENTRIES(getdirentries, off_t)
DIRENTRIES(getdirentries64, off64_t)
static void scanned(int dirfd, const char *p, int r) {
  if (r >= 0)
    say_path('D', dirfd, p, FOLLOW);
  else
    looked(dirfd, p, -1, 0);
}
int scandir(const char *restrict p, struct dirent ***restrict l,
            int (*f)(const struct dirent *),
            int (*c)(const struct dirent **, const struct dirent **)) {
  REAL(int, scandir, const char *, struct dirent ***,
       int (*)(const struct dirent *),
       int (*)(const struct dirent **, const struct dirent **));
  int r = real_scandir(p, l, f, c);
  scanned(AT_FDCWD, p, r);
  return r;
}
int scandir64(const char *restrict p, struct dirent64 ***restrict l,
              int (*f)(const struct dirent64 *),
              int (*c)(const struct dirent64 **, const struct dirent64 **)) {
  REAL(int, scandir64, const char *, struct dirent64 ***,
       int (*)(const struct dirent64 *),
       int (*)(const struct dirent64 **, const struct dirent64 **));
  int r = real_scandir64(p, l, f, c);
  scanned(AT_FDCWD, p, r);
  return r;
}
int scandirat(int d, const char *restrict p, struct dirent ***restrict l,
              int (*f)(const struct dirent *),
              int (*c)(const struct dirent **, const struct dirent **)) {
  REAL(int, scandirat, int, const char *, struct dirent ***,
       int (*)(const struct dirent *),
       int (*)(const struct dirent **, const struct dirent **));
  int r = real_scandirat(d, p, l, f, c);
  scanned(d, p, r);
  return r;
}
int scandirat64(int d, const char *restrict p, struct dirent64 ***restrict l,
                int (*f)(const struct dirent64 *),
                int (*c)(const struct dirent64 **, const struct dirent64 **)) {
  REAL(int, scandirat64, int, const char *, struct dirent64 ***,
       int (*)(const struct dirent64 *),
       int (*)(const struct dirent64 **, const struct dirent64 **));
  int r = real_scandirat64(d, p, l, f, c);
  scanned(d, p, r);
  return r;
}
int inotify_add_watch(int fd, const char *p, uint32_t mask) {
  REAL(int, inotify_add_watch, int, const char *, uint32_t);
  int r = real_inotify_add_watch(fd, p, mask);
  if (!g_on || !p || (r < 0 && void_call(errno))) return r;
  int e = errno;
  struct at at;
  if (r >= 0 && resolve(AT_FDCWD, p, FOLLOW, &at) == THERE &&
      S_ISDIR(at.mode))
    say_in('D', at.path);
  errno = e;
  looked(AT_FDCWD, p, r < 0 ? -1 : 0, 0);
  return r;
}

// ------------------------------------------- what cannot be followed
//
// The C library's own walks (their inner calls do not come through here), and
// what changes what a path means.

int ftw(const char *p, __ftw_func_t f, int n) {
  REAL(int, ftw, const char *, __ftw_func_t, int);
  never("ftw");
  return real_ftw(p, f, n);
}
int ftw64(const char *p, __ftw64_func_t f, int n) {
  REAL(int, ftw64, const char *, __ftw64_func_t, int);
  never("ftw64");
  return real_ftw64(p, f, n);
}
int nftw(const char *p, __nftw_func_t f, int n, int g) {
  REAL(int, nftw, const char *, __nftw_func_t, int, int);
  never("nftw");
  return real_nftw(p, f, n, g);
}
int nftw64(const char *p, __nftw64_func_t f, int n, int g) {
  REAL(int, nftw64, const char *, __nftw64_func_t, int, int);
  never("nftw64");
  return real_nftw64(p, f, n, g);
}
FTS *fts_open(char *const *p, int o,
              int (*c)(const FTSENT **, const FTSENT **)) {
  REAL(FTS *, fts_open, char *const *, int,
       int (*)(const FTSENT **, const FTSENT **));
  never("fts");
  return real_fts_open(p, o, c);
}
FTS64 *fts64_open(char *const *p, int o,
                  int (*c)(const FTSENT64 **, const FTSENT64 **)) {
  REAL(FTS64 *, fts64_open, char *const *, int,
       int (*)(const FTSENT64 **, const FTSENT64 **));
  never("fts64");
  return real_fts64_open(p, o, c);
}
int glob(const char *restrict p, int f, int (*e)(const char *, int),
         glob_t *restrict g) {
  REAL(int, glob, const char *, int, int (*)(const char *, int), glob_t *);
  never("glob");
  return real_glob(p, f, e, g);
}
int glob64(const char *restrict p, int f, int (*e)(const char *, int),
           glob64_t *restrict g) {
  REAL(int, glob64, const char *, int, int (*)(const char *, int), glob64_t *);
  never("glob64");
  return real_glob64(p, f, e, g);
}
int wordexp(const char *restrict w, wordexp_t *restrict e, int f) {
  REAL(int, wordexp, const char *, wordexp_t *, int);
  never("wordexp");
  return real_wordexp(w, e, f);
}
int chroot(const char *p) {
  REAL(int, chroot, const char *);
  never("chroot");
  return real_chroot(p);
}
int mount(const char *s, const char *d, const char *t, unsigned long f,
          const void *data) {
  REAL(int, mount, const char *, const char *, const char *, unsigned long,
       const void *);
  never("mount");
  return real_mount(s, d, t, f, data);
}
int umount(const char *p) {
  REAL(int, umount, const char *);
  never("umount");
  return real_umount(p);
}
int umount2(const char *p, int f) {
  REAL(int, umount2, const char *, int);
  never("umount");
  return real_umount2(p, f);
}
int unshare(int f) {
  REAL(int, unshare, int);
  never("unshare");
  return real_unshare(f);
}
int setns(int fd, int t) {
  REAL(int, setns, int, int);
  never("setns");
  return real_setns(fd, t);
}
// `int name(int, const char *, unsigned)` of <sys/mount.h>.
#define MOUNT_FD(name)                                             \
  int name(int d, const char *p, unsigned f) {                     \
    REAL(int, name, int, const char *, unsigned);                  \
    never(#name);                                                  \
    if (real_##name) return real_##name(d, p, f);                  \
    errno = ENOSYS;                                                \
    return -1;                                                     \
  }
MOUNT_FD(fspick)
MOUNT_FD(open_tree)
int move_mount(int a, const char *p, int b, const char *q, unsigned f) {
  REAL(int, move_mount, int, const char *, int, const char *, unsigned);
  never("move_mount");
  if (real_move_mount) return real_move_mount(a, p, b, q, f);
  errno = ENOSYS;
  return -1;
}
int mount_setattr(int d, const char *p, unsigned f, struct mount_attr *a,
                  size_t n) {
  REAL(int, mount_setattr, int, const char *, unsigned, struct mount_attr *,
       size_t);
  never("mount_setattr");
  if (real_mount_setattr) return real_mount_setattr(d, p, f, a, n);
  errno = ENOSYS;
  return -1;
}
int name_to_handle_at(int d, const char *p, struct file_handle *h, int *m,
                      int f) {
  REAL(int, name_to_handle_at, int, const char *, struct file_handle *, int *,
       int);
  not_here("name_to_handle_at", d, p);
  return real_name_to_handle_at(d, p, h, m, f);
}
int open_by_handle_at(int m, struct file_handle *h, int f) {
  REAL(int, open_by_handle_at, int, struct file_handle *, int);
  never("open_by_handle_at");
  return real_open_by_handle_at(m, h, f);
}
int fanotify_mark(int fd, unsigned f, uint64_t mask, int d, const char *p) {
  REAL(int, fanotify_mark, int, unsigned, uint64_t, int, const char *);
  never("fanotify_mark");
  return real_fanotify_mark(fd, f, mask, d, p);
}
int acct(const char *p) {
  REAL(int, acct, const char *);
  not_here("acct", AT_FDCWD, p);
  return real_acct(p);
}
int swapon(const char *p, int f) {
  REAL(int, swapon, const char *, int);
  not_here("swapon", AT_FDCWD, p);
  return real_swapon(p, f);
}
int swapoff(const char *p) {
  REAL(int, swapoff, const char *);
  not_here("swapoff", AT_FDCWD, p);
  return real_swapoff(p);
}
int quotactl(int c, const char *p, int id, char *a) {
  REAL(int, quotactl, int, const char *, int, char *);
  not_here("quotactl", AT_FDCWD, p);
  return real_quotactl(c, p, id, a);
}
int revoke(const char *p) {
  REAL(int, revoke, const char *);
  not_here("revoke", AT_FDCWD, p);
  return real_revoke(p);
}
int utmpname(const char *p) {
  REAL(int, utmpname, const char *);
  not_here("utmpname", AT_FDCWD, p);
  return real_utmpname(p);
}
int utmpxname(const char *p) {
  REAL(int, utmpxname, const char *);
  not_here("utmpxname", AT_FDCWD, p);
  return real_utmpxname(p);
}
void updwtmp(const char *p, const struct utmp *u) {
  REAL(void, updwtmp, const char *, const struct utmp *);
  not_here("updwtmp", AT_FDCWD, p);
  real_updwtmp(p, u);
}
void updwtmpx(const char *p, const struct utmpx *u) {
  REAL(void, updwtmpx, const char *, const struct utmpx *);
  not_here("updwtmpx", AT_FDCWD, p);
  real_updwtmpx(p, u);
}
// The catalogues are opened later, by the library itself.
char *bindtextdomain(const char *domain, const char *p) {
  REAL(char *, bindtextdomain, const char *, const char *);
  not_here("bindtextdomain", AT_FDCWD, p);
  return real_bindtextdomain(domain, p);
}
nl_catd catopen(const char *p, int f) {
  REAL(nl_catd, catopen, const char *, int);
  if (p && strchr(p, '/')) not_here("catopen", AT_FDCWD, p);
  return real_catopen(p, f);
}

// ----------------------------------------------------- made by the suite

static void made(int dirfd, const char *p, int before, int r) {
  if (!g_on) return;
  if (r == 0 && !before)
    say_path('W', dirfd, p, NOFOLLOW);
  else
    ask(dirfd, p, NOFOLLOW);
}
#define MADE(d, p, call)                                           \
  int b = g_on ? there(d, p) : 1, r = call;                        \
  made(d, p, b, r);                                                \
  return r;
int mkdir(const char *p, mode_t m) {
  REAL(int, mkdir, const char *, mode_t);
  MADE(AT_FDCWD, p, real_mkdir(p, m))
}
int mkdirat(int d, const char *p, mode_t m) {
  REAL(int, mkdirat, int, const char *, mode_t);
  MADE(d, p, real_mkdirat(d, p, m))
}
int mkfifo(const char *p, mode_t m) {
  REAL(int, mkfifo, const char *, mode_t);
  MADE(AT_FDCWD, p, real_mkfifo(p, m))
}
int mkfifoat(int d, const char *p, mode_t m) {
  REAL(int, mkfifoat, int, const char *, mode_t);
  MADE(d, p, real_mkfifoat(d, p, m))
}
int mknod(const char *p, mode_t m, dev_t v) {
  REAL(int, mknod, const char *, mode_t, dev_t);
  MADE(AT_FDCWD, p, real_mknod(p, m, v))
}
int mknodat(int d, const char *p, mode_t m, dev_t v) {
  REAL(int, mknodat, int, const char *, mode_t, dev_t);
  MADE(d, p, real_mknodat(d, p, m, v))
}
int __xmknod(int v, const char *p, mode_t m, dev_t *t) {
  REAL(int, __xmknod, int, const char *, mode_t, dev_t *);
  MADE(AT_FDCWD, p, real___xmknod(v, p, m, t))
}
int __xmknodat(int v, int d, const char *p, mode_t m, dev_t *t) {
  REAL(int, __xmknodat, int, int, const char *, mode_t, dev_t *);
  MADE(d, p, real___xmknodat(v, d, p, m, t))
}
int symlink(const char *t, const char *p) {
  REAL(int, symlink, const char *, const char *);
  MADE(AT_FDCWD, p, real_symlink(t, p))
}
int symlinkat(const char *t, int d, const char *p) {
  REAL(int, symlinkat, const char *, int, const char *);
  MADE(d, p, real_symlinkat(t, d, p))
}
int link(const char *f, const char *p) {
  REAL(int, link, const char *, const char *);
  ask(AT_FDCWD, f, NOFOLLOW);
  MADE(AT_FDCWD, p, real_link(f, p))
}
int linkat(int fd, const char *f, int d, const char *p, int flags) {
  REAL(int, linkat, int, const char *, int, const char *, int);
  ask(fd, f, flags & AT_SYMLINK_FOLLOW ? FOLLOW : NOFOLLOW);
  MADE(d, p, real_linkat(fd, f, d, p, flags))
}
#define MKTEMP(name, params, args)                                 \
  int name params {                                                \
    REAL(int, name, ATTR_TYPES params);                            \
    int fd = real_##name args;                                     \
    if (fd >= 0) made(AT_FDCWD, t, 0, 0);                          \
    return fd;                                                     \
  }
MKTEMP(mkstemp, (char *t), (t))
MKTEMP(mkstemp64, (char *t), (t))
MKTEMP(mkostemp, (char *t, int f), (t, f))
MKTEMP(mkostemp64, (char *t, int f), (t, f))
MKTEMP(mkstemps, (char *t, int s), (t, s))
MKTEMP(mkstemps64, (char *t, int s), (t, s))
MKTEMP(mkostemps, (char *t, int s, int f), (t, s, f))
MKTEMP(mkostemps64, (char *t, int s, int f), (t, s, f))
char *mkdtemp(char *t) {
  REAL(char *, mkdtemp, char *);
  char *r = real_mkdtemp(t);
  if (r) made(AT_FDCWD, r, 0, 0);
  return r;
}
int bind(int s, const struct sockaddr *a, socklen_t n) {
  REAL(int, bind, int, const struct sockaddr *, socklen_t);
  const char *p = unix_path(a, n);
  if (!p) return real_bind(s, a, n);
  MADE(AT_FDCWD, p, real_bind(s, a, n))
}
int connect(int s, const struct sockaddr *a, socklen_t n) {
  REAL(int, connect, int, const struct sockaddr *, socklen_t);
  const char *p = unix_path(a, n);
  if (p) ask(AT_FDCWD, p, FOLLOW);
  return real_connect(s, a, n);
}

int __connect(int s, const struct sockaddr *a, socklen_t n) {
  return connect(s, a, n);
}

// Changes of what is there: whether it is, is what they tell.
#define CHANGE(name, d, last, params, args)                        \
  int name params {                                                \
    REAL(int, name, ATTR_TYPES params);                            \
    ask(d, p, last);                                               \
    return real_##name args;                                       \
  }
CHANGE(unlink, AT_FDCWD, NOFOLLOW, (const char *p), (p))
CHANGE(unlinkat, d, NOFOLLOW, (int d, const char *p, int f), (d, p, f))
CHANGE(rmdir, AT_FDCWD, NOFOLLOW, (const char *p), (p))
CHANGE(remove, AT_FDCWD, NOFOLLOW, (const char *p), (p))
CHANGE(truncate, AT_FDCWD, FOLLOW, (const char *p, off_t n), (p, n))
CHANGE(truncate64, AT_FDCWD, FOLLOW, (const char *p, off64_t n), (p, n))
CHANGE(chmod, AT_FDCWD, FOLLOW, (const char *p, mode_t m), (p, m))
CHANGE(lchmod, AT_FDCWD, NOFOLLOW, (const char *p, mode_t m), (p, m))
CHANGE(fchmodat, d, f & AT_SYMLINK_NOFOLLOW ? NOFOLLOW : FOLLOW,
       (int d, const char *p, mode_t m, int f), (d, p, m, f))
CHANGE(chown, AT_FDCWD, FOLLOW, (const char *p, uid_t u, gid_t g), (p, u, g))
CHANGE(lchown, AT_FDCWD, NOFOLLOW, (const char *p, uid_t u, gid_t g), (p, u, g))
CHANGE(fchownat, d, f & AT_SYMLINK_NOFOLLOW ? NOFOLLOW : FOLLOW,
       (int d, const char *p, uid_t u, gid_t g, int f), (d, p, u, g, f))
CHANGE(utime, AT_FDCWD, FOLLOW, (const char *p, const struct utimbuf *t),
       (p, t))
CHANGE(utimes, AT_FDCWD, FOLLOW, (const char *p, const struct timeval t[2]),
       (p, t))
CHANGE(lutimes, AT_FDCWD, NOFOLLOW, (const char *p, const struct timeval t[2]),
       (p, t))
CHANGE(futimesat, d, FOLLOW, (int d, const char *p, const struct timeval t[2]),
       (d, p, t))
CHANGE(utimensat, d, f & AT_SYMLINK_NOFOLLOW ? NOFOLLOW : FOLLOW,
       (int d, const char *p, const struct timespec t[2], int f), (d, p, t, f))

// Of a directory taken elsewhere, what is inside is not looked at here: all
// of it counts (M).
static void moved(int fd, const char *f, int td, const char *t, int b, int r) {
  if (!g_on) return;
  int e = errno;
  if (r == 0) {
    struct at to;
    switch (resolve(td, t, NOFOLLOW, &to)) {
      case THERE:
        say_path(S_ISDIR(to.mode) ? 'M' : 'R', fd, f, UNSEEN);
        say_in(b ? 'R' : 'W', to.path);
        break;
      case ELSEWHERE: break;
      default: unsure("a move that cannot be told", t);
    }
  } else if (!void_call(e)) {
    ask(fd, f, NOFOLLOW);
    ask(td, t, NOFOLLOW);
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
  if (fl & ~1u) never("a rename that is none");  // more than NOREPLACE
  int b = g_on ? there(td, t) : 1, r = real_renameat2(fd, f, td, t, fl);
  moved(fd, f, td, t, b, r);
  return r;
}

// ------------------------------------------------------------- libraries

static int loaded_one(struct dl_phdr_info *i, size_t n, void *data) {
  (void)n;
  (void)data;
  if (i->dlpi_name && i->dlpi_name[0] == '/')
    say_path('R', AT_FDCWD, i->dlpi_name, FOLLOW);
  return 0;
}
static void loaded(void) {
  if (g_on) dl_iterate_phdr(loaded_one, NULL);
}
static void dlopened(const char *p, void *h) {
  if (!g_on || !p) return;
  int e = errno;
  if (strchr(p, '/')) {
    ask(AT_FDCWD, p, FOLLOW);
  } else {
    // By its name: the directories it was looked for in first.
    const char *dirs = getenv("LD_LIBRARY_PATH");
    while (dirs && *dirs) {
      size_t n = strcspn(dirs, ":;");
      char at[PATH_MAX];
      if (n && n + strlen(p) + 2 < sizeof at) {
        snprintf(at, sizeof at, "%.*s/%s", (int)n, dirs, p);
        ask(AT_FDCWD, at, FOLLOW);
      }
      dirs += n;
      if (*dirs) dirs++;
    }
  }
  if (h) loaded();
  errno = e;
}
void *dlopen(const char *p, int flags) {
  REAL(void *, dlopen, const char *, int);
  void *h = real_dlopen(p, flags);
  dlopened(p, h);
  return h;
}
// Another namespace: this library is not in it, nor are its calls seen.
void *dlmopen(Lmid_t ns, const char *p, int flags) {
  REAL(void *, dlmopen, Lmid_t, const char *, int);
  if (ns != LM_ID_BASE) never("dlmopen");
  void *h = real_dlmopen(ns, p, flags);
  dlopened(p, h);
  return h;
}

// ------------------------------------------------------- straight calls
//
// libuv (node) and others ask the kernel by number.

// Calls that name no path and start nothing. What is not here and not in
// [syscall]'s own cases is `!`.
static int pathless(long n) {
  switch (n) {
    case SYS_read:
    case SYS_write:
    case SYS_readv:
    case SYS_writev:
    case SYS_pread64:
    case SYS_pwrite64:
    case SYS_preadv:
    case SYS_pwritev:
    case SYS_preadv2:
    case SYS_pwritev2:
    case SYS_close:
#ifdef SYS_close_range
    case SYS_close_range:
#endif
    case SYS_fstat:
    case SYS_lseek:
    case SYS_mmap:
    case SYS_mprotect:
    case SYS_munmap:
    case SYS_mremap:
    case SYS_madvise:
    case SYS_msync:
    case SYS_mlock:
    case SYS_mlock2:
    case SYS_munlock:
    case SYS_mincore:
    case SYS_mbind:
    case SYS_set_mempolicy:
    case SYS_get_mempolicy:
    case SYS_brk:
    case SYS_ioctl:
    case SYS_fcntl:
    case SYS_flock:
    case SYS_fsync:
    case SYS_fdatasync:
    case SYS_ftruncate:
    case SYS_fallocate:
    case SYS_sync_file_range:
    case SYS_copy_file_range:
    case SYS_sendfile:
    case SYS_splice:
    case SYS_tee:
    case SYS_dup:
    case SYS_dup3:
    case SYS_pipe2:
    case SYS_eventfd2:
    case SYS_timerfd_create:
    case SYS_timerfd_settime:
    case SYS_timerfd_gettime:
    case SYS_signalfd4:
    case SYS_epoll_create1:
    case SYS_epoll_ctl:
    case SYS_epoll_pwait:
#ifdef SYS_epoll_pwait2
    case SYS_epoll_pwait2:
#endif
    case SYS_ppoll:
    case SYS_pselect6:
    case SYS_memfd_create:
    case SYS_membarrier:
    case SYS_futex:
#ifdef SYS_futex_waitv
    case SYS_futex_waitv:
#endif
    case SYS_set_robust_list:
    case SYS_get_robust_list:
#ifdef SYS_rseq
    case SYS_rseq:
#endif
    case SYS_gettid:
    case SYS_getpid:
    case SYS_getppid:
    case SYS_getpgid:
    case SYS_getsid:
    case SYS_getuid:
    case SYS_geteuid:
    case SYS_getgid:
    case SYS_getegid:
    case SYS_getgroups:
    case SYS_getrandom:
    case SYS_getcpu:
    case SYS_getrusage:
    case SYS_getrlimit:
    case SYS_prlimit64:
    case SYS_getpriority:
    case SYS_setpriority:
    case SYS_ioprio_get:
    case SYS_ioprio_set:
    case SYS_sched_yield:
    case SYS_sched_getaffinity:
    case SYS_sched_setaffinity:
    case SYS_sched_getattr:
    case SYS_sched_setattr:
    case SYS_sched_getscheduler:
    case SYS_sched_setscheduler:
    case SYS_sched_getparam:
    case SYS_sched_setparam:
    case SYS_clock_gettime:
    case SYS_clock_getres:
    case SYS_clock_nanosleep:
    case SYS_nanosleep:
    case SYS_gettimeofday:
    case SYS_uname:
    case SYS_capget:
    case SYS_sysinfo:
    case SYS_prctl:
    case SYS_kill:
    case SYS_tkill:
    case SYS_tgkill:
    case SYS_rt_sigaction:
    case SYS_rt_sigprocmask:
    case SYS_rt_sigtimedwait:
    case SYS_rt_sigqueueinfo:
    case SYS_rt_tgsigqueueinfo:
    case SYS_sigaltstack:
    case SYS_wait4:
    case SYS_waitid:
#ifdef SYS_pidfd_open
    case SYS_pidfd_open:
#endif
#ifdef SYS_pidfd_send_signal
    case SYS_pidfd_send_signal:
#endif
    case SYS_exit:
    case SYS_exit_group:
    case SYS_socket:
    case SYS_socketpair:
    case SYS_listen:
    case SYS_accept4:
    case SYS_getsockname:
    case SYS_getpeername:
    case SYS_getsockopt:
    case SYS_setsockopt:
    case SYS_shutdown:
    case SYS_recvfrom:
    case SYS_recvmsg:
    case SYS_recvmmsg:
    case SYS_perf_event_open:
    case SYS_seccomp:
      return 1;
    default:
      return 0;
  }
}

long syscall(long n, ...) {
  va_list ap;
  va_start(ap, n);
  long a = va_arg(ap, long), b = va_arg(ap, long), c = va_arg(ap, long),
       d = va_arg(ap, long), e = va_arg(ap, long), f = va_arg(ap, long);
  va_end(ap);
#ifdef SYS_openat2
  if (n == SYS_openat2)
    return reads_openat2((int)a, (const char *)b, (const void *)c, (size_t)d);
#endif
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
    case SYS_faccessat:  // it has no flags
      looked((int)a, (const char *)b, (int)r, 0);
      break;
#ifdef SYS_faccessat2
    case SYS_faccessat2:
      looked((int)a, (const char *)b, (int)r, (int)d);
      break;
#endif
    case SYS_readlinkat:
      looked((int)a, (const char *)b, r < 0 ? -1 : 0, AT_SYMLINK_NOFOLLOW);
      break;
    case SYS_getdents64:
      if (r >= 0) listed_fd((int)a);
      break;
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
    case SYS_pipe:
    case SYS_dup2:
    case SYS_poll:
    case SYS_select:
    case SYS_epoll_create:
    case SYS_epoll_wait:
    case SYS_eventfd:
    case SYS_getpgrp:
    case SYS_time:
    case SYS_arch_prctl:
      break;
#endif
    default:
      if (!pathless(n)) {
        char what[64];
        snprintf(what, sizeof what, "call %ld by number", n);
        say('!', what);
      }
      break;
  }
  errno = err;
  return r;
}

// ------------------------------------------------------ what it starts

// Go asks the kernel itself, linked against the C library or not; its linker
// leaves a note of that name.
static int go_note(int fd, const ElfW(Phdr) * ph) {
  char b[4096];
  size_t want = ph->p_filesz < sizeof b ? ph->p_filesz : sizeof b;
  ssize_t got = RAW(SYS_pread64, fd, b, want, (long)ph->p_offset);
  for (size_t at = 0; got > 0 && at + 16 <= (size_t)got;) {
    ElfW(Nhdr) h;
    memcpy(&h, b + at, sizeof h);
    if (h.n_namesz == 4 && !memcmp(b + at + sizeof h, "Go\0", 4)) return 1;
    size_t step = sizeof h + ((h.n_namesz + 3u) & ~3u) + ((h.n_descsz + 3u) & ~3u);
    if (step > sizeof b) break;
    at += step;
  }
  return 0;
}

// Whether [path] can be followed once it runs: this library is loaded into
// it (dynamically linked against glibc), or it is a script of such a one.
static void starts(const char *path, int depth) {
  int fd = raw_open(path, O_RDONLY | O_CLOEXEC, 0);
  opened(AT_FDCWD, path, O_RDONLY, 1, fd);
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
        if (ph.p_type == PT_NOTE && go_note(fd, &ph)) {
          ok = 0;
          break;
        }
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
      snprintf(m, sizeof m, "%.3000s cannot be followed", path);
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
        ask(AT_FDCWD, cand, FOLLOW);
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
  char **out = malloc((n + 8) * sizeof *out);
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
  const char *sdk = getenv("FUSHI_READS_SDK");
  if (sdk && asprintf(&v, "FUSHI_READS_SDK=%s", sdk) > 0) out[k++] = v;
  if (g_log[0] && asprintf(&v, "FUSHI_READS_LOG=%s", g_log) > 0) out[k++] = v;
  out[k] = NULL;
  return out;
}

int execve(const char *p, char *const argv[], char *const env[]) {
  REAL(int, execve, const char *, char *const[], char *const[]);
  starting(p, 0);
  return real_execve(p, argv, carried(env));
}
int execveat(int d, const char *p, char *const argv[], char *const env[],
             int flags) {
  REAL(int, execveat, int, const char *, char *const[], char *const[], int);
  never("execveat");
  return real_execveat(d, p, argv, carried(env), flags);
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


// A descriptor for the child, and no pid: where the library has them.
#define PIDFD_SPAWN(name, search)                                  \
  int name(int *restrict fd, const char *restrict p,               \
           const posix_spawn_file_actions_t *restrict fa,          \
           const posix_spawnattr_t *restrict at,                   \
           char *const argv[restrict], char *const env[restrict]) { \
    REAL(int, name, int *, const char *,                           \
         const posix_spawn_file_actions_t *, const posix_spawnattr_t *, \
         char *const[], char *const[]);                            \
    if (!real_##name) return ENOSYS;                               \
    starting(p, search);                                           \
    return real_##name(fd, p, fa, at, argv, carried(env));         \
  }
PIDFD_SPAWN(pidfd_spawn, 0)
PIDFD_SPAWN(pidfd_spawnp, 1)

// What a child opens before it runs; a relative name depends on where it then
// is, and what it runs on that as well.
int posix_spawn_file_actions_addopen(posix_spawn_file_actions_t *restrict fa,
                                     int fd, const char *restrict p, int flags,
                                     mode_t m) {
  REAL(int, posix_spawn_file_actions_addopen, posix_spawn_file_actions_t *, int,
       const char *, int, mode_t);
  if (p && p[0] == '/')
    not_here("a file a child opens", AT_FDCWD, p);
  else
    never("a file a child opens");
  return real_posix_spawn_file_actions_addopen(fa, fd, p, flags, m);
}
int posix_spawn_file_actions_addchdir_np(
    posix_spawn_file_actions_t *restrict fa, const char *restrict p) {
  REAL(int, posix_spawn_file_actions_addchdir_np, posix_spawn_file_actions_t *,
       const char *);
  never("a child that starts elsewhere");
  return real_posix_spawn_file_actions_addchdir_np(fa, p);
}
int posix_spawn_file_actions_addfchdir_np(posix_spawn_file_actions_t *fa,
                                          int fd) {
  REAL(int, posix_spawn_file_actions_addfchdir_np, posix_spawn_file_actions_t *,
       int);
  never("a child that starts elsewhere");
  return real_posix_spawn_file_actions_addfchdir_np(fa, fd);
}

// The library starts the shell itself, with the environment as it is.
static void shell(void) {
  if (!g_on) return;
  const char *pre = getenv("LD_PRELOAD"), *log = getenv("FUSHI_READS_LOG");
  if (!pre || !strstr(pre, g_self) || !log || strcmp(log, g_log))
    say('!', "a shell without the recorder");
}
int system(const char *c) {
  REAL(int, system, const char *);
  if (c) shell();
  return real_system(c);
}
FILE *popen(const char *c, const char *m) {
  REAL(FILE *, popen, const char *, const char *);
  shell();
  return real_popen(c, m);
}
int __libc_system(const char *c) { return system(c); }
FILE *_IO_popen(const char *c, const char *m) { return popen(c, m); }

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
// the kernel it was given imports the test file by its file:// URL. A kernel
// of all the run's test files (ci/patches/flutter-sdk 0006, BUG-7019) has one
// listener each beside it, listener_<n>.dart, and the process is told its <n>.
static void name_suite(char *cmdline, ssize_t n) {
  static char src[256 * 1024];
  for (char *a = cmdline; a < cmdline + n; a += strlen(a) + 1) {
    size_t len = strlen(a);
    if (len < 11 || strcmp(a + len - 10, ".dart.dill")) continue;
    char listener[PATH_MAX];
    if (len >= sizeof listener) continue;
    memcpy(listener, a, len - 5);
    listener[len - 5] = 0;
    // Not of this process when a suite started this flutter_tester and the
    // variable is that suite's: then there is no such file beside the kernel.
    const char *entry = getenv("FUSHI_FLUTTER_TEST_ENTRY");
    char own[PATH_MAX];
    int m = entry && *entry && strspn(entry, "0123456789") == strlen(entry)
                ? snprintf(own, sizeof own, "%.*s_%s.dart", (int)(len - 10),
                           listener, entry)
                : 0;
    if (!(m > 0 && (size_t)m < sizeof own && slurp(own, src, sizeof src) > 0) &&
        slurp(listener, src, sizeof src) <= 0)
      continue;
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
  int whole = 1;
  // What of its environment bears on it, by name.
  for (char **e = environ; *e; e++) {
    if (strncmp(*e, "GIT_", 4)) continue;
    size_t len = strcspn(*e, "=");
    if (at + len + 8 >= sizeof g_git_args) {
      whole = 0;
      break;
    }
    at += (size_t)snprintf(g_git_args + at, sizeof g_git_args - at,
                           "%s--env=%.*s", at ? " " : "", (int)len, *e);
  }
  int told = getenv("GIT_DIR") != NULL;
  char *a = cmdline + strlen(cmdline) + 1;
  for (; a < cmdline + n; a += strlen(a) + 1) {
    if (!strncmp(a, "--git-dir", 9)) told = 1;
    size_t len = strlen(a);
    if (!whole || at + len + 2 >= sizeof g_git_args) {
      whole = 0;
      continue;
    }
    if (at) g_git_args[at++] = ' ';
    for (size_t k = 0; k < len; k++)
      g_git_args[at++] = (unsigned char)a[k] <= ' ' ? '?' : a[k];
  }
  g_git_args[at] = 0;
  // Nothing of it, rather than what there was room for: no git command.
  if (!whole) snprintf(g_git_args, sizeof g_git_args, "too-long");
  if (told) say_git();
}

// Where the file [p] is, links followed.
static int real_file(const char *p, char *out) {
  int fd = raw_open(p, O_PATH | O_CLOEXEC, 0);
  if (fd < 0) return 0;
  int ok = fd_path(fd, out);
  RAW(SYS_close, fd);
  return ok;
}

// Whether this is the compiler of the Dart SDK the root process is of: one of
// the SDK's own programs ([exe], links followed) running the SDK's own
// frontend_server snapshot. By what it is, not by a word among its arguments: a
// test may start a program with any.
static int is_frontend_server(const char *exe, char *cmdline, ssize_t n) {
  const char *sdk = getenv("FUSHI_READS_SDK");
  size_t len = sdk ? strlen(sdk) : 0;
  if (!len || strncmp(exe, sdk, len) || strncmp(exe + len, "/bin/", 5)) return 0;
  const char *base = exe + len + 5;
  if (strcmp(base, "dart") && strcmp(base, "dartvm") &&
      strcmp(base, "dartaotruntime"))
    return 0;
  // What it runs is its first word that is no option.
  char *a = cmdline + strlen(cmdline) + 1;
  while (a < cmdline + n && *a == '-') a += strlen(a) + 1;
  char at[PATH_MAX];
  if (a >= cmdline + n || !real_file(a, at)) return 0;
  if (strncmp(at, sdk, len) || at[len] != '/') return 0;
  base = strrchr(at, '/') + 1;
  size_t name = strlen(base), end = strlen(".snapshot");
  return !strncmp(base, "frontend_server", strlen("frontend_server")) &&
         name > end && !strcmp(base + name - end, ".snapshot");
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
    if (!strcmp(kind, "dart") && parent && atoi(parent) == getppid() &&
        is_frontend_server(exe, cmd, n))
      return;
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
    // `<sdk>/bin/dart`.
    char sdk[PATH_MAX];
    snprintf(sdk, sizeof sdk, "%s", exe);
    for (int up = 0; up < 2; up++) {
      char *slash = strrchr(sdk, '/');
      if (slash) *slash = 0;
    }
    setenv("FUSHI_READS_SDK", sdk, 1);
  }
  pthread_atfork(before_fork, after_fork, after_fork);
  g_on = 1;
  if (root && !strcmp(kind, "flutter")) name_suite(cmd, n);
  if (!strcmp(base, "git")) name_git(cmd, n);
  loaded();
}
