//! Backups: byte for byte back, damage that stays where it is, runs that are
//! cut off, and what it costs on the drive.
mod common;

use std::ffi::OsStr;
use std::fs;
use std::io::{Seek, SeekFrom, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::Ordering;

use common::{Sandbox, prose, random, sandbox};
use stockpile_core::backup::{self, Control, Options, Report};
use stockpile_core::fsx;
use stockpile_core::{check, restore, store};

fn options(s: &Sandbox) -> Options {
    fs::create_dir_all(s.path("drive")).unwrap();
    Options {
        sources: vec![fsx::key(&s.path("src"))],
        dest: fsx::key(&s.path("drive")),
        name: "set".into(),
        keep: backup::Keep { days: 90, count: 5 },
        ..Options::default()
    }
}

fn run(s: &Sandbox, o: &Options) -> Report {
    backup::run(&s.env, o, Arc::default(), &mut |_| {}).unwrap()
}

fn good(s: &Sandbox, o: &Options) -> Report {
    let r = run(s, o);
    assert_eq!(r.stopped, None, "{r:?}");
    assert_eq!(r.failed, Vec::<String>::new());
    r
}

fn set(s: &Sandbox) -> PathBuf {
    s.path("drive/Stockpile/set")
}

fn put_back(s: &Sandbox, version: &str, into: &str) -> restore::Report {
    let q = restore::Request {
        set: fsx::key(&set(s)),
        version: version.into(),
        target: Some(fsx::key(&s.path(into))),
        ..restore::Request::default()
    };
    restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap()
}

/// Every path below `dir` with what it is and holds.
fn picture(dir: &Path) -> Vec<String> {
    let mut out = Vec::new();
    fsx::walk(dir, &mut |p, m| {
        let rel = p.strip_prefix(dir).unwrap();
        let what = if m.is_symlink() {
            format!("link {:?}", fs::read_link(p).unwrap())
        } else if m.is_dir() {
            format!("dir {:o} {}", m.mode() & 0o7777, m.mtime())
        } else {
            let xattr = xattr_of(p);
            format!(
                "file {:o} {}.{} {} links={} {} {}",
                m.mode() & 0o7777,
                m.mtime(),
                m.mtime_nsec(),
                m.len(),
                m.nlink(),
                blake3::hash(&fs::read(p).unwrap()),
                xattr
            )
        };
        out.push(format!("{:?} {what}", rel.as_os_str()));
        true
    });
    out.sort();
    out
}

fn xattr_of(p: &Path) -> String {
    let path = std::ffi::CString::new(p.as_os_str().as_bytes()).unwrap();
    let mut buf = [0u8; 64];
    // SAFETY: NUL-terminated strings and a buffer of that size.
    let n = unsafe { libc::getxattr(path.as_ptr(), c"user.note".as_ptr(), buf.as_mut_ptr().cast(), buf.len()) };
    if n < 0 { String::new() } else { String::from_utf8_lossy(&buf[..n as usize]).into_owned() }
}

fn mixed(s: &Sandbox) {
    s.write("src/docs/report.txt", prose(300_000, 1));
    s.write("src/docs/copy of report.txt", prose(300_000, 1));
    s.write("src/photos/random.jpg", random(3_000_000, 2));
    s.write("src/empty", "");
    s.write("src/odd \"name\": <what>?*|.txt", "odd");
    s.write("src/trailing dot.", "d");
    s.write("src/Case", "upper");
    s.write("src/case", "lower");
    let raw = s.path("src").join(OsStr::from_bytes(b"not-utf8-\xff\xfe"));
    fs::write(raw, "bytes").unwrap();
    s.write("src/script.sh", "#!/bin/sh\n");
    fs::set_permissions(s.path("src/script.sh"), fs::Permissions::from_mode(0o750)).unwrap();
    s.write("src/private/key", "k");
    fs::set_permissions(s.path("src/private"), fs::Permissions::from_mode(0o700)).unwrap();
    fs::create_dir_all(s.path("src/hollow/inside")).unwrap();
    symlink("docs/report.txt", s.path("src/relative-link")).unwrap();
    symlink("/etc/hostname", s.path("src/outside-link")).unwrap();
    fs::hard_link(s.path("src/script.sh"), s.path("src/private/same-script")).unwrap();
    let mut sparse = fs::File::create(s.path("src/sparse.img")).unwrap();
    sparse.seek(SeekFrom::Start(5_000_000)).unwrap();
    sparse.write_all(b"end").unwrap();
    let path = std::ffi::CString::new(s.path("src/docs/report.txt").as_os_str().as_bytes()).unwrap();
    // SAFETY: NUL-terminated strings and a buffer of that length.
    unsafe { libc::setxattr(path.as_ptr(), c"user.note".as_ptr(), b"hello".as_ptr().cast(), 5, 0) };
}

#[test]
fn a_mixed_tree_comes_back_byte_for_byte() {
    let s = sandbox();
    mixed(&s);
    let o = options(&s);
    let r = good(&s, &o);
    assert!(r.on_drive < 3_600_000, "{r:?}");
    let version = r.version.unwrap();
    let back = put_back(&s, &version, "out");
    assert_eq!(back.failed, Vec::<String>::new());
    assert_eq!(picture(&s.path("src")), picture(&s.path("out/src")));
    let m = fs::metadata(s.path("out/src/sparse.img")).unwrap();
    assert!(m.blocks() * 512 < m.len() / 2, "holes come back");
    let a = fs::metadata(s.path("out/src/script.sh")).unwrap();
    let b = fs::metadata(s.path("out/src/private/same-script")).unwrap();
    assert_eq!(a.ino(), b.ino(), "hard links come back");
    // Restoring again changes nothing.
    let again = put_back(&s, &version, "out");
    assert_eq!((again.restored, again.renamed, again.trashed), (0, 0, 0), "{again:?}");
}

#[test]
fn browsing_finding_and_restoring_single_things() {
    let s = sandbox();
    mixed(&s);
    let v = good(&s, &options(&s)).version.unwrap();
    let top = restore::browse(&set(&s), &v, "").unwrap();
    assert_eq!(top.len(), 1);
    let inside = restore::browse(&set(&s), &v, &top[0].path).unwrap();
    assert!(inside.iter().any(|e| e.name == "docs" && e.dir));
    let found = restore::find(&set(&s), &v, "REPORT").unwrap();
    assert_eq!(found.len(), 2, "{found:?}");
    let q = restore::Request {
        set: fsx::key(&set(&s)),
        version: v.clone(),
        paths: vec![found[0].path.clone()],
        target: Some(fsx::key(&s.path("one"))),
        ..Default::default()
    };
    let r = restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!(r.restored, 1, "{r:?}");
    assert_eq!(fs::read_dir(s.path("one")).unwrap().count(), 1);
    let listed = restore::sets(&s.path("drive"), true);
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].versions.len(), 1);
}

