/* Starts Smelter's box, unprivileged: smelter-box /usr/bin/bwrap ARGS...
 * Closes every descriptor above 2, so nothing the caller holds open reaches the
 * box, and hands bwrap a seccomp filter for what runs inside: no kernel
 * keyring, tracing, bpf, io_uring, mounting, new namespaces or modules, no
 * faking terminal input, and only this architecture's system calls. */
#define _GNU_SOURCE
#include <errno.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/sched.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>

#if !defined(__x86_64__)
#error "the filter is written for x86_64"
#endif

static const int denied[] = {
    SYS_keyctl, SYS_add_key, SYS_request_key,
    SYS_ptrace, SYS_process_vm_readv, SYS_process_vm_writev, SYS_pidfd_getfd, SYS_kcmp,
    SYS_bpf, SYS_perf_event_open, SYS_userfaultfd,
    SYS_io_uring_setup, SYS_io_uring_enter, SYS_io_uring_register,
    SYS_mount, SYS_umount2, SYS_pivot_root, SYS_chroot, SYS_mount_setattr, SYS_open_tree, SYS_move_mount,
    SYS_fsopen, SYS_fsconfig, SYS_fsmount, SYS_fspick, SYS_open_by_handle_at,
    SYS_unshare, SYS_setns,
    SYS_kexec_load, SYS_kexec_file_load, SYS_init_module, SYS_finit_module, SYS_delete_module,
    SYS_reboot, SYS_swapon, SYS_swapoff, SYS_acct, SYS_syslog,
};

static struct sock_filter code[256];
static unsigned short len;

static void op(unsigned short c, unsigned char jt, unsigned char jf, unsigned int k) {
  code[len++] = (struct sock_filter){c, jt, jf, k};
}

#define LOAD(field) op(BPF_LD | BPF_W | BPF_ABS, 0, 0, offsetof(struct seccomp_data, field))
#define RETURN(v) op(BPF_RET | BPF_K, 0, 0, v)
#define UNLESS(jump, k, skip) op(BPF_JMP | jump | BPF_K, 0, skip, k)
#define DENY RETURN(SECCOMP_RET_ERRNO | EPERM)

static void filter(void) {
  LOAD(arch);
  op(BPF_JMP | BPF_JEQ | BPF_K, 1, 0, AUDIT_ARCH_X86_64);
  DENY;
  LOAD(nr);
  UNLESS(BPF_JGE, 0x40000000u, 1); /* x32 */
  DENY;
  for (size_t i = 0; i < sizeof denied / sizeof *denied; i++) {
    UNLESS(BPF_JEQ, denied[i], 1);
    DENY;
  }
  /* clone3 passes its flags in memory, where a filter cannot look: say it does
   * not exist, and the C library uses clone. */
  UNLESS(BPF_JEQ, SYS_clone3, 1);
  RETURN(SECCOMP_RET_ERRNO | ENOSYS);
  UNLESS(BPF_JEQ, SYS_clone, 4);
  LOAD(args[0]);
  UNLESS(BPF_JSET, CLONE_NEWNS | CLONE_NEWCGROUP | CLONE_NEWUTS | CLONE_NEWIPC | CLONE_NEWUSER | CLONE_NEWPID | CLONE_NEWNET, 1);
  DENY;
  RETURN(SECCOMP_RET_ALLOW);
  UNLESS(BPF_JEQ, SYS_ioctl, 5);
  LOAD(args[1]);
  UNLESS(BPF_JEQ, TIOCSTI, 1);
  DENY;
  UNLESS(BPF_JEQ, TIOCLINUX, 1);
  DENY;
  RETURN(SECCOMP_RET_ALLOW);
}

static void die(const char *why) {
  fprintf(stderr, "smelter-box: %s: %s\n", why, strerror(errno));
  exit(125);
}

int main(int argc, char **argv) {
  if (argc < 3) return 2;
  if (syscall(SYS_close_range, 3u, ~0u, 0u)) die("cannot close what is open");
  filter();
  int fd = memfd_create("seccomp", 0);
  if (fd < 0 || write(fd, code, len * sizeof *code) != (ssize_t)(len * sizeof *code) || lseek(fd, 0, SEEK_SET))
    die("cannot make the filter");
  if (fd != 3) {
    if (dup2(fd, 3) < 0) die("dup");
    close(fd);
  }
  char **args = calloc(argc + 2, sizeof *args);
  if (!args) die("memory");
  args[0] = argv[1];
  args[1] = "--seccomp";
  args[2] = "3";
  memcpy(args + 3, argv + 2, (argc - 2) * sizeof *args);
  execv(argv[1], args);
  die(argv[1]);
}
