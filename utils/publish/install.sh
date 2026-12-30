#!/usr/bin/bash -p
# The part of "utils/publish.sh setup" and "forget" that runs as the
# administrator. setup runs this file as the named commit has it (not as the
# checkout has it now); a copy is installed for forget.
#
#   install.sh install COMMIT KEY-FOLDER GITHUB-REPOSITORY
#   install.sh forget
#
# install fetches COMMIT from GitHub into a folder of its own, shows it and asks,
# and takes everything from there: the helper, the public keys and the sources of
# the signing tool, which a throwaway account builds. Nothing of the checkout is
# used. The (still password-locked) keys are read with the caller's own rights.
# Only then are both key passwords asked on the terminal, tried, and kept
# encrypted by systemd-creds to this computer's TPM and host key. A setup that
# fails leaves the one before as it was.
set -euo pipefail
shopt -s nullglob
umask 022
ulimit -c 0

die() { echo "publish setup: $*" >&2; exit 1; }

# Whether this is the computer's own administrator, and not merely uid 0 in a
# user namespace (the tests'), which can do nothing its owner could not.
real_root() {
    local inside outside _
    ((EUID == 0)) || return 1
    read -r inside outside _ </proc/self/uid_map || return 0
    ((inside != 0 || outside == 0))
}

# For the tests, as in helper.sh: also where "GitHub" is.
R=${FORGE_PUBLISH_TEST_ROOT:-}
if [[ -n $R ]]; then
    ! real_root || die "test mode never runs as root"
    creds=$R/bin/systemd-creds run=$R/bin/systemd-run origin=${FORGE_PUBLISH_TEST_ORIGIN:-}
    [[ -x $creds && -x $run ]] || die "test mode without stand-ins"
    as_caller() { "$@"; }
else
    ((EUID == 0)) || die "run utils/publish.sh setup (or forget): it asks for the password itself"
    export PATH=/usr/bin
    creds=/usr/bin/systemd-creds run=/usr/bin/systemd-run origin=""
    as_caller() { setpriv --reuid="$SUDO_UID" --regid="$SUDO_GID" --clear-groups -- "$@"; }
fi
export LC_ALL=C.UTF-8

lib=$R/usr/local/lib/forge-publish conf=$R/etc/forge-publish state=$R/var/lib/forge-publish
policy=$R/usr/share/polkit-1/actions/org.forgeos.publish.policy
# The throwaway account's folder (systemd keeps it under private/).
build=$R/var/lib/forge-publish-build

# Folders only this script makes. The record of what was signed stays.
forget() {
    rm -rf "$conf" "$conf.new" "$conf.old" "$lib" "$lib.new" "$lib.old"
    rm -f "$policy" "$policy.new"
}

