//! Every program Crucible starts goes through here, as a program name and a
//! list of arguments: there is no shell. Secrets travel on stdin or on a pipe
//! at file descriptor 3, and can't be printed by accident.

use std::io::{Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};

use crate::secrets::Secret;

#[derive(Clone, Debug)]
pub enum Input {
    Text(String),
    Secret(Secret),
}

#[derive(Clone, Debug)]
pub struct Cmd {
    pub program: String,
    pub args: Vec<String>,
    pub stdin: Option<Input>,
    pub fd3: Option<Secret>,
}

impl Cmd {
    pub fn new<I, S>(program: &str, args: I) -> Cmd
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        Cmd { program: program.into(), args: args.into_iter().map(Into::into).collect(), stdin: None, fd3: None }
    }

    pub fn text(mut self, t: impl Into<String>) -> Cmd {
        self.stdin = Some(Input::Text(t.into()));
        self
    }

    pub fn secret(mut self, s: Secret) -> Cmd {
        self.stdin = Some(Input::Secret(s));
        self
    }

    /// The command as it goes into the log: never what is on its input.
    pub fn line(&self) -> String {
        std::iter::once(self.program.as_str()).chain(self.args.iter().map(String::as_str)).collect::<Vec<_>>().join(" ")
    }
}

#[derive(Clone, Debug, Default)]
pub struct Out {
    pub code: i32,
    pub stdout: Vec<u8>,
    pub stderr: String,
}

impl Out {
    pub fn ok(&self) -> bool {
        self.code == 0
    }

    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.stdout).into_owned()
    }
}

pub trait Runner {
    /// Runs to the end. An error is only "it could not be started".
    fn run(&mut self, cmd: &Cmd) -> Result<Out, String>;

    /// The same, handing each line (ended by newline or carriage return) on.
    fn run_lines(&mut self, cmd: &Cmd, line: &mut dyn FnMut(&str)) -> Result<Out, String> {
        let out = self.run(cmd)?;
        out.text().split(['\n', '\r']).filter(|l| !l.is_empty()).for_each(line);
        Ok(out)
    }

    /// Only the first `n` bytes of the output; the program is then stopped.
    fn run_head(&mut self, cmd: &Cmd, n: usize) -> Result<Out, String> {
        let mut out = self.run(cmd)?;
        out.stdout.truncate(n);
        Ok(out)
    }
}

/// The real thing.
pub struct SystemRunner;

impl SystemRunner {
    fn command(cmd: &Cmd) -> Command {
        let mut c = Command::new(&cmd.program);
        c.args(&cmd.args).env("LC_ALL", "C");
        c.stdin(if cmd.stdin.is_some() { Stdio::piped() } else { Stdio::null() });
        c.stdout(Stdio::piped()).stderr(Stdio::piped());
        c
    }

    /// A pipe holding `secret`, to become the child's descriptor 3.
    fn pipe(secret: &Secret) -> Result<OwnedFd, String> {
        let mut fds = [0; 2];
        // SAFETY: pipe2 fills the two descriptors, which are then owned here.
        if unsafe { libc::pipe2(fds.as_mut_ptr(), libc::O_CLOEXEC) } != 0 {
            return Err("could not make a pipe".into());
        }
        let (read, write) = unsafe { (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) };
        // Far below a pipe's buffer, so this can't block.
        std::fs::File::from(write).write_all(secret.expose().as_bytes()).map_err(|e| e.to_string())?;
        Ok(read)
    }

    fn spawn(cmd: &Cmd) -> Result<(std::process::Child, Option<OwnedFd>), String> {
        let mut c = Self::command(cmd);
        let held = cmd.fd3.as_ref().map(Self::pipe).transpose()?;
        if let Some(fd) = held.as_ref() {
            let raw = fd.as_raw_fd();
            // SAFETY: only async-signal-safe calls between fork and exec.
            unsafe {
                c.pre_exec(move || {
                    let r = if raw == 3 { libc::fcntl(3, libc::F_SETFD, 0) } else { libc::dup2(raw, 3) };
                    if r < 0 { Err(std::io::Error::last_os_error()) } else { Ok(()) }
                });
            }
        }
        let mut child = c.spawn().map_err(|e| format!("{}: {e}", cmd.program))?;
        if let (Some(input), Some(mut pipe)) = (cmd.stdin.as_ref(), child.stdin.take()) {
            let bytes = match input {
                Input::Text(t) => t.as_bytes(),
                Input::Secret(s) => s.expose().as_bytes(),
            };
            // A program that stops reading early says why on stderr.
            let _ = pipe.write_all(bytes);
        }
        Ok((child, held))
    }
}

fn drain(mut from: impl Read + Send + 'static) -> std::thread::JoinHandle<String> {
    std::thread::spawn(move || {
        let mut all = Vec::new();
        let _ = from.read_to_end(&mut all);
        String::from_utf8_lossy(&all).into_owned()
    })
}

impl Runner for SystemRunner {
    fn run(&mut self, cmd: &Cmd) -> Result<Out, String> {
        let (child, _fd) = Self::spawn(cmd)?;
        let out = child.wait_with_output().map_err(|e| e.to_string())?;
        Ok(Out { code: out.status.code().unwrap_or(-1), stdout: out.stdout, stderr: String::from_utf8_lossy(&out.stderr).into_owned() })
    }

    fn run_lines(&mut self, cmd: &Cmd, line: &mut dyn FnMut(&str)) -> Result<Out, String> {
        let (mut child, _fd) = Self::spawn(cmd)?;
        let err = drain(child.stderr.take().expect("piped"));
        let mut out = child.stdout.take().expect("piped");
        let (mut buf, mut pending, mut tail) = ([0u8; 4096], Vec::new(), Vec::new());
        loop {
            let n = out.read(&mut buf).map_err(|e| e.to_string())?;
            if n == 0 {
                break;
            }
            for &b in &buf[..n] {
                if b == b'\n' || b == b'\r' {
                    if !pending.is_empty() {
                        line(&String::from_utf8_lossy(&pending));
                        tail.extend_from_slice(&pending);
                        tail.push(b'\n');
                        pending.clear();
                    }
                } else {
                    pending.push(b);
                }
            }
            if tail.len() > 32_000 {
                tail.drain(..tail.len() - 16_000);
            }
        }
        let status = child.wait().map_err(|e| e.to_string())?;
        Ok(Out { code: status.code().unwrap_or(-1), stdout: tail, stderr: err.join().unwrap_or_default() })
    }

    fn run_head(&mut self, cmd: &Cmd, n: usize) -> Result<Out, String> {
        let (mut child, _fd) = Self::spawn(cmd)?;
        let err = drain(child.stderr.take().expect("piped"));
        let mut head = Vec::new();
        child.stdout.take().expect("piped").take(n as u64).read_to_end(&mut head).map_err(|e| e.to_string())?;
        let full = head.len() == n;
        if full {
            let _ = child.kill();
        }
        let status = child.wait().map_err(|e| e.to_string())?;
        Ok(Out { code: if full { 0 } else { status.code().unwrap_or(-1) }, stdout: head, stderr: err.join().unwrap_or_default() })
    }
}
