//! A throwaway computer for the tests: a pacman root in a temporary folder,
//! stand-ins for the programs that would touch the real one (btrfs, mount,
//! GRUB, systemd), an "Arch" repository, a feed on a local web server and keys
//! made for the run. Run under `unshare -rm`, which pacman needs.
//!
//! <dir>/pool/@        the root; other "subvolumes" appear beside it
//! <dir>/boot          the boot partition, shared by all of them

#![allow(dead_code)]

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

pub const CLIENT: &str = env!("CARGO_BIN_EXE_rekindle");
pub const HELPER: &str = env!("CARGO_BIN_EXE_rekindle-root");
pub const RELEASE: &str = env!("CARGO_BIN_EXE_rekindle-release");

pub fn write(path: impl AsRef<Path>, text: impl AsRef<[u8]>) {
    let path = path.as_ref();
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

pub fn read(path: impl AsRef<Path>) -> String {
    std::fs::read_to_string(path).unwrap_or_default()
}

pub fn ok(c: &mut Command) -> String {
    let out = c.output().unwrap();
    assert!(out.status.success(), "{c:?}\n{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
    String::from_utf8_lossy(&out.stdout).into_owned()
}

const STUB: &str = r#"#!/bin/sh
D=@DIR@
name=${0##*/}
# A power cut: the program that called the Nth stand-in dies there.
die() {
    [ -f $D/die-at ] || return 0
    [ "$(cat $D/die-when)" = "$1" ] || return 0
    n=$(($(cat $D/count) + 1))
    echo $n >$D/count
    [ $n = "$(cat $D/die-at)" ] || return 0
    echo "$name $args" >$D/died
    kill -9 $PPID
    exit 1
}
args="$*"
echo "$name $*" >>$D/calls
# A shutdown's signal, while this program runs.
[ -f $D/term ] && case "$name $*" in *"$(cat $D/term)"*) kill -TERM $PPID; sleep 0.3 ;; esac
boot_images() {
    for m in $REKINDLE_ROOT/usr/lib/modules/*/; do
        [ -f $m/vmlinuz ] || continue
        base=$(cat $m/pkgbase)
        cp $m/vmlinuz $D/boot/vmlinuz-$base && cp $m/initramfs $D/boot/initramfs-$base.img
    done
    true
}
# A driver build as dkms does it: what make says goes into its own log, never
# to whoever asked, and moves aside when the build is done.
slow_build() { # dkms-tree driver version kernel
    at=$1/$2/$3
    mkdir -p $at/build $at/$4/x86_64/log
    log=$at/build/make.log
    echo "DKMS make.log for $2/$3 for kernel $4 (x86_64)" >$log
    i=0
    while [ $i -lt 10 ]; do
        i=$((i + 1))
        for n in 1 2 3 4 5 6 7 8 9 10; do echo " [ $2 ]  CC           file$i-$n.c" >>$log; done
        sleep 0.4
    done
    mv $log $at/$4/x86_64/log/make.log
}
die before
case $name in
pacman)
    case "$*" in *"--root"*" -Su"* | *"--root"*" -U "*) echo "$REKINDLE_RUN $*" >>$D/inside ;; esac
    /usr/bin/pacman "$@"
    r=$?
    # What Arch's mkinitcpio hook does after a kernel is installed.
    case " $* " in
    *--print* | *" -Suw "*) ;;
    *" -Su "* | *" -U "*)
        [ $r = 0 ] && boot_images
        # What the dkms and mkinitcpio hooks say, and the drivers they leave.
        case " $* " in *" -Su "*)
            cat $D/hook-says 2>/dev/null
            [ -f $D/boot-build ] && slow_build $REKINDLE_ROOT/var/lib/dkms nvidia 550 6.2
            [ -f $D/dkms-after ] && cp $D/dkms-after $D/dkms ;;
        esac
        # forge-groups' and rekindle's hooks run inside the transaction.
        case " $* " in *" -Su "*) [ -f $D/hook ] && @HELPER@ kernel-default >>$D/hook-said 2>&1 ;; esac ;;
    *" -Rs --noconfirm "*)
        # What Arch's mkinitcpio hook does when a kernel is removed.
        for f in $D/boot/vmlinuz-*; do
            base=${f##*/vmlinuz-}
            cat $REKINDLE_ROOT/usr/lib/modules/*/pkgbase | grep -qx $base || rm -f $f $D/boot/initramfs-$base.img
        done ;;
    esac
    die after
    exit $r ;;
uname) cat $D/uname ;;
findmnt)
    case "$2 $3" in
    "FSTYPE /") cat $D/fstype ;;
    "SOURCE /") echo /dev/vda2 ;;
    "FSROOT /") echo /$(cat $D/rootsub) ;;
    "FSROOT /home") [ -f $D/nohome ] && exit 1; echo /@home ;;
    "UUID /boot") echo B007-0001 ;;
    "UUID /") echo 0f0f-root ;;
    esac ;;
lsblk) echo part ;;
mount) rmdir "$5" && ln -s $D/pool "$5" ;;
umount) rm -f "$2" && mkdir "$2" ;;
btrfs)
    case "$2" in
    snapshot) mkdir "$4" && cp -a "$3/." "$4/" ;;
    delete) rm -rf "$4" ;;
    esac ;;
grub-editenv)
    [ -f $D/grub-fail ] && exit 1
    case $2 in
    create) : >"$1" ;;
    set) grep -v "^${3%%=*}=" "$1" >"$1.n"; echo "$3" >>"$1.n"; mv "$1.n" "$1" ;;
    unset) grep -v "^$3=" "$1" >"$1.n"; mv "$1.n" "$1" ;;
    esac ;;
systemctl)
    if [ "$1" = list-jobs ]; then cat $D/jobs 2>/dev/null; fi
    echo "$*" >>$D/systemctl ;;
loginctl)
    if [ "$1" = list-sessions ]; then [ -f $D/session ] && echo "1 1000 me"
    elif [ -f $D/loggedout ]; then echo State=closing
    else
        printf 'Class=user\nType=wayland\nState=active\nTimestampMonotonic=0\n'
        [ -f $D/away ] && echo IdleHint=yes
    fi ;;
mkinitcpio) [ ! -f $D/mkinitcpio-fail ] || exit 1 ;;
grub-mkconfig)
    [ ! -f $D/mkconfig-fail ] || exit 1
    if [ -f $D/mkconfig-says ]; then cp $D/mkconfig-says "$2"; exit 0; fi
    top=$(sed -n 's,^GRUB_TOP_LEVEL="/boot/\(.*\)",\1,p' $REKINDLE_ROOT/etc/default/grub)
    {
        for k in $top $(ls $D/boot | grep ^vmlinuz- | sort -r); do echo "linux /$k root=x"; done | awk '!seen[$0]++'
        echo 'source $prefix/custom.cfg'
    } >"$2" ;;
systemd-inhibit) cat $D/inhibitors 2>/dev/null || echo "[]" ;;
hearthctl) [ -f $D/locked ] && echo "workspaces: *1T(0)   [locked]" || echo "workspaces: *1T(0)" ;;
dkms)
    case "$*" in
    status) cat $D/dkms 2>/dev/null ;;
    *build*)
        [ -d "$SYSSRC" ] && [ "$SYSOUT" = "$SYSSRC" ] || exit 2
        prev=; tree=; module=
        for a in "$@"; do
            [ "$prev" = --sourcetree ] && tree=$a
            [ "$prev" = build ] && module=$a
            prev=$a
        done
        source=$tree/${module%/*}-${module#*/}
        if [ -f $D/dkms-slow ]; then
            prev=; kernel=; out=
            for a in "$@"; do
                [ "$prev" = --dkmstree ] && out=$a
                [ "$prev" = -k ] && kernel=$a
                prev=$a
            done
            slow_build $out ${module%/*} ${module#*/} $kernel
        fi
        cat $source/dkms.conf $source/patches/* >>$D/dkms-saw 2>/dev/null
        if [ -f $D/dkms-fail ]; then
            [ -s $D/dkms-fail ] || exit 1
            for k in $(cat $D/dkms-fail); do case "$*" in *$k) exit 1 ;; esac; done
        fi ;;
    esac ;;
busctl) cat $D/metered 2>/dev/null || echo "u 2" ;;
notify-send) echo "$*" >>$D/notified ;;
pkexec) [ -f $D/dismiss ] && exit 126; echo $$ >$D/helper.pid; REKINDLE_ROOT=$REKINDLE_ROOT exec @HELPER@ "$@" ;;
esac
die after
exit 0
"#;

/// A request the feed got.
pub type Log = Arc<Mutex<Vec<String>>>;

pub struct Feed {
    pub url: String,
    pub log: Log,
    /// Cut the connection after this many bytes of the next large answer.
    pub cut: Arc<AtomicU64>,
    /// How long a package takes to be answered, in milliseconds, and the most
    /// packages that were on their way at the same time.
    pub slow: Arc<AtomicU64>,
    pub most: Arc<AtomicU64>,
}

fn serve(dir: PathBuf) -> Feed {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}/releases/download", listener.local_addr().unwrap());
    let log: Log = Arc::default();
    let cut = Arc::new(AtomicU64::new(u64::MAX));
    let (slow, most, now) = (Arc::new(AtomicU64::new(0)), Arc::new(AtomicU64::new(0)), Arc::new(AtomicU64::new(0)));
    let (l, c, wait, top) = (log.clone(), cut.clone(), slow.clone(), most.clone());
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let (dir, l, c, wait, top, now) = (dir.clone(), l.clone(), c.clone(), wait.clone(), top.clone(), now.clone());
            std::thread::spawn(move || {
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut first = String::new();
            reader.read_line(&mut first).unwrap_or(0);
            let mut from = 0usize;
            loop {
                let mut line = String::new();
                if reader.read_line(&mut line).unwrap_or(0) == 0 || line.trim().is_empty() {
                    break;
                }
                let lower = line.to_ascii_lowercase();
                if let Some(v) = lower.strip_prefix("range: bytes=") {
                    from = v.trim().trim_end_matches('-').parse().unwrap_or(0);
                }
            }
            let path = first.split(' ').nth(1).unwrap_or("").trim_start_matches("/releases/download/").to_string();
            l.lock().unwrap().push(if from > 0 { format!("{path} from {from}") } else { path.clone() });
            let package = path.contains(".pkg.");
            if package {
                top.fetch_max(now.fetch_add(1, Ordering::SeqCst) + 1, Ordering::SeqCst);
                std::thread::sleep(std::time::Duration::from_millis(wait.load(Ordering::SeqCst)));
                now.fetch_sub(1, Ordering::SeqCst);
            }
            let mut stream = stream;
            let Ok(data) = std::fs::read(dir.join(&path)) else {
                let _ = stream.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                return;
            };
            let rest = &data[from.min(data.len())..];
            let status = if from > 0 { "206 Partial Content" } else { "200 OK" };
            let range = if from > 0 {
                format!("Content-Range: bytes {from}-{}/{}\r\n", data.len() - 1, data.len())
            } else {
                String::new()
            };
            let head = format!("HTTP/1.1 {status}\r\n{range}Content-Length: {}\r\nConnection: close\r\n\r\n", rest.len());
            let limit = if rest.len() > 4096 { c.swap(u64::MAX, Ordering::SeqCst) as usize } else { usize::MAX };
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&rest[..rest.len().min(limit)]);
            });
        }
    });
    Feed { url, log, cut, slow, most }
}

/// A package file: (path, contents) and extra .PKGINFO lines.
pub fn package(into: &Path, name: &str, version: &str, files: &[(&str, &[u8])], extra: &[&str]) -> PathBuf {
    let work = into.join(format!(".{name}-{version}"));
    let _ = std::fs::remove_dir_all(&work);
    let size: usize = files.iter().map(|f| f.1.len()).sum();
    let mut info = format!("pkgname = {name}\npkgbase = {name}\npkgver = {version}\npkgdesc = test\nbuilddate = 1\nsize = {size}\narch = any\n");
    for l in extra {
        info.push_str(l);
        info.push('\n');
    }
    write(work.join(".PKGINFO"), info);
    let mut tops = std::collections::BTreeSet::new();
    for (path, data) in files {
        write(work.join(path), data);
        tops.insert(path.split('/').next().unwrap());
    }
    let out = into.join(format!("{name}-{version}-any.pkg.tar.zst"));
    std::fs::create_dir_all(into).unwrap();
    ok(Command::new("bsdtar").arg("--zstd").arg("-cf").arg(&out).arg("-C").arg(&work).arg(".PKGINFO").args(tops));
    std::fs::remove_dir_all(&work).unwrap();
    out
}

pub fn kernel(into: &Path, version: &str, broken: bool) -> PathBuf {
    kernel_called(into, "linux", version.split('-').next().unwrap(), version, broken)
}

/// `release` is the folder in usr/lib/modules.
pub fn kernel_called(into: &Path, name: &str, release: &str, version: &str, broken: bool) -> PathBuf {
    let file = |f: &str| format!("usr/lib/modules/{release}/{f}");
    let image = format!("kernel {version}");
    let initramfs: &[u8] = if broken { b"" } else { image.as_bytes() };
    package(
        into,
        name,
        version,
        &[
            (&file("pkgbase"), format!("{name}\n").as_bytes()),
            (&file("vmlinuz"), image.as_bytes()),
            (&file("initramfs"), initramfs),
        ],
        &[],
    )
}

/// What an app's file holds, big enough to be cut in half.
pub fn body(name: &str, version: &str) -> Vec<u8> {
    // Not compressible, so the package is as large as its content.
    let mut x = name.len() as u64 * 7919 + version.len() as u64 + version.bytes().map(u64::from).sum::<u64>();
    let mut out = format!("{name} {version}\n").into_bytes();
    out.extend((0..20_000).map(|_| {
        x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (x >> 33) as u8
    }));
    out
}

pub fn app(into: &Path, name: &str, version: &str, extra: &[&str]) -> PathBuf {
    let path = format!("usr/bin/forge-{name}");
    package(into, name, version, &[(&path, &body(name, version))], extra)
}

pub struct Computer {
    pub dir: PathBuf,
    pub feed: Feed,
    pub key: PathBuf,
    pub public: PathBuf,
    serial: std::cell::Cell<u64>,
    arch_time: std::cell::Cell<u64>,
}

impl Computer {
    pub fn root(&self) -> PathBuf {
        self.dir.join("pool/@")
    }

    pub fn new(name: &str) -> Computer {
        assert_eq!(unsafe { libc::geteuid() }, 0, "run the tests under `unshare -rm`");
        let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(format!("{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("feed/feed")).unwrap();
        let root = dir.join("pool/@");
        for d in ["var/lib/pacman", "var/log", "boot-dir", "etc/pacman.d/gnupg", "usr/bin", "proc", "run", "usr/share/rekindle/keys", "var/cache/pacman/pkg"] {
            std::fs::create_dir_all(root.join(d)).unwrap();
        }
        std::fs::remove_dir(root.join("boot-dir")).unwrap();
        std::fs::create_dir_all(dir.join("boot/grub")).unwrap();
        std::os::unix::fs::symlink("../../boot", root.join("boot")).unwrap();
        write(dir.join("boot/grub/grub.cfg"), "menu\n");

        let stub = STUB.replace("@DIR@", dir.to_str().unwrap()).replace("@HELPER@", HELPER);
        write(dir.join("stub"), stub);
        ok(Command::new("chmod").arg("+x").arg(dir.join("stub")));
        for n in ["pacman", "uname", "findmnt", "lsblk", "mount", "umount", "btrfs", "snapper", "grub-editenv", "plymouth", "systemctl", "loginctl", "dkms", "busctl", "notify-send", "pkexec", "systemd-inhibit", "hearthctl", "mkinitcpio", "grub-mkconfig"] {
            std::os::unix::fs::symlink(dir.join("stub"), root.join("usr/bin").join(n)).unwrap();
        }
        write(dir.join("uname"), "6.1\n");
        write(dir.join("fstype"), "btrfs\n");
        write(dir.join("rootsub"), "@\n");
        write(root.join("proc/uptime"), "1000.0 1.0\n");
        write(root.join("proc/cmdline"), "BOOT_IMAGE=/vmlinuz-linux root=UUID=0f0f-root rw rootflags=subvol=@ quiet\n");
        write(root.join("etc/pacman.conf"), format!(
            "[options]\nArchitecture = auto\nSigLevel = Never\nLocalFileSigLevel = Never\nIgnorePkg = heldpkg\n\n[core]\nServer = file://{}/arch\n",
            dir.display()
        ));

        let (key, public) = (dir.join("secret.key"), dir.join("public.pub"));
        ok(Command::new(RELEASE).env("REKINDLE_KEY_PASSWORD", "").arg("keygen").arg(&key).arg(&public));
        std::fs::copy(&public, root.join("usr/share/rekindle/keys/forge.pub")).unwrap();
        let feed = serve(dir.join("feed"));
        write(root.join("usr/share/rekindle/feed"), &feed.url);
        write(root.join("usr/share/rekindle/version"), "2.0\n");
        Computer { dir, feed, key, public, serial: 100.into(), arch_time: 1_700_000_000.into() }
    }

    /// Puts packages into "Arch", replacing its database.
    pub fn arch(&self, packages: &[PathBuf]) {
        let repo = self.dir.join("arch");
        std::fs::create_dir_all(&repo).unwrap();
        for p in packages {
            let to = repo.join(p.file_name().unwrap());
            std::fs::copy(p, &to).unwrap();
            ok(Command::new("repo-add").arg("--quiet").arg(repo.join("core.db.tar.gz")).arg(&to));
        }
        // pacman takes a database only if its date is newer.
        let t = self.arch_time.get() + 100;
        self.arch_time.set(t);
        ok(Command::new("touch").arg("-d").arg(format!("@{t}")).arg(repo.join("core.db")));
    }

    /// Installs package files as the computer's starting point.
    pub fn install(&self, packages: &[PathBuf]) {
        let root = self.root();
        ok(Command::new("/usr/bin/pacman")
            .args(["--disable-sandbox", "--noconfirm", "--root"])
            .arg(&root)
            .arg("--dbpath").arg(root.join("var/lib/pacman"))
            .arg("--config").arg(root.join("etc/pacman.conf"))
            .arg("--logfile").arg(root.join("var/log/pacman.log"))
            .arg("--cachedir").arg(root.join("var/cache/pacman/pkg"))
            .arg("-U").args(packages));
        for e in std::fs::read_dir(root.join("usr/lib/modules")).into_iter().flatten().flatten() {
            for (from, to) in [("vmlinuz", "vmlinuz-linux"), ("initramfs", "initramfs-linux.img")] {
                let _ = std::fs::copy(e.path().join(from), self.dir.join("boot").join(to));
            }
        }
    }

    /// "name version" of everything installed.
    pub fn remove(&self, name: &str) {
        let root = self.root();
        ok(Command::new("/usr/bin/pacman")
            .args(["--disable-sandbox", "--noconfirm", "-R", "--root"])
            .arg(&root)
            .arg("--dbpath").arg(root.join("var/lib/pacman"))
            .arg("--config").arg(root.join("etc/pacman.conf"))
            .arg(name));
    }

    pub fn installed(&self) -> String {
        let root = self.root();
        ok(Command::new("/usr/bin/pacman").arg("--root").arg(&root).arg("--dbpath").arg(root.join("var/lib/pacman")).arg("-Q"))
    }

    pub fn next_serial(&self) -> u64 {
        self.serial.set(self.serial.get() + 1);
        self.serial.get()
    }

    pub fn tool(&self, args: &[&str]) -> Output {
        Command::new(RELEASE).env("REKINDLE_KEY_PASSWORD", "").args(args).output().unwrap()
    }

    pub fn sign(&self, file: &Path) {
        ok(Command::new(RELEASE).env("REKINDLE_KEY_PASSWORD", "").arg("sign").arg(&self.key).arg(file));
    }

    /// Publishes a release: `new` packages are built for it, `keep` names stay
    /// as the release before had them. `live` are the applications.
    pub fn publish(&self, version: &str, new: &[PathBuf], keep: &[&str], previous: Option<&str>) -> PathBuf {
        self.publish_sources(version, new, keep, previous, &format!("hash-{version}"))
    }

    /// The same, with the hash of the sources the new packages are built from.
    pub fn publish_sources(&self, version: &str, new: &[PathBuf], keep: &[&str], previous: Option<&str>, hash: &str) -> PathBuf {
        let tag = format!("v{version}");
        let dir = self.dir.join("feed").join(&tag);
        std::fs::create_dir_all(&dir).unwrap();
        if let Some(p) = previous {
            std::fs::copy(self.dir.join(format!("feed/v{p}/forge-os.db")), dir.join("forge-os.db.tar.gz")).unwrap();
        }
        let mut built = String::new();
        let mut files = Vec::new();
        for p in new {
            let to = dir.join(p.file_name().unwrap());
            std::fs::copy(p, &to).unwrap();
            let name = to.file_name().unwrap().to_str().unwrap().rsplitn(4, '-').nth(3).unwrap().to_string();
            built.push_str(&format!("{name} {hash}\n"));
            files.push(to);
        }
        ok(Command::new("repo-add").arg("--quiet").arg(dir.join("forge-os.db.tar.gz")).args(&files));
        std::fs::remove_file(dir.join("forge-os.db")).unwrap();
        std::fs::copy(dir.join("forge-os.db.tar.gz"), dir.join("forge-os.db")).unwrap();
        std::fs::remove_file(dir.join("forge-os.db.tar.gz")).unwrap();
        write(self.dir.join("built"), built);
        write(self.dir.join("keep"), keep.iter().map(|n| format!("{n} old\n")).collect::<String>());
        write(self.dir.join("notes"), "Better: Things are better.\n");
        let previous = previous.map_or("-".into(), |p| self.dir.join(format!("feed/v{p}/release.json")).display().to_string());
        let out = self.tool(&[
            "manifest", dir.to_str().unwrap(),
            &format!("version={version}"), "min-from=2.0", &format!("tag={tag}"),
            &format!("notes={}", self.dir.join("notes").display()),
            "optional=smithy", "live=etch cinder newapp rekindle",
            &format!("previous={previous}"),
            &format!("built={}", self.dir.join("built").display()),
            &format!("keep={}", self.dir.join("keep").display()),
        ]);
        assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
        self.sign(&dir.join("release.json"));
        self.point(version, self.next_serial(), 30, "", "");
        dir
    }

    /// A channel list naming a description the release tool itself would not
    /// write: the right key in the wrong hands.
    pub fn point_at_anything(&self, version: &str) {
        let channel = self.dir.join("feed/feed/channel-stable.json");
        let mut list: serde_json::Value = serde_json::from_str(&read(&channel)).unwrap();
        let release = std::fs::File::open(self.dir.join(format!("feed/v{version}/release.json"))).unwrap();
        list["release_sha256"] = rekindle::feed::sha256_of(release.take(u64::MAX)).unwrap().into();
        list["serial"] = self.next_serial().into();
        write(&channel, serde_json::to_vec_pretty(&list).unwrap());
        self.sign(&channel);
    }

    /// Writes and signs the channel file naming `version`.
    pub fn point(&self, version: &str, serial: u64, days: u64, bad: &str, urgent: &str) {
        let tag = format!("v{version}");
        let feed = self.dir.join("feed/feed");
        write(self.dir.join("bad"), bad);
        let out = self.tool(&[
            "channel", feed.to_str().unwrap(), "stable", &serial.to_string(), &days.to_string(), &tag,
            self.dir.join(format!("feed/{tag}/release.json")).to_str().unwrap(),
            self.dir.join("bad").to_str().unwrap(), urgent,
        ]);
        assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
        self.sign(&feed.join("channel-stable.json"));
    }

    fn env(&self, c: &mut Command) {
        let home = self.dir.join("home");
        c.env_clear()
            .env("PATH", "/usr/bin")
            .env("LC_ALL", "C.UTF-8")
            .env("HOME", &home)
            .env("XDG_CACHE_HOME", home.join("cache"))
            .env("XDG_CONFIG_HOME", home.join("config"))
            .env("XDG_STATE_HOME", home.join("state"))
            .env("REKINDLE_ROOT", self.root())
            .env("REKINDLE_GOOD", "0")
            .env("REKINDLE_POLL", "1")
            .env("REKINDLE_WAIT", "2")
            .env("REKINDLE_COUNTDOWN", "1")
            .env("XDG_SESSION_ID", "1");
    }

    /// `rekindle --json ...`: whether it worked, and the status it printed.
    pub fn client(&self, args: &[&str]) -> (bool, serde_json::Value) {
        let mut c = Command::new(CLIENT);
        self.env(&mut c);
        let out = c.arg("--json").args(args).output().unwrap();
        let text = String::from_utf8_lossy(&out.stdout).into_owned();
        let status = serde_json::from_str(text.lines().last().unwrap_or("{}"))
            .unwrap_or_else(|e| panic!("{e}: {text}{}", String::from_utf8_lossy(&out.stderr)));
        (out.status.success(), status)
    }

    pub fn home(&self) -> PathBuf {
        self.dir.join("home")
    }

    /// The same, `days` from now by the clock of the weekly rhythm.
    pub fn client_later(&self, days: u64, args: &[&str]) -> serde_json::Value {
        let mut c = Command::new(CLIENT);
        self.env(&mut c);
        c.env("REKINDLE_LATER", (days * 86400).to_string());
        let out = c.arg("--json").args(args).output().unwrap();
        assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stdout));
        serde_json::from_slice(out.stdout.split(|b| *b == b'\n').rfind(|l| !l.is_empty()).unwrap()).unwrap()
    }

    /// `rekindle ...` left running; `countdown` in seconds.
    pub fn spawn(&self, args: &[&str], countdown: u64) -> std::process::Child {
        let mut c = Command::new(CLIENT);
        self.env(&mut c);
        c.env("REKINDLE_COUNTDOWN", countdown.to_string())
            .args(args)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::piped())
            .spawn()
            .unwrap()
    }

    pub fn state(&self, args: &[&str]) -> String {
        self.client(args).1["state"].as_str().unwrap().to_string()
    }

    pub fn helper(&self, args: &[&str], input: &[u8]) -> Output {
        let mut c = Command::new(HELPER);
        self.env(&mut c);
        c.args(args)
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped());
        let mut child = c.spawn().unwrap();
        let _ = child.stdin.take().unwrap().write_all(input);
        child.wait_with_output().unwrap()
    }

    /// A hook's `Exec` line as pacman would run it, with `env` added.
    pub fn hook_exec(&self, line: &str, env: &[(&str, &str)]) -> Output {
        let line = line.replace("/usr/lib/rekindle/rekindle-root", HELPER);
        let mut words = line.split_whitespace();
        let mut c = Command::new(words.next().unwrap());
        self.env(&mut c);
        c.args(words).envs(env.iter().copied()).output().unwrap()
    }

    pub fn root_state(&self) -> serde_json::Value {
        serde_json::from_str(&read(self.root().join("var/lib/rekindle/state.json"))).unwrap_or_default()
    }

    pub fn grubenv(&self) -> String {
        read(self.dir.join("boot/grub/grubenv"))
    }

    pub fn boot_file(&self, name: &str) -> String {
        read(self.dir.join("boot").join(name))
    }
}

pub fn text(out: &Output) -> String {
    format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr))
}

pub fn bytes(path: impl AsRef<Path>) -> Vec<u8> {
    let mut v = Vec::new();
    std::fs::File::open(path).unwrap().read_to_end(&mut v).unwrap();
    v
}

/// A real program file that loads `soname`, to put into a package.
pub fn loads(into: &Path, soname: &str) -> Vec<u8> {
    let work = into.join(format!(".cc-{soname}"));
    write(work.join("empty.c"), "");
    let lib = work.join(soname);
    let program = work.join("program");
    ok(Command::new("/usr/bin/cc").args(["-shared", "-nostdlib"]).arg(format!("-Wl,-soname,{soname}")).arg("-o").arg(&lib).arg(work.join("empty.c")));
    ok(Command::new("/usr/bin/cc").args(["-shared", "-nostdlib", "-Wl,--no-as-needed"]).arg("-o").arg(&program).arg(work.join("empty.c")).arg(&lib));
    let data = bytes(&program);
    std::fs::remove_dir_all(&work).unwrap();
    data
}

/// gpg as the scripts call it, with the password a person would type, and
/// homes short enough for gpg's sockets.
pub struct Gpg {
    pub dir: PathBuf,
}

impl Gpg {
    pub fn new(name: &str) -> Gpg {
        let dir = PathBuf::from(format!("/tmp/fk-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        write(dir.join("bin/gpg"), "#!/bin/sh\nexec /usr/bin/gpg --batch --pinentry-mode loopback --passphrase test \"$@\"\n");
        ok(Command::new("chmod").arg("+x").arg(dir.join("bin/gpg")));
        Gpg { dir }
    }

    pub fn path(&self) -> String {
        format!("{}:{}", self.dir.join("bin").display(), std::env::var("PATH").unwrap())
    }

    /// The private half, as utils/make-package-key.sh leaves it.
    pub fn home(&self) -> PathBuf {
        self.dir.join("home")
    }

    /// A repository with the script that makes the key, run.
    pub fn make_key(&self, repo: &Path) {
        let utils = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../utils");
        write(repo.join("utils/make-package-key.sh"), read(utils.join("make-package-key.sh")));
        std::fs::create_dir_all(repo.join("packages/forge-keyring")).unwrap();
        ok(Command::new("bash")
            .arg(repo.join("utils/make-package-key.sh"))
            .env("PATH", self.path())
            .env("FORGE_PACKAGE_KEY_HOME", self.home()));
    }
}

impl Drop for Gpg {
    fn drop(&mut self) {
        let _ = Command::new("gpgconf").arg("--homedir").arg(self.home()).args(["--kill", "all"]).status();
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}
