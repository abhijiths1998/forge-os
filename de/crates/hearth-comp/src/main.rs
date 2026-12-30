//! hearth-comp: Hearth's compositor (Rust + Smithay). Draws windows and
//! their Forge title bars, workspaces, snapping, tiling, the lock screen
//! and the alt-tab switcher; hearth-shell (Flutter) is just a client.
//!
//!   hearth-comp [--startup "cmd" ...]   on the screens (TTY / login manager)
//!   hearth-comp --nested [...]          in a window (auto when WAYLAND_DISPLAY/DISPLAY is set)
//!   hearth-comp --greeter               the login screen, under greetd (greeter/)
//!   hearth-comp --run-session ID        start an installed session (greetd runs this)
//!   hearth-comp --publish-login         copy the user's look for the login screen
//!   hearth-comp --greeter-check         succeed if this build can be the greeter

mod anim;
mod apps;
mod backdrop;
mod capture;
mod contrast;
mod crash;
mod cursor;
mod deco;
mod fade;
mod focus;
mod focus_gate;
mod glass;
mod material;
mod grabs;
mod greeter;
mod guard;
mod outputs;
mod recovery;
mod handlers;
mod idle;
mod input;
mod ipc;
mod layout;
mod lock;
mod lockview;
mod mem;
mod motion;
mod motion_draw;
mod pam;
mod panes;
mod permissions;
mod protocols;
mod render;
#[cfg(test)]
mod sandbox_tests;
mod rlimit;
mod settings;
mod shadow;
mod state;
mod switcher;
mod theme;
mod udev;
mod vkeyboard;
mod wallpaper;
mod watchdog;
mod win;
mod window_capture;
mod winit;
mod wm;
mod xbox;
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
        Err(_) => tracing_subscriber::fmt().with_env_filter("hearth_comp=info,warn").init(),
    }
    #[cfg(feature = "profile")]
    tracy_client::Client::start();
    rlimit::raise();
    mem::settle_allocator();

    let mut startup = Vec::new();
    let mut nested = std::env::var_os("WAYLAND_DISPLAY").is_some() || std::env::var_os("DISPLAY").is_some();
    let mut greeter = false;
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--nested" => nested = true,
            "--greeter" => greeter = true,
            "--greeter-check" => {
                // A login screen that lists nobody locks people out.
                if greeter::people::system().is_empty() {
                    eprintln!("no account that can log in would be listed on the login screen (uid 1000 or more, with a login shell)");
                    std::process::exit(1);
                }
                return Ok(());
            }
            "--publish-login" => return Ok(greeter::prefs::publish(std::path::Path::new("/"))?),
            "--run-session" => {
                let id = args.next().ok_or("--run-session needs a session's name")?;
                return Err(greeter::people::run_session(std::path::Path::new("/"), &id).into());
            }
            "--startup" => startup.extend(args.next()),
            "--version" => {
                println!("hearth-comp {}", env!("CARGO_PKG_VERSION"));
                return Ok(());
            }
            other => return Err(format!("unknown argument {other}").into()),
        }
    }

    if greeter {
        return greeter::main(nested);
    }

    let mut event_loop: EventLoop<'static, Forge> = EventLoop::try_new()?;
    let display: Display<Forge> = Display::new()?;
    raise_client_buffer_limit(&display);
    let mut state = Forge::new(&mut event_loop, display, nested);
    crash::quit_on_signals(&state)?;
    crash::start(&mut state);

    if nested {
        winit::run(&mut event_loop, &mut state)?;
    } else {
        udev::run(&mut event_loop, &mut state)?;
    }
    tracing::info!("Hearth on {} (IPC {})", state.socket_name.to_string_lossy(), state.ipc.path().display());

    state.start_config_watch();
    if let Some(paths) = touchstone::Paths::from_env() {
        state.start_permissions(paths.socket());
    }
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
    watchdog::start(&event_loop)?;
    mem::start(&event_loop)?;
    event_loop.run(None, &mut state, |state| {
        state.winit_maybe_render();
        state.udev_maybe_render();
        state.ipc_flush();
        let _ = state.display_handle.flush_clients();
    })?;
    crash::ended(&state);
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
