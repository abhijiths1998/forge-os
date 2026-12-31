#!/usr/bin/env bash
# Publishes a version of Forge OS for computers to update to (docs/UPDATES.md):
# builds what changed from the last commit, lists and signs it, shows exactly
# what would go out, asks, and only then uploads with gh.
#
#   utils/release.sh 2.1 --notes notes.txt          a new version
#   utils/release.sh --refresh                      sign the list again (it
#                                                   expires; nothing is built)
#
#   --channel stable|early    which computers get it (stable)
#   --key FILE                the secret key (~/.config/forge-release/forge.key)
#   --min-from VERSION        the oldest that may update straight to it (as before; 2.0)
#   --urgent TEXT             tell computers at once, with this line
#   --bad FILE                "package version why" lines: updates holding one wait
#   --rebuild                 build every package, changed or not
#   --without-library-check   publish although this computer lacks a library that
#                             a package loads
#   --dry-run                 do everything but upload; gh is never called
#   --previous DIR            the release before this one is in DIR, not on GitHub
#   --public FILE             the public key, if not the committed one
#   --gpg-home DIR            the key packages are signed with
#                             (~/.config/forge-release/gnupg, made once by
#                             utils/make-package-key.sh)
#   --keyring DIR             its public half, if not packages/forge-keyring
#   --build-only DIR          what GitHub runs (utils/publish/ci-build.sh): build
#                             and list into DIR, sign and upload nothing
#   --from-github             publish what GitHub built from this commit, signed
#                             by the helper with the stored passwords; started
#                             by utils/publish.sh (docs/PUBLISHING.md)
#   --yes                     do not ask again (only with --from-github)
#
# Every release holds every package of its database, each with its signature,
# so that pacman can take them all from the newest one. It is uploaded as a
# draft, four files at a time, checked, and only then published; after an
# interrupted upload, run the same command again.
#
# Notes are lines of "Title: text". The first release needs no previous one.
set -euo pipefail
shopt -s nullglob

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_NAME="${FORGE_GITHUB_REPO:-abhijiths1998/forge-os}"
OUT="${FORGE_RELEASE_OUT:-$ROOT/de/target/release-feed}"
LIVE="etch daymark cinder bloomery prospector ingot patina quench diecast weld smelter striker firstheat meniscus forge-games"
# Rekindle too: rebuilt for every version, and an update applies it at once
# only where its sources are the ones already installed (rekindle: plan.rs).
LIVE="$LIVE rekindle"

die() { echo "release: $*" >&2; exit 1; }
# >>> shared with the publishing helper
# What turns built packages into what gets signed, and the checks of a build
# from GitHub. utils/publish/install.sh copies this block, up to "<<<", to where
# only root can change it, for the helper.

sum() { sha256sum "$1" | cut -d' ' -f1; }

# The database: the previous one with the new packages in and the dropped out.
assemble_db() { # dir-with-the-new-packages previous-release-dir-or-empty name...
    local new=$1 prev=$2 n
    shift 2
    if [[ -n $prev ]]; then cp "$prev/forge-os.db" "$new/forge-os.db.tar.gz"; fi
    repo-add --quiet "$new/forge-os.db.tar.gz" "$new"/*.pkg.tar.zst
    if [[ -n $prev ]]; then
        for n in $(jq -r '.packages[].name' "$prev/release.json"); do
            [[ " $* " == *" $n "* ]] || repo-remove --quiet "$new/forge-os.db.tar.gz" "$n" 2>/dev/null || true
        done
    fi
    cp --remove-destination "$new/forge-os.db.tar.gz" "$new/forge-os.db"
    rm -f "$new"/forge-os.db.tar.gz* "$new"/forge-os.files*
}

# The database must list exactly these package files.
db_matches() { # database file...
    local db=$1 listed there
    shift
    listed=$(bsdtar -xOf "$db" '*/desc' | awk 'f { print; f = 0 } /^%FILENAME%$/ { f = 1 }' | sort)
    there=$(for f in "$@"; do basename "$f"; done | sort)
    [[ $listed == "$there" ]] && return 0
    echo "the database and the packages do not match:" >&2
    diff <(echo "$listed") <(echo "$there") >&2
}

# Whether FILE.sig is a signature of FILE by exactly that key. gpgv trusts the
# committed key and nothing else.
good_signature() { # keyring.gpg fingerprint file
    [[ -f $3.sig ]] && gpgv --keyring "$(readlink -f "$1")" --status-fd 1 "$3.sig" "$3" 2>/dev/null |
        awk -v f="$2" '$2 == "VALIDSIG" && $NF == f { ok = 1 } END { exit !ok }'
}

