#!/usr/bin/env bash
# forge-nvidia and groups.json against pretend systems: fake pacman, curl and
# friends in PATH, a throw-away root and sysfs. Nothing is installed or fetched.
# Never calls install without --root.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${HERE}/../forge-nvidia"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "${T:?}"' EXIT
fails=0
V=610.57.04-1
K=6.20.1-arch1-1

check() { # description, command...
    local what=$1
    shift
    if "$@"; then echo "ok   ${what}"; else
        echo "FAIL ${what}"
        fails=$((fails + 1))
    fi
}
has() { grep -qF -- "$2" <<<"$1"; }

# --- fakes --------------------------------------------------------------------
mkdir -p "${T}/bin"
cat >"${T}/bin/arch-chroot" <<'EOF'
#!/usr/bin/env bash
export R=$1
shift
case "$*" in *rekindle-root*) echo "$*" >>"${FAKE}/calls"; exit 1 ;; esac
exec "$@"

EOF
cat >"${T}/bin/pacman-conf" <<'EOF'
#!/usr/bin/env bash
printf 'core\nextra\n'
[[ -f ${FAKE}/multilib ]] && echo multilib
exit 0
EOF
cat >"${T}/bin/pacman" <<'EOF'
#!/usr/bin/env bash
echo "pacman $*" >>"${FAKE}/calls"
db=${FAKE}/installed
put() { sed -i "/^$1 /d" "$db"; echo "$1 $2" >>"$db"; }
conf="" op="" args=()
while (($#)); do
    case $1 in
    --config) conf=$2; shift ;;
    --ask) shift ;;
    -Q | -Si | -S | -U) op=$1 ;;
    --*) ;;
    *) args+=("$1") ;;
    esac
    shift
done
case $op in
-Q) grep "^${args[0]} " "$db" ;;
-Si) [[ ${args[0]} == linux-headers ]] && echo "Version         : $(cat "${FAKE}/headers-version")" ;;
-S)
    for p in "${args[@]}"; do
        put "$p" 1-1
        if [[ $p == linux-headers ]]; then for d in "$R"/usr/lib/modules/*; do mkdir -p "$d/build"; done; fi
    done
    ;;
-U)
    grep -q '^LocalFileSigLevel = Required TrustedOnly$' "$R$conf" || { echo "signatures not required"; exit 1; }
    grep -q 'SigLevel *= *Never' "$R$conf" && exit 1
    for f in "${args[@]}"; do
        [[ -f $R$f && -f $R$f.sig ]] || { echo "missing $f or its signature"; exit 1; }
        n=${f##*/}; n=${n%-x86_64.pkg.tar.zst}; rel=${n##*-}; n=${n%-*}; ver=${n##*-}; n=${n%-*}
        put "$n" "$ver-$rel"
        if [[ $n == nvidia-open-dkms && ! -f ${FAKE}/dkms-fails ]]; then
            for d in "$R"/usr/lib/modules/*; do
                [[ -d $d/build ]] && mkdir -p "$d/updates/dkms" && : >"$d/updates/dkms/nvidia.ko.zst"
            done
        fi
    done
    ;;
esac
EOF
cat >"${T}/bin/pacman-key" <<'EOF'
#!/usr/bin/env bash
echo "pacman-key $*" >>"${FAKE}/calls"
[[ $(cat "$R$2") == "signature of $(cat "$R$3")" ]]
EOF
cat >"${T}/bin/curl" <<'EOF'
#!/usr/bin/env bash
out="" url="" resume=0
while (($#)); do
    case $1 in
    -o) out=$2; shift ;;
    -C) resume=1; shift ;;
    --retry) shift ;;
    http*) url=$1 ;;
    esac
    shift
done
echo "curl ${url}" >>"${FAKE}/calls"
[[ -f ${FAKE}/offline ]] && exit 6
name=${url##*/}
if [[ $url == *.sig ]]; then printf 'signature of package %s' "${name%.sig}" >"$out"; exit 0; fi
body="package ${name}"
if [[ -f ${FAKE}/break ]]; then rm "${FAKE}/break"; printf '%s' "${body:0:9}" >"$out"; exit 18; fi
if ((resume)) && [[ -f $out ]]; then
    have=$(wc -c <"$out")
    echo "resumed at ${have}" >>"${FAKE}/calls"
    printf '%s' "${body:have}" >>"$out"
