//! The lock screen's talk with PAM. Its own, so that the password is nowhere
//! in this program's memory but in buffers that are wiped: PAM gets a copy
//! made straight from ours, which it (and pam_end) overwrite and free.

use std::ffi::{CStr, CString, c_char, c_int, c_void};

use pam_sys as sys;

/// What the conversation has: the answer to give, and what PAM said.
struct Talk<'a> {
    password: &'a [u8],
    said: Vec<String>,
}

/// More questions at once than this is not a PAM we know.
const MOST: c_int = 16;

/// Wipes and frees what was answered so far (an error mid-way).
unsafe fn discard(replies: *mut sys::pam_response, count: usize) {
    for i in 0..count {
        // SAFETY: the first `count` are ours, each null or a string we made.
        unsafe {
            let text = (*replies.add(i)).resp;
            if !text.is_null() {
                let len = libc::strlen(text);
                libc::explicit_bzero(text.cast(), len);
                libc::free(text.cast());
            }
        }
    }
    // SAFETY: allocated by us with calloc.
    unsafe { libc::free(replies.cast()) };
}

/// PAM's conversation function. The answers are malloc'd, and PAM frees them.
unsafe extern "C" fn converse(
    count: c_int,
    messages: *mut *const sys::pam_message,
    out: *mut *mut sys::pam_response,
    data: *mut c_void,
) -> c_int {
    if count <= 0 || count > MOST || messages.is_null() || out.is_null() || data.is_null() {
        return sys::PAM_CONV_ERR as c_int;
    }
    // SAFETY: `data` is the Talk that `check` keeps alive until pam_end.
    let talk = unsafe { &mut *data.cast::<Talk>() };
    // SAFETY: room for `count` responses, zeroed.
    let replies = unsafe { libc::calloc(count as usize, size_of::<sys::pam_response>()) }.cast::<sys::pam_response>();
    if replies.is_null() {
        return sys::PAM_BUF_ERR as c_int;
    }
    for i in 0..count as usize {
        // SAFETY: Linux-PAM passes an array of `count` pointers.
        let message = unsafe { &**messages.add(i) };
        match message.msg_style {
            sys::PAM_PROMPT_ECHO_OFF => {
                // SAFETY: one more than copied, zeroed, so it ends in NUL.
                let copy = unsafe { libc::calloc(talk.password.len() + 1, 1) }.cast::<c_char>();
                if copy.is_null() {
                    // SAFETY: the i answered so far.
                    unsafe { discard(replies, i) };
                    return sys::PAM_BUF_ERR as c_int;
                }
                // SAFETY: `copy` has room for the password; `replies` for i.
                unsafe {
                    std::ptr::copy_nonoverlapping(talk.password.as_ptr().cast(), copy, talk.password.len());
                    (*replies.add(i)).resp = copy;
                }
            }
            sys::PAM_ERROR_MSG | sys::PAM_TEXT_INFO => {
                if !message.msg.is_null() && talk.said.len() < 16 {
                    // SAFETY: a C string of PAM's for the length of this call.
                    talk.said.push(unsafe { CStr::from_ptr(message.msg) }.to_string_lossy().into_owned());
                }
            }
            // A question with a visible answer: nothing here can answer it.
            _ => {
                // SAFETY: the i answered so far.
                unsafe { discard(replies, i) };
                return sys::PAM_CONV_ERR as c_int;
            }
        }
    }
    // SAFETY: `out` is PAM's place for the array.
    unsafe { *out = replies };
    sys::PAM_SUCCESS as c_int
}

/// Is `password` the one of `user`, by `service`'s rules? Err is what PAM said.
#[cfg_attr(any(test, feature = "fake-auth"), allow(dead_code))]
pub fn check(service: &str, user: &str, password: &str) -> Result<(), Vec<String>> {
    let (Ok(service), Ok(user)) = (CString::new(service), CString::new(user)) else { return Err(Vec::new()) };
    let mut talk = Talk { password: password.as_bytes(), said: Vec::new() };
    let conv = sys::pam_conv { conv: Some(converse), appdata_ptr: (&raw mut talk).cast() };
    let mut handle: *mut sys::pam_handle_t = std::ptr::null_mut();
    // SAFETY: C strings, and a conversation that outlives the handle.
    let started = unsafe { sys::pam_start(service.as_ptr(), user.as_ptr(), &conv, &mut handle) };
    if started != sys::PAM_SUCCESS as c_int || handle.is_null() {
        tracing::warn!("PAM: no context ({started})");
        return Err(Vec::new());
    }
    // SAFETY: the handle pam_start made.
    let result = unsafe { sys::pam_authenticate(handle, 0) };
    if result == sys::PAM_SUCCESS as c_int {
        // As before: the account stage runs, and cannot keep the screen locked.
        // SAFETY: as above.
        unsafe { sys::pam_acct_mgmt(handle, 0) };
    } else {
        tracing::info!("PAM refused ({result})");
    }
    // SAFETY: ends the handle, wiping PAM's own copy of the password.
    unsafe { sys::pam_end(handle, result) };
    if result == sys::PAM_SUCCESS as c_int { Ok(()) } else { Err(talk.said) }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Asks what a module asks, as PAM would.
    fn ask(talk: &mut Talk, style: c_int, text: &str) -> (c_int, Option<String>) {
        let text = CString::new(text).unwrap();
        let message = sys::pam_message { msg_style: style, msg: text.as_ptr() };
        let mut messages = [&message as *const sys::pam_message];
        let mut out: *mut sys::pam_response = std::ptr::null_mut();
        // SAFETY: one message, and a Talk for its data.
        let code = unsafe { converse(1, messages.as_mut_ptr().cast(), &mut out, (talk as *mut Talk).cast()) };
        let mut answer = None;
        if !out.is_null() {
            // SAFETY: one response, as asked; freed as PAM would.
            unsafe {
                if !(*out).resp.is_null() {
                    answer = Some(CStr::from_ptr((*out).resp).to_string_lossy().into_owned());
                }
                discard(out, 1);
            }
        }
        (code, answer)
    }

    #[test]
    fn the_password_goes_to_the_hidden_question_only() {
        let mut talk = Talk { password: b"sunshine", said: Vec::new() };
        let ok = sys::PAM_SUCCESS as c_int;
        assert_eq!(ask(&mut talk, sys::PAM_PROMPT_ECHO_OFF, "Password: "), (ok, Some("sunshine".into())));
        assert_eq!(ask(&mut talk, sys::PAM_TEXT_INFO, "(10 minutes left to unlock)"), (ok, None));
        assert_eq!(ask(&mut talk, sys::PAM_PROMPT_ECHO_ON, "login: "), (sys::PAM_CONV_ERR as c_int, None));
        assert_eq!(talk.said, ["(10 minutes left to unlock)"]);
    }
}