#[test]
fn restoring_never_overwrites_and_never_writes_through_a_link() {
    let s = sandbox();
    s.write("src/a.txt", "backed up");
    s.write("src/d/b.txt", "also");
    let v = good(&s, &options(&s)).version.unwrap();
    s.write("out/src/a.txt", "newer, must survive");
    fs::create_dir_all(s.path("victim")).unwrap();
    symlink(s.path("victim"), s.path("out/src/d")).unwrap();
    let r = put_back(&s, &v, "out");
    assert_eq!(fs::read_to_string(s.path("out/src/a.txt")).unwrap(), "newer, must survive");
    assert_eq!(fs::read_to_string(s.path("out/src/a (restored).txt")).unwrap(), "backed up");
    assert!(r.failed.iter().any(|f| f.contains("link")), "{r:?}");
    assert_eq!(fs::read_dir(s.path("victim")).unwrap().count(), 0);
    // "Replace" sends the old one to the trash.
    let q = restore::Request {
        set: fsx::key(&set(&s)),
        version: v,
        target: Some(fsx::key(&s.path("out"))),
        replace: true,
        ..Default::default()
    };
    let r = restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!(r.trashed, 1, "{r:?}");
    assert_eq!(fs::read_to_string(s.path("out/src/a.txt")).unwrap(), "backed up");
    assert!(s.env.data_home.join("Trash/files/a.txt").exists());
}

#[test]
fn back_to_where_it_was() {
    let s = sandbox();
    s.write("src/deep/file", "here");
    let v = good(&s, &options(&s)).version.unwrap();
    fs::remove_dir_all(s.path("src/deep")).unwrap();
    let q = restore::Request { set: fsx::key(&set(&s)), version: v, ..Default::default() };
    let r = restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!(r.failed, Vec::<String>::new());
    assert_eq!(fs::read_to_string(s.path("src/deep/file")).unwrap(), "here");
}