WORKFLOW=.github/workflows/release.yml

# Whether GitHub attests that FILE was made by the release workflow of exactly
# this commit of this repository, on GitHub's own runner. Offline but for
# GitHub's signing roots: no login is needed.
verify_attestation() { # gh file bundle repository commit
    "$1" attestation verify "$2" --bundle "$3" --repo "$4" --signer-workflow "$4/$WORKFLOW" \
        --source-digest "$5" --signer-digest "$5" --deny-self-hosted-runners >/dev/null
}

# DIR holds a build as release.sh --build-only left it, and nothing else: it
# says what was asked for, and every file is there unchanged.
check_build() { # dir version commit repository channel
    local dir=$1 there listed
    jq -e --arg version "$2" --arg commit "$3" --arg repo "$4" --arg channel "$5" '
        def name: type == "string" and test("^[a-z0-9][a-z0-9._+-]*$");
        def hash: type == "string" and test("^[0-9a-f]{64}$");
        .format == 1 and .repository == $repo and .version == $version and .commit == $commit
        and .channel == $channel and (.min_from | type == "string" and test("^[0-9]+(\\.[0-9]+)*$"))
        and (.names | length > 0 and all(name)) and (.optional | all(name)) and (.live | all(name))
        and (.built | length > 0 and all(hash)) and (.keep | all(hash))
        and ((.built + .keep | keys) == (.names | unique)) and ((.built | keys) - (.keep | keys) == (.built | keys))
        and (.files | all(hash) and (keys | all(. == "notes.txt" or test("^[A-Za-z0-9][A-Za-z0-9._+-]*\\.pkg\\.tar\\.zst$"))))
        and (.files | has("notes.txt"))' "$dir/build.json" >/dev/null || {
        echo "build.json is not a build of Forge $2 from commit ${3:0:12} of $4 for $5" >&2
        return 1
    }
    there=$(cd "$dir" && find . -mindepth 1 -printf '%P\n' | LC_ALL=C sort)
    listed=$(jq -r '.files + {"build.json": ""} | keys[]' "$dir/build.json" | LC_ALL=C sort)
    [[ $there == "$listed" ]] || {
        echo "the build's files are not the ones it lists (< listed, > there):" >&2
        diff <(echo "$listed") <(echo "$there") >&2 || true
        return 1
    }
    (cd "$dir" && jq -r '.files | to_entries[] | "\(.value)  \(.key)"' build.json | sha256sum --status --strict -c -) || {
        echo "a file of the build was changed: its checksum does not fit" >&2
        return 1
    }
}

# The build's new packages are the ones it says, each newer than the release
# before had it, and what it keeps is unchanged since that release.
check_fits() { # dir previous-release.json-or-empty
    local dir=$1 prev=$2 p info name new old seen=" "
    for p in "$dir"/*.pkg.tar.zst; do
        info=$(bsdtar -xOqf "$p" .PKGINFO)
        name=$(sed -n 's/^pkgname = //p' <<<"$info")
        new=$(sed -n 's/^pkgver = //p' <<<"$info")
        if [[ $seen == *" $name "* ]] || ! jq -e --arg n "$name" '.built | has($n)' "$dir/build.json" >/dev/null; then
            echo "${p##*/} is not a package the build was to make" >&2
            return 1
        fi
        seen+="$name "
        [[ -n $prev ]] || continue
        old=$(jq -r --arg n "$name" '.packages[] | select(.name == $n) | .version' "$prev")
        [[ -z $old ]] || (($(vercmp "$new" "$old") > 0)) || {
            echo "$name $new is not newer than the released $old: build again" >&2
            return 1
        }
    done
    (($(jq '.built | length' "$dir/build.json") == $(wc -w <<<"$seen"))) || {
        echo "a package the build was to make is not there" >&2
        return 1
    }
    [[ -n $prev ]] || { jq -e '.keep == {}' "$dir/build.json" >/dev/null || { echo "the build keeps packages of a release that is not there" >&2; return 1; }; return 0; }
    jq -e --slurpfile prev "$prev" '
        . as $b | $b.keep | to_entries | all(. as $k |
            any($prev[0].packages[]; .name == $k.key and .source == $k.value))' "$dir/build.json" >/dev/null || {
        echo "the build keeps a package that changed since the release before: build again" >&2
        return 1
    }
}

# "file sha256 tag" of every package the build keeps from earlier releases.
kept_files() { # build.json previous-release.json
    jq -r --slurpfile b "$1" '
        . as $r | $r.packages[] | select(.name as $n | $b[0].keep | has($n)) | .file as $f
        | $r.files[] | select(.name == $f) | "\(.name) \(.sha256) \(.tag)"' "$2"
}
# <<< shared

