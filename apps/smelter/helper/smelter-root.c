/* The one thing Smelter runs as the administrator, through pkexec (polkit
 * action org.forgeos.smelter.install). It only ever runs pacman, with a copy
 * only root can touch and whose hash it has checked, or with a package name.
 *
 *   smelter-root send NAME SHA256 /path/to/package      (run by the user)
 *   smelter-root install NAME SHA256 < package           (run by pkexec)
 *   smelter-root repo NAME
 *   smelter-root remove NAME
 *
 * "send" has no privileges: it opens the package (and a signature beside it)
 * and runs pkexec with it as standard input, so no path of anyone's choosing is
 * on the command line the password prompt shows. A signature travels at the end
 * of the same stream: package, signature, "SMLTSIG1", its length. NAME is in
 * the arguments so the prompt can show it; the package must really be called
 * that. No shell, absolute paths, its own environment. SMELTER_ROOT and
 * SMELTER_TEST exist only in the tests' build. */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef SMELTER_ROOT
#define SMELTER_ROOT ""
#endif
#define PACMAN SMELTER_ROOT "/usr/bin/pacman"
#define SHA256SUM SMELTER_ROOT "/usr/bin/sha256sum"
#define PKEXEC SMELTER_ROOT "/usr/bin/pkexec"
#define HELPER "/usr/lib/smelter/smelter-root"
#define STATE SMELTER_ROOT "/var/lib/smelter"
#define SCRATCH SMELTER_ROOT "/var/tmp"
#define MAX_SIG (64 << 10)
#define MAGIC "SMLTSIG1"
#define MAX_PACKAGE (8LL << 30)

static char dir[512], copy[600], sig[640];

static void cleanup(void) {
  if (copy[0]) unlink(copy);
  if (sig[0]) unlink(sig);
  if (dir[0]) rmdir(dir);
}

/* Set once pacman may be changing the system: from then on nothing stops us,
 * so that the transaction finishes and the copy is still cleared away. */
static volatile sig_atomic_t committed;

static void interrupted(int signal) {
  if (committed) return;
  cleanup();
  _exit(128 + signal);
}

static void die(const char *why) {
  fprintf(stderr, "smelter-root: %s\n", why);
  exit(1);
}

static char *const clean_env[] = {"PATH=/usr/bin", "LC_ALL=C.UTF-8", "HOME=/root", NULL};