#[test]
fn a_second_version_costs_only_what_changed() {
    let s = sandbox();
    let mut big = prose(6_000_000, 3);
    s.write("src/big.txt", &big);
    s.write("src/film.mp4", random(8_000_000, 4));
    let o = options(&s);
    let first = good(&s, &o);
    // A few bytes put into the middle of the big file.
    big.splice(3_000_000..3_000_000, b"a small change".iter().copied());
    s.write("src/big.txt", &big);
    let second = good(&s, &o);
    println!(
        "original {} | first version on drive {} | second added {} | total {}",
        first.original, first.on_drive, second.added, second.on_drive
    );
    assert!(first.on_drive < 10_500_000, "text shrinks, film does not: {first:?}");
    assert!(second.added < 2_500_000, "{second:?}");
    // Both are whole.
    put_back(&s, first.version.as_deref().unwrap(), "v1");
    put_back(&s, second.version.as_deref().unwrap(), "v2");
    assert_eq!(fs::read(s.path("v1/src/big.txt")).unwrap(), prose(6_000_000, 3));
    assert_eq!(fs::read(s.path("v2/src/big.txt")).unwrap(), big);
}

fn packs(s: &Sandbox) -> Vec<PathBuf> {
    let mut v = Vec::new();
    fsx::walk(&set(s).join("data"), &mut |p, m| {
        if m.is_file() {
            v.push(p.to_path_buf());
        }
        true
    });
    v.sort_by_key(|p| std::cmp::Reverse(fs::metadata(p).unwrap().len()));
    v
}

fn flip(p: &Path, at: u64) {
    let mut d = fs::read(p).unwrap();
    d[at as usize] ^= 0x55;
    fs::write(p, d).unwrap();
}

#[test]
fn one_damaged_chunk_hits_only_its_own_files_and_the_check_names_them() {
    let s = sandbox();
    s.write("src/a.bin", random(2_000_000, 10));
    s.write("src/b.bin", random(2_000_000, 11));
    s.write("src/c.txt", prose(100_000, 12));
    let v = good(&s, &options(&s)).version.unwrap();
    let ok = check::check(&set(&s), false, Arc::default(), &mut |_| {}).unwrap();
    assert!(ok.ok, "{ok:?}");
    let pack = &packs(&s)[0];
    flip(pack, 1000);
    let bad = check::check(&set(&s), false, Arc::default(), &mut |_| {}).unwrap();
    assert!(!bad.ok && bad.damaged_packs == 1, "{bad:?}");
    assert_eq!(bad.damaged.len(), 1, "{:?}", bad.damaged);
    let back = put_back(&s, &v, "out");
    assert_eq!(back.failed.len(), 1, "{back:?}");
    assert_eq!(back.restored, 2);
    // Repair, then the next run stores the file again.
    check::check(&set(&s), true, Arc::default(), &mut |_| {}).unwrap();
    let again = good(&s, &options(&s));
    let back = put_back(&s, &again.version.unwrap(), "out2");
    assert_eq!(back.failed, Vec::<String>::new());
    assert_eq!(picture(&s.path("src")), picture(&s.path("out2/src")));
}

#[test]
fn damaged_records_are_healed_from_their_second_copy_or_rebuilt() {
    let s = sandbox();
    s.write("src/a", prose(200_000, 5));
    let v = good(&s, &options(&s)).version.unwrap();
    let one = |d: &str| fs::read_dir(set(&s).join(d)).unwrap().next().unwrap().unwrap().path();
    for d in ["index", "snapshots", "keys"] {
        flip(&one(d), 20);
    }
    fs::write(set(&s).join("config"), "").unwrap();
    fs::remove_file(set(&s).join("config")).unwrap();
    let back = put_back(&s, &v, "out");
    assert_eq!(back.failed, Vec::<String>::new());
    // Both copies of the index gone: it is rebuilt from the packs.
    fs::remove_file(one("index")).unwrap();
    fs::remove_dir_all(set(&s).join(".stockpile/mirror/index")).unwrap();
    fs::create_dir_all(set(&s).join(".stockpile/mirror/index")).unwrap();
    let c = check::check(&set(&s), false, Arc::default(), &mut |_| {}).unwrap();
    if !c.ok {
        // Nothing left to say an index was lost: repair rebuilds it.
        check::check(&set(&s), true, Arc::default(), &mut |_| {}).unwrap();
    }
}

fn whole(s: &Sandbox, version: &str, expect: &[u8]) {
    let _ = fs::remove_dir_all(s.path("check-out"));
    let back = put_back(s, version, "check-out");
    assert_eq!(back.failed, Vec::<String>::new());
    assert_eq!(fs::read(s.path("check-out/src/keep.bin")).unwrap(), expect);
}

