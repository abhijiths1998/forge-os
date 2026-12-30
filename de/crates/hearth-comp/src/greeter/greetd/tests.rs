//! A stand-in greetd on a real socket: what goes over the wire, and what
//! the screen is told.

use std::{
    io::{Read, Write},
    os::unix::net::{UnixListener, UnixStream},
    path::PathBuf,
    sync::mpsc,
    thread::JoinHandle,
    time::Duration,
};

use serde_json::{Value, json};

use super::*;

/// Where a test's socket goes; short, as socket paths must be.
fn socket(name: &str) -> PathBuf {
    let dir = PathBuf::from(format!("/tmp/fg-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir(&dir).unwrap();
    dir.join("s")
}

fn read(stream: &mut UnixStream) -> Option<Value> {
    let mut len = [0; 4];
    stream.read_exact(&mut len).ok()?;
    let mut body = vec![0; u32::from_ne_bytes(len) as usize];
    stream.read_exact(&mut body).ok()?;
    Some(serde_json::from_slice(&body).expect("JSON"))
}

fn write(stream: &mut UnixStream, body: &[u8]) {
    stream.write_all(&(body.len() as u32).to_ne_bytes()).unwrap();
    stream.write_all(body).unwrap();
}

/// Answers each request with the next of `script`; hands back what it heard.
fn fake(path: &std::path::Path, script: Vec<Value>) -> JoinHandle<Vec<Value>> {
    let listener = UnixListener::bind(path).unwrap();
    std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let mut heard = Vec::new();
        for reply in script {
            let Some(request) = read(&mut stream) else { break };
            heard.push(request);
            write(&mut stream, reply.to_string().as_bytes());
        }
        heard
    })
}

struct Login {
    flow: Flow,
    link: Link,
    replies: mpsc::Receiver<Reply>,
    /// The last thing shown.
    shown: Vec<String>,
}

impl Login {
    fn new(path: &std::path::Path) -> Login {
        let (tx, replies) = mpsc::channel();
        let link = Link::start(path.to_path_buf(), move |r| drop(tx.send(r))).expect("greetd");
        Login { flow: Flow::default(), link, replies, shown: Vec::new() }
    }

    /// Carries the steps out until the user is wanted or it is over.
    fn run(&mut self, mut steps: Vec<Step>) {
        loop {
            let mut sent = false;
            for step in steps {
                match step {
                    Step::Send(request) => {
                        assert!(self.link.send(request));
                        sent = true;
                    }
                    Step::Ask { prompt, secret } => self.shown.push(format!("ask {secret} {prompt}")),
                    Step::Say(text) => self.shown.push(format!("say {text}")),
                    Step::Refused(outcome) => self.shown.push(format!("{outcome:?}")),
                    Step::Failed(why) => self.shown.push(why.into()),
                    Step::Done => self.shown.push("done".into()),
                }
            }
            if !sent {
                return;
            }
            steps = self.flow.reply(self.replies.recv_timeout(Duration::from_secs(5)).expect("a reply"));
        }
    }

    fn submit(&mut self, typed: &str) {
        let steps = self.flow.submit("asha", Zeroizing::new(typed.to_string()), vec!["run".into(), "me".into()], vec!["A=1".into()]);
        self.run(steps);
    }
}

fn ok() -> Value {
    json!({"type": "success"})
}

fn prompt(kind: &str, text: &str) -> Value {
    json!({"type": "auth_message", "auth_message_type": kind, "auth_message": text})
}

fn refused() -> Value {
    json!({"type": "error", "error_type": "auth_error", "description": "pam_authenticate: AUTH_ERR"})
}

#[test]
fn the_right_password_starts_the_session() {
    let path = socket("ok");
    let server = fake(&path, vec![prompt("secret", "Password: "), ok(), ok()]);
    let mut login = Login::new(&path);
    // Every awkward character arrives as typed.
    let password = "p\"a\\s\n\u{1}ß€ 🦀";
    login.submit(password);
    assert_eq!(login.shown, ["done"]);
    assert_eq!(
        server.join().unwrap(),
        [
            json!({"type": "create_session", "username": "asha"}),
            json!({"type": "post_auth_message_response", "response": password}),
            json!({"type": "start_session", "cmd": ["run", "me"], "env": ["A=1"]}),
        ]
    );
    assert!(!login.flow.ready(), "nothing more once it is done");
}

#[test]
fn a_wrong_password_is_cancelled_and_may_be_tried_again() {
    let path = socket("wrong");
    let server = fake(&path, vec![prompt("secret", "Password: "), refused(), ok(), prompt("secret", "Password: "), ok(), ok()]);
    let mut login = Login::new(&path);
    login.submit("nope");
    assert_eq!(login.shown, ["Wrong"]);
    assert!(login.flow.ready());
    login.submit("right");
    assert_eq!(login.shown, ["Wrong", "done"]);
    let heard = server.join().unwrap();
    assert_eq!(heard[2], json!({"type": "cancel_session"}));
    assert_eq!(heard[4]["response"], "right");
}

