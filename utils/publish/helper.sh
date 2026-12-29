#!/usr/bin/bash -p
# The only thing that signs with the stored passwords. Installed, with the shared
# part of release.sh, the signing tool and the keys, by utils/publish/install.sh, where
# only root can change them; started by pkexec, which asks for the laptop's
# password every time and shows the command line: version and commit.
#
#   helper sign VERSION COMMIT CHANNEL   < build and previous release (tar)
#                                        > what was signed (tar)
#
# It takes nothing on trust from the account that calls it. Signed is only what
# GitHub attests the release workflow built from COMMIT, together with files of
# the release before, itself signed; the database and the lists are made here.
set -euo pipefail
shopt -s nullglob
umask 077
ulimit -c 0

die() { echo "publish helper: $*" >&2; exit 1; }

# Whether this is the computer's own administrator, and not merely uid 0 in a
# user namespace (the tests'), which can do nothing its owner could not.
real_root() {
    local inside outside _
    ((EUID == 0)) || return 1
    read -r inside outside _ </proc/self/uid_map || return 0
    ((inside != 0 || outside == 0))
}

# For the tests: a folder that stands for /, with stand-ins in bin/. pkexec
# clears the environment, and as root this is refused.
R=${FORGE_PUBLISH_TEST_ROOT:-}
if [[ -n $R ]]; then
    ! real_root || die "test mode never runs as root"
    gh=$R/bin/gh creds=$R/bin/systemd-creds
    [[ -x $gh && -x $creds ]] || die "test mode without stand-ins"
else
    ((EUID == 0)) || die "runs only through pkexec"
    export PATH=/usr/bin
    gh=/usr/bin/gh creds=/usr/bin/systemd-creds
fi
export LC_ALL=C.UTF-8

here=$(dirname "$(readlink -f "$0")")
# shellcheck source=/dev/null # written by install.sh from release.sh
source "$here/shared.sh"
tool=$here/rekindle-release
conf=$R/etc/forge-publish state=$R/var/lib/forge-publish

