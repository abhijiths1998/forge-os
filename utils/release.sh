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
#   --min-from VERSION        the oldest version that may update straight to it (2.0)
#   --urgent TEXT             tell computers at once, with this line
#   --bad FILE                "package version why" lines: updates holding one wait
#   --rebuild                 build every package, changed or not
#   --without-library-check   publish although this computer lacks a library that
#                             a package loads
#   --dry-run                 do everything but upload; gh is never called
#   --previous DIR            the release before this one is in DIR, not on GitHub
#   --public FILE             the public key, if not the committed one
#
# Notes are lines of "Title: text". The first release needs no previous one.
set -euo pipefail
shopt -s nullglob

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_NAME="${FORGE_GITHUB_REPO:-abhijiths1998/forge-os}"
OUT="${FORGE_RELEASE_OUT:-$ROOT/de/target/release-feed}"
LIVE="etch daymark cinder bloomery prospector ingot patina quench diecast weld smelter striker firstheat meniscus forge-games"

die() { echo "release: $*" >&2; exit 1; }

version="" channel=stable key="$HOME/.config/forge-release/forge.key" min_from=2.0
urgent=- bad="" notes="" rebuild=0 libcheck=1 dry=0 refresh=0 previous="" public="" days=60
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
        --days) days=$2; shift ;;
        --refresh) refresh=1 ;;
        -h | --help) sed -n '2,22p' "$0"; exit 0 ;;
        -*) die "unknown option $1" ;;
        *) [[ -z $version ]] || die "one version"; version=$1 ;;
    esac
    shift
done
[[ $channel == stable || $channel == early ]] || die "--channel is stable or early"
((refresh)) || [[ $version =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "give the version, like 2.1 (or --refresh)"
[[ -r $key ]] || die "no secret key at $key (make one: see apps/rekindle/data/keys/README)"
[[ -z $notes || -r $notes ]] || die "cannot read $notes"
public=${public:-$ROOT/apps/rekindle/data/keys/forge.pub}
[[ -r $public ]] || die "no public key at $public"
if ((!dry)); then
    command -v gh >/dev/null || die "gh is needed to publish"
    [[ -z $previous ]] || die "--previous is for --dry-run"
    git -C "$ROOT" cat-file -e "HEAD:apps/rekindle/data/keys/$(basename "$public")" 2>/dev/null ||
        die "the public key has to be committed, or computers would not have it"
fi

if [[ -n ${FORGE_RELEASE_TOOL:-} ]]; then
    ((dry)) || die "FORGE_RELEASE_TOOL is for --dry-run"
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
elif ((!dry)); then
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
if ((have_previous)); then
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
((dry)) || ! gh release view "$tag" --repo "$REPO_NAME" >/dev/null 2>&1 ||
    die "$tag is already published; a release is never changed"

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
    ((dry)) || die "FORGE_RELEASE_PREBUILT is for --dry-run"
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

# The database: the previous one with the new packages in and the dropped out.
if ((have_previous)); then cp "$prev/forge-os.db" "$new/forge-os.db.tar.gz"; fi
repo-add --quiet "$new/forge-os.db.tar.gz" "$new"/*.pkg.tar.zst
if ((have_previous)); then
    for n in $(sed -n 's/^ *"name": "\([a-z0-9._+-]*\)",\?$/\1/p' "$prev/release.json" | grep -v '\.'); do
        [[ " ${names[*]} " == *" $n "* ]] || repo-remove --quiet "$new/forge-os.db.tar.gz" "$n" 2>/dev/null || true
    done
fi
cp --remove-destination "$new/forge-os.db.tar.gz" "$new/forge-os.db"
rm -f "$new"/forge-os.db.tar.gz* "$new"/forge-os.files*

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

assets=("$new"/*.pkg.tar.zst "$new/forge-os.db" "$new/release.json" "$new/release.json.minisig")
echo
echo "Would publish on github.com/$REPO_NAME, from commit $(git -C "$ROOT" rev-parse --short HEAD):"
echo "  new release $tag:"
for f in "${assets[@]}"; do printf '    %10s  %s\n' "$(numfmt --to=iec "$(stat -c %s "$f")")" "$(basename "$f")"; done
echo "  release feed (replaced): channel-$channel.json, channel-$channel.json.minisig"
sed 's/^/    /' "$new/channel-$channel.json"
echo
echo "Everything is in $new."
((!dry)) || [[ -n ${FORGE_RELEASE_REMEMBER:-} ]] || { echo "dry run: nothing was uploaded"; exit 0; }
((dry)) || confirm "$version"
# The version first, complete; only then the list that points at it.
if ((!dry)); then
    gh release create "$tag" --repo "$REPO_NAME" --title "Forge $version" --notes-file "$notes" \
        --target "$(git -C "$ROOT" rev-parse HEAD)" "${assets[@]}"
    upload_channel "$new"
fi
remember "$tag"
echo "Forge $version is out on $channel. The list expires in $days days: utils/release.sh --refresh renews it."
