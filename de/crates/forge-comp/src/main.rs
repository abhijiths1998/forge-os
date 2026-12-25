//! forge-comp: ForgeDE's compositor (Rust + Smithay). Draws windows and
//! their Forge title bars, workspaces, snapping, tiling, the lock screen
//! and the alt-tab switcher; forge-shell (Flutter) is just a client.
//!
//!   forge-comp [--startup "cmd" ...]   on the screens (TTY / login manager)
//!   forge-comp --nested [...]          in a window (auto when WAYLAND_DISPLAY/DISPLAY is set)

mod anim;
mod apps;
mod capture;
mod contrast;
mod cursor;
mod deco;
mod fade;
mod focus;
mod glass;
mod material;
mod grabs;
mod outputs;
mod recovery;
mod handlers;
mod idle;
mod input;
mod ipc;
mod layout;
mod lock;
mod panes;
mod protocols;
mod render;
mod rlimit;
mod settings;
mod shadow;
mod state;
mod switcher;
mod theme;
mod udev;
mod wallpaper;
mod win;
mod winit;
mod wm;
mod xwayland;

use std::time::Duration;

use smithay::reexports::{
    calloop::{EventLoop, timer::{TimeoutAction, Timer}},
    wayland_server::Display,
};

use state::Forge;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    match tracing_subscriber::EnvFilter::try_from_default_env() {
        Ok(filter) => tracing_subscriber::fmt().with_env_filter(filter).init(),
        Err(_) => tracing_subscriber::fmt().with_env_filter("forge_comp=info,warn").init(),
    }
    #[cfg(feature = "profile")]
    tracy_client::Client::start();
    rlimit::raise();

    let mut startup = Vec::new();
    let mut nested = std::env::var_os("WAYLAND_DISPLAY").is_some() || std::env::var_os("DISPLAY").is_some();
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--nested" => nested = true,
            "--startup" => startup.extend(args.next()),
            "--version" => {
                println!("forge-comp {}", env!("CARGO_PKG_VERSION"));
                return Ok(());
            }
            other => return Err(format!("unknown argument {other}").into()),
        }
    }

    let mut event_loop: EventLoop<'static, Forge> = EventLoop::try_new()?;
    let display: Display<Forge> = Display::new()?;
    raise_client_buffer_limit(&display);
    let mut state = Forge::new(&mut event_loop, display, nested);

    if nested {
        winit::run(&mut event_loop, &mut state)?;
    } else {
        udev::run(&mut event_loop, &mut state)?;
    }
    tracing::info!("ForgeDE on {} (IPC {})", state.socket_name.to_string_lossy(), state.ipc.path().display());

    state.start_config_watch();
    state.start_idle_timer();
    state.start_xwayland();
    // Our children see this compositor; systemd user units too.
    // SAFETY: single-threaded at this point.
    unsafe {
        std::env::set_var("WAYLAND_DISPLAY", &state.socket_name);
        std::env::set_var("FORGE_SOCK", state.ipc.path());
    }
    let mut pending = std::mem::take(&mut startup);
    pending.extend(state.config.autostart.clone());
    event_loop.handle().insert_source(Timer::from_duration(Duration::from_millis(600)), move |_, _, state| {
        for cmd in &pending {
            state.spawn(cmd);
        }
        TimeoutAction::Drop
    })?;
    watchdog(&event_loop)?;
    event_loop.run(None, &mut state, |state| {
        state.winit_maybe_render();
        state.udev_maybe_render();
        state.ipc_flush();
        let _ = state.display_handle.flush_clients();
    })?;
    Ok(())
}

/// If the event loop stops turning (a GPU call that never returns), abort
/// after 12 s so the login screen comes back instead of a frozen screen.
fn watchdog(event_loop: &EventLoop<'static, Forge>) -> Result<(), Box<dyn std::error::Error>> {
    use std::sync::{Arc, atomic::{AtomicU64, Ordering}};
    if std::env::var_os("FORGE_NO_WATCHDOG").is_some() {
        return Ok(());
    }
    let start = std::time::Instant::now();
    let beat = Arc::new(AtomicU64::new(0));
    let loop_beat = beat.clone();
    // 5 s heartbeat: cheap, and well inside the 12 s limit.
    event_loop.handle().insert_source(Timer::from_duration(Duration::from_secs(5)), move |_, _, _| {
        loop_beat.store(start.elapsed().as_secs(), Ordering::Relaxed);
        TimeoutAction::ToDuration(Duration::from_secs(5))
    })?;
    std::thread::Builder::new().name("watchdog".into()).spawn(move || loop {
        std::thread::sleep(Duration::from_secs(3));
        let now = start.elapsed().as_secs();
        let last = beat.load(Ordering::Relaxed);
        if now > 8 && now.saturating_sub(last) > 12 {
            eprintln!("forge-comp: event loop stuck for {}s, giving up", now - last);
            std::process::abort();
        }
    })?;
    Ok(())
}

// libwayland-server's default per-client buffer is 4096 bytes; a client whose queue
// briefly fills (e.g. Brave while the compositor lags) is disconnected with
// "Data too big for buffer". Raise it to 1 MiB like other compositors (libwayland >= 1.23).
fn raise_client_buffer_limit(display: &Display<Forge>) {
    #[link(name = "wayland-server")]
    unsafe extern "C" {
        fn wl_display_set_default_max_buffer_size(display: *mut std::ffi::c_void, max_buffer_size: usize);
    }
    const MAX: usize = 1 << 20;
    let ptr = display.handle().backend_handle().display_ptr();
    // SAFETY: valid wl_display owned by `display`; called before any client connects.
    unsafe { wl_display_set_default_max_buffer_size(ptr.cast(), MAX) };
    tracing::info!("wayland client buffer limit set to {MAX} bytes");
}