(($# == 4)) && [[ $1 == sign ]] || die "usage: helper sign VERSION COMMIT CHANNEL"
version=$2 commit=$3 channel=$4
[[ $version =~ ^[0-9]{1,6}(\.[0-9]{1,6}){0,3}$ ]] || die "not a version"
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "not a commit"
[[ $channel == stable || $channel == early ]] || die "not a channel"

# Standard output carries only the signed files.
exec 3>&1 1>&2
[[ -r $conf/minisign.cred && -r $conf/gpg.cred ]] || die "no stored passwords: run utils/publish.sh setup"
repo=$(<"$conf/repository")
keys=("$conf"/keys/*.pub)
fingerprint=$(head -1 "$conf/forge-trusted" | cut -d: -f1)

mkdir -p "$state/home"
exec 9>"$state/lock"
flock -n 9 || die "another release is being signed"
work=$(mktemp -d "$state/work.XXXXXX")
cleanup() {
    [[ ! -d $work/gnupg ]] || gpgconf --homedir "$work/gnupg" --kill all 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
export HOME=$state/home XDG_CACHE_HOME=$state/home/cache XDG_CONFIG_HOME=$state/home/config \
    XDG_DATA_HOME=$state/home/data XDG_STATE_HOME=$state/home/state

# Flat, ordinary files only: the caller's folders are never opened by root.
# Read through standard input, where tar unpacks no compression.
head -c $((4 << 30)) >"$work/in.tar"
tar -tf - <"$work/in.tar" >"$work/names" || die "what was sent is not readable"
tar --numeric-owner -tvf - <"$work/in.tar" >"$work/list" || die "what was sent is not readable"
! grep -qvE '^[A-Za-z0-9][A-Za-z0-9._+-]*$' "$work/names" || die "a file with a path or an odd name was sent"
[[ -z $(sort "$work/names" | uniq -d) ]] || die "a file was sent twice"
! grep -qv '^-' "$work/list" || die "something other than a plain file was sent"
# A sparse entry would unpack to more than was sent. (Owners as numbers: a
# name with a space in it would move the size to another column.)
total=$(awk '{ s += $3 } END { printf "%.0f", s }' "$work/list")
((total <= $(stat -c %s "$work/in.tar"))) || die "the files would unpack to more than was sent"
mkdir "$work/build" "$work/prev" "$work/kept" "$work/sigs" "$work/out"
tar -xf - -C "$work/build" --no-same-owner --no-same-permissions <"$work/in.tar"
rm "$work/in.tar"
b=$work/build
[[ -f $b/build.json && -f $b/bundle.jsonl ]] || die "no build, or no attestation, was sent"
mv "$b/bundle.jsonl" "$work/bundle.jsonl"
for f in release.json release.json.minisig forge-os.db "channel-$channel.json" "channel-$channel.json.minisig"; do
    [[ ! -f $b/$f ]] || mv "$b/$f" "$work/prev/"
done
for f in "$b"/*.sig; do mv "$f" "$work/sigs/"; done

verify_attestation "$gh" "$b/build.json" "$work/bundle.jsonl" "$repo" "$commit" ||
    die "GitHub does not attest that this was built from commit ${commit:0:12} of $repo by $WORKFLOW"

# The release before, believed by its signature.
prev="" listed=0
if [[ -f $work/prev/release.json ]]; then
    "$tool" check-previous "$work/prev" "$channel" "${keys[@]}" ||
        die "the previous release is not the one that was signed"
    prev=$work/prev/release.json
    listed=$(jq -r .serial "$work/prev/channel-$channel.json")
    before=$(jq -r .version "$prev")
    (($(vercmp "$version" "$before") > 0)) || die "$version is not newer than the published $before"
fi
# What was last signed here, which no other program of the account can change:
# the serial signed, the published serial seen then, version and commit. A
# signing whose upload never happened leaves the published serial where it was:
# that one is taken again, as long as the version does not go down. An older one
# never is.
last=0 seen=0 last_version="" last_commit=""
[[ ! -f $state/signed-$channel ]] || read -r last seen last_version last_commit <"$state/signed-$channel"
if [[ -n $last_version ]]; then
    ((seen == 0)) || [[ -n $prev ]] || die "something was released from here before: the release before has to be sent"
    ((listed >= seen)) ||
        die "the published list (serial $listed) is older than the last one seen here ($seen): someone may have put it back"
    (($(vercmp "$version" "$last_version") >= 0)) || die "$version is not newer than $last_version, which was signed here"
    # What was signed last did get published: the next one has to be higher.
    ((listed < last)) || (($(vercmp "$version" "$last_version") > 0)) || [[ $commit == "$last_commit" ]] ||
        die "$version is not newer than $last_version, which was signed here"
fi

# Files the release before had go beside the build, not into it.
if [[ -n $prev ]]; then
    while read -r name hash _; do
        [[ -f $b/$name && $(sum "$b/$name") == "$hash" ]] || die "$name, kept from before, is missing or changed"
        mv "$b/$name" "$work/kept/"
    done < <(kept_files "$b/build.json" "$prev")
fi
check_build "$b" "$version" "$commit" "$repo" "$channel" || die "refused"
check_fits "$b" "$prev" || die "refused"

get() { jq -r "$1" "$b/build.json"; }
jq -r '.built | to_entries[] | "\(.key) \(.value)"' "$b/build.json" >"$work/built"
jq -r '.keep | to_entries[] | "\(.key) \(.value)"' "$b/build.json" >"$work/keep"
read -r -a names <<<"$(get '.names | join(" ")')"
serial=$(date +%s)
((serial > last)) || serial=$((last + 1))
((serial > listed)) || serial=$((listed + 1))
tag=v$version out=$work/out

cp "$b"/*.pkg.tar.zst "$out/"
assemble_db "$out" "${prev:+$work/prev}" "${names[@]}"
"$tool" manifest "$out" "version=$version" "min-from=$(get .min_from)" "tag=$tag" "notes=$b/notes.txt" \
    "optional=$(get '.optional | join(" ")')" "live=$(get '.live | join(" ")')" "previous=${prev:--}" \
    "built=$work/built" "keep=$work/keep"
carry=()
[[ -z $prev ]] || carry=("$work/prev/channel-$channel.json")
# The list of bad versions goes on; --bad and --urgent are for release.sh.
"$tool" channel "$out" "$channel" "$serial" 60 "$tag" "$out/release.json" - "" "${carry[@]}"
packages=("$out"/*.pkg.tar.zst "$work"/kept/*.pkg.tar.zst)
db_matches "$out/forge-os.db" "${packages[@]}" || die "refused"

echo "publish helper: signing Forge $version, commit ${commit:0:12}, $channel, ${#packages[@]} packages"
word=$("$creds" decrypt --name=forge-minisign "$conf/minisign.cred" -) || die "the stored password cannot be opened"
REKINDLE_KEY_PASSWORD=$word "$tool" sign "$conf/forge.key" "$out/release.json" "$out/channel-$channel.json" ||
    die "the release key did not open: run utils/publish.sh setup again"
"$tool" verify "$conf/signing.pub" "$out" "$channel" "$(get .min_from)"

word=$("$creds" decrypt --name=forge-gpg "$conf/gpg.cred" -) || die "the stored password cannot be opened"
g=$work/gnupg
mkdir -m 700 "$g" "$g/private-keys-v1.d"
cp "$conf"/gnupg/private-keys-v1.d/*.key "$g/private-keys-v1.d/"
gpg --homedir "$g" --batch --quiet --import "$conf/forge.gpg"
for f in "${packages[@]}" "$out/forge-os.db"; do
    name=${f##*/}
    # A signature that fits is used again: the same file keeps the same one.
    if [[ -f $work/sigs/$name.sig && $f == *.pkg.tar.zst ]]; then
        cp "$work/sigs/$name.sig" "$f.sig"
        ! good_signature "$conf/forge.gpg" "$fingerprint" "$f" || { mv -n "$f.sig" "$out/" 2>/dev/null || true; continue; }
        rm "$f.sig"
    fi
    gpg --homedir "$g" --batch --pinentry-mode loopback --passphrase-fd 4 --local-user "$fingerprint" \
        --detach-sign --output "$f.sig" "$f" 4< <(printf '%s\n' "$word") || die "$name could not be signed"
    good_signature "$conf/forge.gpg" "$fingerprint" "$f" || die "the signature of $name does not fit the public key"
    [[ $f.sig == "$out/$name.sig" ]] || mv "$f.sig" "$out/"
done
unset word

echo "$serial $listed $version $commit" >"$state/signed-$channel.new"
# Readable: the window lists what came after this commit.
chmod 644 "$state/signed-$channel.new"
mv "$state/signed-$channel.new" "$state/signed-$channel"
cd "$out"
tar -cf - release.json release.json.minisig "channel-$channel.json" "channel-$channel.json.minisig" \
    forge-os.db ./*.sig | cat >&3
