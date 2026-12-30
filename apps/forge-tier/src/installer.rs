//! Calamares' tier page (its packagechooser module), written on the setup
//! medium with what was found. Needs no network.

use crate::{Decision, Look};

/// Without one Calamares shows its own placeholder, a parcel.
const PICTURE: &str = "/etc/calamares/branding/forge-os/forge-os-logo.png";

/// The page's choices, proposed one among them: (id, name, what it is).
pub fn choices(d: &Decision) -> (String, Vec<(String, String, String)>) {
    let usual = |tier: u8| if tier >= 3 { Look::Liquid } else { Look::Frosted };
    let suffix = |tier: u8, look: Look| match look {
        l if l == usual(tier) => "",
        Look::Liquid => "l",
        Look::Frosted => "f",
        Look::Plain => "p",
    };
    // The proposal keeps its glass; the others have their usual one.
    // Ids start with a letter: Calamares reads "1" as a number even when it is
    // quoted, and a number for an id comes out empty.
    let id = |tier: u8| format!("t{tier}{}", if tier == d.tier { suffix(tier, d.look) } else { "" });
    let mut list: Vec<(String, String, String)> = vec![
        (id(1), "Light".into(), "For older computers. Frosted glass, little movement and the everyday apps: no games, developer tools, voice typing or AI features.".into()),
        (id(2), "Standard".into(), "Frosted glass and all apps. Without the AI features (Mettle, Ollama, Striker, Ask).".into()),
    ];
    if d.tier == 2 && d.can_liquid {
        list.push(("t2l".into(), "Standard, with liquid glass".into(), "Standard's apps with the liquid glass look.".into()));
    }
    list.push((id(3), "Full".into(), "Liquid glass and everything.".into()));
    list.push((id(4), "Monster".into(), "Everything, for a very powerful computer. Monster mode is off.".into()));
    if d.tier == 4 {
        list.push((
            "t4m".into(),
            "Monster, with Monster mode on".into(),
            "Everything, and the performance profile while the computer is plugged in. A live wallpaper at full rate and a larger local model are not there yet.".into(),
        ));
    }
    let proposed = id(d.tier);
    for (id, name, text) in &mut list {
        if *id == proposed {
            name.push_str(" (proposed)");
            *text = format!("{text} Proposed because: {}", d.reasons.join(" "));
        }
    }
    (proposed, list)
}

/// The module's configuration. YAML accepts JSON's strings, so they are
/// quoted by serde_json.
pub fn config(d: &Decision) -> String {
    let q = |s: &str| serde_json::to_string(s).unwrap_or_default();
    let (proposed, list) = choices(d);
    let mut out = format!("# Written by forge-tier for this computer.\n---\nmode: required\nmethod: legacy\nid: tier\nlabels:\n    step: \"This computer\"\ndefault: {}\nitems:\n", q(&proposed));
    for (id, name, text) in list {
        out.push_str(&format!("    - id: {}\n      name: {}\n      description: {}\n      screenshot: {}\n", q(&id), q(&name), q(&text), q(PICTURE)));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(tier: u8, look: Look, can_liquid: bool) -> Decision {
        Decision { tier, look, can_liquid, reasons: vec!["A \"reason\".".into()] }
    }

    #[test]
    fn the_proposal_is_preselected_and_says_why() {
        let (proposed, list) = choices(&d(3, Look::Frosted, false));
        assert_eq!(proposed, "t3f");
        let ids: Vec<_> = list.iter().map(|c| c.0.as_str()).collect();
        assert_eq!(ids, ["t1", "t2", "t3f", "t4"]);
        assert!(list[2].1.ends_with("(proposed)") && list[2].2.contains("reason"));
    }

    #[test]
    fn extras_only_where_they_fit() {
        let ids = |d: &Decision| choices(d).1.into_iter().map(|c| c.0).collect::<Vec<_>>();
        assert_eq!(ids(&d(2, Look::Frosted, true)), ["t1", "t2", "t2l", "t3", "t4"]);
        assert_eq!(ids(&d(4, Look::Liquid, true)), ["t1", "t2", "t3", "t4", "t4m"]);
    }

    /// Every id the page can offer has its command in Calamares.
    #[test]
    fn calamares_knows_every_choice() {
        let conf = include_str!("../../../profile/airootfs/etc/calamares/modules/contextualprocess_tier.conf");
        for tier in 1..=4 {
            for look in [Look::Liquid, Look::Frosted, Look::Plain] {
                for can in [false, true] {
                    for (id, _, _) in choices(&d(tier, look, can)).1 {
                        assert!(conf.contains(&format!("\"{id}\":")), "{id} is missing");
                        let tier = id.strip_prefix('t').expect("an id Calamares keeps as text");
                        assert!(crate::apply::parse(tier).is_some(), "{id}");
                        assert!(conf.contains(&format!("forge-tier apply {tier} --trim")), "{id}");
                    }
                }
            }
        }
    }

    #[test]
    fn the_file_quotes_its_text() {
        let c = config(&d(1, Look::Plain, false));
        assert!(c.contains("default: \"t1p\"") && c.contains("\\\"reason\\\""), "{c}");
    }
}
