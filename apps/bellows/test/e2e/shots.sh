# Every pill state and the settings window, in $MODE.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
T=$HOME/typed
mkdir -p "$T"
shot() {
    sleep "${2:-0.6}"
    hearthctl screenshot "$OUT/$1-$MODE.png" >/dev/null
    sleep 1.5
}
window editor "$T/a"
export BELLOWS_TEST_AUDIO=$E2E/en.wav
bellows start
shot listening 2
fresh
BELLOWS_WHISPER=$E2E/bin/whisper-slow bellows start
sleep 3
bellows stop >/dev/null
shot thinking 1
fresh
BELLOWS_WHISPER=$E2E/bin/whisper-unicode bellows start
sleep 3
bellows stop >/dev/null
until_status typed 30
shot typed 0.3
fresh
bellows start
sleep 6
window other "$T/b"
bellows stop >/dev/null
until_status copied 40
shot copied 0.3
fresh
BELLOWS_TEST_AUDIO=$E2E/silence.wav bellows start
until_status error 20
shot error 0.3
fresh
mkdir -p "$HOME/none"
BELLOWS_MODELS=$HOME/none bellows start
until_status error 10
shot nomodel 0.3
fresh
BELLOWS_MODELS=$HOME/none bellows settings &
shot settings-nomodel 7
kill $! 2>/dev/null
sleep 0.5
bellows settings &
shot settings 7
kill $! 2>/dev/null
exit 0