/* Runs a program, optionally keeping the start of its output. */
static int run(const char *const argv[], char *out, size_t size) {
  int fd[2];
  if (out && pipe(fd)) die("pipe");
  pid_t pid = fork();
  if (pid < 0) die("fork");
  if (pid == 0) {
    if (out) {
      dup2(fd[1], 1);
      close(fd[0]);
      close(fd[1]);
    }
    execve(argv[0], (char *const *)argv, clean_env);
    perror(argv[0]);
    _exit(127);
  }
  if (out) {
    close(fd[1]);
    size_t got = 0;
    ssize_t n;
    char spill[256];
    while ((n = read(fd[0], got < size - 1 ? out + got : spill,
                     got < size - 1 ? size - 1 - got : sizeof spill)) > 0)
      if (got < size - 1) got += n;
    out[got] = 0;
    close(fd[0]);
  }
  int status;
  while (waitpid(pid, &status, 0) < 0)
    if (errno != EINTR) die("wait");
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

static int good_name(const char *s) {
  size_t n = strlen(s);
  if (n == 0 || n > 128 || s[0] == '-' || s[0] == '.') return 0;
  return strspn(s, "abcdefghijklmnopqrstuvwxyz0123456789@._+-") == n;
}

/* Copies [length] bytes from where [from] stands to a new file of ours. */
static void copy_part(int from, const char *to, long long length) {
  int out = open(to, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (out < 0) die("cannot make the private copy");
  static char buf[1 << 20];
  while (length > 0) {
    ssize_t n = read(from, buf, length < (long long)sizeof buf ? (size_t)length : sizeof buf);
    if (n <= 0) die("cannot copy the file");
    length -= n;
    for (ssize_t done = 0; done < n;) {
      ssize_t w = write(out, buf + done, n - done);
      if (w <= 0) die("cannot write the private copy");
      done += w;
    }
  }
  if (close(out)) die("cannot write the private copy");
}

/* Removes stage folders left by runs that were killed, more than a day ago.
 * One in use is locked by its run, and left. */
static void sweep(void) {
  DIR *state = opendir(STATE);
  if (!state) return;
  struct dirent *e;
  while ((e = readdir(state))) {
    struct stat st;
    if (strncmp(e->d_name, "stage-", 6) || fstatat(dirfd(state), e->d_name, &st, AT_SYMLINK_NOFOLLOW) ||
        !S_ISDIR(st.st_mode) || time(NULL) - st.st_mtime < 24 * 60 * 60)
      continue;
    int fd = openat(dirfd(state), e->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) continue;
    DIR *old = flock(fd, LOCK_EX | LOCK_NB) ? NULL : fdopendir(fd);
    if (!old) {
      close(fd);
      continue;
    }
    struct dirent *f;
    while ((f = readdir(old))) unlinkat(dirfd(old), f->d_name, 0);
    unlinkat(dirfd(state), e->d_name, AT_REMOVEDIR);
    closedir(old);
  }
  closedir(state);
}

static int install(const char *name, const char *sha) {
  if (!good_name(name)) die("bad package name");
  if (strlen(sha) != 64 || strspn(sha, "0123456789abcdef") != 64) die("bad hash");
  struct stat in;
  if (fstat(0, &in) || !S_ISREG(in.st_mode)) die("the package must be given as a file on standard input");
  long long length = in.st_size, signed_by = 0;
  unsigned char tail[16];
  if (length >= 16 && pread(0, tail, 16, length - 16) == 16 && !memcmp(tail, MAGIC, 8)) {
    uint64_t n;
    memcpy(&n, tail + 8, 8);
    if (n == 0 || n > MAX_SIG || (long long)n > length - 16) die("that is not a package file");
    signed_by = n;
    length -= 16 + signed_by;
  }
  if (length > MAX_PACKAGE) die("the file is too large");

  if (mkdir(STATE, 0700) && errno != EEXIST) die("cannot make " STATE);
  struct stat st;
  if (lstat(STATE, &st) || !S_ISDIR(st.st_mode) || st.st_uid != geteuid() || (st.st_mode & 077))
    die(STATE " is not a private folder");
  struct sigaction act = {.sa_handler = interrupted, .sa_flags = SA_RESTART};
  sigaction(SIGINT, &act, NULL);
  sigaction(SIGTERM, &act, NULL);
  sigaction(SIGHUP, &act, NULL);
  sweep();
  snprintf(dir, sizeof dir, "%s/stage-XXXXXX", STATE);
  if (!mkdtemp(dir)) die("cannot make a staging folder");
  atexit(cleanup);
  int held = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (held < 0 || flock(held, LOCK_EX)) die("cannot hold the staging folder");
  snprintf(copy, sizeof copy, "%s/package.pkg.tar.zst", dir);

  if (lseek(0, 0, SEEK_SET)) die("cannot read the package");
  copy_part(0, copy, length);
  /* The signature goes beside the copy, so pacman checks it. */
  if (signed_by) {
    snprintf(sig, sizeof sig, "%s.sig", copy);
    copy_part(0, sig, signed_by);
  }

  char sum[128];
  const char *const hash[] = {SHA256SUM, "--", copy, NULL};
  if (run(hash, sum, sizeof sum) || strncmp(sum, sha, 64))
    die("the file is not the one you looked at");

  char real[256];
  const char *const query[] = {PACMAN, "-Qqp", "--", copy, NULL};
  if (run(query, real, sizeof real)) die("pacman cannot read the package");
  real[strcspn(real, "\n")] = 0;
  if (strcmp(real, name)) die("the package is not called what the prompt said");

  committed = 1;
  signal(SIGPIPE, SIG_IGN);
  const char *const add[] = {PACMAN, "-U", "--noconfirm", "--", copy, NULL};
  return run(add, NULL, 0);
}

/* Opens a regular file, not through a link. */
static int open_file(const char *path, long long max, long long *size) {
  int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  struct stat st;
  if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size > max) return -1;
  *size = st.st_size;
  return fd;
}

static void append(int to, int from, long long length) {
  static char buf[1 << 20];
  while (length > 0) {
    ssize_t n = read(from, buf, length < (long long)sizeof buf ? (size_t)length : sizeof buf);
    if (n <= 0 || write(to, buf, n) != n) die("cannot prepare the package");
    length -= n;
  }
}

/* The user's side: no privileges, and no way to get any but pkexec's. */
static int send(const char *name, const char *sha, const char *path) {
  if (!good_name(name)) die("bad package name");
  if (path[0] != '/' || strlen(path) > 4000) die("the file must be given by its full path");
  long long size, sig_size = 0;
  int fd = open_file(path, MAX_PACKAGE, &size);
  if (fd < 0) die("cannot open the file (links are not followed)");

  char beside[4100];
  snprintf(beside, sizeof beside, "%s.sig", path);
  struct stat st;
  int sig_fd = -1;
  if (lstat(beside, &st)) {
    if (errno != ENOENT) die("cannot look for the signature beside the file");
  } else if ((sig_fd = open_file(beside, MAX_SIG, &sig_size)) < 0 || sig_size == 0) {
    die("there is a signature beside the file that cannot be read (or is a link)");
  }
  if (sig_fd >= 0) {
    char both[] = SCRATCH "/smelter-XXXXXX";
    int all = mkostemp(both, O_CLOEXEC);
    if (all < 0 || unlink(both)) die("cannot prepare the package");
    append(all, fd, size);
    append(all, sig_fd, sig_size);
    uint64_t n = sig_size;
    if (write(all, MAGIC, 8) != 8 || write(all, &n, 8) != 8 || lseek(all, 0, SEEK_SET)) die("cannot prepare the package");
    fd = all;
  }
  if (fd != 0 && dup2(fd, 0) < 0) die("cannot pass the file on");
  execl(PKEXEC, "pkexec", HELPER, "install", name, sha, (char *)NULL);
  perror(PKEXEC);
  return 127;
}

int main(int argc, char **argv) {
  umask(022);
  if (argc == 5 && !strcmp(argv[1], "send")) {
    if (getuid() != geteuid() || (geteuid() == 0 && getenv("PKEXEC_UID"))) die("send is for the user, not the administrator");
    return send(argv[2], argv[3], argv[4]);
  }
#ifndef SMELTER_TEST
  if (geteuid() != 0) die("run me through pkexec");
#endif
  if (argc == 4 && !strcmp(argv[1], "install")) return install(argv[2], argv[3]);
  if (argc == 3 && (!strcmp(argv[1], "repo") || !strcmp(argv[1], "remove"))) {
    if (!good_name(argv[2])) die("bad package name");
    const char *const add[] = {PACMAN, "-S", "--needed", "--noconfirm", "--", argv[2], NULL};
    const char *const del[] = {PACMAN, "-R", "--noconfirm", "--", argv[2], NULL};
    signal(SIGINT, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);
    return run(strcmp(argv[1], "repo") ? del : add, NULL, 0);
  }
  die("usage: send NAME SHA256 PATH | install NAME SHA256 | repo NAME | remove NAME");
  return 2;
}
