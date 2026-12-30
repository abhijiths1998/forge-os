#!/usr/bin/env bash
# Makes the pictures and fonts of the start menu and the splash from art/ and
# the wallpaper. Run by hand after a change; what it makes is committed, so the
# package builds without these tools (librsvg, imagemagick, fonttools, grub).
set -euo pipefail
cd "$(dirname "$0")"
R=../..
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
magick "$R/de/session/wallpapers/ForgeStillWater/contents/times/night.jpg" -resize 1920x1080 -quality 97 "$T/night.jpg"
cp art/*.svg "$T"
rsvg-convert "$T/scene.svg" -o "$T/scene.png"
magick "$T/scene.png" -alpha off -depth 8 -interlace none -define png:color-type=2 plymouth/scene.png
magick "$T/scene.png" -alpha off -interlace none -sampling-factor 4:4:4 -quality 94 grub/scene.jpg

svg() { # name width height body
    printf '<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s"><defs><linearGradient id="r" x1=".35" y1="0" x2=".65" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".7"/><stop offset=".3" stop-color="#fff" stop-opacity=".18"/><stop offset=".65" stop-color="#fff" stop-opacity=".12"/><stop offset="1" stop-color="#fff" stop-opacity=".4"/></linearGradient></defs>%s</svg>' "$2" "$3" "$4" >"$T/x.svg"
    rsvg-convert "$T/x.svg" -o "$T/x.png"
    magick "$T/x.png" -depth 8 -define png:color-type=6 "$1"
}
svg grub/panel.png 780 276 '<rect x=".75" y=".75" width="778.5" height="274.5" rx="38" fill="#1a1f3b" fill-opacity=".66" stroke="url(#r)" stroke-width="1.5"/>'
# GRUB puts boxes together from nine pieces: the chosen row.
svg "$T/row.png" 72 72 '<rect width="72" height="72" rx="24" fill="#fff" fill-opacity=".2"/>'
i=0
for n in nw n ne w c e sw s se; do
    magick "$T/row.png" -crop "24x24+$((i % 3 * 24))+$((i / 3 * 24))" +repage -define png:color-type=6 "grub/row_$n.png"
    magick -size 24x24 xc:none -depth 8 -define png:color-type=6 "grub/rest_$n.png"
    i=$((i + 1))
done
# The countdown: a line of light on the shore line.
svg grub/track_c.png 8 28 '<rect y="13" width="8" height="2" fill="#fff" fill-opacity=".1"/>'
svg grub/light_c.png 8 28 '<g fill="#aab6ff"><rect y="4" width="8" height="20" fill-opacity=".05"/><rect y="7" width="8" height="14" fill-opacity=".09"/><rect y="10" width="8" height="8" fill-opacity=".22"/></g><rect y="12.500" width="8" height="3" fill="#eef1ff"/>'

# The splash. The light grows from the middle of the shore line; these are its
# full length, and the script makes them narrower.
svg plymouth/light.png 1920 24 '<defs><linearGradient id="l"><stop offset="0" stop-color="#dfe5ff" stop-opacity="0"/><stop offset=".18" stop-color="#dfe5ff"/><stop offset=".5" stop-color="#fff"/><stop offset=".82" stop-color="#dfe5ff"/><stop offset="1" stop-color="#dfe5ff" stop-opacity="0"/></linearGradient></defs><g fill="url(#l)"><rect y="2" width="1920" height="20" fill-opacity=".05"/><rect y="5" width="1920" height="14" fill-opacity=".09"/><rect y="8" width="1920" height="8" fill-opacity=".2"/><rect y="10.500" width="1920" height="3"/></g>'
svg plymouth/glow.png 1920 272 '<defs><radialGradient id="g"><stop offset="0" stop-color="#aab6ff" stop-opacity=".32"/><stop offset=".5" stop-color="#aab6ff" stop-opacity=".1"/><stop offset="1" stop-color="#aab6ff" stop-opacity="0"/></radialGradient></defs><rect width="1920" height="272" fill="url(#g)"/>'
svg plymouth/ember.png 60 60 '<defs><radialGradient id="g"><stop offset="0" stop-color="#ffb27a" stop-opacity=".9"/><stop offset=".3" stop-color="#ff6a1a" stop-opacity=".5"/><stop offset="1" stop-color="#ff6a1a" stop-opacity="0"/></radialGradient></defs><circle cx="30" cy="30" r="30" fill="url(#g)"/>'
svg plymouth/pill.png 480 84 '<rect x=".75" y=".75" width="478.500" height="82.500" rx="41.250" fill="#1a1f3b" fill-opacity=".66" stroke="url(#r)" stroke-width="1.500"/>'
i=0
for d in 'M0-5.800A5.800 5.800 0 1 1 0 5.800A5.800 5.800 0 1 1 0-5.800Z' 'M-3-5.200H3A2.200 2.200 0 0 1 5.200-3V3A2.200 2.200 0 0 1 3 5.200H-3A2.200 2.200 0 0 1-5.200 3V-3A2.200 2.200 0 0 1-3-5.200Z' 'M0-6L6.300 5H-6.300Z' 'M0-6.700L6.700 0L0 6.700L-6.700 0Z' 'M0-8Q0 0 8 0Q0 0 0 8Q0 0-8 0Q0 0 0-8Z'; do
    svg "plymouth/shape$i.png" 24 24 "<path transform='translate(12 12) scale(1.45)' fill='#f3f1f6' d='$d'/>"
    i=$((i + 1))
done

F=$R/de/shell/fonts/PlusJakartaSans-Variable.ttf
for f in "500 Medium 22" "600 SemiBold 25"; do
    read -r w n px <<<"$f"
    fonttools varLib.instancer -q "$F" "wght=$w" -o "$T/$n.ttf"
    grub-mkfont -n "Plus Jakarta Sans $n" -s "$px" -r 0x20-0x17f,0x2010-0x2026 -o "grub/$n-$px.pf2" "$T/$n.ttf"
done
