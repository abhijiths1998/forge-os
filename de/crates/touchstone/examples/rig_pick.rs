//! The question's picker for the headless rig (hearth-portal/tests/
//! rig_share.sh): prints what is offered, keeps the previews, and picks the
//! source whose title holds the first argument. Never installed.

use std::{path::PathBuf, time::Duration};

use touchstone::{
    Paths,
    engine::ARM_MS,
    ipc::{Client, Event, Request},
};

fn main() {
    let mut args = std::env::args().skip(1);
    let wanted = args.next().expect("part of a title");
    let keep = PathBuf::from(args.next().expect("a folder for the previews"));
    let socket = Paths::from_env().expect("XDG_RUNTIME_DIR").socket();
    let mut shell = Client::connect(&socket, "rig-pick").expect("broker");
    shell.subscribe().expect("subscribe");
    while let Ok(event) = shell.next_event() {
        let Event::Ask(q) = event else { continue };
        println!("asked: {} terms={:?}", q.name, q.terms);
        for (n, s) in q.pick.iter().enumerate() {
            println!("offered: {} window={} title={:?} app={:?} preview={}", s.id, s.window, s.title, s.app, s.preview.is_some());
            if let Some(p) = &s.preview {
                let _ = std::fs::copy(p, keep.join(format!("preview-{n}.png")));
            }
        }
        std::thread::sleep(Duration::from_millis(ARM_MS + 200));
        let request = match q.pick.iter().find(|s| s.title.contains(&wanted)) {
            Some(s) => Request::Choose { question: q.id, nonce: q.nonce, source: s.id.clone() },
            None => Request::Answer { question: q.id, nonce: q.nonce, allow: None },
        };
        println!("answered: {:?}", shell.request(request));
    }
}
