//! Playback only, proved against a real sound server: a private PipeWire with
//! two null devices, run without any of the machine's own (`/dev` is empty),
//! never the session's.

mod common;

use std::{
    io::Read,
    os::unix::net::UnixListener,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};

use common::*;
use touchstone::audio::{Microphone, NoMicrophone, Proxy};

struct Kill(Child);

impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

struct Sound {
    _daemons: Vec<Kill>,
    /// The server's own socket: unrestricted, what a box must never get.
    server: PathBuf,
    sandbox: Sandbox,
}

fn put(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

fn wait_for(what: &str, mut ready: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ready() {
        assert!(start.elapsed() < Duration::from_secs(15), "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// A second of a loud square wave.
fn tone() -> Vec<u8> {
    (0..48_000 * 2).flat_map(|i| if (i / 100) % 2 == 0 { 12_000i16 } else { -12_000 }.to_le_bytes()).collect()
}

impl Sound {
    fn new() -> Sound {
        let sandbox = Sandbox::new();
        let p = &sandbox.paths;
        let null = |name: &str, class: &str| {
            format!(
                "{{ factory = adapter args = {{ factory.name = support.null-audio-sink node.name = {name} \
                 media.class = {class} audio.position = [ FL FR ] object.linger = true }} }}\n"
            )
        };
        put(
            &p.config.join("pipewire/pipewire.conf.d/null.conf"),
            &format!("context.objects = [\n{}{}]\n", null("speaker", "Audio/Sink"), null("mic", "Audio/Source/Virtual")),
        );
        put(
            &p.config.join("wireplumber/wireplumber.conf.d/none.conf"),
            "wireplumber.profiles = { main = { monitor.alsa = disabled monitor.bluez = disabled \
             monitor.bluez.midi = disabled monitor.v4l2 = disabled monitor.libcamera = disabled \
             support.reserve-device = disabled support.logind = disabled support.portal-permissionstore = disabled } }\n",
        );
        put(&sandbox.root.join("tone.raw"), "");
        std::fs::write(sandbox.root.join("tone.raw"), tone()).unwrap();
        let server = p.runtime.join("pulse/native");
        let mut sound = Sound { _daemons: Vec::new(), server: server.clone(), sandbox };
        for daemon in ["pipewire", "wireplumber", "pipewire-pulse"] {
            let p = &sound.sandbox.paths;
            let log = std::fs::File::create(sound.sandbox.root.join(format!("{daemon}.log"))).unwrap();
            let child = Command::new("bwrap")
                // The test's own folders, and no device of the machine's.
                .args(["--die-with-parent", "--bind", "/", "/", "--dev", "/dev", "--"])
                .arg(format!("/usr/bin/{daemon}"))
                .env_clear()
                .env("PATH", "/usr/bin")
                .env("HOME", &p.home)
                .env("XDG_RUNTIME_DIR", &p.runtime)
                .env("XDG_CONFIG_HOME", &p.config)
                .env("XDG_STATE_HOME", &p.state)
                .env("XDG_DATA_HOME", &p.data)
                .env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent")
                .env("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/nonexistent")
                .stdout(log.try_clone().unwrap())
                .stderr(log)
                .spawn()
                .expect("pipewire is installed");
            sound._daemons.push(Kill(child));
            let ready = if daemon == "pipewire" { p.runtime.join("pipewire-0") } else { server.clone() };
            if daemon != "wireplumber" {
                wait_for(daemon, || ready.exists());
            }
        }
        wait_for("the null devices", || {
            let (ok, out) = pactl(&sound.server, &["list", "short", "sources"]);
            ok && out.contains("speaker.monitor") && out.contains("mic")
        });
        // These need the session manager, which may still be starting.
        wait_for("the defaults", || {
            pactl(&sound.server, &["set-default-sink", "speaker"]).0 && pactl(&sound.server, &["set-default-source", "mic"]).0
        });
        // Set is not yet in force: the session manager does that.
        wait_for("the defaults to hold", || {
            pactl(&sound.server, &["get-default-sink"]).1.trim() == "speaker"
                && pactl(&sound.server, &["get-default-source"]).1.trim() == "mic"
        });
        sound
    }

    fn tone(&self) -> PathBuf {
        self.sandbox.root.join("tone.raw")
    }

    fn proxy(&self, name: &str, mic: Arc<dyn Microphone>) -> (PathBuf, Arc<Proxy>) {
        let path = self.sandbox.paths.runtime.join(name);
        let listener = UnixListener::bind(&path).unwrap();
        (path.clone(), Proxy::start(listener, self.server.clone(), "org.x.app".into(), mic))
    }
}

fn client(socket: &Path, program: &str) -> Command {
    let mut c = Command::new(program);
    c.env_clear()
        .env("PATH", "/usr/bin")
        .env("HOME", "/nonexistent")
        .env("LANG", "C")
        .env("PULSE_SERVER", format!("unix:{}", socket.display()))
        .stdin(Stdio::null());
    c
}

fn pactl(socket: &Path, args: &[&str]) -> (bool, String) {
    let out = client(socket, "pactl").args(args).output().unwrap();
    (out.status.success(), String::from_utf8_lossy(&out.stdout).into_owned())
}

const RAW: [&str; 4] = ["--raw", "--rate=48000", "--channels=2", "--format=s16le"];

fn play(socket: &Path, file: &Path) -> Kill {
    Kill(client(socket, "paplay").args(RAW).arg(file).spawn().unwrap())
}

/// Records for a moment: whether the program was still recording at the end,
/// and how loud the loudest sample was.
fn record(socket: &Path, extra: &[&str]) -> (bool, i16) {
    let mut child = client(socket, "parecord").args(RAW).args(["--latency-msec=20"]).args(extra).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().unwrap();
    let mut out = child.stdout.take().unwrap();
    let reader = std::thread::spawn(move || {
        let mut all = Vec::new();
        let _ = out.read_to_end(&mut all);
        all
    });
    std::thread::sleep(Duration::from_millis(900));
    let recording = child.try_wait().unwrap().is_none();
    let _ = child.kill();
    let _ = child.wait();
    let data = reader.join().unwrap();
    let loudest = data.as_chunks::<2>().0.iter().map(|s| i16::from_le_bytes(*s).saturating_abs()).max().unwrap_or(0);
    (recording && !data.is_empty(), loudest)
}

/// Whether recording gets going, however slow the computer is. A program that
/// is turned away ends by itself: then it does not.
fn can_record(socket: &Path, extra: &[&str]) -> bool {
    let mut child =
        Kill(client(socket, "parecord").args(RAW).args(["--latency-msec=20"]).args(extra).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().unwrap());
    let mut out = child.0.stdout.take().unwrap();
    let (send, first) = std::sync::mpsc::channel();
    std::thread::spawn(move || send.send(out.read(&mut [0; 4096]).unwrap_or(0)));
    first.recv_timeout(Duration::from_secs(15)).is_ok_and(|n| n > 0) && child.0.try_wait().unwrap().is_none()
}

#[test]
fn a_box_can_play_and_can_hear_nothing() {
    let sound = Sound::new();
    let (boxed, _proxy) = sound.proxy("box", Arc::new(NoMicrophone));

    // Control: with the server's own socket the speakers can be recorded, so
    // a refusal below means something.
    let player = play(&sound.server, &sound.tone());
    let (ok, loudest) = record(&sound.server, &["--device=speaker.monitor"]);
    assert!(ok && loudest > 5000, "the rig can't record at all ({ok}, {loudest})");
    drop(player);

    // Through the filter, playing works and arrives at the speaker.
    let long = sound.sandbox.root.join("long.raw");
    std::fs::write(&long, tone().repeat(4)).unwrap();
    let mut player = play(&boxed, &long);
    let (ok, loudest) = record(&sound.server, &["--device=speaker.monitor"]);
    assert!(ok && loudest > 5000, "no sound from the box ({ok}, {loudest})");
    assert!(player.0.try_wait().unwrap().is_none_or(|s| s.success()), "the player failed");

    // Another program is playing; the box tries everything against it.
    let _other = play(&sound.server, &long);
    std::thread::sleep(Duration::from_millis(400));
    let (ok, inputs) = pactl(&sound.server, &["list", "short", "sink-inputs"]);
    assert!(ok);
    let other = inputs.lines().last().and_then(|l| l.split_whitespace().next()).expect("the other stream").to_string();
    for extra in [vec![], vec!["--device=speaker.monitor"], vec!["--device=mic"], vec![&*format!("--monitor-stream={other}")]] {
        assert_eq!(record(&boxed, &extra), (false, 0), "recorded with {extra:?}");
    }
    for denied in [
        vec!["list", "short", "sink-inputs"],
        vec!["list", "short", "source-outputs"],
        vec!["list", "short", "clients"],
        vec!["list", "short", "modules"],
        vec!["list", "short", "sources"],
        vec!["load-module", "module-null-sink"],
        vec!["load-module", "module-pipe-sink", "file=/tmp/never"],
        vec!["set-default-sink", "speaker"],
        vec!["set-sink-volume", "speaker", "0%"],
        vec!["set-sink-mute", "speaker", "1"],
        vec!["suspend-sink", "speaker", "1"],
        vec!["set-sink-input-volume", &other, "0%"],
        vec!["kill-sink-input", &other],
        vec!["move-sink-input", &other, "speaker"],
        vec!["upload-sample", "/nonexistent"],
    ] {
        let (ok, out) = pactl(&boxed, &denied);
        assert!(!ok || out.trim().is_empty(), "{denied:?} went through: {out}");
    }
    // What a player needs.
    assert!(pactl(&boxed, &["list", "short", "sinks"]).1.contains("speaker"));
    assert!(pactl(&boxed, &["info"]).0);
}

#[derive(Default)]
struct Switch {
    on: AtomicBool,
    recording: AtomicUsize,
}

impl Microphone for Switch {
    fn allowed(&self) -> bool {
        self.on.load(Ordering::SeqCst)
    }
    fn in_use(&self, on: bool) {
        if on {
            self.recording.fetch_add(1, Ordering::SeqCst);
        } else {
            self.recording.fetch_sub(1, Ordering::SeqCst);
        }
    }
}

#[test]
fn with_the_microphone_only_a_microphone_can_be_recorded() {
    let sound = Sound::new();
    let mic = Arc::new(Switch::default());
    mic.on.store(true, Ordering::SeqCst);
    let (boxed, proxy) = sound.proxy("box", mic.clone());
    assert!(can_record(&boxed, &[]), "the default microphone");
    assert!(can_record(&boxed, &["--device=mic"]), "the microphone by name");
    wait_for("the recording to be reported over", || mic.recording.load(Ordering::SeqCst) == 0);

    let _other = play(&sound.server, &sound.tone());
    let streams = |what: &str| pactl(&sound.server, &["list", "short", what]).1.lines().count();
    wait_for("the other stream", || streams("sink-inputs") > 0);
    let (_, inputs) = pactl(&sound.server, &["list", "short", "sink-inputs"]);
    let other = inputs.split_whitespace().next().expect("the other stream").to_string();
    assert_eq!(record(&boxed, &["--device=speaker.monitor"]), (false, 0));
    assert_eq!(record(&boxed, &[&format!("--monitor-stream={other}")]), (false, 0));
    // A default "microphone" that is really a speaker's monitor.
    assert!(pactl(&sound.server, &["set-default-source", "speaker.monitor"]).0);
    assert_eq!(record(&boxed, &[]), (false, 0));
    assert!(pactl(&sound.server, &["set-default-source", "mic"]).0);

    // Two at once: in use until the last one stops.
    let spawn = || Kill(client(&boxed, "parecord").args(RAW).stdout(Stdio::null()).stderr(Stdio::null()).spawn().unwrap());
    let (first, second) = (spawn(), spawn());
    wait_for("both recordings", || streams("source-outputs") == 2);
    drop(first);
    wait_for("the first to be over", || streams("source-outputs") == 1);
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(mic.recording.load(Ordering::SeqCst), 1, "still recording");
    drop(second);
    wait_for("both to be over", || mic.recording.load(Ordering::SeqCst) == 0);

    // Taken back while recording: it ends.
    let mut running = Kill(client(&boxed, "parecord").args(RAW).stdout(Stdio::null()).stderr(Stdio::null()).spawn().unwrap());
    wait_for("the recording", || mic.recording.load(Ordering::SeqCst) == 1);
    mic.on.store(false, Ordering::SeqCst);
    proxy.stop_recording();
    wait_for("the recorder to be cut off", || running.0.try_wait().unwrap().is_some());
    wait_for("the report", || mic.recording.load(Ordering::SeqCst) == 0);
    assert_eq!(record(&boxed, &[]), (false, 0));
}

/// Says yes, and has the permission taken back before the answer arrives.
#[derive(Default)]
struct TakenBack {
    proxy: std::sync::OnceLock<Arc<Proxy>>,
    recording: AtomicUsize,
}

impl Microphone for TakenBack {
    fn allowed(&self) -> bool {
        self.proxy.get().unwrap().stop_recording();
        true
    }
    fn in_use(&self, on: bool) {
        self.recording.fetch_add(usize::from(on), Ordering::SeqCst);
    }
}

#[test]
fn a_microphone_taken_back_while_asking_records_nothing() {
    let sound = Sound::new();
    let mic = Arc::new(TakenBack::default());
    let (boxed, proxy) = sound.proxy("box", mic.clone());
    let _ = mic.proxy.set(proxy);
    assert_eq!(record(&boxed, &[]), (false, 0));
    assert_eq!(mic.recording.load(Ordering::SeqCst), 0);
}

#[test]
fn a_program_of_the_users_that_records_is_seen_on_the_graph() {
    let sound = Sound::new();
    let other = Sandbox::new();
    // pw-dump, pointed at this test's server.
    let dump = sound.sandbox.root.join("pw-dump");
    put(&dump, &format!("#!/bin/sh\nXDG_RUNTIME_DIR={} exec /usr/bin/pw-dump \"$@\"\n", sound.sandbox.paths.runtime.display()));
    std::fs::set_permissions(&dump, std::os::unix::fs::PermissionsExt::from_mode(0o700)).unwrap();
    let clock = touchstone::clock::ManualClock::at(NOON);
    let engine = engine(&other.paths, &clock, Box::new(FakePortal::default()));
    let broker = Broker::start_watching(&other.paths, engine, my_roles(), Some(dump));
    let mut shell = broker.client("shell");
    shell.subscribe().unwrap();
    shell.stream().set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    let mut using = || loop {
        if let touchstone::ipc::Event::InUse(uses) = shell.next_event().expect("the dot") {
            break uses.iter().map(|u| (u.app.to_string(), u.permission)).collect::<Vec<_>>();
        }
    };
    assert!(using().is_empty());

    // Playing is not listening, nor is recording what plays.
    let _player = play(&sound.server, &sound.tone());
    record(&sound.server, &["--device=speaker.monitor"]);
    let mut recorder = Kill(client(&sound.server, "parecord").args(RAW).stdout(Stdio::null()).stderr(Stdio::null()).spawn().unwrap());
    // pactl's recorder is one program under two names.
    let name = std::fs::read_link(format!("/proc/{}/exe", recorder.0.id())).unwrap();
    let want = format!("local.program.{}", name.file_name().unwrap().to_string_lossy());
    assert_eq!(using(), [(want, touchstone::types::Permission::Microphone)]);
    recorder.0.kill().unwrap();
    recorder.0.wait().unwrap();
    assert!(using().is_empty());
}

/// The launcher's filter takes the program's number off a box's stream, so
/// the graph doesn't name the box's program as one of the user's.
#[test]
fn a_boxed_recording_is_left_to_the_launcher() {
    let sound = Sound::new();
    let mic = Arc::new(Switch::default());
    mic.on.store(true, Ordering::SeqCst);
    let (boxed, _proxy) = sound.proxy("box", mic);
    let _recorder = Kill(client(&boxed, "parecord").args(RAW).stdout(Stdio::null()).stderr(Stdio::null()).spawn().unwrap());
    std::thread::sleep(Duration::from_millis(800));
    let out = Command::new("/usr/bin/pw-dump").env("XDG_RUNTIME_DIR", &sound.sandbox.paths.runtime).output().unwrap();
    let mut graph = touchstone::media::Graph::default();
    let using = graph.feed(&out.stdout).unwrap();
    assert!(using.is_empty(), "{using:?}");
}