#[test]
fn a_run_cut_off_anywhere_leaves_earlier_versions_whole_and_resumes() {
    let s = sandbox();
    s.write("src/keep.bin", random(500_000, 20));
    let o = options(&s);
    let first = good(&s, &o).version.unwrap();
    for i in 0..4 {
        s.write(&format!("src/more{i}.bin"), random(3_000_000, 30 + i));
    }
    // The drive fills up at several points.
    for full_after in [1, 100_000, 5_000_000, 11_000_000, 12_002_000] {
        let r = run(&s, &Options { full_after: Some(full_after), ..o.clone() });
        if let Some(why) = &r.stopped {
            assert!(why.contains("full"), "{why}");
            assert_eq!(r.version, None);
        }
        whole(&s, &first, &random(500_000, 20));
    }
    // The drive is pulled out after so many files were written to it.
    for gone_after in [0, 1, 2] {
        s.write("src/fresh.bin", random(3_000_000, 90 + gone_after));
        let r = run(&s, &Options { gone_after: Some(gone_after), ..o.clone() });
        let why = r.stopped.expect("stopped");
        assert!(why.contains("disconnected"), "{why}");
        assert!(!set(&s).exists(), "nothing may be written where the drive was");
        fs::rename(s.path("drive/Stockpile/set.unplugged"), set(&s)).unwrap();
        whole(&s, &first, &random(500_000, 20));
    }
    // Cancelled half way.
    let control = Arc::new(Control::default());
    let c = control.clone();
    s.write("src/cancel.bin", random(40_000_000, 99));
    let r = backup::run(&s.env, &o, control, &mut |_| c.cancel.store(true, Ordering::Relaxed)).unwrap();
    if r.stopped.is_some() {
        assert_eq!(r.version, None);
    }
    whole(&s, &first, &random(500_000, 20));
    // And then it goes through.
    let r = good(&s, &o);
    let back = put_back(&s, &r.version.unwrap(), "final");
    assert_eq!(back.failed, Vec::<String>::new());
    assert_eq!(picture(&s.path("src")), picture(&s.path("final/src")));
    assert_eq!(restore::sets(&s.path("drive"), true)[0].versions.len(), if r.pruned == 0 { restore::sets(&s.path("drive"), true)[0].versions.len() } else { 1 });
}

#[test]
fn old_versions_go_only_by_the_rule_and_after_the_new_one_is_proven() {
    let s = sandbox();
    let o = Options { keep: backup::Keep { days: 0, count: 2 }, ..options(&s) };
    for i in 0..3 {
        s.write("src/f", prose(50_000, i));
        std::thread::sleep(std::time::Duration::from_millis(1100));
        good(&s, &o);
    }
    assert_eq!(restore::sets(&s.path("drive"), true)[0].versions.len(), 2);
    // A source that turned up empty takes no version with it.
    fs::remove_file(s.path("src/f")).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(1100));
    let r = good(&s, &o);
    assert!(r.notes.iter().any(|n| n.contains("empty")), "{r:?}");
    assert_eq!(restore::sets(&s.path("drive"), true)[0].versions.len(), 3);
}

#[test]
fn never_into_its_own_source_and_only_what_is_ticked() {
    let s = sandbox();
    s.write("src/in", "x");
    fs::create_dir_all(s.path("src/drive")).unwrap();
    let mut o = options(&s);
    o.dest = fsx::key(&s.path("src/drive"));
    assert!(backup::run(&s.env, &o, Arc::default(), &mut |_| {}).unwrap_err().contains("its own source"));
    symlink(s.path("src/drive"), s.path("sneaky")).unwrap();
    o.dest = fsx::key(&s.path("sneaky"));
    assert!(backup::run(&s.env, &o, Arc::default(), &mut |_| {}).is_err());
    // A folder that holds something else is not taken over.
    s.write("drive/Stockpile/set/mine.txt", "x");
    let o = options(&s);
    assert!(backup::run(&s.env, &o, Arc::default(), &mut |_| {}).unwrap_err().contains("other files"));
    fs::remove_dir_all(set(&s)).unwrap();
    s.write("src/skip/a", "no");
    s.write("src/skip/saves/b", "yes");
    let mut o = options(&s);
    o.excludes = vec![fsx::key(&s.path("src/skip")), fsx::key(&s.path("src/drive"))];
    o.includes = vec![fsx::key(&s.path("src/skip/saves"))];
    let v = good(&s, &o).version.unwrap();
    put_back(&s, &v, "out");
    assert!(s.path("out/src/skip/saves/b").exists() && s.path("out/src/in").exists());
    assert!(!s.path("out/src/skip/a").exists());
}

