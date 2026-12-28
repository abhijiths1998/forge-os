//! Checking the user's own password (for full access to a downloaded app),
//! through PAM's helper. The password goes over a pipe and is never logged.

use std::{
    io::Write,
    process::{Command, Stdio},
};

pub trait PasswordCheck: Send {
    fn check(&self, password: &[u8]) -> bool;
}

pub struct UnixChkpwd;

impl PasswordCheck for UnixChkpwd {
    fn check(&self, password: &[u8]) -> bool {
        if password.is_empty() || password.contains(&0) {
            return false;
        }
        let Some(user) = user_name() else { return false };
        let child = Command::new("/usr/bin/unix_chkpwd")
            .args([user.as_str(), "nonull"])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn();
        let Ok(mut child) = child else { return false };
        if let Some(mut pipe) = child.stdin.take() {
            let _ = pipe.write_all(password).and_then(|_| pipe.write_all(&[0]));
        }
        child.wait().is_ok_and(|s| s.success())
    }
}

pub fn user_name() -> Option<String> {
    let mut buf = vec![0u8; 4096];
    let mut pw: libc::passwd = unsafe { std::mem::zeroed() };
    let mut out = std::ptr::null_mut();
    let rc = unsafe { libc::getpwuid_r(libc::getuid(), &mut pw, buf.as_mut_ptr().cast(), buf.len(), &mut out) };
    if rc != 0 || out.is_null() {
        return None;
    }
    unsafe { std::ffi::CStr::from_ptr(pw.pw_name) }.to_str().ok().map(str::to_string)
}