version="" channel=stable key="$HOME/.config/forge-release/forge.key" min_from=""
urgent=- bad="" notes="" rebuild=0 libcheck=1 dry=0 refresh=0 previous="" public="" days=60
gpg_home="" keyring="" build_only="" from_github=0 yes=0
while (($#)); do
    case $1 in
        --channel) channel=$2; shift ;;
        --key) key=$2; shift ;;
        --min-from) min_from=$2; shift ;;
        --urgent) urgent=$2; shift ;;
        --bad) bad=$2; shift ;;
        --notes) notes=$2; shift ;;
        --rebuild) rebuild=1 ;;
        --without-library-check) libcheck=0 ;;
        --dry-run) dry=1 ;;
        --previous) previous=$2; shift ;;
        --public) public=$2; shift ;;
        --gpg-home) gpg_home=$2; shift ;;
        --keyring) keyring=$2; shift ;;
        --days) days=$2; shift ;;
        --refresh) refresh=1 ;;
        --build-only) build_only=$2; shift ;;
        --from-github) from_github=1 ;;
        --yes) yes=1 ;;
        -h | --help) sed -n '2,38p' "$0"; exit 0 ;;
        -*) die "unknown option $1" ;;
        *) [[ -z $version ]] || die "one version"; version=$1 ;;
    esac
    shift
