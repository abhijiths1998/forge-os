#!/usr/bin/env bash
# Run once by whoever publishes Forge: makes the key that packages are signed
# with. gpg asks for its password. The private half stays in
# ~/.config/forge-release/gnupg (back that folder up); only the public half is
# written into the repository, in packages/forge-keyring/, to be committed.
# It never replaces a key that is there.
#
#   utils/make-package-key.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
home="${FORGE_PACKAGE_KEY_HOME:-$HOME/.config/forge-release/gnupg}"
out="$ROOT/packages/forge-keyring"

die() { echo "make-package-key: $*" >&2; exit 1; }
[[ -d $out ]] || die "no $out"
[[ ! -e $out/forge.gpg && ! -e $out/forge-trusted ]] || die "the repository has a key already ($out); it is not replaced"
[[ ! -e $home ]] || die "$home exists already; it is not touched"

mkdir -p "$(dirname "$home")"
mkdir -m 700 "$home"
GPG_TTY=$(tty || true)
export GPG_TTY
# No expiry: an expired key would stop `pacman -Sy` on every computer.
if ! gpg --homedir "$home" --quick-generate-key "Forge OS packages <packages@forge-os.invalid>" ed25519 sign never; then
    gpgconf --homedir "$home" --kill all || true
    rm -rf "$home"
    die "no key was made"
fi
fingerprint=$(gpg --homedir "$home" --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" { print $10; exit }')
[[ -n $fingerprint ]] || die "the new key cannot be read"
gpg --homedir "$home" --batch --export "$fingerprint" >"$out/forge.gpg"
printf '%s:4:\n' "$fingerprint" >"$out/forge-trusted"
gpgconf --homedir "$home" --kill all || true
echo
echo "Key $fingerprint made. Back up $home, then commit:"
echo "  git add packages/forge-keyring/forge.gpg packages/forge-keyring/forge-trusted"
