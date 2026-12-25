//! forge-kwin: makes KWin look like forge-comp to the rest of ForgeDE, by
//! serving forge.sock on top of it. Nothing here polls: KWin's script, D-Bus
//! signals, inotify and the sockets wake it.
//!
//!   forge-kwin                        run the bridge (in a KWin session)
//!   forge-kwin --write-config <dir>   write KWin's config before it starts

mod app;
mod idle;
mod ipc;
mod keys;
mod kwin;
mod kwinconf;
mod model;
mod outputs;
mod screenshot;
mod shortcuts;
mod spawn;
mod testinput;

use std::{os::unix::ffi::OsStrExt, path::PathBuf, time::Duration};

use forge_ipc::Config;
use inotify::{Inotify, WatchMask};
use tokio::{
    io::{Interest, unix::AsyncFd},
    signal::unix::{SignalKind, signal},
};

use crate::app::Shared;

type Error = Box<dyn std::error::Error>;

fn main() -> Result<(), Error> {
    let level = if std::env::var_os("FORGE_KWIN_DEBUG").is_some() { tracing::Level::DEBUG } else { tracing::Level::INFO };
    // zbus is chatty below info.
    tracing_subscriber::fmt().with_max_level(level).with_writer(std::io::stderr).init();

    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        None => {}
        Some("--write-config") => {
            let dir = args.next().ok_or("--write-config <dir>")?;
            let (config, error) = Config::load();
            if let Some(e) = error {
                tracing::warn!("forge.toml: {e} (using the defaults)");
            }
            let dir = PathBuf::from(dir);
            kwinconf::write(&dir, &config)?;
            kwinconf::write_launcher(&dir)?;
            return Ok(());
        }
        Some("--version") => {
            println!("forge-kwin {}", env!("CARGO_PKG_VERSION"));
            return Ok(());
        }
        Some(other) => return Err(format!("unknown argument {other}").into()),
    }
    tokio::runtime::Builder::new_current_thread().enable_all().build()?.block_on(run())
}

async fn run() -> Result<(), Error> {
    let mut term = signal(SignalKind::terminate())?;
    let mut int = signal(SignalKind::interrupt())?;
    let (config, error) = Config::load();
    if let Some(e) = error {
        tracing::warn!("forge.toml: {e} (using the defaults)");
    }
    let autostart = config.autostart.clone();

    let conn = zbus::Connection::session().await?;
    let sock = forge_ipc::comp_socket();
    let app = app::App::new(conn.clone(), sock.clone(), config);
    conn.object_server().at(kwin::PATH, kwin::Service(app.clone())).await?;
    // One bridge per session.
    conn.request_name_with_flags(kwin::NAME, zbus::fdo::RequestNameFlags::DoNotQueue.into())
        .await
        .map_err(|e| format!("{}: {e} (is forge-kwin already running?)", kwin::NAME))?;

    let listener = ipc::bind(&sock).map_err(|e| format!("{}: {e}", sock.display()))?;
    tokio::spawn(ipc::serve(app.clone(), listener));
    tokio::spawn(watch_config(app.clone()));
    tokio::spawn(idle::run(app.clone(), app.idle_timers()));
    let hotplug = app.clone();
    tokio::spawn(async move {
        outputs::watch_hotplug(move || {
            let app = hotplug.clone();
            tokio::spawn(async move { app.screens_changed().await });
        })
        .await;
    });
    let mut watcher = tokio::spawn(kwin::watch(app.clone()));
    tracing::info!("serving {}", sock.display());
    for command in &autostart {
        spawn::launch(&app.lock().config, command, &sock);
    }

    let result = tokio::select! {
        _ = term.recv() => Ok(()),
        _ = int.recv() => Ok(()),
        _ = app.quitting() => {
            // Let the reply reach whoever asked.
            tokio::time::sleep(Duration::from_millis(100)).await;
            end_session(&conn).await
        }
        r = &mut watcher => match r {
            Ok(Ok(())) => Err("the session bus closed".into()),
            Ok(Err(e)) => Err(e.into()),
            Err(e) => Err(e.into()),
        },
    };
    let _ = tokio::time::timeout(Duration::from_millis(500), kwin::unload_script(&conn)).await;
    let _ = std::fs::remove_file(&sock);
    result
}

/// Log out: end KWin (through its wrapper, or it would be started again).
async fn end_session(conn: &zbus::Connection) -> Result<(), Error> {
    let dbus = zbus::fdo::DBusProxy::new(conn).await?;
    let mut pid = dbus.get_connection_unix_process_id("org.kde.KWin".try_into()?).await? as i32;
    // /proc/<pid>/stat: "pid (comm) state ppid …"
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat"))?;
    let parent: i32 = stat.rsplit(')').next().and_then(|s| s.split_whitespace().nth(1)).and_then(|p| p.parse().ok()).unwrap_or(0);
    if parent > 1 && std::fs::read_to_string(format!("/proc/{parent}/comm")).is_ok_and(|c| c.starts_with("kwin_wayland_wr")) {
        pid = parent;
    }
    // SAFETY: a plain signal to the process just looked up.
    unsafe { libc::kill(pid, libc::SIGTERM) };
    Ok(())
}

/// forge.toml hot reload, as forge-comp does it.
async fn watch_config(app: Shared) {
    let path = Config::path();
    let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else { return };
    let _ = std::fs::create_dir_all(dir);
    let watch = || -> std::io::Result<AsyncFd<Inotify>> {
        let inotify = Inotify::init()?;
        inotify.watches().add(dir, WatchMask::CLOSE_WRITE | WatchMask::MOVED_TO)?;
        // SAFETY: the Inotify owns its descriptor for as long as the AsyncFd owns it.
        unsafe { AsyncFd::register_with_interest(inotify, Interest::READABLE) }.map_err(|e| std::io::Error::other(e.to_string()))
    };
    let mut inotify = match watch() {
        Ok(i) => i,
        Err(e) => return tracing::warn!("can't watch {}: {e}", dir.display()),
    };
    let mut buffer = [0u8; 4096];
    loop {
        let changed = {
            let Ok(mut ready) = inotify.readable_mut().await else { return };
            let mut changed = false;
            match ready.get_inner_mut().read_events(&mut buffer) {
                Ok(events) => {
                    for event in events {
                        changed |= event.name.is_some_and(|n| n.as_bytes() == name.as_bytes());
                    }
                }
                Err(_) => ready.clear_ready(),
            }
            changed
        };
        if changed {
            app.reload().await;
        }
    }
}
