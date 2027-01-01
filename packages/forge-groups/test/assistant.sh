#!/usr/bin/env bash
# forge-assistant against a pretend computer: a throw-away HOME, small files
# from a server on this machine, fake systemctl, findmnt and colibri.
# Nothing is installed and no model is fetched.
#
#   test/assistant.sh          everything
#   FORGE_TEST_COLIBRI_FEED=DIR test/assistant.sh
#                              also colibri's real installer, with the release
#                              files already downloaded into DIR
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
A="${HERE}/../forge-assistant"
T="$(mktemp -d)" || exit 1
fails=0
SERVER=""
cleanup() {
    [[ -z ${SERVER} ]] || kill "${SERVER}" 2>/dev/null
    for p in "${T}"/*/unit.pid; do [[ -f $p ]] && kill -- "-$(<"$p")" 2>/dev/null; done
    rm -rf "${T:?}"
}
trap cleanup EXIT

check() { # description, command...
    local what=$1
    shift
    if "$@"; then echo "ok   ${what}"; else
        echo "FAIL ${what}"
        fails=$((fails + 1))
    fi
}
has() { grep -qF -- "$2" <<<"$1"; }
not() { ! "$@"; }

mkdir -p "${T}/bin" "${T}/www" "${T}/ctl"
python3 -I "${HERE}/server.py" "${T}/www" "${T}/ctl" &
SERVER=$!
for _ in $(seq 100); do [[ -s ${T}/ctl/port ]] && break; sleep 0.1; done
URL="http://127.0.0.1:$(<"${T}/ctl/port")"

# --- the model and a pretend colibri, small -----------------------------------
REPO="${T}/www/org/model/resolve/rev1"
mkdir -p "${REPO}/Q" "${REPO}/MTP" "${T}/www/colibri"
head -c 300000 /dev/urandom >"${REPO}/Q/m-00001-of-00002.gguf"
head -c 200000 /dev/urandom >"${REPO}/Q/m-00002-of-00002.gguf"
head -c 50000 /dev/urandom >"${REPO}/MTP/mtp-m.gguf"
cat >"${T}/www/colibri/install.sh" <<'EOS'
set -eu
t="$COLIBRI_HOME/terminal"
mkdir -p "$t/bin" "$t/python/bin" "$t/app/tools" "$HOME/.local/bin"
printf '#!/bin/sh\necho "colibri $* home=$COLI_SETUP_HOME feed=$COLIBRI_FEED" >>"$FAKE/colibri"\nif [ "$1" = setup ]; then [ ! -f "$FAKE/engine-fails" ] || exit 1; mkdir -p "$COLI_SETUP_HOME"; : >"$COLI_SETUP_HOME/setup.json"; fi\n' >"$t/bin/colibri"
printf '#!/bin/sh\nshift 3\necho "import $*" >>"$FAKE/colibri"\n: >"$2/config.json"\n' >"$t/python/bin/python3"
chmod +x "$t/bin/colibri" "$t/python/bin/python3"
printf 'home="%s"\n' "$COLIBRI_HOME" >"$HOME/.local/bin/colibri"
EOS
f() { # path under www
    printf '"size": %s, "sha256": "%s"' "$(stat -c %s "${T}/www/$1")" "$(sha256sum "${T}/www/$1" | cut -d' ' -f1)"
}
R=org/model/resolve/rev1
RB=org/bonsai/resolve/rev2
mkdir -p "${T}/www/${RB}"
head -c 120000 /dev/urandom >"${T}/www/${RB}/b.gguf"
cat >"${T}/catalog.json" <<EOS
{"colibri": {"version": "1", "base": "${URL}/colibri", "download": 1000, "engine_download": 1000,
   "files": [{"name": "install.sh", $(f colibri/install.sh)}]},
 "models": {
 "medium": {"id": "m9", "name": "Bonsai", "does": "Simple questions and answers.", "base": "${URL}",
   "repo": "org/bonsai", "revision": "rev2", "ram_min_gb": 4, "ram_good_gb": 6,
   "files": [{"path": "b.gguf", $(f $RB/b.gguf)}]},
 "large": {"id": "m1", "name": "M", "does": "Complicated tasks.", "base": "${URL}", "repo": "org/model",
   "revision": "rev1", "ram_min_gb": 10, "ram_good_gb": 28, "mtp": true, "files": [
   {"path": "Q/m-00001-of-00002.gguf", $(f $R/Q/m-00001-of-00002.gguf)},
   {"path": "Q/m-00002-of-00002.gguf", $(f $R/Q/m-00002-of-00002.gguf)},
   {"path": "MTP/mtp-m.gguf", $(f $R/MTP/mtp-m.gguf), "optional": true}]}}}
EOS

# --- models.json: one file, and a base with its adapter -------------------------
mkdir -p "${T}/www/org/one/resolve/r1" "${T}/www/org/two/resolve/r2"
head -c 140000 /dev/urandom >"${T}/www/org/one/resolve/r1/one-Q4.gguf"
head -c 120000 /dev/urandom >"${T}/www/org/two/resolve/r2/base-Q4.gguf"
head -c 40000 /dev/urandom >"${T}/www/org/two/resolve/r2/adapter.gguf"
cat >"${T}/models.json" <<EOS
{"default": "one", "models": [
 {"id": "one", "name": "One 15B", "does": "Harder questions.", "repo": "org/one", "revision": "r1", "base": "${URL}",
  "license": "Apache-2.0", "credit": "By Someone",
  "files": [{"role": "model", "path": "one-Q4.gguf", $(f org/one/resolve/r1/one-Q4.gguf)}]},
 {"id": "two", "name": "Two 9B", "does": "Tools.", "repo": "org/two", "revision": "r2", "base": "${URL}",
  "license": "MIT", "credit": "By Them", "note": "Says yes to more.", "refusals_removed": true,
  "files": [{"role": "model", "path": "base-Q4.gguf", $(f org/two/resolve/r2/base-Q4.gguf)},
            {"role": "adapter", "path": "adapter.gguf", $(f org/two/resolve/r2/adapter.gguf)}]}]}
EOS

# --- library.json: one of the database, split in two ---------------------------
mkdir -p "${T}/www/org/lib/resolve/r3/Q"
head -c 90000 /dev/urandom >"${T}/www/org/lib/resolve/r3/Q/big-Q4-00001-of-00002.gguf"
head -c 70000 /dev/urandom >"${T}/www/org/lib/resolve/r3/Q/big-Q4-00002-of-00002.gguf"
L=org/lib/resolve/r3/Q
cat >"${T}/library.json" <<EOS
{"made": "2027-01-01", "base": "${URL}", "models": [
 {"id": "lib-big", "name": "Big-8B", "repo": "org/lib", "revision": "r3", "license": "mit", "files": [
   {"role": "model", "path": "Q/big-Q4-00001-of-00002.gguf", $(f $L/big-Q4-00001-of-00002.gguf)},
   {"role": "model", "path": "Q/big-Q4-00002-of-00002.gguf", $(f $L/big-Q4-00002-of-00002.gguf)}]},
 {"id": "lib-wrong", "name": "Wrong", "repo": "org/lib", "revision": "r3", "license": "mit", "files": [
   {"role": "model", "path": "Q/big-Q4-00002-of-00002.gguf", "size": 70000,
    "sha256": "0000000000000000000000000000000000000000000000000000000000000000"}]}]}
EOS

# --- fakes --------------------------------------------------------------------
cat >"${T}/bin/systemctl" <<EOS
#!/usr/bin/env bash
shift # --user
echo "systemctl \$*" >>"\${FAKE}/systemctl"
verb=\$1
alive() { [[ -f \${FAKE}/unit.pid ]] && kill -0 "\$(<"\${FAKE}/unit.pid")" 2>/dev/null; }
stop() { alive || return 0; kill -TERM -- "-\$(<"\${FAKE}/unit.pid")" 2>/dev/null; for _ in \$(seq 100); do alive || return 0; sleep 0.05; done; }
start() { setsid "${A}" run </dev/null >>"\${FAKE}/unit.log" 2>&1 & echo \$! >"\${FAKE}/unit.pid"; }
case \$verb in
enable) : >"\${FAKE}/enabled" ;;
restart) stop; start ;;
disable) rm -f "\${FAKE}/enabled"; [[ " \$* " != *" --now "* ]] || stop ;;
is-active) alive ;;
is-enabled) [[ -f \${FAKE}/enabled ]] ;;
esac
EOS
cat >"${T}/bin/findmnt" <<'EOS'
#!/usr/bin/env bash
what=$2 path=${@: -1}
on=/
[[ $path == "${FAKE}/drive"* && ! -f ${FAKE}/unplugged ]] && on=${FAKE}/drive
case $what in
TARGET) echo "$on" ;;
FSTYPE) if [[ $on != / && -f ${FAKE}/vfat ]]; then echo vfat; else echo ext4; fi ;;
SOURCE) if [[ $on != / && -f ${FAKE}/dead ]]; then echo "<missing disk>"; elif [[ $on == / ]]; then echo /dev/fake0; else echo /dev/fake1; fi ;;
esac
EOS
cat >"${T}/bin/lsblk" <<'EOS'
#!/usr/bin/env bash
case "$*" in
*PKNAME*) ;;
*fake1*) echo "0 0 usb" ;;
*) echo "0 0 nvme" ;;
esac
EOS
cat >"${T}/bin/df" <<'EOS'
#!/usr/bin/env bash
echo Avail
if [[ ${@: -1} == "${FAKE}/drive"* && -f ${FAKE}/drive-free ]]; then cat "${FAKE}/drive-free"
elif [[ -f ${FAKE}/free ]]; then cat "${FAKE}/free"
else echo 500000000000; fi
EOS
printf '#!/bin/sh\necho "$*" >>"$FAKE/notified"\n' >"${T}/bin/notify-send"
printf '#!/bin/sh\n[ -f "$FAKE/vram" ] && cat "$FAKE/vram"\n' >"${T}/bin/nvidia-smi"
printf '#!/bin/sh\necho "$*" >>"$FAKE/striker"\n' >"${T}/bin/striker"
chmod +x "${T}"/bin/*
export PATH="${T}/bin:${PATH}"
export FORGE_ASSISTANT_CATALOG="${T}/catalog.json" FORGE_ASSISTANT_MODELS="${T}/models.json" FORGE_ASSISTANT_OLD=1
export FORGE_ASSISTANT_TICK=0.1 FORGE_ASSISTANT_RETRY_SLEEP=0 FORGE_ASSISTANT_SPEED=900

gb() { echo "MemTotal: $(($1 * 1000000000 / 1024)) kB" >"${FAKE}/meminfo"; }
fresh() { # name: a computer of its own
    export FAKE="${T}/$1"
    export HOME="${FAKE}/home" XDG_CONFIG_HOME="${FAKE}/home/.config" XDG_DATA_HOME="${FAKE}/home/.local/share"
    export XDG_STATE_HOME="${FAKE}/home/.local/state" XDG_CACHE_HOME="${FAKE}/home/.cache"
    export FORGE_MEMINFO="${FAKE}/meminfo" FORGE_SYSFS="${FAKE}/sys" FORGE_ASSISTANT_DRIVES="${FAKE}/drive"
    unset COLIBRI_HOME
    mkdir -p "${HOME}" "${FAKE}/drive"
    rm -f "${T}"/ctl/{drop,slow,requests}
    gb 64
    DATA="${XDG_DATA_HOME}/forge-assistant"
    STATE="${XDG_STATE_HOME}/forge-assistant"
    MODEL="${DATA}/models/m1"
    CONF="${XDG_CONFIG_HOME}/forge/mind.conf"
}
run() { OUT="$("${A}" "$@" 2>&1)"; RC=$?; }
j() { "${A}" status --json | jq -r "$1"; }
wait_phase() { # phase [seconds]
    local _
    for _ in $(seq $((${2:-30} * 10))); do
        [[ $(j .phase) == "$1" ]] && return 0
        sleep 0.1
    done
    echo "     (still $(j '[.phase, .error]|join(" ")'))"
    return 1
}
wait_part() { # file: until some of it is there
    local _
    for _ in $(seq 200); do [[ -s $1 ]] && return 0; sleep 0.05; done
    return 1
}
whole() { # every model file there, right, and no part left
    local p
    for p in Q/m-00001-of-00002.gguf Q/m-00002-of-00002.gguf MTP/mtp-m.gguf; do
        cmp -s "${REPO}/$p" "$1/$p" || return 1
    done
    [[ -z $(find "$1" -name '*.part') ]]
}
nothing_left() {
    [[ ! -e ${DATA} && ! -e ${STATE} && ! -e ${XDG_DATA_HOME}/colibri && ! -e ${HOME}/.local/bin/colibri &&
        -z $(find "${XDG_CACHE_HOME}" -type f 2>/dev/null) ]]
}

# --- the old models are offered to nobody, and the places ------------------------
fresh check
c() { jq -r "$1" <<<"${OUT}"; }
run check --json
check "neither colibri model is offered" test "$(c '"\(.choices.medium.offered) \(.choices.large.offered)"')" = "false false"
check "the list is models.json, the default named" test "$(c '"\(.default) \(.list|join(","))"')" = "one one,two"
check "a listed one is offered, with its note, page and size" test "$(c '.choices.two|"\(.offered) \(.note) \(.download) \(.page)"')" = "true Says yes to more. 160000 ${URL}/org/two"
echo 6144 >"${FAKE}/vram"
run check --json
check "removed refusals are said" test "$(c '"\(.choices.one.refusals_removed) \(.choices.two.refusals_removed)"')" = "false true"
check "graphics memory" test "$(c .vram)" = $((6144 * 1048576))
check "nothing is selected by looking" test "$(c .active)" = null
check "an old one's download is the pinned bytes plus colibri" test "$(c .choices.large.download)" = $((550000 + 2000))
check "a listed one's is its files, no colibri" test "$(c .choices.one.download)" = 140000
check "this computer is the default place" test "$(c .choices.large.default_place)" = "${DATA}/models"
check "a USB drive is allowed with a warning" has "$(c '.places[]|select(.external)|.warning')" "can be unplugged"
FORGE_ASSISTANT_SPEED=35 run check --json --dir "${FAKE}/drive"
check "a slow drive is said" has "$(c '.places[]|select(.external)|.warning')" "reads slowly (35 MB a second)"
: >"${FAKE}/vfat"
run check --json
check "FAT32 is refused" test "$(c '.places[]|select(.external)|.fits.large')" = false
rm "${FAKE}/vfat"
echo 30000000000 >"${FAKE}/free"
run check --json
check "30 GB free is kept: no default place" test "$(c '"\(.choices.large.default_place) \(.choices.one.default_place)"')" = "null null"
check "and says why" has "$(c '.places[]|select(.external|not)|.why.one')" "30 GB should stay free"
run install large
check "so install is refused" has "${OUT}" "30 GB should stay free"
echo 1000 >"${FAKE}/drive-free"
run install large --dir "${FAKE}/drive"
check "a full drive is refused before anything is fetched" bash -c "[[ ${RC} == 1 ]] && ! grep -q GET '${T}/ctl/requests' 2>/dev/null"
fresh retired
FORGE_ASSISTANT_OLD='' run install medium
check "a new install of an old model is refused" has "${OUT}" "no longer offered"
mkdir -p "${FAKE}/drive/mine"
FORGE_ASSISTANT_OLD='' run use large "${FAKE}/drive/mine"
check "and so are files for one" has "${OUT}" "no longer offered"
check "nothing fetched, nothing left" bash -c "! grep -q GET '${T}/ctl/requests' 2>/dev/null && [[ ! -e '${STATE}' && ! -e '${DATA}' ]]"
: >"${T}/ctl/slow"
run install medium
check "one begun before the update" wait_part "${DATA}/models/m9/b.gguf.part"
FORGE_ASSISTANT_OLD='' run pause
rm "${T}/ctl/slow"
FORGE_ASSISTANT_OLD='' run resume
check "an unfinished download of one can still be resumed" wait_phase "done"
FORGE_ASSISTANT_OLD='' run switch none
FORGE_ASSISTANT_OLD='' run install medium
check "and the installed one used" grep -qx assistant=medium "${CONF}"

# --- no model -----------------------------------------------------------------
fresh none
run install none
check "no model leaves nothing behind" bash -c "[[ ${RC} == 0 ]] && [[ -z \$(find '${HOME}' -type f) ]]"

# --- medium, then large beside it ------------------------------------------------
fresh both
run install medium
check "medium installs" wait_phase "done"
check "medium: its one file" grep -qF "import ${DATA}/models/m9/b.gguf ${DATA}/model-medium --mode link" "${FAKE}/colibri"
check "medium: no draft-head flag" not grep -q -- '-mtp' "${FAKE}/colibri"
check "medium is in use, and Striker is told where" bash -c "grep -qx assistant=medium '${CONF}' && grep -qx 'medium_model=${DATA}/model-medium' '${CONF}'"
run install large
check "large installs beside it" wait_phase "done"
check "both are installed, large in use" test "$(j '"\(.assistant) \(.installed|keys|join(","))"')" = "large large,medium"
check "status says where and how much" test "$(j '.installed.medium|"\(.root) \(.bytes) \(.connected) \(.external)"')" = "${DATA}/models/m9 120000 true false"
: >"${T}/ctl/requests"
run switch medium
check "switching is at once, both paths kept" bash -c "grep -qx assistant=medium '${CONF}' && [[ \$(grep -c '_model=' '${CONF}') == 2 && ! -s '${T}/ctl/requests' ]]"
run install large
check "install of an installed one only switches" bash -c "grep -qx assistant=large '${CONF}' && [[ ! -s '${T}/ctl/requests' ]]"
run idle medium 25
check "idle time is Striker's key, and told" bash -c "grep -qx medium_idle_minutes=25 '${CONF}'"
check "in status" test "$(j '.idle_minutes|"\(.medium) \(.large)"')" = "25 10"
run idle medium 0
check "nonsense is refused" test "${RC}" = 2
check "nothing is served from here" not grep -qE 'colibri (start|serve)' "${FAKE}/colibri"
run remove large --list --json
check "remove large lists large only" test "$(jq -r '[.items[].path]|(any(contains("/m1/")) and (any(contains("/m9/") or endswith("terminal"))|not))' <<<"${OUT}")" = true
check "listing stops nothing" test ! -e "${FAKE}/striker"
run remove large --yes
check "the one in use is let go of first" grep -qx "engine stop" "${FAKE}/striker"
rm -f "${FAKE}/striker"
check "large is gone, medium stays, nothing in use" bash -c "[[ ! -e '${MODEL}' && ! -e '${DATA}/model-large' && -f '${DATA}/models/m9/b.gguf' && -x '${XDG_DATA_HOME}/colibri/terminal/bin/colibri' ]] && grep -qx assistant=none '${CONF}' && ! grep -q large_model '${CONF}'"
run remove medium --yes
check "one not in use is not stopped" test ! -e "${FAKE}/striker"
check "the last one takes colibri with it" bash -c "[[ ! -e '${DATA}' && ! -e '${STATE}' && ! -e '${XDG_DATA_HOME}/colibri' ]]"

# --- a whole file that was checked under another name (a drive that came back) -------
fresh again
run install large
check "installed" wait_phase "done"
: >"${XDG_STATE_HOME:-${HOME}/.local/state}/forge-assistant/verified"
rm -rf "${DATA}/installed" "${XDG_STATE_HOME:-${HOME}/.local/state}/forge-assistant/job.json"
: >"${T}/ctl/requests"
run install large
check "whole files already there are checked" wait_phase "done"
check "and not downloaded again" bash -c "! grep -q gguf '${T}/ctl/requests'"

# --- check its files, move it to another drive -----------------------------------
fresh move
run install large
check "installed" wait_phase "done"
run verify large
check "a sound model passes" wait_phase "done"
: >"${T}/ctl/requests"
run move large "${FAKE}/drive"
D="${FAKE}/drive/forge-assistant/m1"
check "it moves" wait_phase "done"
check "whole on the drive, gone from here" bash -c "[[ ! -e '${MODEL}' ]]"
check "and right" whole "${D}"
check "re-linked there, nothing downloaded" bash -c "grep -qF 'import ${D}/Q/m-00001-of-00002.gguf ${DATA}/model-large' '${FAKE}/colibri' && ! grep -q gguf '${T}/ctl/requests'"
check "status knows it is on the drive" test "$(j '.installed.large|"\(.root) \(.external)"')" = "${D} true"
: >"${FAKE}/unplugged"
check "unplugged: said to be disconnected" test "$(j .installed.large.connected)" = false
run move large internal
check "and it can't be moved then" has "${OUT}" "isn't connected"
rm "${FAKE}/unplugged"
# Pulled out while in use: the old mount stays, and answers with errors.
: >"${FAKE}/dead"
check "a dead mount: said to be disconnected" test "$(j '.installed.large|"\(.connected) \(.missing)"')" = "false false"
rm "${FAKE}/dead"
check "back again: all there" test "$(j '.installed.large|"\(.connected) \(.missing)"')" = "true false"
mv "${D}/Q/m-00001-of-00002.gguf" "${FAKE}/aside"
check "a file gone from a connected drive: said to be missing" test "$(j '.installed.large|"\(.connected) \(.missing)"')" = "true true"
mv "${FAKE}/aside" "${D}/Q/m-00001-of-00002.gguf"
run move large internal
check "it moves back" wait_phase "done"
check "whole here, the drive empty" bash -c "[[ -z \$(find '${FAKE}/drive' -mindepth 1) && -f '${MODEL}/Q/m-00001-of-00002.gguf' ]]"
echo keep >"${FAKE}/drive/holiday.txt"
# A move that is cut: the old files must stay until the copies are checked.
head -c 200000 /dev/urandom >"${MODEL}/Q/m-00002-of-00002.gguf"
run move large "${FAKE}/drive"
check "a damaged file stops the move" wait_phase failed
check "the old files stay" test -s "${MODEL}/Q/m-00001-of-00002.gguf"
run cancel
check "cancel takes the copies away, the model stays" bash -c "[[ \$(find '${FAKE}/drive' -mindepth 1) == '${FAKE}/drive/holiday.txt' && -f '${MODEL}/Q/m-00001-of-00002.gguf' ]] && grep -qF 'large_model=' '${CONF}'"
run verify large
check "check its files finds the damage" wait_phase failed
check "in plain words" has "$(j .error)" "is damaged"

# The files went with a drive that left a dead mount behind.
fresh dead
run install medium --dir "${FAKE}/drive"
check "medium on a drive" wait_phase "done"
: >"${FAKE}/dead"
rm -r "${FAKE}/drive/forge-assistant"
run remove medium --yes
check "it can still be removed" test "${RC} $(j '.installed|length')" = "0 0"
run install medium
check "and got again, on this computer" wait_phase "done"
check "with its files" test "$(j '.installed.medium|"\(.connected) \(.missing)"')" = "true false"

# --- strong, and a broken connection ------------------------------------------
fresh strong
mkdir -p "$(dirname "${CONF}")"
printf 'model=qwen3:4b\n' >"${CONF}"
: >"${T}/ctl/drop"
run install large
check "install returns at once" test "${RC}" = 0
check "and finishes" wait_phase "done"
check "every file whole, checked, no part" whole "${MODEL}"
check "the cut download went on where it stopped" grep -qE 'GET .*\.gguf|GET /colibri/install.sh bytes=' "${T}/ctl/requests"
check "with a Range request" grep -qE 'bytes=[1-9]' "${T}/ctl/requests"
check "the importer got the first part and the MTP head" grep -qF "import ${MODEL}/Q/m-00001-of-00002.gguf ${DATA}/model-large --mode link --mtp ${MODEL}/MTP/mtp-m.gguf" "${FAKE}/colibri"
check "colibri is set up apart from the user's own, on the pinned feed" grep -qF "setup --model-dir ${DATA}/model-large --no-start --yes --no-browser home=${DATA}/colibri feed=${URL}/colibri/colibri-components.json" "${FAKE}/colibri"
check "mind.conf: choice and model, the rest kept" test "$(cat "${CONF}")" = "model=qwen3:4b
large_model=${DATA}/model-large
assistant=large"
check "told, and the unit is off" bash -c "grep -q 'is ready' '${FAKE}/notified' && [[ ! -e '${FAKE}/enabled' ]]"
run remove --list --json
check "remove says what goes and how much" test "$(c '.total > 550000 and ([.items[].path]|any(endswith("m-00001-of-00002.gguf")))')" = true
run remove
check "remove needs --yes" test "${RC}" = 1
echo mine >"${DATA}/models/mine.txt"
run remove --yes
check "removed: only what it put there" bash -c "[[ -f '${DATA}/models/mine.txt' && ! -e '${MODEL}' && ! -e '${DATA}/model-large' && ! -e '${XDG_DATA_HOME}/colibri' && ! -e '${STATE}' ]]"
check "mind.conf back to no model" test "$(cat "${CONF}")" = "model=qwen3:4b
assistant=none"

# --- a colibri of the user's own is used, and kept -------------------------------
fresh owncolibri
COLIBRI_HOME="${XDG_DATA_HOME}/colibri" FAKE="${FAKE}" sh "${T}/www/colibri/install.sh"
echo "their setup" >"${XDG_DATA_HOME}/colibri/setup.json"
run install large
check "with their colibri it finishes" wait_phase "done"
check "their colibri was not fetched again" not grep -q '/colibri/install.sh' "${T}/ctl/requests"
run remove --yes
check "and stays, with their settings" bash -c "[[ -x '${XDG_DATA_HOME}/colibri/terminal/bin/colibri' && \$(cat '${XDG_DATA_HOME}/colibri/setup.json') == 'their setup' && -e '${HOME}/.local/bin/colibri' ]]"

# --- wrong hash ---------------------------------------------------------------
fresh hash
cp "${REPO}/Q/m-00002-of-00002.gguf" "${T}/good"
head -c 200000 /dev/urandom >"${REPO}/Q/m-00002-of-00002.gguf"
run install large
check "a wrong file fails" wait_phase failed
check "in plain words" has "$(j .error)" "checksum doesn't match"
check "never under its name, and no part kept" bash -c "[[ ! -e '${MODEL}/Q/m-00002-of-00002.gguf' && ! -e '${MODEL}/Q/m-00002-of-00002.gguf.part' ]]"
check "tried twice" test "$(grep -c 'GET .*m-00002' "${T}/ctl/requests")" = 2
cp "${T}/good" "${REPO}/Q/m-00002-of-00002.gguf"
"${A}" resume >/dev/null
check "resume fetches it right" wait_phase "done"
check "without fetching the good one again" test "$(grep -c 'GET .*m-00001' "${T}/ctl/requests")" = 1

# --- no connection -------------------------------------------------------------
fresh offline
sed 's#"base": "'"${URL}"'", "repo"#"base": "http://127.0.0.1:1", "repo"#' "${T}/catalog.json" >"${FAKE}/catalog.json"
FORGE_ASSISTANT_CATALOG="${FAKE}/catalog.json" run install large
check "no connection: it gives up and says so" wait_phase failed
check "in plain words" has "$(j .error)" "connection was lost"

# --- the disk fills up ---------------------------------------------------------
fresh full
mkdir -p "${MODEL}/Q"
ln -s /dev/full "${MODEL}/Q/m-00001-of-00002.gguf.part"
run install large
check "a full disk fails" wait_phase failed
check "in plain words" has "$(j .error)" "disk full"
check "no file under the final name" test ! -e "${MODEL}/Q/m-00001-of-00002.gguf"

# --- the drive is unplugged halfway ----------------------------------------------
fresh unplug
: >"${T}/ctl/slow"
run install large --dir "${FAKE}/drive"
check "the drive's warning is given" has "${OUT}" "can be unplugged"
D="${FAKE}/drive/forge-assistant/m1"
check "it starts" wait_part "${D}/Q/m-00001-of-00002.gguf.part"
: >"${FAKE}/unplugged"
check "unplugging stops it" wait_phase failed
check "in plain words" has "$(j .error)" "drive was disconnected"
run resume
check "resume waits for the drive" has "${OUT}" "isn't connected"
rm "${FAKE}/unplugged" "${T}/ctl/slow"
"${A}" resume >/dev/null
check "plugged in again, it finishes" wait_phase "done"
check "whole on the drive" whole "${D}"
echo keep >"${FAKE}/drive/holiday.txt"
run remove --yes
check "remove leaves the drive as it was" test "$(find "${FAKE}/drive" -mindepth 1)" = "${FAKE}/drive/holiday.txt"

# --- pause, a shutdown, cancel --------------------------------------------------
fresh pause
: >"${T}/ctl/slow"
run install large
P="${MODEL}/Q/m-00001-of-00002.gguf.part"
check "it starts" wait_part "${P}"
check "nothing under the final name meanwhile" test ! -e "${MODEL}/Q/m-00001-of-00002.gguf"
run install large
check "a second download is refused" has "${OUT}" "already going on"
run pause
check "paused" test "$(j .phase)" = paused
have=$(stat -c %s "${P}")
sleep 0.6
check "and nothing more arrives" test "$(stat -c %s "${P}")" = "${have}"
"${A}" resume >/dev/null
sleep 0.5
kill -TERM -- "-$(<"${FAKE}/unit.pid")" # the computer shuts down
sleep 0.5
check "after a shutdown it is not marked paused" test "$(j .phase)" != paused
rm "${T}/ctl/slow"
systemctl --user restart forge-assistant.service # the next login
check "and goes on by itself" wait_phase "done"

fresh cancel
: >"${T}/ctl/slow"
run install large
check "it starts" wait_part "${MODEL}/Q/m-00001-of-00002.gguf.part"
run cancel
sleep 0.5
check "cancel leaves nothing" nothing_left
check "and no mind.conf" test ! -e "${CONF}"

# --- the caller goes away (Welcome closed) -----------------------------------------
fresh closed
: >"${T}/ctl/slow"
setsid bash -c '"$0" install large; sleep 30' "${A}" >/dev/null 2>&1 &
caller=$!
sleep 0.7
kill -- "-${caller}" 2>/dev/null
rm "${T}/ctl/slow"
check "closing what started it doesn't stop it" wait_phase "done"

# --- engine setup fails ------------------------------------------------------------
fresh engine
: >"${FAKE}/engine-fails"
run install large
check "an engine that can't be set up is said" wait_phase failed
check "no assistant is chosen" test ! -e "${CONF}"
rm "${FAKE}/engine-fails"
: >"${T}/ctl/requests"
"${A}" resume >/dev/null
check "resume finishes without downloading again" wait_phase "done"
check "no second model download" not grep -q gguf "${T}/ctl/requests"

# --- a folder already there -----------------------------------------------------------
fresh use
mkdir -p "${FAKE}/drive/mine"
cp "${REPO}"/Q/* "${REPO}"/MTP/* "${FAKE}/drive/mine/"
run use large "${FAKE}/drive/mine"
check "use: accepted" test "${RC}" = 0
check "use: checked and set up" wait_phase "done"
check "use: nothing downloaded" not grep -q gguf "${T}/ctl/requests"
check "use: points at their files" grep -qF "import ${FAKE}/drive/mine/m-00001-of-00002.gguf" "${FAKE}/colibri"
run move large internal
check "use: moving in copies their files" wait_phase "done"
check "use: and leaves the originals, saying so" bash -c "[[ \$(find '${FAKE}/drive/mine' -type f | wc -l) == 3 && -f '${MODEL}/Q/m-00001-of-00002.gguf' ]]"
check "use: says it" has "$(j .note)" "originals are still where they were"
run remove --yes
check "use: remove keeps their files" test "$(find "${FAKE}/drive/mine" -type f | wc -l)" = 3
truncate -s 1000 "${FAKE}/drive/mine/m-00002-of-00002.gguf"
run use large "${FAKE}/drive/mine"
check "use: a half file is refused at once" has "${OUT}" "not complete"
head -c 200000 /dev/urandom >"${FAKE}/drive/mine/m-00002-of-00002.gguf"
run use large "${FAKE}/drive/mine"
check "use: a wrong one is found by its checksum" wait_phase failed
check "use: and left as it is" test -s "${FAKE}/drive/mine/m-00002-of-00002.gguf"

# --- a listed model: llama.cpp's, no colibri ---------------------------------------
export FORGE_ASSISTANT_OLD=
has_conf() { grep -qxF -- "$1" "${CONF}"; }
fresh listed
mkdir -p "$(dirname "${CONF}")"
printf 'model=qwen3:4b\n' >"${CONF}"
O="${DATA}/models/one"
run install one
check "a listed model downloads" wait_phase "done"
check "into models/<id>, right and with no part" bash -c "cmp -s '${O}/one-Q4.gguf' '${T}/www/org/one/resolve/r1/one-Q4.gguf' && [[ -z \$(find '${O}' -name '*.part') ]]"
check "from the pinned revision" grep -qF "GET /org/one/resolve/r1/one-Q4.gguf" "${T}/ctl/requests"
check "no colibri is fetched or installed" bash -c "! grep -q colibri '${T}/ctl/requests' && [[ ! -e '${XDG_DATA_HOME}/colibri' && ! -e '${FAKE}/colibri' ]]"
check "mind.conf: llama.cpp's model, the rest kept" test "$(cat "${CONF}")" = "model=qwen3:4b
model_id=one
model_name=One 15B
model_file=${O}/one-Q4.gguf
model_context=16384
model_cache=f16
assistant=model"
check "status names it as the one in use" test "$(j '"\(.assistant) \(.installed.one.name) \(.installed.one.bytes) \(.installed.one.connected)"')" = "one One 15B 140000 true"
check "no folder for colibri" test ! -e "${DATA}/model-one"
run idle one 25
check "idle time is Striker's key" has_conf model_idle_minutes=25
check "in status" test "$(j .idle_minutes.model)" = 25
run verify one
check "a sound model passes" wait_phase "done"
: >"${T}/ctl/requests"
run switch none
run install one
check "installing it again only switches" bash -c "grep -qx assistant=model '${CONF}' && [[ ! -s '${T}/ctl/requests' ]]"
run switch two
check "an absent one can't be switched to" has "${OUT}" "isn't installed"
run install nothing-such
check "an unknown id is refused" test "${RC}" = 2
run install ../one
check "and a path for an id" test "${RC}" = 2

# --- base and adapter: both there and checked before it is used ---
: >"${T}/ctl/requests"
run install two
check "the second downloads" wait_phase "done"
T2="${DATA}/models/two"
check "both files" bash -c "cmp -s '${T2}/base-Q4.gguf' '${T}/www/org/two/resolve/r2/base-Q4.gguf' && cmp -s '${T2}/adapter.gguf' '${T}/www/org/two/resolve/r2/adapter.gguf'"
check "base and adapter in mind.conf" bash -c "grep -qx 'model_file=${T2}/base-Q4.gguf' '${CONF}' && grep -qx 'model_adapter=${T2}/adapter.gguf' '${CONF}' && grep -qx model_id=two '${CONF}'"
run switch one
check "switching writes all its lines, the adapter gone" bash -c "grep -qx model_id=one '${CONF}' && ! grep -q model_adapter '${CONF}' && grep -qx model_idle_minutes=25 '${CONF}'"
mv "${T2}/adapter.gguf" "${FAKE}/aside"
run switch two
check "with a file gone it is not switched to" has "${OUT}" "files are gone"
check "and nothing changed" has_conf model_id=one
mv "${FAKE}/aside" "${T2}/adapter.gguf"

# --- move and remove ---
run move one "${FAKE}/drive"
check "it moves" wait_phase "done"
D1="${FAKE}/drive/forge-assistant/one"
check "the one in use is found where it went" bash -c "[[ ! -e '${O}' ]] && grep -qx 'model_file=${D1}/one-Q4.gguf' '${CONF}' && grep -qx assistant=model '${CONF}'"
run move two "${FAKE}/drive"
check "moving another does not switch to it" wait_phase "done"
check "the model lines still name the first" bash -c "grep -qx model_id=one '${CONF}' && grep -qx 'model_file=${D1}/one-Q4.gguf' '${CONF}' && ! grep -q model_adapter '${CONF}'"
run switch two
check "then it can be used from there" has_conf "model_adapter=${FAKE}/drive/forge-assistant/two/adapter.gguf"
run remove two --list --json
check "remove lists both its files, no others" test "$(jq -r '"\(.total) \(.items|length)"' <<<"${OUT}")" = "160000 2"
run remove two --yes
check "removed: its lines gone, no model in use" bash -c "[[ ! -e '${FAKE}/drive/forge-assistant/two' ]] && grep -qx assistant=none '${CONF}' && ! grep -q -e '^model_file=' -e '^model_id=' -e '^model_adapter=' '${CONF}' && grep -qx model=qwen3:4b '${CONF}'"
check "the other stays" test -s "${D1}/one-Q4.gguf"
run remove one --yes
check "the last one leaves nothing" bash -c "[[ ! -e '${DATA}' && ! -e '${STATE}' && -z \$(find '${FAKE}/drive' -mindepth 1) ]]"

# --- damaged, broken off, no room, cancel ---
fresh listedbad
good="${T}/www/org/two/resolve/r2/adapter.gguf"
cp "${good}" "${T}/good2"
head -c 40000 /dev/urandom >"${good}"
run install two
check "a damaged adapter fails the model" wait_phase failed
check "in plain words" has "$(j .error)" "checksum doesn't match"
check "not installed, not switched to" bash -c "[[ ! -e '${DATA}/installed/two' && ! -e '${CONF}' ]]"
cp "${T}/good2" "${good}"
"${A}" resume >/dev/null
check "resume gets it right" wait_phase "done"
check "without the good base again" test "$(grep -c 'GET .*base-Q4' "${T}/ctl/requests")" = 1
check "and it is in use" has_conf model_id=two

fresh listedcut
: >"${T}/ctl/drop"
run install one
check "a broken connection goes on where it stopped" wait_phase "done"
check "with a Range request" grep -qE 'GET /org/one.* bytes=[1-9]' "${T}/ctl/requests"
check "whole" cmp -s "${DATA}/models/one/one-Q4.gguf" "${T}/www/org/one/resolve/r1/one-Q4.gguf"

fresh listedroom
echo 100000 >"${FAKE}/free"
run install one
check "no room is said" has "${OUT}" "Not enough room"
check "and nothing fetched" bash -c "[[ ${RC} == 1 ]] && ! grep -q GET '${T}/ctl/requests' 2>/dev/null"

fresh listedpause
: >"${T}/ctl/slow"
run install one
check "it starts" wait_part "${DATA}/models/one/one-Q4.gguf.part"
run pause
check "paused" test "$(j .phase)" = paused
run cancel
check "cancel leaves nothing" nothing_left
check "and no mind.conf" test ! -e "${CONF}"

fresh listeduse
mkdir -p "${FAKE}/drive/mine"
cp "${T}"/www/org/two/resolve/r2/* "${FAKE}/drive/mine/"
run use two "${FAKE}/drive/mine"
check "use: their files are checked and set up" wait_phase "done"
check "use: nothing downloaded" not grep -q gguf "${T}/ctl/requests"
check "use: mind.conf names their files" has_conf "model_adapter=${FAKE}/drive/mine/adapter.gguf"
run remove two --yes
check "use: remove keeps them" test "$(find "${FAKE}/drive/mine" -type f | wc -l)" = 2

# --- an old Medium install beside it -----------------------------------------------
fresh beside
FORGE_ASSISTANT_OLD=1 run install medium
check "an old Medium install" wait_phase "done"
: >"${T}/ctl/requests"
run install one
check "the new model beside it" wait_phase "done"
check "Medium stays, its line too" bash -c "[[ -s '${DATA}/models/m9/b.gguf' ]] && grep -qx 'medium_model=${DATA}/model-medium' '${CONF}' && grep -qx assistant=model '${CONF}'"
check "both installed, the new one in use" test "$(j '"\(.assistant) \(.installed|keys|join(","))"')" = "one medium,one"
run switch medium
check "back to Medium" has_conf assistant=medium
run verify medium
check "Medium can be checked" wait_phase "done"
run move medium "${FAKE}/drive"
check "and moved" wait_phase "done"
run switch one
run remove medium --yes
check "removing Medium takes colibri, keeps the new one" bash -c "[[ ! -e '${XDG_DATA_HOME}/colibri/terminal' && ! -e '${DATA}/model-medium' && -s '${DATA}/models/one/one-Q4.gguf' ]] && ! grep -q medium_model '${CONF}' && grep -qx assistant=model '${CONF}'"
check "and it is still in status" test "$(j '.installed|keys|join(",")')" = one

# an update that drops a model from the list leaves the installed one usable
printf '{"default":"two","models":[%s]}' "$(jq -c '.models[1]' "${T}/models.json")" >"${FAKE}/models.json"
FORGE_ASSISTANT_MODELS="${FAKE}/models.json" run check --json
check "a dropped one still has its row" test "$(c '.choices.one|"\(.installed) \(.offered) \(.name)"')" = "true false One 15B"
FORGE_ASSISTANT_MODELS="${FAKE}/models.json" run switch one
check "and can be used" test "${RC}" = 0
FORGE_ASSISTANT_MODELS="${FAKE}/models.json" run remove one --yes
check "and removed" test "${RC} $(j '.installed|length')" = "0 0"

# --- one of the database: the same checked path --------------------------------
fresh database
run check --json
check "the database's models aren't asked about one by one" test "$(c '.choices["lib-big"] // "none"')" = none
run check --json --model lib-big
check "until one is wanted" test "$(c '.choices["lib-big"] | "\(.name) \(.download)"') $(c '.places[0].fits["lib-big"]')" = "Big-8B 160000 true"
run install lib-big
check "it downloads" wait_phase "done"
root="${XDG_DATA_HOME}/forge-assistant/models/lib-big"
check "both parts, at the pinned revision" test -f "${root}/Q/big-Q4-00001-of-00002.gguf" -a -f "${root}/Q/big-Q4-00002-of-00002.gguf"
check "llama.cpp gets the first part" grep -qxF "model_file=${root}/Q/big-Q4-00001-of-00002.gguf" "${XDG_CONFIG_HOME}/forge/mind.conf"
check "it is the model in use" grep -qxF "model_id=lib-big" "${XDG_CONFIG_HOME}/forge/mind.conf"
run check --json
check "once here it is among the choices" test "$(c '.choices["lib-big"] | "\(.installed) \(.download)"')" = "true 160000"
run verify lib-big
check "its files check" wait_phase "done"
run remove lib-big --yes
check "it is removed" not test -e "${root}"
run install lib-wrong
check "a file that isn't the listed one is refused" wait_phase failed
check "and is not installed" not test -e "${XDG_DATA_HOME}/forge-assistant/installed/lib-wrong"
run cancel

# --- colibri's real installer, when its release files are at hand ----------------------
if [[ -n ${FORGE_TEST_COLIBRI_FEED:-} ]]; then
    fresh realcolibri
    jq --arg base "file://${FORGE_TEST_COLIBRI_FEED}" --slurpfile real "${HERE}/../assistant.json" \
        '.colibri = ($real[0].colibri | .base = $base)' "${T}/catalog.json" >"${FAKE}/catalog.json"
    FORGE_ASSISTANT_CATALOG="${FAKE}/catalog.json" "${A}" install large >/dev/null
    wait_phase failed 120 >/dev/null # the model is pretend: colibri's importer refuses it
    check "the real installer ran and passed its signature check" bash -c "[[ -x '${XDG_DATA_HOME}/colibri/terminal/bin/colibri' ]]"
    check "the real importer refused a pretend model, in plain words" has "$(j .error)" "couldn't read the model"
    version="$("${XDG_DATA_HOME}/colibri/terminal/bin/colibri" --version 2>&1)"
    check "colibri answers (${version%%$'\n'*})" has "${version}" "2.5.0"
    FORGE_ASSISTANT_CATALOG="${FAKE}/catalog.json" "${A}" remove --yes >/dev/null
    check "and is removed again" test ! -e "${XDG_DATA_HOME}/colibri"
fi

echo
((fails == 0)) && echo "all passed" || echo "${fails} failed"
((fails == 0))
