#!/usr/bin/bash -p
# The part of "utils/publish.sh setup" and "forget" that runs as the
# administrator (through sudo).
#
#   install.sh install CHECKOUT KEY-FOLDER SIGNING-TOOL GITHUB-REPOSITORY
#   install.sh forget
#
# install puts the helper, the tool, the polkit action and copies of the
# publisher's (still password-locked) keys where only root can change them,
# asks both key passwords on the terminal, tries them, and keeps them encrypted
# by systemd-creds to this computer's TPM and host key.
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

# For the tests, as in helper.sh.
R=${FORGE_PUBLISH_TEST_ROOT:-}
if [[ -n $R ]]; then
    ! real_root || die "test mode never runs as root"
    creds=$R/bin/systemd-creds
    [[ -x $creds ]] || die "test mode without stand-ins"
else
    ((EUID == 0)) || die "run utils/publish.sh setup (or forget): it asks for the password itself"
    export PATH=/usr/bin
    creds=/usr/bin/systemd-creds
fi

lib=$R/usr/local/lib/forge-publish conf=$R/etc/forge-publish state=$R/var/lib/forge-publish
policy=$R/usr/share/polkit-1/actions/org.forgeos.publish.policy

# Only what install made. The record of what was signed stays.
forget() {
    rm -f "$conf"/minisign.cred "$conf"/gpg.cred "$conf"/forge.key "$conf"/forge.gpg "$conf"/forge-trusted \
        "$conf"/signing.pub "$conf"/repository "$conf"/keys/*.pub "$conf"/gnupg/private-keys-v1.d/*.key \
        "$lib"/helper "$lib"/shared.sh "$lib"/rekindle-release "$policy"
    local d
    for d in "$conf/gnupg/private-keys-v1.d" "$conf/gnupg" "$conf/keys" "$conf" "$lib"; do
        [[ ! -d $d ]] || rmdir "$d"
    done
}

case ${1:-} in
    forget)
        (($# == 1)) || die "usage: install.sh forget"
        forget
        echo "The stored passwords, the key copies and the helper are removed."
        exit 0
        ;;
    install) (($# == 5)) || die "usage: install.sh install CHECKOUT KEY-FOLDER SIGNING-TOOL REPOSITORY" ;;
    *) die "install or forget" ;;
esac
checkout=$2 from=$3 tool=$4 repo=$5
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "not a repository: $repo"
[[ -r $from/forge.key ]] || die "no release key at $from/forge.key"
keys=("$from"/gnupg/private-keys-v1.d/*.key)
((${#keys[@]})) || die "no package key in $from/gnupg (utils/make-package-key.sh)"
keyring=$checkout/packages/forge-keyring
pub=$checkout/apps/rekindle/data/keys
[[ -r $pub/forge.pub && -r $keyring/forge.gpg && -r $keyring/forge-trusted ]] ||
    die "the public keys are not in $checkout"
[[ -x $tool ]] || die "no signing tool at $tool"

install -d -m755 "$lib" "${policy%/*}"
install -d -m700 "$conf" "$conf/keys" "$conf/gnupg" "$conf/gnupg/private-keys-v1.d" "$state"
install -m755 "$checkout/utils/publish/helper.sh" "$lib/helper"
sed -n "/^# >>> shared/,/^# <<< shared/p" "$checkout/utils/release.sh" >"$lib/shared.sh"
grep -q "^check_build()" "$lib/shared.sh" || die "no shared block in $checkout/utils/release.sh"
chmod 644 "$lib/shared.sh"
install -m755 "$tool" "$lib/rekindle-release"
install -m644 "$checkout/utils/publish/forge-publish.policy" "$policy"
install -m600 "$from/forge.key" "$conf/forge.key"
install -m600 "${keys[@]}" "$conf/gnupg/private-keys-v1.d/"
install -m644 "$keyring/forge.gpg" "$keyring/forge-trusted" "$conf/"
install -m644 "$pub"/*.pub "$conf/keys/"
install -m644 "$pub/forge.pub" "$conf/signing.pub"
echo "$repo" >"$conf/repository"

work=$(mktemp -d "$state/setup.XXXXXX")
done_well=0
cleanup() {
    [[ ! -d $work/gnupg ]] || gpgconf --homedir "$work/gnupg" --kill all 2>/dev/null || true
    rm -rf "$work"
    # A setup that failed leaves no half of itself.
    ((done_well)) || { forget; echo "publish setup: nothing was stored" >&2; }
}
trap cleanup EXIT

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
    printf '%s' "$2" | "$creds" encrypt --with-key=host+tpm2 --name="forge-$1" - "$conf/$1.cred" ||
        die "systemd-creds could not keep the password"
    chmod 600 "$conf/$1.cred"
}

echo "test" >"$work/trial"
word=$(ask "Password of the release key ($from/forge.key): ")
REKINDLE_KEY_PASSWORD=$word "$lib/rekindle-release" sign "$conf/forge.key" "$work/trial" ||
    die "that password does not open the release key"
# The key has to be the one computers trust: both name the same key id.
id() { sed -n 2p "$1" | base64 -d | head -c 10 | tail -c 8 | od -An -tx1; }
[[ $(id "$work/trial.minisig") == "$(id "$conf/signing.pub")" ]] ||
    die "that key is not the one whose public half is apps/rekindle/data/keys/forge.pub"
store minisign "$word"

word=$(ask "Password of the package key (gpg): ")
fingerprint=$(head -1 "$conf/forge-trusted" | cut -d: -f1)
g=$work/gnupg
mkdir -m 700 "$g" "$g/private-keys-v1.d"
cp "$conf"/gnupg/private-keys-v1.d/*.key "$g/private-keys-v1.d/"
gpg --homedir "$g" --batch --quiet --import "$conf/forge.gpg"
gpg --homedir "$g" --batch --pinentry-mode loopback --passphrase-fd 4 --local-user "$fingerprint" \
    --detach-sign --output "$work/trial.sig" "$work/trial" 4< <(printf '%s\n' "$word") ||
    die "that password does not open the package key"
store gpg "$word"
unset word
done_well=1
echo "Stored. Publishing now asks only for this computer's password."
