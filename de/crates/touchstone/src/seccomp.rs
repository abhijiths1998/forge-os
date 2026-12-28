//! The system-call filter of a box, as the classic BPF bubblewrap loads.

use libc::{
    BPF_ABS, BPF_JEQ, BPF_JGE, BPF_JMP, BPF_JSET, BPF_K, BPF_LD, BPF_RET, BPF_W, SECCOMP_RET_ALLOW,
    SECCOMP_RET_ERRNO, SECCOMP_RET_KILL_PROCESS,
};

#[cfg(not(target_arch = "x86_64"))]
compile_error!("the box's seccomp filter is only written for x86_64");

const AUDIT_ARCH_X86_64: u32 = 0xC000_003E;
const X32_BIT: u32 = 0x4000_0000;
// Offsets into struct seccomp_data.
const NR: u32 = 0;
const ARCH: u32 = 4;
const ARG0: u32 = 16;
const ARG1: u32 = 24;

fn op(code: u32, k: u32) -> libc::sock_filter {
    libc::sock_filter { code: code as u16, jt: 0, jf: 0, k }
}

fn jump(code: u32, k: u32, jt: u8, jf: u8) -> libc::sock_filter {
    libc::sock_filter { code: code as u16, jt, jf, k }
}

/// `userns`: the app may make user namespaces (a browser's own sandbox).
pub fn filter(userns: bool) -> Vec<libc::sock_filter> {
    let errno = |e: i32| op(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | e as u32);
    let load = |at: u32| op(BPF_LD | BPF_W | BPF_ABS, at);
    let mut f = vec![
        load(ARCH),
        jump(BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_X86_64, 1, 0),
        op(BPF_RET | BPF_K, SECCOMP_RET_KILL_PROCESS),
        load(NR),
        jump(BPF_JMP | BPF_JGE | BPF_K, X32_BIT, 0, 1),
        op(BPF_RET | BPF_K, SECCOMP_RET_KILL_PROCESS),
    ];
    let mut refused = vec![
        libc::SYS_keyctl,
        libc::SYS_add_key,
        libc::SYS_request_key,
        libc::SYS_mount,
        libc::SYS_umount2,
        libc::SYS_pivot_root,
        libc::SYS_mount_setattr,
        libc::SYS_open_tree,
        libc::SYS_move_mount,
        libc::SYS_fsopen,
        libc::SYS_fsconfig,
        libc::SYS_fsmount,
        libc::SYS_fspick,
        libc::SYS_open_by_handle_at,
        libc::SYS_name_to_handle_at,
        libc::SYS_process_vm_readv,
        libc::SYS_process_vm_writev,
        libc::SYS_kcmp,
        libc::SYS_pidfd_getfd,
        libc::SYS_bpf,
        libc::SYS_perf_event_open,
        libc::SYS_userfaultfd,
        libc::SYS_kexec_load,
        libc::SYS_kexec_file_load,
        libc::SYS_init_module,
        libc::SYS_finit_module,
        libc::SYS_delete_module,
        libc::SYS_reboot,
        libc::SYS_swapon,
        libc::SYS_swapoff,
        libc::SYS_syslog,
        libc::SYS_acct,
        libc::SYS_quotactl,
    ];
    if !userns {
        refused.push(libc::SYS_setns);
    }
    for nr in refused {
        f.push(jump(BPF_JMP | BPF_JEQ | BPF_K, nr as u32, 0, 1));
        f.push(errno(libc::EPERM));
    }
    // clone3 hides its flags in memory, io_uring works around the filter:
    // "not there" makes callers fall back to what can be checked.
    for nr in [libc::SYS_clone3, libc::SYS_io_uring_setup, libc::SYS_io_uring_enter, libc::SYS_io_uring_register] {
        f.push(jump(BPF_JMP | BPF_JEQ | BPF_K, nr as u32, 0, 1));
        f.push(errno(libc::ENOSYS));
    }
    // Typing into a terminal from outside. The kernel reads 32 bits of the
    // command, so only those are compared.
    f.extend([
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::SYS_ioctl as u32, 0, 5),
        load(ARG1),
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::TIOCSTI as u32, 1, 0),
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::TIOCLINUX as u32, 0, 1),
        errno(libc::EPERM),
        load(NR),
    ]);
    // Only the socket families a network namespace covers (not vsock,
    // bluetooth, ...).
    f.extend([
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::SYS_socket as u32, 0, 7),
        load(ARG0),
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::AF_UNIX as u32, 4, 0),
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::AF_INET as u32, 3, 0),
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::AF_INET6 as u32, 2, 0),
        jump(BPF_JMP | BPF_JEQ | BPF_K, libc::AF_NETLINK as u32, 1, 0),
        errno(libc::EAFNOSUPPORT),
        load(NR),
    ]);
    if !userns {
        for nr in [libc::SYS_unshare, libc::SYS_clone] {
            f.extend([
                jump(BPF_JMP | BPF_JEQ | BPF_K, nr as u32, 0, 4),
                load(ARG0),
                jump(BPF_JMP | BPF_JSET | BPF_K, libc::CLONE_NEWUSER as u32, 0, 1),
                errno(libc::EPERM),
                load(NR),
            ]);
        }
    }
    f.push(op(BPF_RET | BPF_K, SECCOMP_RET_ALLOW));
    f
}

/// The filter as bytes, the way `bwrap --seccomp FD` reads it.
pub fn bytes(filter: &[libc::sock_filter]) -> Vec<u8> {
    filter
        .iter()
        .flat_map(|i| {
            let mut b = [0u8; 8];
            b[..2].copy_from_slice(&i.code.to_ne_bytes());
            b[2] = i.jt;
            b[3] = i.jf;
            b[4..].copy_from_slice(&i.k.to_ne_bytes());
            b
        })
        .collect()
}
