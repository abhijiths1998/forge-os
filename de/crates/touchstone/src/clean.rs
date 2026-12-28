//! An app's own words, made safe to draw: no control or direction characters,
//! nothing invisible, no towers of accents, cut short.

use unicode_properties::{GeneralCategoryGroup, UnicodeGeneralCategory};

/// The longest reason an app may give, in characters.
pub const WORDS: usize = 140;
/// The longest name an app may have.
pub const NAME: usize = 40;
/// Marks on one letter: accents, and a script's own vowels and tones (Hindi
/// stacks three on a letter in everyday words).
const ACCENTS: u8 = 2;
const MARKS: u8 = 4;

pub fn clean(text: &str, max: usize) -> String {
    let mut out = String::new();
    let (mut count, mut marks, mut space) = (0usize, 0u8, false);
    for c in text.chars().take(4096) {
        if c.is_whitespace() {
            space = !out.is_empty();
            marks = 0;
            continue;
        }
        if hidden(c) {
            continue;
        }
        if c.general_category_group() == GeneralCategoryGroup::Mark {
            marks = marks.saturating_add(1);
            if marks > if accent(c) { ACCENTS } else { MARKS } || out.is_empty() {
                continue;
            }
        } else {
            marks = 0;
        }
        let need = 1 + usize::from(space);
        if count + need > max {
            out.push('…');
            break;
        }
        if space {
            out.push(' ');
            space = false;
        }
        out.push(c);
        count += need;
    }
    out
}

/// Characters that steer the text around them or can't be seen.
fn hidden(c: char) -> bool {
    c.is_control()
        || matches!(c as u32,
            0x00AD | 0x034F | 0x061C | 0x115F | 0x1160 | 0x17B4 | 0x17B5 | 0x180B..=0x180F
            | 0x200B..=0x200F | 0x2028..=0x202E | 0x2060..=0x206F | 0x2800 | 0x3164 | 0xFE00..=0xFE0F
            | 0xFEFF | 0xFFA0 | 0xFFF0..=0xFFFF | 0x1BCA0..=0x1BCAF | 0x1D173..=0x1D17A
            | 0xE0000..=0xE0FFF)
}

/// The marks made for piling on any letter.
fn accent(c: char) -> bool {
    matches!(c as u32, 0x0300..=0x036F | 0x0483..=0x0489 | 0x0591..=0x05C7 | 0x0610..=0x061A
        | 0x064B..=0x065F | 0x1AB0..=0x1AFF | 0x1DC0..=0x1DFF | 0x20D0..=0x20FF | 0xFE20..=0xFE2F)
}
