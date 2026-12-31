#!/usr/bin/env bash
# Publishing a release in one click (docs/PUBLISHING.md): GitHub builds it, this
# computer checks and signs it. Only the publisher needs this.
#
#   utils/publish.sh setup            once: keep the key passwords (sudo), and
#                                     add the Publish window to the launcher
#   utils/publish.sh window           only the window again (no password)
#   utils/publish.sh auto VERSION     all of it: have GitHub build this commit,
#                                     wait, then sign (asks for the laptop's
#                                     password), publish it, check that it is out
#                                     and have GitHub make the ISO of it
#   utils/publish.sh iso VERSION      only the ISO, of a version that is out
#   utils/publish.sh build VERSION    have GitHub build this commit
#   utils/publish.sh status [VERSION] where that stands (--json for the window)
#   utils/publish.sh VERSION          check what was built, sign it (asks for the
#                                     laptop's password) and publish it
#   utils/publish.sh forget           remove the stored passwords
#
#   --channel stable|early            which computers get it (stable)
#   --yes                             do not ask again before uploading
set -euo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
REPO_NAME="${FORGE_GITHUB_REPO:-abhijiths1998/forge-os}"
die() { echo "publish: $*" >&2; exit 1; }
# Where the helper and its record are; a test points these into its own folder.
state_root=""
[[ $REPO_NAME != test/* ]] || state_root=${FORGE_PUBLISH_TEST_ROOT:-}
helper=$state_root/usr/local/lib/forge-publish/helper

command=${1:-status}
shift || true
channel=stable json=0 yes=() version=""
while (($#)); do
    case $1 in
        --channel) channel=$2; shift ;;
        --json) json=1 ;;
        --yes) yes=(--yes) ;;
        -*) die "unknown option $1" ;;
        *) [[ -z $version ]] || die "one version"; version=$1 ;;
    esac
    shift
done
[[ $channel == stable || $channel == early ]] || die "--channel is stable or early"

# The ISO of a published version, from its own tag (.github/workflows/iso.yml).
start_iso() {
    gh workflow run iso.yml --repo "$REPO_NAME" --ref "v$version" -f "release=$version" >/dev/null || return 1
    echo "GitHub is making the ISO of Forge $version: https://github.com/$REPO_NAME/actions/workflows/iso.yml"
}

# The Publish window, built from this checkout and added to the launcher.
build_window() {
    echo "==> building the window"
    local window="$ROOT/utils/publish/window" data="${XDG_DATA_HOME:-$HOME/.local/share}"
    (cd "$window" && flutter build linux --release --no-tree-shake-icons)
    mkdir -p "$data/forge-publish/window" "$data/applications"
    cp -R "$window"/build/linux/*/release/bundle/. "$data/forge-publish/window/"
    cat >"$data/applications/org.forgeos.publish.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Publish Forge
Comment=Publish a release of Forge OS
Exec=env "FORGE_PUBLISH_CHECKOUT=$ROOT" "$data/forge-publish/window/forge_publish"
Icon=system-software-update
Categories=Development;
DESKTOP
}

case $command in
    -h | --help) sed -n '2,20p' "$0"; exit 0 ;;
    [0-9]*)
        [[ -z $version ]] || die "one version"
        exec "$ROOT/utils/release.sh" "$command" --from-github --channel "$channel" "${yes[@]}"
        ;;
