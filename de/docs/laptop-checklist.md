# ForgeDE on your laptop: a checklist

About 45 minutes. Do the steps in order and write down anything that differs
from "You should see". The new version has only been tested in a window on a
desktop, never on the real screen, keyboard, lid or suspend, which is what
this list is for.

## If something goes wrong (read this first)

- **Screen frozen or black:** press `Ctrl+Alt+F3`, log in with your name and
  password, then run `sudo systemctl restart sddm`. That ends the desktop
  (unsaved work in it is lost) and brings back the login screen.
  `Ctrl+Alt+F1` or `Ctrl+Alt+F2` goes back to the desktop if it is alive.
- **ForgeDE won't start:** at the login screen pick **Hyprland** in the
  session list, then log in.
- **Logs:** `~/.local/state/forge/session.log` (this session) and
  `session.prev.log` (the one before). The panel and services:
  `journalctl --user -b -u forgede-shell -u forgede-daemon`.
- **The whole machine hangs:** hold the power button. Afterwards run
  `forge-crashlog last` to see temperatures and power just before.
- **Undo the install:** there is no uninstall command in the project. Restore
  the backup from step 2 instead (from any session or `Ctrl+Alt+F3`):

      sudo tar -xpf ~/forgede-before.tar -C /
      sudo systemctl restart sddm

  This puts the old files back. Files that only the new version added stay
  behind and do no harm.

## Before you start

1. Save your work and close what you don't want to lose. Plug in the charger.
2. Back up the desktop you have now, and your settings. In a terminal:

       sudo tar --ignore-failed-read -cpf ~/forgede-before.tar /usr/bin/forge-* /usr/bin/forgectl /usr/bin/forgede-* /usr/lib/forgede /usr/lib/systemd/user/forge* /usr/share/forge /usr/share/wayland-sessions/forge* /etc/pam.d/forge-lock /etc/gamemode.ini
       (cd ~ && tar -czf ~/forge-home-before.tar.gz .config/forge .local/lib/forge-* .local/bin/forge-* .local/share/applications/org.forgeos.* .local/share/icons/hicolor/scalable/apps/org.forgeos.notes.svg)

   You should see: no errors (a line about removing the leading `/` is fine),
   and `ls -lh ~/forgede-before.tar` shows a file of tens of MB.
   If it says a file is missing, that is fine; anything else, stop here.
3. Install. The finished version is built and tested already, in a folder of
   its own (the project folder itself has unfinished work in it):

       cd ~/Projects/forge-os-de/de/target/wt-final/de
       sudo tools/install.sh /usr

   You should see: `ForgeDE installed under /usr`.
   If it says something is "older than its sources", build it again there and
   repeat the last line:

       cargo build --release
       (cd shell && flutter build linux --release)
       (cd settings && flutter build linux --release)

4. Install the apps, with their new look and icons. Close them first (Files,
   Notes, Themes and so on): one that is open gets closed. As yourself, no sudo:

       cd ~/Projects/forge-os-de/de/target/wt-final
       mv ~/.local/share/icons/hicolor/scalable/apps/org.forgeos.notes.svg ~/org.forgeos.notes.old.svg
       utils/dev-install-app.sh forge-files forge-themes forge-calendar forge-launcher forge-notes forge-shot forge-store forge-thermal forge-gaming forge-terminal

   You should see: `installed in ...` ten times. (The `mv` puts the old Notes
   icon aside: ForgeDE never replaces an icon it didn't make.)
   To undo the apps: `tar -xzf ~/forge-home-before.tar.gz -C ~`.

## First login

5. Log out. At the login screen pick **ForgeDE**, then log in.
   You should see: the wallpaper, a panel and a dock within a few seconds.
   If not: see "If something goes wrong".
   For the new panel: Settings, Panel, Style, "Still Water". Your old settings
   are kept, so it doesn't change by itself.
6. **Pointer:** move the touchpad or mouse. You should see the pointer move
   smoothly over the desktop, over windows and over the panel.
   If there is no pointer, or it lags behind: run
   `echo 'export FORGE_NO_PLANES=1' >> ~/.zprofile`, log out and in again.
   Report that you needed this. (Remove the line to undo.)
7. Press `Super` (the Windows key), type `files`, press Enter. You should see
   Files open. Drag its title bar to the left edge: it takes the left half.
8. Leave the laptop alone for a minute. You should see nothing moving, and the
   fans staying quiet.

## Sleep, lid and screens

9. **Suspend:** press `Ctrl+Alt+Delete` for the power menu and pick
   **Sleep**. Wait 20 seconds and press a key or the power button.
   You should see: the lock screen, once, without flickering; after your
   password, everything as you left it, with Wi-Fi and sound working.
10. **Lid, no external screen:** close the lid for 30 seconds and open it.
    You should see the same as in step 9.
11. **External screen:** plug it in. You should see the desktop on both, and
    be able to move a window across. If the second screen stays black, unplug
    it, plug it in again, and note the screen's model.
12. **Lid with the external screen:** close the lid. You should see the
    desktop carry on at the external screen, with no sleep. Open the lid: the
    laptop screen comes back.
13. **Unplug:** with a window on the external screen, unplug it. You should
    see the window move to the laptop screen, fully reachable.
14. **Scale:** open Settings (quick settings, then the gear), Displays, set
    150 %, then back. You should see everything resize, with no window left
    off the screen.
15. **Another VT:** press `Ctrl+Alt+F3`, then `Ctrl+Alt+F1` (or `F2`).
    You should see a text login, then your desktop again, with the keyboard
    and pointer working and no keys stuck.

## Lock

16. **Careful:** after **3 wrong passwords within 15 minutes your account is
    locked for 10 minutes** (this laptop's standard `faillock` settings; it
    applies to `sudo` too). Type at most one wrong one.
17. Press `Super+L`. Type a wrong password, press Enter. You should see it
    refused. Type the right one: the lock screen fades to your desktop.
    If the right password is refused: `Ctrl+Alt+F3`, log in, run
    `faillock --user $USER` to see the failures, wait 10 minutes. To get out
    of the session meanwhile: `sudo systemctl restart sddm`.

## Games and battery

18. **Fullscreen game:** start a game you know from Forge Gaming or Steam,
    fullscreen. Play 5 minutes. Then `Alt+Tab` or `Super` to leave and return.
    You should see it run as smoothly as before, with sound, and the desktop
    come back intact when you quit.
19. **Battery, idle:** unplug the charger, leave the laptop untouched for
    6 minutes. You should see the screen dim, then lock and turn off at about
    5 minutes (and sleep after 15). Move the pointer to wake it.
20. Still on battery, awake and idle, note the battery percentage now and 15
    minutes later, with the screen on (turn on "Keep awake" in quick settings
    first, and off again after).

## Sending back results

21. Note for each step: OK, or what you saw instead. Then collect the logs:

        tar -czf ~/forgede-results.tar.gz -C ~ .local/state/forge
        journalctl --user -b -u forgede-shell -u forgede-daemon > ~/forgede-services.txt
        journalctl -k -b > ~/forgede-kernel.txt

    Send those three files with your notes. Look through them first if you
    share them outside your own machine: they can contain file names and
    Wi-Fi names.
22. A screenshot helps for anything that looks wrong: press `Print`.
