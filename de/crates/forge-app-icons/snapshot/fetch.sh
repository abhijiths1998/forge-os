#!/usr/bin/env bash
# The only step that needs the network: fetch.sh EMPTY_DIR downloads the three
# glyph sources at their pinned versions. Then, offline:
#   forge-app-icons-gen snapshot EMPTY_DIR && forge-app-icons-gen build
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?usage: fetch.sh EMPTY_DIR}
ARCTICONS=459a0113a626fa22c74929e544ef93844b2dba51
mkdir -p "$out/dl" "$out/si" "$out/lucide" "$out/arcticons"
get() { curl --proto '=https' -sSfL --retry 3 -A forge-fetch "$@"; }
get -o "$out/dl/si.tgz" https://registry.npmjs.org/simple-icons/-/simple-icons-16.41.0.tgz
get -o "$out/dl/lucide.tgz" https://registry.npmjs.org/lucide-static/-/lucide-static-1.96.0.tgz
(cd "$out/dl" && sha256sum -c <<'SUMS'
1c3449241d3069e6cdb778f64477ac7e4ebc5fff3e315a46b06d5386eceb42c1  si.tgz
55faf332b704730797ac13af8158324f35ac6e700076f9850c537d342a21ee58  lucide.tgz
SUMS
)
tar -xzf "$out/dl/si.tgz" -C "$out/si"
tar -xzf "$out/dl/lucide.tgz" -C "$out/lucide"
# Only the Arcticons drawings the set uses.
grep -v '^#' "$here/apps.tsv" | cut -f3 | sed -n 's/^arc://p' | sort -u | while read -r name; do
  [[ $name =~ ^[a-z0-9_]+$ ]] || { echo "bad name: $name" >&2; exit 1; }
  printf 'url = "https://raw.githubusercontent.com/Arcticons-Team/Arcticons/%s/icons/black/%s.svg"\noutput = "%s/arcticons/%s.svg"\n' \
    "$ARCTICONS" "$name" "$out" "$name"
done > "$out/dl/arcticons.cfg"
get --parallel --parallel-max 4 -K "$out/dl/arcticons.cfg"