else printf '%s' "$body" >"$out"; fi
EOF
cat >"${T}/bin/dkms" <<'EOF'
#!/usr/bin/env bash
echo "dkms $*" >>"${FAKE}/calls"
exit 1
EOF
cat >"${T}/bin/grub-mkconfig" <<'EOF'
#!/usr/bin/env bash
echo "grub-mkconfig $*" >>"${FAKE}/calls"
EOF
chmod +x "${T}"/bin/*
export FORGE_NVIDIA_FIXES="${HERE}/../nvidia" PATH="${T}/bin:${PATH}" FORGE_PCI_IDS="${T}/pci.ids"
printf '10de  NVIDIA Corporation\n\t25ec  GA107BM [GeForce RTX 3050 6GB Laptop GPU]\n\t1b80  GP104 [GeForce GTX 1080]\n1002  AMD\n\t2786  wrong\n' >"${T}/pci.ids"

# sysfs NAME CHASSIS vendor:device:class...
sysfs() {
    local dir="${T}/sys-$1" chassis=$2 n=0 v d c
    shift 2
    mkdir -p "${dir}/bus/pci/devices" "${dir}/class/dmi/id"
    echo "${chassis}" >"${dir}/class/dmi/id/chassis_type"
    for spec in "$@"; do
        IFS=: read -r v d c <<<"${spec}"
        n=$((n + 1))
        mkdir "${dir}/bus/pci/devices/0000:0${n}:00.0"
        echo "0x$v" >"${dir}/bus/pci/devices/0000:0${n}:00.0/vendor"
        echo "0x$d" >"${dir}/bus/pci/devices/0000:0${n}:00.0/device"
        echo "0x$c" >"${dir}/bus/pci/devices/0000:0${n}:00.0/class"
    done
}
sysfs none 3 8086:15f3:020000
sysfs laptop 10 8086:a7a0:030000 10de:25ec:030200 10de:2291:040300
sysfs desktop 3 10de:2786:030000
sysfs old 3 10de:1b80:030000
sysfs amd 3 1002:744c:030000

# A new target: one kernel, stock pacman.conf, stock grub defaults.
fresh() { # name
    R_DIR="${T}/root-$1"
    export FAKE="${T}/fake-$1"
    mkdir -p "${FAKE}" "${R_DIR}/etc/default" "${R_DIR}/usr/lib/modules/${K}" "${R_DIR}/boot/grub"
    echo linux >"${R_DIR}/usr/lib/modules/${K}/pkgbase"
    printf '[options]\nIgnorePkg = mesa\nSigLevel = Required DatabaseOptional\nLocalFileSigLevel = Optional\n[core]\n' >"${R_DIR}/etc/pacman.conf"
    printf 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"\n' >"${R_DIR}/etc/default/grub"
    : >"${R_DIR}/boot/grub/grub.cfg"
    echo "linux 6.20.1.arch1-1" >"${FAKE}/installed"
    echo "6.20.1.arch1-1" >"${FAKE}/headers-version"
    : >"${FAKE}/calls"
    : >"${FAKE}/multilib"
}
run() { # sysfs, command...; sets OUT and RC
    local s=$1
    shift
    OUT="$(FORGE_SYSFS="${T}/sys-${s}" "${SCRIPT}" "$@" 2>&1)"
    RC=$?
}

# --- detect -------------------------------------------------------------------
j() { jq -r "$1" <<<"${OUT}"; }
want() { [[ $(j "[.found,.supported,.generation,.laptop,.second_gpu]|map(tostring)|join(\" \")") == "$1" ]]; }
run none detect; check "no card" want "false false null false null"
run laptop detect; check "3050 laptop with Intel" want "true true Ampere true Intel"
check "card name from pci.ids" test "$(j .name)" = "NVIDIA GeForce RTX 3050 6GB Laptop GPU"
run desktop detect; check "desktop RTX" want "true true Ada false null"
check "name without an entry" test "$(j .name)" = "NVIDIA card (10de:2786)"
run old detect; check "GTX 1080" want "true false Pascal false null"
run amd detect; check "AMD only" want "false false null false AMD"

# --- install ------------------------------------------------------------------
for s in none amd old; do
    fresh "$s"
    run "$s" install --root "${R_DIR}"
    code=0
    [[ $s == old ]] && code=3
    check "$s: exit ${code}" test "${RC}" = "${code}"
    check "$s: nothing fetched or installed" test ! -s "${FAKE}/calls"
done
check "old card is said plainly" has "${OUT}" "too old"

fresh good
run laptop install --root "${R_DIR}"
check "install succeeds" test "${RC}" = 0
check "tested set installed" test "$(grep -c " ${V}\$" "${FAKE}/installed")" = 4
check "archive urls and signatures" grep -qF "curl https://archive.archlinux.org/packages/l/lib32-nvidia-utils/lib32-nvidia-utils-${V}-x86_64.pkg.tar.zst.sig" "${FAKE}/calls"
check "headers and extras" grep -q '^egl-wayland ' "${FAKE}/installed"
check "headers before the driver" test "$(grep -n -m1 'S --needed --noconfirm linux-headers' "${FAKE}/calls" | cut -d: -f1)" -lt "$(grep -n -m1 ' -U ' "${FAKE}/calls" | cut -d: -f1)"
D="${R_DIR}/etc/dkms/nvidia-${V%-*}.conf"
check "kernel fixes where dkms looks" bash -c "source '${D}' && test -f '${R_DIR}/usr/src/nvidia-${V%-*}/patches/'\"\${PATCH[0]}\""
check "held, others kept" grep -qx 'IgnorePkg = lib32-nvidia-utils mesa nvidia-open-dkms nvidia-settings nvidia-utils' "${R_DIR}/etc/pacman.conf"
check "one IgnorePkg line" test "$(grep -c IgnorePkg "${R_DIR}/etc/pacman.conf")" = 1
check "pacman.conf backup" test -f "${R_DIR}/etc/pacman.conf.before-nvidia-pin"
check "kernel parameter" grep -qx 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash nvidia-drm.modeset=1"' "${R_DIR}/etc/default/grub"
check "temporary config removed" test ! -e "${R_DIR}/var/cache/pacman/pkg/forge-nvidia-pacman.conf"
check "built is said" has "${OUT}" "built for kernel ${K}"
run laptop status --root "${R_DIR}"
check "status ready" test "$(j '.installed,.ready' | paste -sd' ')" = "${V} true"
: >"${FAKE}/calls"
cp "${R_DIR}/etc/pacman.conf" "${T}/conf.once"
cp "${R_DIR}/etc/default/grub" "${T}/grub.once"
run laptop install --root "${R_DIR}"
check "second run succeeds" test "${RC}" = 0
check "second run downloads and installs no driver" bash -c "! grep -qE '^curl| -U ' '${FAKE}/calls'"
check "second run changes no file" bash -c "cmp -s '${T}/conf.once' '${R_DIR}/etc/pacman.conf' && cmp -s '${T}/grub.once' '${R_DIR}/etc/default/grub'"

fresh nomultilib
rm "${FAKE}/multilib"
run desktop install --root "${R_DIR}"
check "no multilib: no lib32" bash -c "[[ ${RC} == 0 ]] && ! grep -q lib32 '${FAKE}/installed'"

fresh broken
: >"${FAKE}/break"
run laptop install --root "${R_DIR}"
check "broken download is retried and resumed" bash -c "[[ ${RC} == 0 ]] && grep -q 'resumed at 9' '${FAKE}/calls'"

fresh badpart
mkdir -p "${R_DIR}/var/cache/pacman/pkg"
echo "nonsense that is longer than the package" >"${R_DIR}/var/cache/pacman/pkg/nvidia-utils-${V}-x86_64.pkg.tar.zst.part"
run laptop install --root "${R_DIR}"
check "a bad part-file does not wedge it" test "${RC}" = 0

fresh offline
: >"${FAKE}/offline"
run laptop install --root "${R_DIR}"
check "offline fails" test "${RC}" = 1
check "offline: nothing installed or held" bash -c "! grep -qE ' -U | -S --needed' '${FAKE}/calls' && grep -qx 'IgnorePkg = mesa' '${R_DIR}/etc/pacman.conf'"
rm "${FAKE}/offline"
run laptop install --root "${R_DIR}"
check "and works afterwards" test "${RC}" = 0

fresh corrupt
mkdir -p "${R_DIR}/var/cache/pacman/pkg"
echo garbage >"${R_DIR}/var/cache/pacman/pkg/nvidia-utils-${V}-x86_64.pkg.tar.zst"
echo bad >"${R_DIR}/var/cache/pacman/pkg/nvidia-utils-${V}-x86_64.pkg.tar.zst.sig"
run laptop install --root "${R_DIR}"
check "a bad cached package is fetched again" bash -c "[[ ${RC} == 0 ]] && grep -q 'curl .*/nvidia-utils-${V}-x86_64.pkg.tar.zst\$' '${FAKE}/calls'"

