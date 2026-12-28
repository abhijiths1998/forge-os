//! Landlock, for the one hole namespaces leave when a box shares the network:
//! abstract Unix sockets (XWayland's, some buses) belong to the network
//! namespace, not the file system. Scoping closes them.

use std::io;

#[repr(C)]
struct Ruleset {
    handled_access_fs: u64,
    handled_access_net: u64,
    scoped: u64,
}

const SCOPE_ABSTRACT_UNIX_SOCKET: u64 = 1;
const SCOPE_SIGNAL: u64 = 2;
const CREATE_VERSION: u32 = 1;

/// Limits this process and all it starts. Call single-threaded, just before
/// running the app (a Landlock domain also forbids mounting).
pub fn scope_self() -> io::Result<()> {
    // SAFETY: plain system calls with a valid attribute struct.
    unsafe {
        let abi = libc::syscall(libc::SYS_landlock_create_ruleset, std::ptr::null::<Ruleset>(), 0usize, CREATE_VERSION);
        if abi < 6 {
            return Err(io::Error::other("this kernel's Landlock can't scope abstract sockets (needs 6.12)"));
        }
        let attr = Ruleset { handled_access_fs: 0, handled_access_net: 0, scoped: SCOPE_ABSTRACT_UNIX_SOCKET | SCOPE_SIGNAL };
        let fd = libc::syscall(libc::SYS_landlock_create_ruleset, &attr, std::mem::size_of::<Ruleset>(), 0u32);
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        let ok = libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) == 0 && libc::syscall(libc::SYS_landlock_restrict_self, fd, 0u32) == 0;
        let e = io::Error::last_os_error();
        libc::close(fd as i32);
        if ok { Ok(()) } else { Err(e) }
    }
}
