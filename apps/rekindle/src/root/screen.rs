//! The restart screen is Forge's Plymouth theme, which no package owns: the
//! setup puts it there. To show how far an update is it has to listen, so a
//! theme exactly as Forge shipped it is replaced by the one that does. One that
//! somebody changed is left alone.

use crate::sys::{Sys, write_atomic};

pub const THEME: &str = "usr/share/plymouth/themes/forge-os/forge-os.script";
const NEW: &str = include_str!("../../data/forge-os.script");
/// SHA-256 of every theme Forge shipped before this one.
const OLD: [&str; 4] = [
    "afd5b200d41cd0a0b8eac3aa206d93fe628ca9b835941576bf9a238299ffc4e9",
    "dedeee8ea3c5f300a10d016d0d46ae8d208f880992c737caed1202a43f669406",
    "f93ca2d3bfef7c2e97db25f8f0d6ca04752ba83b2db7548f81418ca8cc75a890",
    // 2.0: no passphrase prompt.
    "848687ef9ad0143292894b123124aea4146704d62c3d708a6768b18a695989e9",
];

/// Run by a pacman hook when Rekindle is installed or upgraded. The start-up
/// images are made again only when the theme in them changed: a new number on
/// Rekindle alone must not rebuild them on a running computer. Never fails.
pub fn screen(sys: &Sys) {
    let at = sys.path(THEME);
    let Ok(have) = std::fs::File::open(&at).and_then(crate::feed::sha256_of) else { return };
    if !OLD.contains(&have.as_str()) {
        return;
    }
    match write_atomic(&at, NEW.as_bytes()) {
        Ok(()) => {
            println!("The restart screen now shows how far an update is.");
            if let Err(e) = sys.run("mkinitcpio", &["-P"]) {
                println!("The start-up images could not be made again, so the screen changes later: {e}");
            }
        }
        Err(e) => println!("The restart screen could not be updated: {e}"),
    }
}
