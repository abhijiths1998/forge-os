# Duress mode (plan, no release chosen)

Asked for by the user on 2026-12-31, for a future release. Nothing is built.

**The idea:** a second password. Typed at the lock screen or at sign-in in place
of the real one, it opens an ordinary-looking desktop that holds nothing real.
For when somebody makes you unlock the computer.

## What the person sees

- Settings, under Privacy: choose the second password, then fill the decoy
  (wallpaper, a few files, apps). It is set up only after the real password.
- The same screen, name and animation for both passwords, and no message that
  tells them apart.
- The way back: lock, then the real password.

## What the decoy is

- An account of its own, not an administrator, with its own home folder. Not a
  filter over the real one: what is not there can't leak.
- It can't read the real home, its keyring, browser, clipboard, notifications,
  recent files, search index, or running programs (names included).
- No other drives, no saved Wi-Fi passwords, no Bluetooth pairings, no sudo.
- Internet: off, looking like an ordinary missing connection (proposed; the
  user decides, see below).
- Work done in it goes when it closes, back to the decoy as it was set up.

## Where it goes in the code

- Lock screen: `de/crates/hearth-comp/src/lock.rs` checks the password of the
  account that is signed in, through PAM (`forge-lock`). It needs a second
  answer, "decoy", which leaves the real session locked and shows the other.
- Sign-in: `hearth-comp --greeter` under greetd (`packages/forge-login`). SDDM
  can't do this, so the new login has to be everyone's first.
- To try first, before any interface: one name leading to two accounts in
  greetd, without a longer wait or an extra failed try that gives it away.

## What it can't do, to be said in Settings

- It holds against somebody looking through the computer, not against an expert
  with the disk. The second account, the used space and the logs can be found.
- The disk password at start-up opens the whole disk. The real home needs
  encryption of its own, with a key the decoy never has; without that, the disk
  read in another computer shows everything.
- If the real session is only locked, its keys are still in memory. Safer: shut
  down before a situation where it may be needed.
- Forge is open source, so it is known that this mode exists. Settings must not
  show in the decoy whether it is set up.
- In some countries it is an offence to mislead an official about this.

It never deletes real files: a wrong key press must not cost anybody their work.

## Done means

- From inside the decoy, an independent tester with a terminal finds no real
  file, name of a program, network or account secret.
- Both passwords take equally long and look the same on film.
- Tested: wrong passwords, the lock-out after too many, sleep, restart, an
  update, and a power cut in the decoy.
- A security review by somebody who did not build it.

## Open, for the user

1. Internet in the decoy: off (proposed), or on through its own connection?
2. Which release? It is large enough for a flagship; the next free one is 2.3.
