# 2.1.1: each feature tried in a VM before it goes out

The user, 1 Jan 2027: "you can just test it in a vm and send it via ota" and "not
just the update individual features". The VM is a Forge 2.1 from the public ISO,
updated to a trial 2.1.1 (own keys, nothing uploaded). Each row is done by hand
through the real screens, in the updated system, with a picture or a figure kept.
Result: Pass, Fail (with what happened), or Not possible here. A Fail is fixed and
its row done again; nothing is published while one is open.

| # | Feature | What is done | Passes when | Result |
|---|---|---|---|---|
| 1 | Update | 2.1 to 2.1.1 in Updates | One password, one message, a restart only as needed, signs in, no failed service | Pass, twice: 2.1 to trial 4, and a fresh 2.1 to trial 6 (197 MB, one password, about 3 minutes with the restart) |
| 2 | Way back | Start menu, the version before | 2.1 starts, files are there; then 2.1.1 again | Pass: back to 2.1 from the menu, files and settings kept; then "Try 2.1.1 again" works, chats and models still there. For 2.1.2: the menu's list is hard to read, and Updates says 2.1.1 didn't start though the user chose to go back |
| 3 | Start-up | Restart twice | Menu to splash without white text; only real systems listed | Pass: menu and splash clean at both restarts, only real systems listed |
| 4 | Ext4 | The same update on an ext4 install | As 1, and says honestly if there is no way back | Pass (4th trial, Standard edition): says there is no way back and waits for "Update all the same"; then 2.1.1, the file kept, no failed service |
| 5 | Crucible | The new ISO: whole disk encrypted; beside a stand-in Windows; no internet | Installs, unlocks, Windows' files unchanged; the name Calamares nowhere | With the fixed setup on the 2.1 stick: the partition editor opens (it never did: fixed), "Set it up myself" stays, only the chosen partition is erased, a file on the one beside it is unchanged, the system starts from the disk. A locked disk without /boot is refused plainly. Still to do: the newly built ISO, when there is one |
| 6 | Screens | Second screen plugged in, out; the only one switched off | Bar and dock stay; another screen lights up | Pass: second screen in and out; the main one pulled out moves bar, dock and windows to the other and back; the only one switched off in Settings stays lit, also after a restart |
| 7 | Memory | Sign in, wait 5 minutes | Xwayland, Daymark and Firesteel not loaded; figure noted | Pass: 1.9 GB before, 1.2 GB after; Xwayland and Firesteel not loaded, Daymark 8 MB a minute after signing in |
| 8 | X11 programs | Start an X11 program, close it, start again | Opens, copy and paste both ways | Pass: xterm, both directions, closed and started again |
| 9 | Reminder | Event in 3 minutes with the calendar closed; one across sleep | The reminder comes, once | Pass: on the minute with the calendar closed, once; over sleep it comes on waking, once. The lock screen shows nothing of it |
| 10 | Firesteel | Shortcut after 5 idle minutes | Opens; calculator result copies | Pass: opens from cold, 391 copied |
| 11 | Search | "Lock", the first letters of an app | Locks; that app comes first | Pass: "lock" first and it locks; "pro" gives Prospector first; "updates" finds Settings (4th trial) |
| 12 | Windows programs | Open a .exe without Wine | Offers to install it | Pass: "Wine is needed first", with Install Wine |
| 13 | Smelter | A package with special permissions | Opens | Pass: opendoas (setuid) opens, and Smelter says what it can change |
| 14 | Foundry | Table and shape, change theme; theme on 100 slides; Redo after saving | Colours follow; seconds; Redo works | Pass: shape and table take the theme's colours; a change of theme colours all, the template's big shapes too (fixed in trial 6); Undo and Redo after saving. Many slides at once: by the automated test (60). Gradients of a template keep their own colours |
| 15 | Slide templates | Each of the ten: new, type, new slide of each layout, chart data, save, reopen | Looks like the design, nothing lost, template file unchanged | Overprint: typed, saved (6 slides, chart, template file unchanged), shown. The other nine: by the test suite (172 tests), not by hand |
| 16 | Striker, desktop | Brightness, sound, dark look, notifications, open an app, Undo | Done and undone | Pass: dark look, volume, do not disturb, open Files; Undo puts back |
| 17 | Striker, questions first | Turn Wi-Fi off, close a window, restart | Asks; No changes nothing | Pass: asks for Wi-Fi off and restart; No changes nothing, Yes restarts. At the command line none of it happens without a yes |
| 18 | Striker, files | Allow a folder, find a file, read one; ask to delete it | Found; says at once that it can't delete | Pass: found and read; asked to delete, it says at once that it can't |
| 19 | Calendar and notes | "Anything on Monday?", a note's content | Right answer | Pass: the calendar, and the note's content (after the fix) |
| 20 | Web, off | A question that needs the web | Offers once; "Answer without it" sends nothing (watched on the network) | Pass: one offer; after Answer without it no name was looked up and nothing sent, and the answer says it doesn't know |
| 21 | Web, on | The same question, no mention of searching | Searches by itself, answers, names its sources; links open | Pass with SearXNG: searches first, answers, links under the answer open in Prospector |
| 22 | Web, not needed | A sum, a file, a desktop command | No search | Pass: a sum with the web on, no search |
| 23 | Web, private | A question after reading a file | Shows the exact words first; changed words are what is sent | Pass: the exact words are shown and can be changed; the changed words are what was sent |
| 24 | Web, other sources | Wikipedia; own server; a wrong address | Works; says what is wrong | Pass: Wikipedia; an own server on this computer; a wrong address is explained; plain http to another computer is refused with a reason; "Try it" uses the address just typed |
| 25 | SearXNG | After 5 minutes; after closing Striker; after killing it | Nothing left running | Pass: stopped after 5 idle minutes; after SIGKILL of all of Striker nothing was left, the memory free |
| 26 | Mettle, download | The suggested model: pause, resume, network cut, then finish | Resumes, checksum right, Striker can use it | Pass: jump to the progress, pause, resume, network cut, finish. A hard restart right after a download left a short file listed as ready: now written to disk first |
| 27 | Mettle, small computer | The VM with 4 GB, then 8 GB of memory | Offers a smaller model, or none, with the reason | Pass: 3.5 and 5 GB, none suggested and why; 8 GB, the 4B model suggested, the larger ones too big |
| 28 | Mettle, table | Search, sort, filters, details, a download from it, no internet | Right and smooth; list shows offline | Pass: search, sort, filters, details, download; without internet the whole list and the details are there |
| 29 | Mettle, old models | A 2.1 with Medium installed, updated | Still works, can be removed | Pass: Medium downloaded on 2.1, updated, it answers, shows as in use, and can be removed. Its engine stayed in memory after the removal: fixed, with a test |
| 30 | Model problems | Too little memory, missing adapter, damaged file | A plain sentence, no crash | Pass: damaged file, deleted file and too little memory each give a plain sentence and the way out. Missing adapter: by the automated tests only |
| 31 | Licence and website links | About, credits | SearXNG, Odysseus, fonts and models are credited | The repository and packages credit Odysseus, opencode, SearXNG, fonts and models. The website's line is ready on its branch site-2.1.1, not pushed |

On the laptop itself, without installing, since a VM has no such card: MiniCPM5 on
card and RAM, its answers on rows 18 to 23, and speed beside a busy desktop.

Not possible before publishing: real games and NVIDIA sleep with the memory work,
Crucible beside a real Windows, over Wi-Fi, and on VMD drives, real PowerPoint.
These go into the release notes' "not tried" line, in plain words.

## On the laptop

The Striker of trial 6 with MiniCPM5 15B and a throw-away home, 1 January: the
model loaded in 8 seconds on the card and memory (4.8 GB on the card), searched
Wikipedia by itself, opened the page, answered with its source, and gave the
memory back when stopped. The first answer took 65 seconds, with a game running
beside it. Not together with SearXNG: its parts come with the update. SearXNG
passed in the VM with a smaller model.
