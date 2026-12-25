//! forge.toml's "Super+Shift+S" as Qt key codes, which is what KWin's global
//! shortcut service (kglobalaccel) takes.

const SHIFT: i32 = 0x0200_0000;
const CTRL: i32 = 0x0400_0000;
const ALT: i32 = 0x0800_0000;
const META: i32 = 0x1000_0000;
/// Qt::Key_Meta: the Super key on its own.
pub const SUPER_KEY: i32 = 0x0100_0022;

fn named(name: &str) -> Option<i32> {
    let n = name.to_ascii_lowercase();
    if n.len() == 1 {
        let c = n.chars().next()?;
        return c.is_ascii_graphic().then(|| c.to_ascii_uppercase() as i32);
    }
    if let Some(f) = n.strip_prefix('f').and_then(|f| f.parse::<i32>().ok()) {
        return (1..=35).contains(&f).then(|| 0x0100_0030 + f - 1);
    }
    Some(match n.as_str() {
        "escape" => 0x0100_0000,
        "tab" => 0x0100_0001,
        "backspace" => 0x0100_0003,
        "return" => 0x0100_0004,
        "kp_enter" => 0x0100_0005,
        "insert" => 0x0100_0006,
        "delete" => 0x0100_0007,
        "pause" => 0x0100_0008,
        "print" => 0x0100_0009,
        "home" => 0x0100_0010,
        "end" => 0x0100_0011,
        "left" => 0x0100_0012,
        "up" => 0x0100_0013,
        "right" => 0x0100_0014,
        "down" => 0x0100_0015,
        "page_up" | "prior" => 0x0100_0016,
        "page_down" | "next" => 0x0100_0017,
        "space" => 0x20,
        "grave" => '`' as i32,
        "minus" => '-' as i32,
        "equal" => '=' as i32,
        "comma" => ',' as i32,
        "period" => '.' as i32,
        "slash" => '/' as i32,
        "backslash" => '\\' as i32,
        "semicolon" => ';' as i32,
        "apostrophe" => '\'' as i32,
        "bracketleft" => '[' as i32,
        "bracketright" => ']' as i32,
        "xf86audioraisevolume" => 0x0100_0072,
        "xf86audiolowervolume" => 0x0100_0070,
        "xf86audiomute" => 0x0100_0071,
        "xf86audiomicmute" => 0x0100_0113,
        "xf86monbrightnessup" => 0x0100_00b2,
        "xf86monbrightnessdown" => 0x0100_00b3,
        "xf86audioplay" => 0x0100_0080,
        "xf86audiopause" => 0x0100_0085,
        "xf86audionext" => 0x0100_0083,
        "xf86audioprev" => 0x0100_0082,
        "xf86poweroff" => 0x0100_00b7,
        _ => return None,
    })
}

/// The key sequences for a combo (usually one). None: a key we don't know.
pub fn parse_combo(combo: &str) -> Option<Vec<i32>> {
    let mut mods = 0;
    let mut key = None;
    for part in combo.split('+').map(str::trim).filter(|p| !p.is_empty()) {
        match part.to_ascii_lowercase().as_str() {
            "super" | "logo" | "mod4" | "win" | "meta" => mods |= META,
            "ctrl" | "control" => mods |= CTRL,
            "alt" | "mod1" => mods |= ALT,
            "shift" => mods |= SHIFT,
            _ => key = Some(named(part)?),
        }
    }
    let key = key?;
    let mut out = vec![mods | key];
    // Qt calls Shift+Tab "Backtab".
    if key == 0x0100_0001 && mods & SHIFT != 0 {
        out.push(mods | 0x0100_0002);
    }
    // KWin may see the shifted symbol instead of Shift+digit (US layout).
    if mods & SHIFT != 0
        && let Some(i) = "1234567890".chars().position(|c| c as i32 == key)
    {
        let symbol = b"!@#$%^&*()"[i] as i32;
        out.push(mods | symbol);
        out.push((mods & !SHIFT) | symbol);
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn combos() {
        assert_eq!(parse_combo("Super+Shift+S"), Some(vec![META | SHIFT | 'S' as i32]));
        assert_eq!(parse_combo("Alt+F4"), Some(vec![ALT | 0x0100_0033]));
        assert_eq!(parse_combo("Print"), Some(vec![0x0100_0009]));
        assert_eq!(parse_combo("Super+Shift+Tab").unwrap().len(), 2);
        assert_eq!(parse_combo("Super+Shift+3").unwrap(), [META | SHIFT | '3' as i32, META | SHIFT | '#' as i32, META | '#' as i32]);
        assert_eq!(parse_combo("Super+Nonsense"), None);
        assert_eq!(parse_combo("Super"), None);
    }

    #[test]
    fn every_default_binding_has_a_key() {
        for kb in forge_ipc::config_io::default_keybinds() {
            assert!(parse_combo(&kb.combo).is_some(), "{}", kb.combo);
        }
    }
}