fresh nodkms
: >"${FAKE}/dkms-fails"
run laptop install --root "${R_DIR}"
check "module not built: fails" test "${RC}" = 1
check "and says so" has "${OUT}" "was NOT built for kernel ${K}"
check "still held" grep -q 'IgnorePkg.*nvidia-utils' "${R_DIR}/etc/pacman.conf"
run laptop status --root "${R_DIR}"
check "status not ready" test "$(j .ready)" = false

fresh mismatch
echo "6.21.0.arch1-1" >"${FAKE}/headers-version"
run laptop install --root "${R_DIR}"
check "newer headers than kernel: stops first" bash -c "[[ ${RC} == 1 ]] && ! grep -qE '^curl| -U ' '${FAKE}/calls'"

run laptop install --bogus; check "usage" test "${RC}" = 2

# Asked from inside pacman under pkexec, rekindle-root must not take itself for
# the one somebody asked for.
fresh zen
S="${R_DIR}/usr/src/nvidia-${V%-*}"
mkdir -p "${S}" "${R_DIR}/usr/lib/modules/6.20.1-zen/build"
: >"${S}/dkms.conf"
echo linux-zen >"${R_DIR}/usr/lib/modules/6.20.1-zen/pkgbase"
run laptop fixes --root "${R_DIR}"
check "removal is asked without PKEXEC_UID" grep -qF '/usr/bin/env -u PKEXEC_UID /usr/lib/rekindle/rekindle-root removes linux-zen' "${FAKE}/calls"



