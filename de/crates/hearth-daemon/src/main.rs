//! hearth-daemon: Hearth's system services. Event-driven (D-Bus signals,
//! libpulse events, inotify); polls nothing faster than once a second.

mod app_tiles;
mod audio;
mod bluetooth;
mod brightness;
mod focus;
mod forged_compat;
mod icons;
mod ipc;
mod media;
mod network;
mod notifications;
mod picture;
mod power;
mod power_policy;
mod settings;
mod sndfile;
mod sounds;
mod state;
mod stats;
mod thermal;
mod usb;
mod util;
mod wallpaper;

use std::sync::Arc;

use state::{Ctx, Hub};
use zbus::fdo::{RequestNameFlags, RequestNameReply};

struct Args {
    replace: bool,
    notifications: bool,
    forged_compat: bool,
    /// Off for nested test runs: the real session keeps the lid.
    power_policy: bool,
    /// Run forge-theme-sync on theme changes even without the forged bridge
    /// (private test sessions).
    theme_sync: bool,
    forged_name: String,
    notif_name: String,
}

fn parse_args() -> Args {
    let mut a = Args { replace: false, notifications: true, forged_compat: true, power_policy: true, theme_sync: false, forged_name: forged_compat::NAME.into(), notif_name: notifications::NAME.into() };
    let mut it = std::env::args().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--replace" => a.replace = true,
            "--no-notifications" => a.notifications = false,
            "--no-forged-compat" => a.forged_compat = false,
            "--no-power-policy" => a.power_policy = false,
            "--theme-sync" => a.theme_sync = true,
            "--forged-name" => a.forged_name = it.next().unwrap_or_default(),
            "--notifications-name" => a.notif_name = it.next().unwrap_or_default(),
            "-h" | "--help" => {
                println!("hearth-daemon [--replace] [--no-notifications] [--no-forged-compat] [--no-power-policy] [--forged-name NAME] [--notifications-name NAME]\n\nSystem services for Hearth; socket: $FORGE_DAEMON_SOCK or $XDG_RUNTIME_DIR/forge-daemon.sock");
                std::process::exit(0);
            }
            other => {
                eprintln!("hearth-daemon: unknown argument {other}");
                std::process::exit(2);
            }
        }
    }
    a
}

/// Take a bus name; a name someone else owns is a warning, not a failure.
async fn own_name(conn: &zbus::Connection, name: &str, replace: bool) -> bool {
    let mut flags = RequestNameFlags::AllowReplacement | RequestNameFlags::DoNotQueue;
    if replace {
        flags |= RequestNameFlags::ReplaceExisting;
    }
    match conn.request_name_with_flags(name, flags).await {
        Ok(RequestNameReply::PrimaryOwner | RequestNameReply::AlreadyOwner) => {
            tracing::info!("serving {name}");
            true
        }
        Ok(_) | Err(zbus::Error::NameTaken) => {
            tracing::warn!("{name} is owned by another process; running without it (use --replace to take it)");
            false
        }
        Err(e) => {
            tracing::warn!("couldn't take {name}: {e}");
            false
        }
    }
}

/// The sign-in sound: once the sound server answers, and once per session.
async fn sign_in(hub: Arc<Hub>, audio: audio::Audio) {
    let socket = forge_ipc::comp_socket();
    for _ in 0..150 {
        // The hub has it too by then: whether the output is muted.
        if !audio.latest().default_sink.is_empty() && socket.exists() {
            if sounds::first_of_session(&socket, &util::runtime_forge_dir().join("signed-in")) {
                hub.set(|s| &mut s.dnd, settings::read_dnd());
                hub.sound("start");
            }
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
}

fn main() {
    // Decoded pictures (the wallpaper's colours, thumbnails, icons) go back
    // to the system when freed, instead of staying in a thread's arena.
    // SAFETY: a setting of the allocator, made before any other thread.
    unsafe { libc::mallopt(libc::M_MMAP_THRESHOLD, 4 << 20) };
    tracing_subscriber::fmt().with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into())).init();
    let args = parse_args();
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("tokio runtime");
    let result = runtime.block_on(run(args));
    // Dropping the runtime would wait for every blocking task, and one reading
    // from a compositor that has stopped answering (log out) never returns:
    // SIGTERM looked ignored and the session stalled.
    runtime.shutdown_timeout(std::time::Duration::from_millis(200));
    if let Err(e) = result {
        tracing::error!("{e}");
        std::process::exit(1);
    }
}

