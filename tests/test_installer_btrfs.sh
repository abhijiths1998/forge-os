#!/usr/bin/env bash
# The btrfs guard of the image, run as it is written: setup's refusal of an
# fstab without the subvolumes.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); air=$here/profile/airootfs
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

{ awk '/^# Every btrfs subvolume setup mounted/,/^fi$/' "$air/usr/local/bin/forge-postinstall.sh" | sed "s|/etc/fstab|$tmp/fstab|g"; echo 'echo passed'; } >"$tmp/check.sh"
mkdir "$tmp/bin"
cat >"$tmp/bin/findmnt" <<'F'
#!/bin/sh
case "$*" in
*FSTYPE*) echo btrfs ;;
*FSROOT*) echo /@ ;;
*"-nvo SOURCE /"*) echo /dev/a2 ;;
*TARGET,SOURCE*) printf '/ /dev/a2\n/home %s\n' "${HOME_ON:-/dev/a2}" ;;
*) exit 1 ;;
esac
F
chmod +x "$tmp/bin/findmnt"
printf 'UUID=x / btrfs subvol=/@,defaults 0 0\n' >"$tmp/fstab"
if PATH="$tmp/bin:$PATH" bash -euo pipefail "$tmp/check.sh" 2>/dev/null; then echo "a missing /home line passed" >&2; exit 1; fi
printf 'UUID=x /home btrfs subvol=/@home,defaults 0 0\n' >>"$tmp/fstab"
[[ $(PATH="$tmp/bin:$PATH" bash -euo pipefail "$tmp/check.sh") == passed ]]
# A btrfs /home of its own that was kept is mounted whole, without subvol=.
printf 'UUID=x / btrfs subvol=/@,defaults 0 0\nUUID=y /home btrfs defaults 0 0\n' >"$tmp/fstab"
[[ $(HOME_ON=/dev/b1 PATH="$tmp/bin:$PATH" bash -euo pipefail "$tmp/check.sh") == passed ]]
echo "installer btrfs guard: OK"