done
[[ $channel == stable || $channel == early ]] || die "--channel is stable or early"
((refresh)) || [[ $version =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "give the version, like 2.1 (or --refresh)"
[[ -n $build_only ]] || ((from_github)) || [[ -r $key ]] || die "no secret key at $key (make one: see apps/rekindle/data/keys/README)"
[[ -z $build_only || -n $notes ]] || notes="$ROOT/docs/releases/$version.txt"
[[ -z $notes || -r $notes ]] || die "cannot read $notes"
public=${public:-$ROOT/apps/rekindle/data/keys/forge.pub}
[[ -r $public ]] || die "no public key at $public"
[[ -z $build_only ]] || ((!dry && !refresh && !from_github)) || die "--build-only goes without --dry-run, --refresh and --from-github"
if ((from_github)); then
    ((!dry && !refresh && !rebuild)) || die "--from-github goes without --dry-run, --refresh and --rebuild"
    [[ -z $notes$bad$previous && $urgent == - ]] ||
        die "--from-github takes the notes from the build and keeps the list's warnings: no --notes, --bad, --urgent or --previous"
fi
((!yes || from_github)) || die "--yes is for --from-github"
if ((!dry)) && [[ -z $build_only ]]; then
    command -v gh >/dev/null || die "gh is needed to publish"
    [[ -z $previous ]] || die "--previous is for --dry-run"
    git -C "$ROOT" cat-file -e "HEAD:apps/rekindle/data/keys/$(basename "$public")" 2>/dev/null ||
        die "the public key has to be committed, or computers would not have it"
fi

# Tests publish to a "test/" repository, with a stand-in for gh.
testing=0
((!dry)) && [[ $REPO_NAME != test/* ]] || testing=1
# There, gh and pkexec are stand-ins, and the real ones are never used.
if ((from_github && testing)); then
    [[ -x ${FORGE_PUBLISH_TEST_BIN:-}/gh && -x $FORGE_PUBLISH_TEST_BIN/pkexec ]] || die "no stand-ins for gh and pkexec (FORGE_PUBLISH_TEST_BIN)"
    PATH="$FORGE_PUBLISH_TEST_BIN:$PATH"
fi

# Without the package key nothing new can be published (--refresh signs no package).
if ((!refresh)); then
    command -v jq >/dev/null || die "jq is needed (sudo pacman -S jq)"
    keyring=${keyring:-$ROOT/packages/forge-keyring}
fi
# The secret halves are needed only where the signing is done here.
if ((!refresh && !from_github)) && [[ -z $build_only ]]; then
    gpg_home=${gpg_home:-$HOME/.config/forge-release/gnupg}
    keyring=${keyring:-$ROOT/packages/forge-keyring}
    [[ -s $keyring/forge.gpg && -s $keyring/forge-trusted ]] ||
        die "no package key in $keyring: run utils/make-package-key.sh once and commit what it writes"
    fingerprint=$(head -1 "$keyring/forge-trusted" | cut -d: -f1)
    # shellcheck disable=SC2015
    [[ -d $gpg_home ]] && gpg --homedir "$gpg_home" --batch --list-secret-keys "$fingerprint" >/dev/null 2>&1 ||
        die "the secret half of the package key $fingerprint is not in $gpg_home"
    if ((!dry)); then
        # shellcheck disable=SC2015
        for f in forge.gpg forge-trusted; do
            git -C "$ROOT" cat-file -e "HEAD:packages/forge-keyring/$f" 2>/dev/null &&
                git -C "$ROOT" diff --quiet HEAD -- "packages/forge-keyring/$f" ||
                die "packages/forge-keyring/$f has to be committed, or computers would not have it"
        done
    fi
fi

if [[ -n ${FORGE_RELEASE_TOOL:-} ]]; then
    ((testing)) || die "FORGE_RELEASE_TOOL is for --dry-run"
    tool="$FORGE_RELEASE_TOOL"
else
    cargo build --quiet --release --locked --features release --bin rekindle-release \
        --manifest-path "$ROOT/apps/rekindle/Cargo.toml" --target-dir "$ROOT/apps/rekindle/build/cargo"
    tool="$ROOT/apps/rekindle/build/cargo/release/rekindle-release"
fi

mkdir -p "$OUT"
prev="$OUT/previous"
rm -rf "$prev"
mkdir -p "$prev"
have_previous=0

# The release computers are on now, believed by its signature like they do.
if [[ -n $previous ]]; then
    cp "$previous"/release.json "$previous"/release.json.minisig "$previous"/forge-os.db \
        "$previous/channel-$channel.json" "$previous/channel-$channel.json.minisig" "$prev/"
    have_previous=1
elif ((!dry)) && [[ -z $build_only ]]; then
    if gh release view feed --repo "$REPO_NAME" >/dev/null 2>&1; then
        gh release download feed --repo "$REPO_NAME" --dir "$prev" \
            --pattern "channel-$channel.json" --pattern "channel-$channel.json.minisig"
        if [[ -f $prev/channel-$channel.json ]]; then
            tag=$(sed -n 's/^ *"tag": "\([A-Za-z0-9._-]*\)",\?$/\1/p' "$prev/channel-$channel.json")
            [[ -n $tag ]] || die "the published list names no release"
            gh release download "$tag" --repo "$REPO_NAME" --dir "$prev" \
                --pattern release.json --pattern release.json.minisig --pattern forge-os.db
            have_previous=1
        fi
    fi
fi
# Nothing from GitHub is taken on trust: what is not signed must be what a
# signed file names. Any committed key will do, so that keys can be changed.
if ((have_previous)); then
    "$tool" check-previous "$prev" "$channel" "$public" "$ROOT"/apps/rekindle/data/keys/*.pub ||
        die "the previous release is not the one that was signed"
fi
# Unless told otherwise, who could update straight to the release before still
# can: only the newest release is listed, so a computer below this is stranded.
if [[ -z $min_from ]] && ((!refresh)); then
    min_from=2.0
    ((!have_previous)) || min_from=$(jq -r .min_from "$prev/release.json")
fi

upload_channel() { # dir
    gh release view feed --repo "$REPO_NAME" >/dev/null 2>&1 ||
        gh release create feed --repo "$REPO_NAME" --title "Update feed" --latest=false \
            --notes "The signed lists Forge computers read. Not a download."
    gh release upload feed --repo "$REPO_NAME" --clobber \
        "$1/channel-$channel.json" "$1/channel-$channel.json.minisig"
}

confirm() { # word
    local answer
    read -r -p "Type $1 to publish, anything else to stop: " answer
    [[ $answer == "$1" ]] || die "nothing was uploaded"
}

# A serial that only ever rises.
serial=$(date +%s)

# What was last published from here, so that an older list put back on GitHub
# is never built on. Kept beside the key, which outlives the build folders.
record="$(dirname "$key")/signed-$channel"
remember() { echo "$serial $1" >"$record"; }
if ((have_previous)) && [[ -z $build_only ]]; then
    listed=$(sed -n 's/^ *"serial": \([0-9]*\),\?$/\1/p' "$prev/channel-$channel.json" | head -1)
    if [[ -r $record ]]; then
        read -r last last_tag <"$record"
        ((listed >= last)) || die "the published $channel list (serial $listed) is older than the last one \
published from here ($last_tag, serial $last): someone may have put an old one back. If it is right after all, \
delete $record and run this again."
    else
        echo "note: nothing was published to $channel from this computer yet. Check that the published list" \
            "is the newest one (serial $listed, $(date -d "@$listed" '+%F %R')); it is recorded in $record from now on."
    fi
fi

# The unchanged files, "name sha256 tag" on standard input, into $new/kept: from
# an earlier run's folder or from the release that first had them.
fetch_kept() {
    local name hash from found f
    while read -r name hash from; do
        found=""
        for f in "$OUT"/*/"$name" "$OUT"/*/kept/"$name" "$OUT"/build/pkgs/"$name" ${previous:+"$previous/$name"}; do
            [[ $f != "$new/"* && -f $f && $(sum "$f") == "$hash" ]] || continue
            found=$f
            break
        done
        if [[ -n $found ]]; then
            cp --reflink=auto "$found" "$new/kept/$name"
        else
            ((!dry)) || die "$name (unchanged, from $from) is not on this computer"
            echo "==> fetching $name from $from"
            gh release download "$from" --repo "$REPO_NAME" --dir "$new/kept" --pattern "$name"
            [[ $(sum "$new/kept/$name") == "$hash" ]] || die "$name in $from is not the file that was published"
        fi
    done
}

# Whether GitHub has that commit, on a branch or under a tag.
on_origin() { # repository-folder commit
    git -C "$1" fetch --quiet origin || die "GitHub cannot be reached"
    [[ -n $(git -C "$1" branch -r --contains "$2" --list 'origin/*') ]] ||
        { refs=$(git -C "$1" ls-remote origin) && grep -q "^$2" <<<"$refs"; }
}

# What the build hands to the publisher: the new packages, the notes, and
# build.json naming every package of the release and every file's checksum.
# GitHub attests it, and the helper signs nothing that is not in it.
write_build() {
    local f
    [[ -f $notes ]] || die "no notes: write docs/releases/$version.txt first (or --notes FILE)"
    [[ ! -e $build_only ]] || [[ -z $(ls -A "$build_only") ]] || die "$build_only is not empty"
    mkdir -p "$build_only"
    cp "$new"/*.pkg.tar.zst "$build_only/"
    cp "$notes" "$build_only/notes.txt"
    (cd "$build_only" && sha256sum -- *.pkg.tar.zst notes.txt) |
        jq -Rn --arg repo "$REPO_NAME" --arg version "$version" --arg channel "$channel" \
            --arg commit "$(git -C "$ROOT" rev-parse HEAD)" --arg min_from "$min_from" \
            --arg optional "${editors[*]}" --arg live "$LIVE" --arg names "${names[*]}" \
            --rawfile built "$OUT/built" --rawfile keep "$OUT/keep" '
            def words: split(" ") | map(select(length > 0));
            def pairs: split("\n") | map(select(length > 0) | split(" ") | {(.[0]): .[1]}) | add // {};
            {format: 1, repository: $repo, version: $version, channel: $channel, commit: $commit,
             min_from: $min_from, names: ($names | words), optional: ($optional | words),
             live: ($live | words), built: ($built | pairs), keep: ($keep | pairs),
             files: ([inputs | capture("^(?<h>[0-9a-f]{64})  (?<n>.+)$") | {(.n): .h}] | add)}' \
            >"$build_only/build.json"
    echo "==> built into $build_only"
}

# What is in $new with its packages, shown, asked about and uploaded.
ship() {
    # Packages first and the database last.
    assets=()
    for f in "${packages[@]}"; do assets+=("$f" "$f.sig"); done
    assets+=("$new/release.json" "$new/release.json.minisig" "$new/forge-os.db" "$new/forge-os.db.sig")
    echo
    echo "Would publish on github.com/$REPO_NAME, from commit $(git -C "$ROOT" rev-parse --short HEAD):"
    echo "  new release $tag:"
    for f in "${assets[@]}"; do printf '    %10s  %s\n' "$(numfmt --to=iec "$(stat -c %s "$f")")" "$(basename "$f")"; done
    echo "  release feed (replaced): channel-$channel.json, channel-$channel.json.minisig"
    sed 's/^/    /' "$new/channel-$channel.json"
    echo
    echo "Everything is in $new."
    ((!dry)) || [[ -n ${FORGE_RELEASE_REMEMBER:-} ]] || { echo "dry run: nothing was uploaded"; exit 0; }
    ((dry || yes)) || confirm "$version"
    # A draft, which nobody is given, takes the files; only when all of them are
    # there is it published, in one step, and only then the list that points at it.
    on_github() { gh release view "$tag" --repo "$REPO_NAME" --json assets --jq '.assets[] | "\(.name) \(.size) \(.digest)"'; }
    # One connection alone is often far slower than the line.
    at_once=4
    [[ -z ${FORGE_UPLOAD_AT_ONCE:-} ]] || ((!testing)) || at_once=$FORGE_UPLOAD_AT_ONCE
    # The window reads how far it is from the end of this line.
    said() { # speed-or-words
        echo "==> uploading $1: $count of ${#assets[@]} files, $((done_bytes / 1000000)) of $((all / 1000000)) MB done"
    }
    # The files of "todo", several at a time, in that order. After a failure no
    # other is started, and the ones under way are waited for.
    upload() {
        local i=0 f pid code sent=0 failed="" start ms
        local -A running=()
        trap 'kill $(jobs -p) 2>/dev/null; exit 130' INT TERM HUP
        start=$(date +%s%3N)
        ((!${#todo[@]})) || said "$at_once at once"
        while ((i < ${#todo[@]} || ${#running[@]})); do
            while [[ -z $failed ]] && ((i < ${#todo[@]} && ${#running[@]} < at_once)); do
                f=${todo[i]} i=$((i + 1))
                echo "  sending ${f##*/} ($(numfmt --to=si "${size[$f]}")B)"
                gh release upload "$tag" --repo "$REPO_NAME" --clobber "$f" &
                running[$!]=$f
            done
            ((${#running[@]})) || break
            code=0
            wait -n -p pid "${!running[@]}" || code=$?
            f=${running[$pid]}
            unset "running[$pid]"
            if ((code)); then
                failed=${f##*/}
                continue
            fi
            count=$((count + 1)) done_bytes=$((done_bytes + size[$f])) sent=$((sent + size[$f]))
            ms=$(($(date +%s%3N) - start))
            said "at $(awk -v b="$sent" -v ms="$ms" 'BEGIN { printf "%.1f", b / 1000 / (ms ? ms : 1) }') MB/s"
        done
        trap - INT TERM HUP
        [[ -z $failed ]] || die "the upload of $failed stopped. $tag is still a draft: run the same command again to finish it"
    }
    # Whether GitHub has exactly this file. Where it gives no checksum, the file
    # is fetched back and compared.
    arrived() { # file
        local name=${1##*/}
        ! grep -qxF "$name ${size[$1]} sha256:${hash[$1]}" <<<"$have" || return 0
        grep -qxF -e "$name ${size[$1]} null" -e "$name ${size[$1]} " <<<"$have" || return 1
        rm -rf "$OUT/check"
        mkdir -p "$OUT/check"
        gh release download "$tag" --repo "$REPO_NAME" --dir "$OUT/check" --pattern "$name" || return 1
        [[ $(sum "$OUT/check/$name") == "${hash[$1]}" ]]
    }
    publish() {
        local f name have want=" " latest=--latest count=0 done_bytes=0 all=0 todo=() largest
        local -A size=() hash=()
        [[ -n $draft ]] || gh release create "$tag" --repo "$REPO_NAME" --draft --title "Forge $version" --notes-file "$notes" \
            --target "$(git -C "$ROOT" rev-parse HEAD)"
        have=$(on_github)
        for f in "${assets[@]}"; do
            size[$f]=$(stat -c %s "$f") hash[$f]=$(sum "$f") all=$((all + size[$f]))
            want+="${f##*/} "
        done
        # The largest first, so that none is left over at the end. What is up
        # already and identical stays.
        mapfile -t largest < <(for f in "${assets[@]}"; do echo "${size[$f]} $f"; done | sort -s -k1,1nr | cut -d' ' -f2-)
        for f in "${largest[@]}"; do
            if grep -qxF "${f##*/} ${size[$f]} sha256:${hash[$f]}" <<<"$have"; then
                count=$((count + 1)) done_bytes=$((done_bytes + size[$f]))
            else
                todo+=("$f")
            fi
        done
        upload
        echo "==> checking what GitHub has, then making it public"
        # What an earlier try left and this one has no use for.
        while read -r name _; do
            [[ -z $name || $want == *" $name "* ]] || gh release delete-asset "$tag" "$name" --repo "$REPO_NAME" --yes
        done <<<"$have"
        have=$(on_github)
        for f in "${assets[@]}"; do
            arrived "$f" || die "${f##*/} is not right on GitHub. $tag is still a draft: run the same command again"
        done
        (($(grep -c . <<<"$have") == ${#assets[@]})) || die "$tag has other files than these. It is still a draft"
        # pacman takes its packages from Latest: only what every computer gets.
        [[ $channel == stable ]] || latest=--latest=false
        gh release edit "$tag" --repo "$REPO_NAME" --draft=false "$latest"
    }
    if ((!dry)); then
        publish
        upload_channel "$new" || die "$tag is published, but the update list is not. Upload it with:
  gh release upload feed --repo $REPO_NAME --clobber $new/channel-$channel.json $new/channel-$channel.json.minisig"
    fi
    remember "$tag"
    echo "Forge $version is out on $channel. The list expires in $days days: utils/release.sh --refresh renews it."
}

if ((refresh)); then
    ((have_previous)) || die "there is no release to sign again"
    new="$OUT/refresh"
    rm -rf "$new"
    mkdir -p "$new"
    tag=$(sed -n 's/^ *"tag": "\([A-Za-z0-9._-]*\)",\?$/\1/p' "$prev/channel-$channel.json" | head -1)
    "$tool" channel "$new" "$channel" "$serial" "$days" "$tag" "$prev/release.json" "${bad:--}" "$urgent" \
        "$prev/channel-$channel.json"
    "$tool" sign "$key" "$new/channel-$channel.json"
    echo "Would upload to the release \"feed\" of $REPO_NAME:"
    cat "$new/channel-$channel.json"
    ((!dry)) || [[ -n ${FORGE_RELEASE_REMEMBER:-} ]] || { echo "dry run: nothing was uploaded"; exit 0; }
    ((dry)) || confirm refresh
    ((dry)) || upload_channel "$new"
    remember "$tag"
    exit 0
fi

tag="v$version"
# A draft is an upload that was interrupted: it is finished, not refused.
if ((!dry)) && [[ -z $build_only ]]; then
    draft=$(gh release view "$tag" --repo "$REPO_NAME" --json isDraft --jq .isDraft 2>/dev/null || true)
    [[ $draft != false ]] || die "$tag is already published; a release is never changed"
fi

if ((from_github)); then
    # shellcheck source=utils/publish/github.sh
    source "$ROOT/utils/publish/github.sh"
    ship
    exit 0
fi

[[ -z $(git -C "$ROOT" status --porcelain -- apps packages de games) ]] ||
    echo "note: uncommitted changes are NOT in this release"

# The package names, from the build script itself; the editors are optional.
# The list ends at the first ")", which may be on the line it starts on.
list() { awk -v n="$1=(" 'index($0, n) == 1 { on = 1; $0 = substr($0, length(n) + 1) } on { e = sub(/\).*/, ""); print; if (e) exit }' "$ROOT/utils/build-forge-2.sh"; }
read -r -d '' -a all < <(list all) || true
read -r -d '' -a editors < <(list editors) || true
[[ " ${all[*]} " == *" rekindle "* ]] || all+=(rekindle)
names=("${all[@]}")
[[ -z ${FORGE_RELEASE_PACKAGES:-} ]] || read -r -a names <<<"$FORGE_RELEASE_PACKAGES"
if [[ -z ${FORGE_RELEASE_PACKAGES:-} ]]; then
    # An editor this computer cannot build is left out, unless computers have it
    # already: then it has to stay, and build-forge-2.sh says what is missing.
    for e in "${editors[@]}"; do
        case $e in
            smithy) needs=nvim ;;
            drophammer) needs=emacs ;;
            *) needs=true ;;
        esac
        if command -v "$needs" >/dev/null || { ((have_previous)) && grep -q "\"name\": \"$e\"" "$prev/release.json"; }; then
            names+=("$e")
        else
            echo "note: $e is NOT in this release: building it needs $needs"
        fi
    done
    # Something of Forge's that a package here needs and that is not here would
    # stop the update on every computer.
    missing=""
    for n in "${names[@]}"; do
        for f in "$ROOT"/{apps,packages}/"$n"/PKGBUILD; do
            [[ -f $f ]] || continue
            # shellcheck source=/dev/null
            for dep in $(set +u; depends=(); source "$f" >/dev/null; printf '%s\n' "${depends[@]%%[<>=:]*}"); do
                [[ -f $ROOT/apps/$dep/PKGBUILD || -f $ROOT/packages/$dep/PKGBUILD ]] || continue
                [[ " ${names[*]} " == *" $dep "* ]] || missing+=" $n needs $dep;"
            done
        done
    done
    [[ -z $missing ]] || die "not in utils/build-forge-2.sh:$missing"
fi

new="$OUT/$version"
rm -rf "$new"
mkdir -p "$new" "$OUT/shim"
if ((have_previous)); then before="$prev/release.json"; else before=-; fi
"$tool" plan-build "$ROOT" "$before" "${names[@]}" >"$OUT/plan"
: >"$OUT/built"
: >"$OUT/keep"
: >"$OUT/pkgrels"
build=()
while read -r name what a b; do
    if [[ $what == keep ]]; then
        # rekindle carries the version's number, so it is always built.
        if ((rebuild)) || [[ $name == rekindle ]]; then
            rel=$(sed -n "/\"name\": \"$name\"/,/}/s/^ *\"version\": \".*-\([0-9]*\)\",\?$/\1/p" "$prev/release.json" | head -1)
            echo "$name $((${rel:-0} + 1))" >>"$OUT/pkgrels"
            echo "$name $a" >>"$OUT/built"
            build+=("$name")
        else
            echo "$name $a" >>"$OUT/keep"
        fi
    else
        echo "$name $a" >>"$OUT/pkgrels"
        echo "$name $b" >>"$OUT/built"
        build+=("$name")
    fi
done <"$OUT/plan"
((${#build[@]})) || die "nothing changed since the last release"
echo "==> to build: ${build[*]}"
echo "==> unchanged: $(cut -d' ' -f1 "$OUT/keep" | tr '\n' ' ')"

# pacman takes a package only if its number rose: makepkg, in the build's own
# copy of each PKGBUILD, is given the number the plan worked out.
cat >"$OUT/shim/makepkg" <<'SHIM'
#!/usr/bin/env bash
rel=$(awk -v n="$(basename "$PWD")" '$1 == n { print $2 }' "$REKINDLE_PKGRELS")
[[ -z $rel ]] || sed -i "s/^pkgrel=.*/pkgrel=$rel/" PKGBUILD
exec /usr/bin/makepkg "$@"
SHIM
chmod +x "$OUT/shim/makepkg"
if [[ -n ${FORGE_RELEASE_PREBUILT:-} ]]; then
    # Tests hand in ready-made packages instead of building for half an hour.
    ((testing)) || die "FORGE_RELEASE_PREBUILT is for --dry-run"
    built_dir="$FORGE_RELEASE_PREBUILT"
else
    PATH="$OUT/shim:$PATH" REKINDLE_PKGRELS="$OUT/pkgrels" FORGE_VERSION="$version" FORGE_2_REUSE="$((!rebuild))" \
        FORGE_2_OUT="$OUT/build" "$ROOT/utils/build-forge-2.sh" "${build[@]}"
    built_dir="$OUT/build/pkgs"
fi
for p in "$built_dir"/*.pkg.tar.zst; do
    n=$(bsdtar -xOqf "$p" .PKGINFO | sed -n 's/^pkgname = //p')
    [[ " ${build[*]} " != *" $n "* ]] || cp "$p" "$new/"
done

if [[ -n $build_only ]]; then
    "$tool" libraries "$new" || die "see above"
    write_build
    exit 0
fi

dir=""
((!have_previous)) || dir=$prev
assemble_db "$new" "$dir" "${names[@]}"

if ! "$tool" libraries "$new"; then
    ((!libcheck)) || die "see above (or --without-library-check)"
fi

[[ -n $notes ]] || { notes="$OUT/notes"; echo "Forge $version: Fixes and updates." >"$notes"; }
"$tool" manifest "$new" "version=$version" "min-from=$min_from" "tag=$tag" "notes=$notes" \
    "optional=${editors[*]}" "live=$LIVE" "previous=$before" "built=$OUT/built" "keep=$OUT/keep"
# The list of bad versions goes on to the new version unless --bad replaces it.
carry=()
((!have_previous)) || carry=("$prev/channel-$channel.json")
"$tool" channel "$new" "$channel" "$serial" "$days" "$tag" "$new/release.json" "${bad:--}" "${urgent#-}" "${carry[@]}"
"$tool" sign "$key" "$new/release.json" "$new/channel-$channel.json"
"$tool" verify "$public" "$new" "$channel" "$min_from"

# pacman looks for every package in the newest release, so the ones that did
# not change go into it too: the very same files.
mkdir -p "$new/kept" "$OUT/signatures"
fetch_kept < <(jq -r --arg tag "$tag" '.files[] | select(.tag != $tag and .tag != "") | "\(.name) \(.sha256) \(.tag)"' "$new/release.json")
packages=("$new"/*.pkg.tar.zst "$new"/kept/*.pkg.tar.zst)

# One signature per file, kept and used again as long as it verifies.
GPG_TTY=$(tty || true)
export GPG_TTY
sign_file() { # file
    local kept
    kept="$OUT/signatures/$(sum "$1").sig"
    if [[ -f $kept ]]; then
        cp "$kept" "$1.sig"
        ! good_signature "$keyring/forge.gpg" "$fingerprint" "$1" || return 0
    fi
    rm -f "$1.sig"
    gpg --homedir "$gpg_home" --local-user "$fingerprint" --detach-sign --output "$1.sig" "$1" ||
        die "$(basename "$1") could not be signed"
    good_signature "$keyring/forge.gpg" "$fingerprint" "$1" || die "the signature of $(basename "$1") does not fit the public key in $keyring"
    cp "$1.sig" "$kept"
}
for f in "${packages[@]}" "$new/forge-os.db"; do sign_file "$f"; done

# The database must list exactly the files that are there.
db_matches "$new/forge-os.db" "${packages[@]}" || die "nothing was uploaded"

ship