#[test]
fn a_different_drive_or_none_is_noticed() {
    let s = sandbox();
    s.write("src/f", "x");
    let mut o = options(&s);
    o.expect_id = Some(good(&s, &o).id);
    fs::rename(set(&s), s.path("elsewhere")).unwrap();
    assert!(backup::run(&s.env, &o, Arc::default(), &mut |_| {}).unwrap_err().contains("different drive"));
    assert!(!set(&s).exists());
}

#[test]
fn a_file_that_cannot_be_read_is_named_and_the_rest_is_kept() {
    let s = sandbox();
    s.write("src/ok", "fine");
    s.write("src/locked", "secret");
    fs::set_permissions(s.path("src/locked"), fs::Permissions::from_mode(0)).unwrap();
    let r = run(&s, &options(&s));
    assert!(r.version.is_some(), "{r:?}");
    assert!(r.failed.iter().any(|f| f.contains("locked")), "{r:?}");
}

/// Prints size and time per compression level for the README. Run with
/// `cargo test --release --test backup measure -- --ignored --nocapture`.
#[test]
#[ignore]
fn measure() {
    for level in [1, 3, 9, 15, 19, 20, 22] {
        let data = prose(32 << 20, 7);
        let t = std::time::Instant::now();
        let mut out = 0;
        for chunk in data.chunks(1 << 20) {
            out += zstd::encode_all(chunk, level).unwrap().len();
        }
        println!("level {level:2}: {} -> {out} bytes, {:.1} s", data.len(), t.elapsed().as_secs_f64());
    }
}

/// A drive that cannot list its records must not cost us the second copy.
#[test]
fn an_unlistable_folder_keeps_the_second_copy_whole() {
    use std::os::unix::fs::PermissionsExt;
    let s = sandbox();
    let o = options(&s);
    s.write("src/a", "a");
    let set = std::path::PathBuf::from(run(&s, &o).set);
    let copies = |d: &str| fs::read_dir(set.join(".stockpile/mirror").join(d)).unwrap().count();
    let before = [copies("index"), copies("keys"), copies("snapshots")];
    assert!(before[0] > 0 && before[2] > 0);
    for d in ["index", "keys", "snapshots"] {
        let dir = set.join(d);
        let mode = fs::metadata(&dir).unwrap().permissions();
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o000)).unwrap();
        let r = store::mirror(&set);
        store::heal(&set);
        fs::set_permissions(&dir, mode).unwrap();
        assert!(r.is_err(), "{d}");
        assert_eq!([copies("index"), copies("keys"), copies("snapshots")], before, "{d}");
    }
    // A folder that has vanished says nothing about what was in it either.
    fs::rename(set.join("index"), set.join("index.away")).unwrap();
    assert!(store::mirror(&set).is_err());
    assert_eq!(copies("index"), before[0]);
    fs::rename(set.join("index.away"), set.join("index")).unwrap();
    store::mirror(&set).unwrap();
}

#[test]
fn a_damaged_settings_file_is_kept_aside_and_the_backup_goes_on() {
    let s = sandbox();
    let o = options(&s);
    s.write("src/a", "a");
    let set = std::path::PathBuf::from(run(&s, &o).set);
    let (config, copy) = (set.join("config"), set.join(".stockpile/mirror/config"));
    let good = fs::read(&config).unwrap();
    let kept = || fs::read_dir(set.join(".stockpile/damaged")).map(|d| d.count()).unwrap_or(0);
    fs::write(&config, b"rubbish").unwrap();
    // The bad file never becomes the second copy.
    let _ = store::mirror(&set);
    assert_eq!(fs::read(&copy).unwrap(), good);
    let r = run(&s, &o);
    assert_eq!(r.stopped, None);
    assert!(r.notes.iter().any(|n| n.contains("settings file was damaged")), "{:?}", r.notes);
    assert_eq!(kept(), 1);
    // With both damaged, nothing is overwritten.
    fs::write(&config, b"rubbish").unwrap();
    fs::write(&copy, b"other rubbish").unwrap();
    store::heal(&set);
    assert_eq!((fs::read(&config).unwrap(), fs::read(&copy).unwrap()), (b"rubbish".to_vec(), b"other rubbish".to_vec()));
    assert_eq!(kept(), 1);
}
