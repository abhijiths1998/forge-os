. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
T=$HOME/typed
mkdir -p "$T"

echo "== a clip ends up as text in the focused window"
window editor-a "$T/a"
export BELLOWS_TEST_AUDIO=$E2E/en.wav
check "status is idle before" is "$(status)" idle
check "stop with nothing running is harmless" is "$(bellows stop)" idle
start=$(date +%s%N)
bellows start
check "listening" until_status listening 5
sleep 5.5
bellows stop >/dev/null
released=$(date +%s%N)
check "typed" until_status typed 40
echo "     stop → typed: $((($(date +%s%N) - released) / 1000000)) ms"
echo "     window has: $(contents "$T/a")"
check "the words arrived" grep -qi "report" "$T/a"
check "spoken punctuation" grep -q "," "$T/a"

echo "== it stops by itself after silence"
: >"$T/a"
sleep 2
bellows toggle >/dev/null
check "typed without a stop" until_status typed 40

echo "== silence types nothing"
fresh
before=$(contents "$T/a")
BELLOWS_TEST_AUDIO=$E2E/silence.wav bellows start
check "gives up" until_status error 20
check "nothing typed" is "$(contents "$T/a")" "$before"

echo "== other scripts, whatever the layout"
fresh
window editor-u "$T/u"
BELLOWS_WHISPER=$E2E/bin/whisper-unicode bellows start
sleep 3
bellows stop >/dev/null
check "typed" until_status typed 30
sleep 0.5
want='Héllo naïve café — ß €
Привет, नमस्ते, 日本語 🎉 {ok} '\''q'\'' \ $HOME `id`'
check "exact Unicode text" is "$(contents "$T/u")" "$want"
echo "     window has: $(contents "$T/u" | tr '\n' '|')"

echo "== the real keyboard is as it was"
hearthctl test key 30 >/dev/null
hearthctl test key 57 >/dev/null
hearthctl test key 16 >/dev/null
sleep 0.5
check "a physical a, space, q follow" is "$(contents "$T/u")" "$want""a q"

echo "== long text is typed whole"
: >"$T/u"
window editor-l "$T/l"
long=$(for i in $(seq 1 60); do printf 'Wörd%s αβγδεζηθ 一二三四五六七八九十 ' "$i"; done)
printf '%s\n%s' "$(printf %s "$long" | wc -c)" "$long" | bellows __type >/dev/null
sleep 1
check "every character of $(printf %s "$long" | wc -m)" is "$(contents "$T/l")" "$long"

echo "== an X11 window (XWayland)"
: >"$T/x"
hearthctl launch "env GDK_BACKEND=x11 $E2E/bin/target editor-x $T/x" >/dev/null
sleep 3
x11='Xwayland ünï — 日本 ok'
printf '%s\n%s' "$(printf %s "$x11" | wc -c)" "$x11" | bellows __type >/dev/null
sleep 1
check "X11 gets it too" is "$(contents "$T/x")" "$x11"

echo "== the window changed: clipboard, nothing typed"
fresh
window editor-b "$T/b"
bellows start
sleep 6
window editor-c "$T/c"
bellows stop >/dev/null
check "copied" until_status copied 40
check "old window untouched" is "$(contents "$T/b")" ""
check "new window untouched" is "$(contents "$T/c")" ""
echo "     clipboard: $(wl-paste -n)"
check "clipboard has the words" sh -c 'wl-paste -n | grep -qi report'

echo "== who sees the virtual keyboard"
seen=$(sandboxed)
echo "$seen" | sed 's/^/     /'
check "a plain client does" grep -q "plain: keyboard=1 context=1" <<<"$seen"
check "a sandboxed one doesn't" grep -q "sandboxed: keyboard=0 context=0" <<<"$seen"
check "no protocol (another compositor): exit 3" sh -c 'WAYLAND_DISPLAY=forge-host bellows __type </dev/null; [ $? = 3 ]'

echo "== locked"
fresh
window editor-d "$T/d"
bellows start
sleep 6
hearthctl lock >/dev/null
check "copied, not typed" until_status copied 40
check "nothing in the window" is "$(contents "$T/d")" ""
printf '6\nsecret' | bellows __type >/dev/null
sleep 1
check "the compositor drops keys while locked" is "$(contents "$T/d")" ""
fresh
bellows start
sleep 1
check "doesn't listen at a lock screen" is "$(status)" idle

fresh
echo "== $fails failed"
exit $((fails > 0))
