#!/usr/bin/env bash
# Publishing a release in one click (docs/PUBLISHING.md): GitHub builds it, this
# computer checks and signs it. Only the publisher needs this.
#
#   utils/publish.sh setup            once: keep the key passwords (sudo), and
#                                     add the Publish window to the launcher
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
helper=/usr/local/lib/forge-publish/helper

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

case $command in
    -h | --help) sed -n '2,16p' "$0"; exit 0 ;;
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
    [[ $command == status || $command == build ]] || die "not in a test"
fi
# shellcheck disable=SC2329 # the same checks release.sh makes
on_origin() {
    git -C "$ROOT" fetch --quiet origin 2>/dev/null || return 2
    [[ -n $(git -C "$ROOT" branch -r --contains "$1" --list 'origin/*') ]] ||
        git -C "$ROOT" ls-remote origin | grep -q "^$1"
}
runs_of() { # commit
    gh run list --repo "$REPO_NAME" --workflow release.yml --commit "$1" --limit 30 \
        --json databaseId,status,conclusion,url,displayTitle 2>/dev/null
}

case $command in
    setup)
        [[ -z $version ]] || die "setup takes no version"
        for f in "$HOME/.config/forge-release/forge.key" "$ROOT/packages/forge-keyring/forge.gpg"; do
            [[ -e $f ]] || die "no $f: make the keys first (docs/PUBLISHING.md)"
        done
        echo "==> building the signing tool and the window"
        cargo build --quiet --release --locked --features release --bin rekindle-release \
            --manifest-path "$ROOT/apps/rekindle/Cargo.toml" --target-dir "$ROOT/apps/rekindle/build/cargo"
        window="$ROOT/utils/publish/window"
        (cd "$window" && flutter build linux --release --no-tree-shake-icons)
        data="${XDG_DATA_HOME:-$HOME/.local/share}"
        mkdir -p "$data/forge-publish/window" "$data/applications"
        cp -r "$window"/build/linux/*/release/bundle/. "$data/forge-publish/window/"
        cat >"$data/applications/org.forgeos.publish.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Publish Forge
Comment=Publish a release of Forge OS
Exec=env "FORGE_PUBLISH_CHECKOUT=$ROOT" "$data/forge-publish/window/forge_publish"
Icon=system-software-update
Categories=Development;
DESKTOP
        echo "==> the signing helper and the passwords (sudo asks for this computer's password)"
        sudo -- "$ROOT/utils/publish/install.sh" install "$ROOT" "$HOME/.config/forge-release" \
            "$ROOT/apps/rekindle/build/cargo/release/rekindle-release" "$REPO_NAME"
        ;;
    forget)
        sudo -- "$ROOT/utils/publish/install.sh" forget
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
        last=$(gh release view --repo "$REPO_NAME" --json tagName --jq .tagName 2>/dev/null || true)
        changes=""
        [[ -z $last ]] || changes=$(git -C "$ROOT" log --no-decorate --format='%h %an: %s' "$last..HEAD" 2>/dev/null || true)
        if ((json)); then
            jq -n --arg version "$version" --arg versions "${versions[*]}" --arg commit "$head" --arg branch "$branch" \
                --argjson pushed "$pushed" --argjson dirty "$dirty" --arg notes "$notes" --arg build "$build" \
                --arg message "$message" --arg url "$url" --argjson published "$published" --argjson setup "$ready" \
                --arg last "$last" --arg changes "$changes" \
                '{version: $version, versions: ($versions | split(" ") | map(select(length > 0))), commit: $commit,
                  branch: $branch, pushed: $pushed, dirty: $dirty, notes: $notes, build: $build, message: $message,
                  url: $url, published: $published, setup: $setup, last: $last, changes: $changes}'
        else
            echo "Forge ${version:-?} from ${head:0:12} ($branch): $message"
            [[ $published == false ]] || echo "It is already published."
            [[ $dirty == false ]] || echo "Uncommitted changes are not in it."
            [[ $ready == true ]] || echo "Not set up yet: utils/publish.sh setup"
        fi
        ;;
    *) die "unknown command $command (--help)" ;;
esac