#[test]
fn a_password_that_has_run_out_is_said_and_not_called_wrong() {
    let path = socket("expired");
    let expired = json!({"type": "error", "error_type": "auth_error", "description": "pam_acct_mgmt: NEW_AUTHTOK_REQD"});
    let server = fake(&path, vec![prompt("secret", "Password: "), expired, ok()]);
    let mut login = Login::new(&path);
    login.submit("right");
    assert_eq!(login.shown, [EXPIRED]);
    assert!(login.flow.ready());
    assert_eq!(server.join().unwrap()[2], json!({"type": "cancel_session"}));
}

#[test]
fn faillock_is_read_from_pam_s_words() {
    let path = socket("lock");
    let server = fake(
        &path,
        vec![
            prompt("error", "The account is locked due to 3 failed logins."),
            prompt("info", "(10 minutes left to unlock)"),
            prompt("secret", "Password: "),
            refused(),
            ok(),
        ],
    );
    let mut login = Login::new(&path);
    login.submit("right");
    assert_eq!(login.shown.last().unwrap(), "Wait(Some(10))");
    let heard = server.join().unwrap();
    assert_eq!(heard[1], json!({"type": "post_auth_message_response"}), "a remark is answered with nothing");
    assert_eq!(heard[3]["response"], "right");
}

#[test]
fn several_prompts_are_asked_one_by_one() {
    let path = socket("steps");
    let server = fake(&path, vec![prompt("secret", "Password: "), prompt("visible", "Code: "), prompt("secret", "New password: "), ok(), ok()]);
    let mut login = Login::new(&path);
    login.submit("first");
    assert_eq!(login.shown, ["ask false Code: "]);
    assert!(login.flow.asking());
    login.submit("123456");
    assert_eq!(login.shown[1], "ask true New password: ");
    login.submit("second");
    assert_eq!(login.shown[2], "done");
    let heard = server.join().unwrap();
    assert_eq!(heard[2]["response"], "123456");
    assert_eq!(heard[3]["response"], "second");
}

#[test]
fn an_empty_field_waits_for_pam_to_ask_and_can_be_given_up() {
    let path = socket("empty");
    let server = fake(&path, vec![prompt("secret", "Password: "), ok()]);
    let mut login = Login::new(&path);
    login.submit("");
    assert_eq!(login.shown, ["ask true Password: "]);
    let steps = login.flow.cancel();
    login.run(steps);
    assert!(login.flow.ready() && !login.flow.asking());
    assert_eq!(server.join().unwrap()[1], json!({"type": "cancel_session"}));
}

#[test]
fn a_general_error_says_so_without_pam_s_details() {
    let path = socket("error");
    let server = fake(&path, vec![json!({"type": "error", "error_type": "error", "description": "asha: no such user"}), ok()]);
    let mut login = Login::new(&path);
    login.submit("x");
    assert_eq!(login.shown, [FAILED]);
    assert!(login.flow.ready());
    server.join().unwrap();
}

#[test]
fn a_socket_that_goes_is_said_and_found_again() {
    let path = socket("gone");
    let server = fake(&path, vec![]);
    let mut login = Login::new(&path);
    server.join().unwrap();
    login.submit("x");
    assert_eq!(login.shown, [GONE]);
    assert!(login.flow.ready());
    // Still gone: said again, nothing hangs.
    std::fs::remove_file(&path).unwrap();
    login.submit("x");
    assert_eq!(login.shown, [GONE, GONE]);
    let server = fake(&path, vec![prompt("secret", "Password: "), ok(), ok()]);
    login.submit("x");
    assert_eq!(login.shown.last().unwrap(), "done");
    server.join().unwrap();
    assert!(Link::start(path.with_extension("none"), |_| {}).is_err());
}

#[test]
fn nonsense_and_huge_replies_are_no_reply() {
    assert_eq!(Reply::parse(b"{"), Reply::Gone);
    assert_eq!(Reply::parse(br#"{"type":"auth_message","auth_message_type":"odd"}"#), Reply::Gone);
    let path = socket("huge");
    let listener = UnixListener::bind(&path).unwrap();
    let server = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        read(&mut stream);
        stream.write_all(&u32::MAX.to_ne_bytes()).unwrap();
        stream
    });
    let mut login = Login::new(&path);
    login.submit("x");
    assert_eq!(login.shown, [GONE]);
    drop(server.join());
}

#[test]
fn a_request_s_buffer_never_grows() {
    let password = "\u{1}".repeat(1024);
    let request = Request::Answer { response: Some(Zeroizing::new(password)) };
    let bytes = request.encode();
    assert!(bytes.len() <= bytes.capacity());
    assert!(bytes.capacity() < 2 * 6 * 1024 + 200, "it was made big enough at once");
}