async fn run(args: Args) -> Result<(), String> {
    let sock = forge_ipc::daemon_socket();
    let listener = ipc::bind(&sock).map_err(|e| format!("socket {}: {e}", sock.display()))?;
    let hub = Hub::new();
    let session = zbus::Connection::session().await.map_err(|e| format!("session bus: {e}"))?;
    let system = match zbus::Connection::system().await {
        Ok(c) => Some(c),
        Err(e) => {
            tracing::warn!("no system bus ({e}): network, Bluetooth, power and brightness are unavailable");
            None
        }
    };
    let (audio, mut snapshots) = match audio::Audio::start() {
        Ok(p) => p,
        Err(e) => {
            tracing::warn!("no audio: {e}");
            (audio::Audio::none(), tokio::sync::mpsc::unbounded_channel().1)
        }
    };
    // Notifications have a connection of their own with nothing else on it: an
    // app in a box that may notify can reach every object of whoever owns that
    // name.
    let notify_bus = zbus::Connection::session().await.map_err(|e| format!("session bus: {e}"))?;
    let thermal_tool = util::find_tool("forge-thermal");
    let system_bus = system.clone();
    let ctx = Arc::new(Ctx { hub: hub.clone(), session: session.clone(), notify_bus: notify_bus.clone(), owners: Default::default(), system, audio: audio.clone(), thermal_tool: thermal_tool.clone(), sync_theme: args.forged_compat || args.theme_sync });

    // Thermal profiles are static; load them before anyone connects.
    if let Some(tool) = &thermal_tool {
        let profiles = thermal::load_profiles(tool).await;
        hub.modify(|s| s.thermal.profiles = profiles);
    }
    notifications::clean_images();
    hub.sounds.connect(Box::new(audio.clone()), sounds::folder(), sounds::settings, sounds::screen_shared);
    hub.focus.open(util::state_dir());

    tokio::spawn(hub.clone().broadcaster());
    {
        let (hub, audio) = (hub.clone(), audio.clone());
        tokio::spawn(async move {
            let mut first = true;
            while let Some(s) = snapshots.recv().await {
                audio::apply(&hub, &audio, s, &mut first);
            }
        });
    }
    tokio::spawn(network::run(ctx.clone()));
    tokio::spawn(bluetooth::run(ctx.clone()));
    tokio::spawn(power::run_battery(ctx.clone()));
    tokio::spawn(power::run_profiles(ctx.clone()));
    tokio::spawn(power::run_logind(ctx.clone()));
    if args.power_policy {
        tokio::spawn(power_policy::run(ctx.clone()));
    }
    tokio::spawn(brightness::run(ctx.clone()));
    tokio::spawn(media::run(ctx.clone()));
    tokio::spawn(settings::run(ctx.clone()));
    tokio::spawn(app_tiles::run(ctx.clone()));
    tokio::spawn(stats::run(ctx.clone()));
    tokio::spawn(focus::run(hub.clone()));
    tokio::spawn(usb::run(hub.clone()));
    tokio::spawn(sign_in(hub.clone(), audio.clone()));

    if args.notifications {
        notify_bus.object_server().at(notifications::PATH, notifications::Notifications { ctx: ctx.clone() }).await.map_err(|e| e.to_string())?;
        own_name(&notify_bus, &args.notif_name, args.replace).await;
    }
    if args.forged_compat {
        session.object_server().at(forged_compat::PATH, forged_compat::Forged { ctx: ctx.clone() }).await.map_err(|e| e.to_string())?;
        if own_name(&session, &args.forged_name, args.replace).await {
            tokio::spawn(forged_compat::emit_changes(ctx.clone(), args.forged_name.clone()));
        }
    }

    tracing::info!("listening on {}", sock.display());
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).map_err(|e| e.to_string())?;
    // Without its bus the daemon can do nothing: end with an error, and
    // systemd starts a fresh one.
    let system_gone = async {
        match &system_bus {
            Some(c) => c.closed().await,
            None => std::future::pending().await,
        }
    };
    let result = tokio::select! {
        _ = ipc::serve(ctx.clone(), listener) => Ok(()),
        _ = term.recv() => Ok(()),
        _ = tokio::signal::ctrl_c() => Ok(()),
        _ = session.closed() => Err("the session bus went away".to_string()),
        _ = system_gone => Err("the system bus went away".to_string()),
    };
    hub.focus.save(&focus::Now::current());
    let _ = std::fs::remove_file(&sock);
    result
}
