use super::*;

fn paths(dir: &Path) -> Paths {
    Paths {
        home: dir.join("home"),
        runtime: dir.join("run"),
        data: dir.join("data"),
        state: dir.join("state"),
        config: dir.join("config"),
        data_dirs: vec![dir.join("system")],
    }
}

fn entry(dir: &Path, stem: &str, exec: &str, extra: &str) -> App {
    let apps = dir.join("system/applications");
    std::fs::create_dir_all(&apps).unwrap();
    let text = format!("[Desktop Entry]\nType=Application\nName={stem}\nExec={exec}\n{extra}");
    std::fs::write(apps.join(format!("{stem}.desktop")), text).unwrap();
    forge_ipc::apps::scan_in(&[dir.join("system")]).into_iter().find(|a| a.id == stem).unwrap()
}

fn state(id: &str, change: impl FnOnce(&mut Record)) -> AppState {
    let mut record = Record::default();
    change(&mut record);
    AppState { app: AppId::new(id).unwrap(), record, running: false }
}

#[test]
fn contained_means_it_really_starts_in_a_box() {
    let dir = std::env::temp_dir().join(format!("admin-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let entries = [
        entry(&dir, "steam", "steam %U", ""),
        entry(&dir, "org.example.huddle", "touchstone run org.example.huddle", "X-Smelter=1\n"),
        entry(&dir, "org.example.forced", "/usr/bin/touchstone run --contained org.example.forced", ""),
        entry(&dir, "org.example.draw", "flatpak run org.example.draw", "X-Flatpak=org.example.draw\n"),
        // Marked as installed by Smelter, but nothing boxes it.
        entry(&dir, "org.example.loose", "loose", "X-Smelter=1\n"),
    ];
    let records = [
        // A record can't box what the menu starts directly.
        state("app.local.steam", |r| r.kind = Some(Kind::Contained)),
        state("file.reel.h0123456789abcdef", |r| {
            r.name = "Reel".into();
            r.downloaded = true;
        }),
        state("local.program.recorder", |r| {
            r.name = "recorder".into();
            r.kind = Some(Kind::Full);
        }),
    ];
    let rows = rows(&paths(&dir), &entries, &records);
    let get = |id: &str| rows.iter().find(|r| r.id.as_str() == id).unwrap_or_else(|| panic!("no {id}"));

    let steam = get("app.local.steam");
    assert!(steam.full && !steam.movable);

    let huddle = get("org.example.huddle");
    assert!(!huddle.full && huddle.movable && !huddle.network, "downloaded: no internet until given");
    assert!(huddle.needs_password);

    let forced = get("org.example.forced");
    assert!(!forced.full && !forced.movable);

    let draw = get("org.example.draw");
    assert!(!draw.full && draw.flatpak && !draw.movable);

    assert!(get("org.example.loose").full);

    let reel = get("file.reel.h0123456789abcdef");
    assert_eq!((reel.full, reel.movable, reel.network, reel.source), (false, true, false, Source::DownloadedFile));
    assert!(get("local.program.recorder").full);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn internet_and_folders_follow_the_record() {
    let mut record = Record::default();
    assert!(internet(&record, false));
    assert!(!internet(&record, true));
    record.grants.insert(Permission::Network, Setting::Always);
    assert!(internet(&record, true));
    record.grants.insert(Permission::Network, Setting::Never);
    assert!(!internet(&record, false));
    record.grants.insert(Permission::Files(Folder::Pictures), Setting::Always);
    record.grants.insert(Permission::Files(Folder::Music), Setting::Never);
    assert_eq!(folders(&record), [Folder::Pictures]);
}