# --- groups.json ---------------------------------------------------------------
G="${HERE}/../groups.json"
check "groups.json shape" jq -e '
    [.groups[].id] == ["gaming","developer","office","ai","brave","asian-fonts"]
    and all(.groups[]; (.name|type) == "string" and (.description|test("\n")|not)
        and all(.packages|keys[]; IN("arch","multilib","chaotic-aur","forge"))
        and all(.packages[][]; type == "string"))
    and ([.groups[].packages[][]] | length == (unique|length))' "${G}" >/dev/null
# Against this machine's package databases, read-only, when it has them.
if command -v /usr/bin/pacman >/dev/null && [[ -f /var/lib/pacman/sync/chaotic-aur.db ]]; then
    wrong=""
    while read -r repo name; do
        got="$(LC_ALL=C /usr/bin/pacman -Si "${name}" 2>/dev/null | sed -n 's/^Repository *: //p' | head -n 1)"
        case ${repo} in
        arch) [[ ${got} == core || ${got} == extra ]] || wrong+=" ${name}" ;;
        *) [[ ${got} == "${repo}" ]] || wrong+=" ${name}" ;;
        esac
    done < <(jq -r '.groups[].packages | to_entries[] | select(.key != "forge") | .key as $r | .value[] | "\($r) \(.)"' "${G}")
    check "every package is where it says (${wrong:-all})" test -z "${wrong}"
fi

echo
((fails == 0)) && echo "all passed" || echo "${fails} failed"
((fails == 0))
