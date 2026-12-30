//! Who can log in and into what: the accounts, and the sessions in
//! wayland-sessions/ and xsessions/.

use std::path::{Path, PathBuf};

/// The folders of installed data; a test rig has its own under `root`.
pub const DATA_DIRS: [&str; 2] = ["usr/local/share", "usr/share"];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Person {
    pub uid: u32,
    /// The account's name.
    pub user: String,
    /// What the screen calls them.
    pub name: String,
}

/// An account a person logs in with (not a service's).
fn person(user: &str, uid: u32, gecos: &str, shell: &str) -> Option<Person> {
    let shell = shell.rsplit('/').next().unwrap_or_default();
    // 60001-60513 are systemd-homed's; an empty shell field means /bin/sh.
    let human = ((1000..60000).contains(&uid) || (60001..=60513).contains(&uid)) && !matches!(shell, "nologin" | "false") && !user.is_empty();
    human.then(|| {
        let full = gecos.split(',').next().unwrap_or_default().trim();
        let name: String = if full.is_empty() { user } else { full }.chars().filter(|c| !c.is_control()).take(40).collect();
        Person { uid, user: user.into(), name }
    })
}

/// From a passwd file's text.
pub fn from_passwd(text: &str) -> Vec<Person> {
    let mut out: Vec<Person> = text
        .lines()
        .filter_map(|line| {
            let f: Vec<&str> = line.split(':').collect();
            (f.len() == 7).then(|| person(f[0], f[2].parse().ok()?, f[4], f[6])).flatten()
        })
        .collect();
    tidy(&mut out);
    out
}

fn tidy(out: &mut Vec<Person>) {
    out.sort_by_key(|p| p.uid);
    out.dedup_by(|a, b| a.user == b.user);
    out.truncate(64);
}