case ${1:-} in
    forget)
        (($# == 1)) || die "usage: install.sh forget"
        forget
        echo "The stored passwords, the key copies and the helper are removed."
        exit 0
        ;;
    install) (($# == 4)) || die "usage: install.sh install COMMIT KEY-FOLDER REPOSITORY" ;;
    *) die "install or forget" ;;
esac
commit=$2 from=$3 repo=$4
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "not a commit: $commit"
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "not a repository: $repo"
[[ -n $R ]] || [[ ${SUDO_UID:-0} =~ ^[1-9][0-9]*$ && ${SUDO_GID:-} =~ ^[0-9]+$ ]] ||
    die "run it through sudo from your own account"
[[ -z $R || -d $origin ]] || die "test mode without stand-ins"
origin=${origin:-https://github.com/$repo.git}

install -d -m755 "$state"
src="" work=""
cleanup() {
    [[ -z $work || ! -d $work/gnupg ]] || gpgconf --homedir "$work/gnupg" --kill all 2>/dev/null || true
    rm -rf ${src:+"$src"} ${work:+"$work"} "$build" "${build%/*}/private/${build##*/}" "$conf.new" "$lib.new"
    rm -f "$policy.new"
}
trap cleanup EXIT
# Readable by the account that builds, writable only by root.
src=$(mktemp -d "$R/var/lib/forge-publish-src.XXXXXX")
chmod 755 "$src"
work=$(mktemp -d "$state/setup.XXXXXX")

# git with no configuration but its own, in a repository root made.
git_() {
    env -i PATH="$PATH" HOME="$work" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
        git --git-dir="${repo_dir:-$work/git}" "$@"
}
# GitHub also hands out, by its number, a commit that only a fork has: it has to
# be on a branch of this repository. Only the history is fetched for that.
repo_dir=$work/branches
git_ init -q --bare
git_ fetch -q --filter=tree:0 "$origin" '+refs/heads/*:refs/heads/*' </dev/null || die "GitHub cannot be reached"
[[ -n $(git_ for-each-ref --contains "$commit" refs/heads 2>/dev/null) ]] ||
    die "commit ${commit:0:12} is on no branch of $repo on GitHub: push it first"
repo_dir=""
git_ init -q --bare
git_ fetch -q --depth=1 "$origin" "$commit" </dev/null || die "GitHub does not give commit ${commit:0:12} of $repo: push it first"
echo "From a branch of github.com/$repo:"
echo "  commit $commit"
git_ log -1 --format='  by %an, %ad%n  %s' "$commit" | tr -d '\000-\010\013-\037\177'
echo "The helper that will sign, and the public keys, are taken from exactly this."
if [[ -n $R ]]; then
    IFS= read -r answer || die "nothing was changed"
else
    IFS= read -rp "Type yes to install it: " answer </dev/tty || die "nothing was changed"
fi
[[ $answer == yes ]] || die "nothing was changed"

git_ archive "$commit" apps/rekindle utils packages/forge-keyring | tar -x -C "$src" --no-same-owner
[[ -z $(find "$src" -type l -print) ]] || die "the commit has a symbolic link where a file is expected"
keyring=$src/packages/forge-keyring
pub=$src/apps/rekindle/data/keys
[[ -f $pub/forge.pub && -f $keyring/forge.gpg && -f $keyring/forge-trusted ]] ||
    die "the public keys are not in commit ${commit:0:12}"

echo "==> building the signing tool (a few minutes)"
rm -rf "$build" "${build%/*}/private/${build##*/}"
# ExecPaths: systemd mounts such an account's folder noexec, and cargo runs the
# build scripts it makes there.
"$run" --wait --pipe --quiet --collect \
    -p DynamicUser=yes -p StateDirectory=forge-publish-build -p ExecPaths=/var/lib/forge-publish-build -p ProtectHome=yes -p PrivateTmp=yes -p NoNewPrivileges=yes \
    --working-directory="$src/apps/rekindle" \
    --setenv=HOME=/var/lib/forge-publish-build --setenv=CARGO_HOME=/var/lib/forge-publish-build/cargo \
    /usr/bin/cargo build --locked --release --features release --bin rekindle-release \
    --target-dir /var/lib/forge-publish-build/target </dev/null || die "the signing tool did not build"
built=$build/target/release/rekindle-release
[[ -f $built && $(readlink -f "$built") == "$(readlink -f "$build")/target/release/rekindle-release" ]] ||
    die "the signing tool did not build"

# Everything goes beside what is installed, and takes its place only at the end.
rm -rf "$conf.new" "$lib.new"
install -d -m755 "$lib.new" "${policy%/*}"
install -d -m700 "$conf.new" "$conf.new/keys" "$conf.new/gnupg" "$conf.new/gnupg/private-keys-v1.d"
install -m755 "$src/utils/publish/helper.sh" "$lib.new/helper"
install -m755 "$src/utils/publish/install.sh" "$lib.new/install.sh"
sed -n "/^# >>> shared/,/^# <<< shared/p" "$src/utils/release.sh" >"$lib.new/shared.sh"
grep -q "^check_build()" "$lib.new/shared.sh" || die "no shared block in utils/release.sh"
chmod 644 "$lib.new/shared.sh"
install -m755 "$built" "$lib.new/rekindle-release"
install -m644 "$src/utils/publish/forge-publish.policy" "$policy.new"
install -m644 "$keyring/forge.gpg" "$keyring/forge-trusted" "$conf.new/"
install -m644 "$pub"/*.pub "$conf.new/keys/"
install -m644 "$pub/forge.pub" "$conf.new/signing.pub"
echo "$repo" >"$conf.new/repository"

# The caller's keys, read as the caller: a link there shows root nothing.
take() { # file destination
    [[ -f $1 && ! -L $1 ]] || die "not a plain file: $1"
    (umask 077 && as_caller cat -- "$1" >"$2") || die "cannot read $1"
}
for d in "$from" "$from/gnupg" "$from/gnupg/private-keys-v1.d"; do
    [[ -d $d && ! -L $d ]] || die "not a folder: $d (utils/make-package-key.sh)"
done
take "$from/forge.key" "$conf.new/forge.key"
keys=("$from"/gnupg/private-keys-v1.d/*.key)
((${#keys[@]})) || die "no package key in $from/gnupg (utils/make-package-key.sh)"
for k in "${keys[@]}"; do take "$k" "$conf.new/gnupg/private-keys-v1.d/${k##*/}"; done

ask() { # prompt
    local answer
    if [[ -n $R ]]; then
        IFS= read -r answer || die "no password given"
    else
        IFS= read -rsp "$1" answer </dev/tty || die "no password given"
        echo >/dev/tty
    fi
    printf '%s' "$answer"
}
store() { # name password
    printf '%s' "$2" | "$creds" encrypt --with-key=host+tpm2 --name="forge-$1" - "$conf.new/$1.cred" ||
        die "systemd-creds could not keep the password"
    chmod 600 "$conf.new/$1.cred"
}

echo "test" >"$work/trial"
word=$(ask "Password of the release key ($from/forge.key): ")
REKINDLE_KEY_PASSWORD=$word "$lib.new/rekindle-release" sign "$conf.new/forge.key" "$work/trial" ||
    die "that password does not open the release key"
# The key has to be the one computers trust: both name the same key id.
id() { sed -n 2p "$1" | base64 -d | head -c 10 | tail -c 8 | od -An -tx1; }
[[ $(id "$work/trial.minisig") == "$(id "$conf.new/signing.pub")" ]] ||
    die "that key is not the one whose public half is apps/rekindle/data/keys/forge.pub"
store minisign "$word"

word=$(ask "Password of the package key (gpg): ")
fingerprint=$(head -1 "$conf.new/forge-trusted" | cut -d: -f1)
g=$work/gnupg
mkdir -m 700 "$g" "$g/private-keys-v1.d"
cp "$conf.new"/gnupg/private-keys-v1.d/*.key "$g/private-keys-v1.d/"
gpg --homedir "$g" --batch --quiet --import "$conf.new/forge.gpg"
gpg --homedir "$g" --batch --pinentry-mode loopback --passphrase-fd 4 --local-user "$fingerprint" \
    --detach-sign --output "$work/trial.sig" "$work/trial" 4< <(printf '%s\n' "$word") ||
    die "that password does not open the package key"
store gpg "$word"
unset word

# In place of the one before, with nothing of it left (a retired key too).
rm -rf "$conf.old" "$lib.old"
[[ ! -d $conf ]] || mv "$conf" "$conf.old"
[[ ! -d $lib ]] || mv "$lib" "$lib.old"
mv "$conf.new" "$conf"
mv "$lib.new" "$lib"
mv "$policy.new" "$policy"
rm -rf "$conf.old" "$lib.old"
echo "Stored. Publishing now asks only for this computer's password."
