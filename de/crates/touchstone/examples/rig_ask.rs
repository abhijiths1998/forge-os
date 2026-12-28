//! A gate for the headless rig (tests/rig_ask.sh): asks once whether an app
//! may use the camera, and prints the answer when it comes. Never installed.

use touchstone::{
    Paths,
    ipc::{Client, Request, Subject},
    types::Permission,
};

fn main() {
    let app = std::env::args().nth(1).expect("app id");
    let paths = Paths::from_env().expect("HOME and XDG_RUNTIME_DIR");
    let mut client = Client::connect(&paths.socket(), "rig").expect("broker");
    let check = Request::Check { subject: Subject::Portal(app), permission: Permission::Camera, app_words: None };
    println!("{:?}", client.request(check).expect("answer"));
}
