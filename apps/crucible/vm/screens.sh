# Every case of a screen that is switched off in Settings, inside the VM of
# "FORGE_TWO_SCREENS=1 drive.py ui": put this and hearth-comp into the share
# folder, then ctl.py sh "bash /run/host/screens.sh new" ("old" keeps its own).
F=/home/liveuser/.config/forge/forge.toml; L=/home/liveuser/.local/state/forge/session.log
state() { sleep 4; echo "CASE $1: $(for n in 1 2; do s=/sys/class/drm/card1-Virtual-$n; echo -n "V$n=$(cat $s/status)/$(cat $s/enabled) "; done)"; }
plug() { echo $1 > /sys/class/drm/card1-Virtual-2/status; udevadm trigger --action=change /sys/class/drm/card1; }
set1() { sed -i '/# TEST/,$d' $F; printf '# TEST\n[[outputs]]\nname = "Virtual-1"\nenabled = %s\n' $1 >> $F; chown liveuser: $F; }
cp /run/host/hearth-comp /usr/bin/hearth-comp.new; [ "$1" = new ] && mv /usr/bin/hearth-comp.new /usr/bin/hearth-comp
plug off; set1 false; systemctl restart sddm; sleep 12
state "only screen, switched off in settings"
plug on; state "second plugged in"
plug off; state "second unplugged"
plug on; sleep 3; set1 true; state "switched on while running"
set1 false; state "switched off while running"
plug off; state "second unplugged again"
echo "comp restarts: $(pgrep -c -x hearth-comp) running"; grep -aE "screen |switched off|panick|WARN.*udev" $L | sed 's/\x1b\[[0-9;]*m//g' | cut -c12-190; echo SCREENS-DONE