fn text(p: *const libc::c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    // SAFETY: a string of getpwent's, valid until the next call.
    unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// Every account the system knows (NSS, so systemd's users too). Call before
/// there are other threads.
pub fn system() -> Vec<Person> {
    let mut out = Vec::new();
    // SAFETY: the getpwent walk, on one thread.
    unsafe {
        libc::setpwent();
        for _ in 0..4096 {
            let entry = libc::getpwent();
            if entry.is_null() {
                break;
            }
            let e = &*entry;
            out.extend(person(&text(e.pw_name), e.pw_uid, &text(e.pw_gecos), &text(e.pw_shell)));
        }
        libc::endpwent();
    }
    tidy(&mut out);
    out
}

/// The account with `uid`, for the lock screen's name.
pub fn by_uid(uid: u32) -> Option<Person> {
    // SAFETY: a zeroed passwd and a buffer of the length given; the strings
    // are copied out before the buffer goes.
    unsafe {
        let mut entry: libc::passwd = std::mem::zeroed();
        let mut found = std::ptr::null_mut();
        let mut buf = vec![0 as libc::c_char; 4096];
        if libc::getpwuid_r(uid, &mut entry, buf.as_mut_ptr(), buf.len(), &mut found) != 0 || found.is_null() {
            return None;
        }
        let full = text(entry.pw_gecos);
        let user = text(entry.pw_name);
        let full = full.split(',').next().unwrap_or_default().trim();
        let name = if full.is_empty() { user.clone() } else { full.to_string() };
        Some(Person { uid, user, name })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Session {
    /// The entry's file name, e.g. "hearth.desktop".
    pub id: String,
    pub name: String,
    pub exec: Vec<String>,
    pub x11: bool,
    /// XDG_CURRENT_DESKTOP's value.
    pub desktops: String,
}

/// Forge's own session, the default.
pub const OURS: &str = "hearth.desktop";

/// Splits an Exec line as the desktop entry rules say, without field codes.
fn words(exec: &str) -> Option<Vec<String>> {
    let mut out = Vec::new();
    let mut word = String::new();
    let (mut any, mut quoted) = (false, false);
    let mut chars = exec.chars();
    while let Some(c) = chars.next() {
        match c {
            '"' => (quoted, any) = (!quoted, true),
            '\\' if quoted => word.push(chars.next()?),
            ' ' | '\t' if !quoted => {
                if any {
                    out.push(std::mem::take(&mut word));
                    any = false;
                }
            }
            '%' if !quoted => {
                if chars.next() == Some('%') {
                    word.push('%');
                    any = true;
                }
            }
            c => {
                word.push(c);
                any = true;
            }
        }
    }
    if any {
        out.push(word);
    }
    (!quoted && !out.is_empty()).then_some(out)
}

/// One session file; None if it is hidden or says too little.
pub fn entry(id: &str, body: &str, x11: bool) -> Option<Session> {
    let mut ours = false;
    let (mut name, mut exec, mut desktops) = (None, None, String::new());
    for line in body.lines().map(str::trim) {
        if line.starts_with('[') {
            ours = line == "[Desktop Entry]";
            continue;
        }
        let Some((key, value)) = line.split_once('=').filter(|_| ours) else { continue };
        let value = value.trim();
        match key.trim() {
            "Name" => name = Some(value.chars().filter(|c| !c.is_control()).take(32).collect::<String>()),
            "Exec" => exec = words(value),
            "DesktopNames" => desktops = value.trim_end_matches(';').replace(';', ":"),
            "Hidden" | "NoDisplay" if value == "true" => return None,
            _ => {}
        }
    }
    // The design's word for Forge's desktop.
    let name = if id == OURS { "Desktop".into() } else { name.filter(|n| !n.is_empty())? };
    Some(Session { id: id.into(), name, exec: exec?, x11, desktops })
}

fn on_path(root: &Path, program: &str) -> bool {
    if program.starts_with('/') {
        return root.join(program.trim_start_matches('/')).is_file();
    }
    ["usr/local/bin", "usr/bin"].iter().any(|d| root.join(d).join(program).is_file())
}

/// The sessions to offer, Forge's first. X ones only where startx can run
/// them.
pub fn sessions(root: &Path) -> Vec<Session> {
    let startx = on_path(root, "startx");
    let mut out: Vec<Session> = Vec::new();
    let mut seen: Vec<std::ffi::OsString> = Vec::new();
    for (folder, x11) in [("wayland-sessions", false), ("xsessions", true)] {
        if x11 && !startx {
            continue;
        }
        for dir in DATA_DIRS {
            let Ok(files) = std::fs::read_dir(root.join(dir).join(folder)) else { continue };
            let mut files: Vec<PathBuf> = files.flatten().map(|f| f.path()).filter(|p| p.extension().is_some_and(|e| e == "desktop")).collect();
            files.sort();
            for path in files {
                let Some(id) = path.file_name() else { continue };
                if seen.iter().any(|s| s == id) {
                    continue;
                }
                seen.push(id.to_os_string());
                let Ok(body) = std::fs::read_to_string(&path) else { continue };
                let Some(session) = entry(&id.to_string_lossy(), &body, x11) else { continue };
                if session.exec.first().is_some_and(|p| on_path(root, p)) {
                    out.push(session);
                }
            }
        }
    }
    out.sort_by_key(|s| (s.id != OURS, s.x11));
    out
}

impl Session {
    /// What greetd adds to the session's environment before PAM opens it,
    /// so logind knows what kind it is.
    pub fn env(&self) -> Vec<String> {
        let short = self.id.trim_end_matches(".desktop");
        let mut env = vec![
            format!("XDG_SESSION_TYPE={}", if self.x11 { "x11" } else { "wayland" }),
            format!("XDG_SESSION_DESKTOP={short}"),
            format!("DESKTOP_SESSION={short}"),
        ];
        if !self.desktops.is_empty() {
            env.push(format!("XDG_CURRENT_DESKTOP={}", self.desktops));
        }
        env
    }

    /// The program and arguments that run it.
    pub fn command(&self) -> Vec<String> {
        if self.x11 {
            std::iter::once("/usr/bin/startx".to_string()).chain(["/usr/bin/env".to_string()]).chain(self.exec.clone()).collect()
        } else {
            self.exec.clone()
        }
    }
}

/// `hearth-comp --run-session ID`: what greetd runs as the user, for a login
/// and for autologin alike. Only an installed session's entry names what runs.
pub fn run_session(root: &Path, id: &str) -> std::io::Error {
    let Some(session) = sessions(root).into_iter().find(|s| s.id == id) else {
        return std::io::Error::other(format!("no session {id}"));
    };
    let command = session.command();
    let mut run = std::process::Command::new(&command[0]);
    run.args(&command[1..]);
    for pair in session.env() {
        if let Some((key, value)) = pair.split_once('=') {
            run.env(key, value);
        }
    }
    use std::os::unix::process::CommandExt;
    run.exec()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_people_are_listed() {
        let text = "root:x:0:0::/root:/bin/bash\n\
            bin:x:1:1::/:/usr/bin/nologin\n\
            greeter:x:950:950::/:/bin/bash\n\
            asha:x:1000:1000:Asha Rao,,,:/home/asha:/usr/bin/zsh\n\
            svc:x:1001:1001::/:/usr/bin/nologin\n\
            ben:x:1002:1002::/home/ben:/bin/bash\n\
            nobody:x:65534:65534:Nobody:/:/usr/bin/nologin\n\
            junk line\n";
        let people = from_passwd(text);
        assert_eq!(people.iter().map(|p| (p.user.as_str(), p.name.as_str())).collect::<Vec<_>>(), [("asha", "Asha Rao"), ("ben", "ben")]);
    }

    #[test]
    fn a_session_entry() {
        let body = "[Desktop Entry]\nName=Steam\nExec=gamescope -e -- \"steam big\" %U 100%%\nDesktopNames=gamescope;\n[Other]\nName=no\n";
        let s = entry("steam.desktop", body, false).unwrap();
        assert_eq!(s.name, "Steam");
        assert_eq!(s.exec, ["gamescope", "-e", "--", "steam big", "100%"]);
        assert_eq!(s.env(), ["XDG_SESSION_TYPE=wayland", "XDG_SESSION_DESKTOP=steam", "DESKTOP_SESSION=steam", "XDG_CURRENT_DESKTOP=gamescope"]);
        assert_eq!(entry(OURS, "[Desktop Entry]\nName=Hearth\nExec=hearth-session", false).unwrap().name, "Desktop");
        assert!(entry("a.desktop", "[Desktop Entry]\nName=a\nExec=a\nHidden=true", false).is_none());
        assert!(entry("a.desktop", "[Desktop Entry]\nName=a\nExec=\"a", false).is_none());
        assert!(entry("a.desktop", "Name=a\nExec=a", false).is_none());
        let x = entry("i3.desktop", "[Desktop Entry]\nName=i3\nExec=i3", true).unwrap();
        assert_eq!(x.command(), ["/usr/bin/startx", "/usr/bin/env", "i3"]);
        assert_eq!(x.env()[0], "XDG_SESSION_TYPE=x11");
    }

    #[test]
    fn sessions_are_those_that_can_run() {
        let root = std::env::temp_dir().join(format!("hearth-sessions-{}", std::process::id()));
        let put = |path: &str, body: &str| {
            let p = root.join(path);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, body).unwrap();
        };
        let e = |name: &str, exec: &str| format!("[Desktop Entry]\nName={name}\nExec={exec}\n");
        put("usr/share/wayland-sessions/a-steam.desktop", &e("Steam", "steam-session"));
        put("usr/share/wayland-sessions/hearth.desktop", &e("Hearth", "hearth-session"));
        put("usr/share/wayland-sessions/forgede.desktop", &(e("Old", "hearth-session") + "NoDisplay=true\n"));
        put("usr/share/wayland-sessions/gone.desktop", &e("Gone", "not-installed"));
        put("usr/share/xsessions/i3.desktop", &e("i3", "steam-session"));
        put("usr/bin/steam-session", "");
        put("usr/bin/hearth-session", "");
        let ids = |r: &Path| sessions(r).into_iter().map(|s| s.id).collect::<Vec<_>>();
        assert_eq!(ids(&root), ["hearth.desktop", "a-steam.desktop"]);
        put("usr/bin/startx", "");
        assert_eq!(ids(&root), ["hearth.desktop", "a-steam.desktop", "i3.desktop"]);
        assert!(run_session(&root, "../etc/passwd").to_string().starts_with("no session"));
        std::fs::remove_dir_all(&root).unwrap();
    }
}
