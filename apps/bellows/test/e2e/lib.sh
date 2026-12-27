# Shared by the hooks (run inside the headless session).
set -u
export PATH="$E2E/bin:$PATH"
real_home=$(getent passwd "$(id -u)" | cut -d: -f6)
export BELLOWS_MODELS=${E2E_MODELS:-$real_home/.local/share/classnotes/models}
export BELLOWS_WHISPER=${E2E_WHISPER:-$real_home/.local/share/classnotes/whisper.cpp/build/bin/whisper-cli}
fails=0
check() { # description, command…
    local what=$1
    shift
    if "$@" >/dev/null 2>&1; then echo "ok   $what"; else
        echo "FAIL $what"
        fails=$((fails + 1))
    fi
}
is() { [ "$1" = "$2" ]; }
status() { bellows status; }
until_status() { # state, seconds
    local i
    for ((i = 0; i < ${2:-60} * 10; i++)); do
        [ "$(status)" = "$1" ] && return 0
        sleep 0.1
    done
    echo "     (still $(status), wanted $1)"
    return 1
}
# The listener keeps the environment it started with.
fresh() {
    pkill -x bellows 2>/dev/null
    sleep 0.5
}
window() { # app_id file
    : >"$2"
    target "$1" "$2" &
    sleep 1.5
}
contents() { cat "$1" 2>/dev/null; }