esac
[[ -z $version || $version =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "not a version: $version"

# Tests use a "test/" repository; there gh is a stand-in, never the real one.
if [[ $REPO_NAME == test/* ]]; then
    [[ -x ${FORGE_PUBLISH_TEST_BIN:-}/gh ]] || die "no stand-in for gh (FORGE_PUBLISH_TEST_BIN)"
    PATH="$FORGE_PUBLISH_TEST_BIN:$PATH"
    [[ $command == status || $command == build || $command == auto ]] || die "not in a test"
fi
# shellcheck disable=SC2329 # the same checks release.sh makes
on_origin() {
    git -C "$ROOT" fetch --quiet origin 2>/dev/null || return 2
    [[ -n $(git -C "$ROOT" branch -r --contains "$1" --list 'origin/*') ]] ||
        { refs=$(git -C "$ROOT" ls-remote origin) && grep -q "^$1" <<<"$refs"; }
}
runs_of() { # commit
    gh run list --repo "$REPO_NAME" --workflow release.yml --commit "$1" --limit 30 \
        --json databaseId,status,conclusion,url,displayTitle 2>/dev/null
}

# Where the list of commits to read begins: "commit<TAB>in words", or nothing.
# Never from what GitHub calls the newest release, which whoever has the account
# can move: from the record the helper keeps of what it last signed, else from
# the signed update list.
since() {
    local v="" c="" record=$state_root/var/lib/forge-publish/signed-$channel dir tool f
    if [[ -r $record ]]; then
        read -r _ _ v c <"$record" || true
        if [[ $c =~ ^[0-9a-f]{40}$ ]] && git -C "$ROOT" cat-file -e "$c^{commit}" 2>/dev/null; then
            printf '%s\tsince Forge %s, last signed here\n' "$c" "$v"
        fi
        return 0
    fi
    for tool in "${FORGE_RELEASE_TOOL:-}" "$state_root/usr/local/lib/forge-publish/rekindle-release" \
        "$ROOT/apps/rekindle/build/cargo/release/rekindle-release"; do
        [[ -z $tool || ! -x $tool ]] || break
    done
    [[ -x $tool ]] || return 0
    dir=$(mktemp -d) || return 0
    if gh release download feed --repo "$REPO_NAME" --dir "$dir" \
        --pattern "channel-$channel.json" --pattern "channel-$channel.json.minisig" >/dev/null 2>&1 &&
        f=$(jq -r .tag "$dir/channel-$channel.json") && [[ $f =~ ^v[0-9.]+$ ]] &&
        gh release download "$f" --repo "$REPO_NAME" --dir "$dir" \
            --pattern release.json --pattern release.json.minisig --pattern forge-os.db >/dev/null 2>&1 &&
        "$tool" check-previous "$dir" "$channel" "$ROOT"/apps/rekindle/data/keys/*.pub >/dev/null 2>&1; then
        v=$(jq -r .version "$dir/release.json")
        # Where its notes were first written, in this history: no tag to move.
        # Earlier than the release itself, so nothing is left out.
        c=$(git -C "$ROOT" log --diff-filter=A --format=%H -- "docs/releases/$v.txt" | tail -n1)
        [[ -z $c ]] || printf '%s\tsince the notes of Forge %s, which the signed update list names\n' "$c" "$v"
    fi
    rm -f "${dir:?}"/*
    rmdir "$dir"
}

case $command in
    setup)
        [[ -z $version ]] || die "setup takes no version"
        for f in "$HOME/.config/forge-release/forge.key" "$ROOT/packages/forge-keyring/forge.gpg"; do
            [[ -e $f ]] || die "no $f: make the keys first (docs/PUBLISHING.md)"
        done
        commit=$(git -C "$ROOT" rev-parse HEAD)
        on_origin "$commit" || die "commit ${commit:0:12} is not on GitHub: push it first"
        build_window
        echo "==> the signing helper and the passwords (sudo asks for this computer's password)"
        # As the commit has it, not as the file is now: what runs as root is
        # what you can read on GitHub.
        script=$(git -C "$ROOT" show "$commit:utils/publish/install.sh") || die "commit ${commit:0:12} has no setup"
        sudo -- /usr/bin/bash -p -c "$script" forge-publish-setup install "$commit" "$HOME/.config/forge-release" "$REPO_NAME"
        ;;
    window) build_window ;;
    forget)
        installed=/usr/local/lib/forge-publish/install.sh
        [[ -x $installed ]] || die "nothing is set up here"
        sudo -- "$installed" forget
        ;;
    build)
        [[ -n $version ]] || die "build which version?"
        head=$(git -C "$ROOT" rev-parse HEAD)
        git -C "$ROOT" cat-file -e "HEAD:docs/releases/$version.txt" 2>/dev/null ||
            die "write docs/releases/$version.txt and commit it first: it is what users read"
        on_origin "$head" || die "commit ${head:0:12} is not on GitHub: push it first"
        # A tag is never moved: a second try takes the next name.
        tags=$(git -C "$ROOT" ls-remote --tags origin "build-$version" "build-$version+*") ||
            die "GitHub cannot be reached"
        tag="build-$version"
        [[ $channel == stable ]] || tag+="-$channel"
        n=1 name=$tag
        while grep -q "refs/tags/${name//+/[+]}\$" <<<"$tags"; do
            if grep -q "^${head}[[:space:]]refs/tags/${name//+/[+]}\$" <<<"$tags"; then
                failed=$(runs_of "$head" | jq -r --arg t "$name" \
                    '[.[] | select(.status == "completed" and .conclusion != "success" and .displayTitle == "Release " + $t)][0].databaseId // empty')
                [[ -n $failed ]] || { echo "GitHub was already asked to build this ($name)."; exit 0; }
            fi
            name="$tag+$((++n))"
        done
        git -C "$ROOT" push origin "$head:refs/tags/$name"
        echo "GitHub is building Forge $version from ${head:0:12}. It takes a while."
        ;;
    auto)
        [[ -n $version ]] || die "publish which version?"
        head=$(git -C "$ROOT" rev-parse HEAD)
        every=30 release=("$ROOT/utils/release.sh")
        [[ $REPO_NAME != test/* ]] || every=0 release=("$FORGE_PUBLISH_TEST_BIN/release")
        tell() { # a message on the desktop, for whoever is doing something else
            ! command -v notify-send >/dev/null || notify-send -a "Publish Forge" "$1" "$2" 2>/dev/null || true
        }
        look() {
            local s
            s=$("$ROOT/utils/publish.sh" status "$version" --channel "$channel" --json) || s='{}'
            IFS=$'\t' read -r build url published setup <<<"$(jq -r '[.build // "unknown", .url // "" | if . == "" then "-" else . end] + [.published, .setup | tostring] | @tsv' <<<"$s")"
        }
        look
        [[ $published != true ]] || die "Forge $version is already published"
        [[ $setup == true ]] || die "not set up yet: run utils/publish.sh setup"
        old="" looks=0
        if [[ $build == none || $build == failed ]]; then
            # A run that failed before stays the newest until GitHub starts the next.
            [[ $build == none ]] || old=$url
            "$ROOT/utils/publish.sh" build "$version" --channel "$channel"
            build=waiting
        fi
        [[ $build == ready ]] || echo "==> GitHub is building and testing Forge $version"
        while [[ $build != ready ]]; do
            sleep "$every"
            # What gets signed is what was asked for, not what came after it.
            [[ $(git -C "$ROOT" rev-parse HEAD) == "$head" ]] ||
                die "this checkout has moved on from ${head:0:12}: nothing was signed. Press the button again for the new commit"
            look
            if [[ $build == failed && $url != "$old" ]]; then
                tell "Forge $version was not published" "The build on GitHub failed."
                die "the build on GitHub failed: $url"
            fi
            if [[ $build == none || $build == failed ]]; then
                ((++looks < 20)) || die "GitHub did not start the build: look at the Actions page"
            fi
        done
        tell "Forge $version is built and tested" "Enter this computer's password to sign and publish it."
        "${release[@]}" "$version" --from-github --channel "$channel" --yes || {
            tell "Forge $version was not published" "Publish Forge says why."
            exit 1
        }
        echo "==> checking that computers are offered it"
        for ((n = 0; n < 10; n++)); do
            listed=$(gh release download feed --repo "$REPO_NAME" --pattern "channel-$channel.json" --output - 2>/dev/null |
                jq -r .version) || listed=""
            [[ $listed != "$version" ]] || break
            sleep "$((every / 3))"
        done
        [[ $listed == "$version" ]] || die "it was uploaded, but the update list says ${listed:-nothing}, not $version"
        tell "Forge $version is out" "Every Forge computer is offered it now."
        echo "Forge $version is out."
        # For new computers, with the very packages that were just published. The
        # update is out whatever becomes of it.
        if [[ $channel == stable ]]; then
            start_iso || echo "The ISO was not started. Later: utils/publish.sh iso $version" >&2
        fi
        ;;
    iso)
        [[ -n $version ]] || die "the ISO of which version?"
        start_iso || die "GitHub did not start the ISO of Forge $version: is it published?"
        ;;
    status)
        head=$(git -C "$ROOT" rev-parse HEAD)
        branch=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)
        dirty=false
        [[ -z $(git -C "$ROOT" status --porcelain -- apps packages de games) ]] || dirty=true
        mapfile -t versions < <(cd "$ROOT/docs/releases" 2>/dev/null &&
            for f in *.txt; do [[ -e $f ]] && echo "${f%.txt}"; done | sort -Vr)
        version=${version:-${versions[0]:-}}
        notes=""
        [[ -z $version ]] || notes=$(git -C "$ROOT" show "HEAD:docs/releases/$version.txt" 2>/dev/null || true)
        ready=false
        [[ ! -x $helper ]] || ready=true
        pushed=true build=unknown message="GitHub cannot be reached." url="" published=false code=0
        on_origin "$head" || code=$?
        if ((code == 1)); then
            pushed=false build=none message="This commit is not on GitHub yet: push it first."
        elif ((code == 0)) && runs=$(runs_of "$head"); then
            title="Release build-$version"
            [[ $channel == stable ]] || title+="-$channel"
            # The newest run for this version; its name is the tag, or the input.
            run=$(jq -c --arg t "$title" \
                '[.[] | select(.displayTitle == $t or (.displayTitle | startswith($t + "+")))][0] // empty' <<<"$runs")
            url=$(jq -r '.url // empty' <<<"${run:-null}")
            case $(jq -r '"\(.status) \(.conclusion)"' <<<"${run:-null}") in
                "null null") build=none message="Not built yet." ;;
                "completed success") build=ready message="Built and tested on GitHub." ;;
                completed\ *) build=failed message="The build on GitHub failed." ;;
                *) build=running message="GitHub is building and testing it." ;;
            esac
        fi
        if [[ -n $version ]] &&
            [[ $(gh release view "v$version" --repo "$REPO_NAME" --json isDraft --jq .isDraft 2>/dev/null) == false ]]; then
            published=true
        fi
        since="" changes=""
        IFS=$'\t' read -r from since < <(since) || true
        [[ -z $since ]] || changes=$(git -C "$ROOT" log --no-decorate --format='%h %an: %s' "$from..HEAD")
        if ((json)); then
            jq -n --arg version "$version" --arg versions "${versions[*]}" --arg commit "$head" --arg branch "$branch" \
                --argjson pushed "$pushed" --argjson dirty "$dirty" --arg notes "$notes" --arg build "$build" \
                --arg message "$message" --arg url "$url" --argjson published "$published" --argjson setup "$ready" \
                --arg since "$since" --arg changes "$changes" \
                '{version: $version, versions: ($versions | split(" ") | map(select(length > 0))), commit: $commit,
                  branch: $branch, pushed: $pushed, dirty: $dirty, notes: $notes, build: $build, message: $message,
                  url: $url, published: $published, setup: $setup, since: $since, changes: $changes}'
        else
            echo "Forge ${version:-?} from ${head:0:12} ($branch): $message"
            [[ $published == false ]] || echo "It is already published."
            [[ $dirty == false ]] || echo "Uncommitted changes are not in it."
            [[ $ready == true ]] || echo "Not set up yet: utils/publish.sh setup"
        fi
        ;;
    *) die "unknown command $command (--help)" ;;
esac
