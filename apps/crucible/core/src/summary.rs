//! The words and bars of the last check, made from the plan and nothing else
//! (safety rule 4).

use serde::Serialize;

use crate::choice::{LANGUAGES, Mode};
use crate::groups::Group;
use crate::plan::{Effect, Plan, What};
use crate::{MIB, OS_NAME, size_text};

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Bar {
    pub label: String,
    pub bytes: u64,
    /// "windows", "forge", "free" or "other".
    pub tone: &'static str,
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Fact {
    pub name: &'static str,
    pub value: String,
    /// The screen that changes it.
    pub screen: u8,
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Summary {
    pub loss: String,
    pub loss_more: String,
    /// Something with files on it is erased: the button says so.
    pub destructive: bool,
    pub confirm: String,
    pub button: String,
    pub before: Vec<Bar>,
    pub after: Vec<Bar>,
    pub facts: Vec<Fact>,
    pub done: Vec<String>,
}

/// Partitions that hold nothing of anyone's.
fn worth_naming(e: &Effect) -> bool {
    !(e.holds == "A partition of unknown kind" && e.size <= 20 * MIB)
}

fn bars(plan: &Plan, after: bool) -> Vec<Bar> {
    let mut out = Vec::new();
    let mut at = 0;
    let gap = |out: &mut Vec<Bar>, to: u64, from: u64| {
        if to > from + 1_000_000_000 {
            out.push(Bar { label: format!("Free, {}", size_text(to - from)), bytes: to - from, tone: "free" });
        }
    };
    for e in &plan.effects {
        let shown = if after { e.what != What::Erase } else { e.what != What::New };
        if !shown {
            continue;
        }
        let size = if after { e.new_size } else { e.size };
        gap(&mut out, e.start, at);
        at = e.start + size;
        // Slivers would be unreadable.
        if size < plan.disk_size / 100 {
            continue;
        }
        let tone = match e.holds.as_str() {
            "Windows" => "windows",
            "Forge OS" => "forge",
            _ => "other",
        };
        let label = if e.holds == "Windows" { "Windows and your files".to_string() } else { e.holds.clone() };
        out.push(Bar { label: format!("{label}, {}", size_text(size)), bytes: size, tone });
    }
    gap(&mut out, plan.disk_size, at);
    if out.is_empty() {
        out.push(Bar { label: "Empty".into(), bytes: plan.disk_size, tone: "free" });
    }
    out
}

/// The groups that will be downloaded, as the last check names them. Their
/// names are in the list, not in the plan.
pub fn programs(groups: &[Group]) -> Fact {
    let value = if groups.is_empty() {
        "None to download".to_string()
    } else {
        format!("{}, downloaded while setting up", groups.iter().map(|g| g.name.as_str()).collect::<Vec<_>>().join(", "))
    };
    Fact { name: "Programs", value, screen: 3 }
}

pub fn summary(plan: &Plan) -> Summary {
    let c = &plan.choice;
    let disk = &plan.disk_name;
    let erased: Vec<&Effect> = plan.effects.iter().filter(|e| e.what == What::Erase && worth_naming(e)).collect();
    let listed = erased.iter().map(|e| format!("{} ({}, {})", e.holds, e.device.trim_start_matches("/dev/"), size_text(e.size))).collect::<Vec<_>>().join("; ");
    let destructive = !erased.is_empty();
    let (loss, loss_more, confirm) = match &c.mode {
        Mode::Erase if destructive => (
            format!("Everything on {disk} will be erased"),
            format!("{listed}. This can't be undone."),
            "Erase this disk. I have copies of what I need.".to_string(),
        ),
        Mode::Erase => (
            format!("Nothing that can be read is on {disk}"),
            "The disk will be overwritten. The other disks are not touched.".to_string(),
            "This is right. Start installing.".to_string(),
        ),
        Mode::Beside { .. } => {
            let w = plan.effects.iter().find(|e| e.what == What::Shrink);
            let change = w.map(|w| format!("Windows shrinks from {} to {} to make room. ", size_text(w.size), size_text(w.new_size))).unwrap_or_default();
            (
                "Windows and your files stay".to_string(),
                format!("{change}Back up anything you can't replace first."),
                "This is right. Start installing.".to_string(),
            )
        }
        Mode::Own { .. } if destructive => (
            "Only the partitions you chose will change".to_string(),
            format!("Erased: {listed}. This can't be undone."),
            "Erase those partitions. I have copies of what I need.".to_string(),
        ),
        Mode::Own { .. } => (
            "Only the partitions you chose will change".to_string(),
            "None of them holds anything that can be read.".to_string(),
            "This is right. Start installing.".to_string(),
        ),
    };
    let loss_more = std::iter::once(loss_more).chain(plan.spans.iter().cloned()).collect::<Vec<_>>().join(" ");
    let button = if destructive { "Erase and install" } else { "Install" };
    let how = match &c.mode {
        Mode::Erase => "The whole disk".to_string(),
        Mode::Beside { .. } => {
            let forge: u64 = plan.effects.iter().filter(|e| e.what == What::New).map(|e| e.size).sum();
            format!("{} beside Windows", size_text(forge))
        }
        Mode::Own { .. } => "Your own partitions".to_string(),
    };
    let language = LANGUAGES.iter().find(|l| l.0 == c.locale).map_or(c.locale.as_str(), |l| l.1);
    let done = vec![
        "It was checked and will start on its own".to_string(),
        match c.mode {
            Mode::Beside { .. } => format!("You choose {OS_NAME} or Windows each time you start up"),
            _ => format!("{OS_NAME} starts when you turn the computer on"),
        },
        "Your keyboard, language and Wi-Fi came along".to_string(),
    ];
    Summary {
        loss,
        loss_more,
        destructive,
        confirm,
        button: button.into(),
        before: bars(plan, false),
        after: bars(plan, true),
        facts: vec![
            Fact { name: "Disk", value: format!("{disk}, {how}"), screen: 1 },
            Fact { name: "Disk lock", value: if c.encrypt { "On, with a recovery key".into() } else { "Off".into() }, screen: 2 },
            Fact { name: "Account", value: format!("{} ({})", c.account.full_name, c.account.username), screen: 2 },
            Fact { name: "Computer", value: c.hostname.clone(), screen: 2 },
            Fact { name: "Language", value: language.to_string(), screen: 0 },
        ],
        done,
    }
}
