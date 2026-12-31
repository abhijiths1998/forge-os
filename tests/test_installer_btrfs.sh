#!/usr/bin/env bash
# The two btrfs guards of the image, run as they are written: the patch of
# Calamares's modules, and setup's refusal of an fstab without the subvolumes.
# CALAMARES_MODULES=/path/to/unpatched/modules also tries the patch on them.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); air=$here/profile/airootfs
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

awk '/^# --- Installer: btrfs/,/^done$/' "$air/root/customize_airootfs.sh" | sed "s|/usr/lib/calamares/modules|$tmp/modules|" >"$tmp/patch.sh"
for m in fstab bootloader; do
    mkdir -p "$tmp/modules/$m"
    echo 'if partition["fs"] == "btrfs":' >"$tmp/modules/$m/main.py"
    [[ -z ${CALAMARES_MODULES:-} ]] || cp "$CALAMARES_MODULES/$m/main.py" "$tmp/modules/$m/main.py"
done
bash -eu "$tmp/patch.sh"
grep -q 'partition\["fs"\].lower() == "btrfs"' "$tmp/modules/fstab/main.py" "$tmp/modules/bootloader/main.py"
# A second run finds no line to patch and has to stop the build.
if bash -eu "$tmp/patch.sh" 2>/dev/null; then echo "patched twice" >&2; exit 1; fi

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
echo "installer btrfs guards: OK"
