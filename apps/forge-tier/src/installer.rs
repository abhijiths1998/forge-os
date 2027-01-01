//! The kinds of computer setup offers, with what was found. Needs no network.

use crate::{Decision, Look};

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
    // Setup hands the id back without its "t" to `forge-tier apply`.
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

#[cfg(test)]
mod tests {
    use super::*;

    fn d(tier: u8, look: Look, can_liquid: bool) -> Decision {
        Decision { tier, look, can_liquid, reasons: vec!["A reason.".into()] }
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

    /// Every id that can be offered is one `forge-tier apply` takes.
    #[test]
    fn every_choice_can_be_applied() {
        for tier in 1..=4 {
            for look in [Look::Liquid, Look::Frosted, Look::Plain] {
                for can in [false, true] {
                    for (id, _, _) in choices(&d(tier, look, can)).1 {
                        assert!(crate::apply::parse(id.strip_prefix('t').unwrap()).is_some(), "{id}");
                    }
                }
            }
        }
    }
}
