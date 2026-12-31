#!/usr/bin/env python3
"""Cuts Forge OS's system sounds out of real recordings (credits.md).

    make.py RECORDINGS OUT      RECORDINGS holds nat/, nat2/ (Wikimedia) and
                                vcsl/, vcsl2/; the page's list is written too

Nothing is generated: a sound is one or more recorded moments laid one after
the other, with rumble below the sound taken away, fades and a set loudness."""
import base64, json, os, re, subprocess, sys
import numpy as np

SR = 48000
SRC, OUT = sys.argv[1:3]
SUI, TIDE, GARDEN = "nat/Suikinkutsu-LS100109.ogg", "nat/Water_over_rocks_as_tide_recedes.ogg", "nat/Birds_chirping_in_a_garden.ogg"
ROBIN, GURGLE, KNOCK, PLOP = "nat/Oriental_magpie-robin_call.ogg", "nat/Water_bubbles_chortling.ogg", "nat/Knocking_on_wood_or_door.ogg", "nat/Emptying_syringe_in_water_fast.ogg"
K = "vcsl/Kalimba__Mbira6_Normal_MainSpirit_%s_vl3_rr2.wav"
H = "vcsl/HandChimes__sus_%s_r01_main.wav"
N, V = "nat2/%s.ogg", "vcsl2/%s.wav"
# name: (file, from second (None: where it begins), length, rumble cut Hz, fade in, fade out)
drop = lambda t, n=.75: (SUI, t - .02, n, 750, .008, .3)
kal = lambda n, long=1.6: (K % n, None, long, 90, 0, .6)
chime = lambda n, long=2.2: (H % n, None, long, 150, 0, 1.2)
C = {
    "low1": drop(13.165, .8), "low2": drop(18.68), "low3": drop(34.75), "low4": drop(15.365),
    "mid1": drop(19.535), "mid2": drop(26.935), "mid3": drop(30.52, .58), "mid4": drop(29.405),
    "high1": drop(35.845), "high2": drop(31.135, .7), "high3": drop(41.51), "high4": drop(42.895),
    "tide": (TIDE, 6.4, 3, 120, .15, 1.8), "dawn": (GARDEN, 127.6, 3.6, 1500, .35, 1.6),
    "robin": (ROBIN, .02, 1.36, 1500, .01, .1), "gurgle": (GURGLE, 6.2, 1.3, 100, .02, .5), "plop": (PLOP, .17, .5, 200, .005, .2),
    "knock1": (KNOCK, .45, .26, 60, .004, .1), "knock2": (KNOCK, .72, .3, 60, .004, .14),
    "kb3": kal("B3_k12"), "kc4": kal("Cs4_k2"), "kd4": kal("Ds4_k13"), "kf4": kal("Fs4_k14"), "kb4": kal("B4_k15"), "kg3": kal("Gs3_k11"), "ka4": kal("A4_k1"), "kf3": kal("Fs3_k10", 2.2), "kb2": kal("B2_k8", 2.6),
    "click": ("vcsl/Woodblock__wood_click3_vl1.wav", None, .22, 150, 0, .1), "clave": ("vcsl/Claves__Claves2_Hit_v1_rr1_Mid.wav", None, .3, 200, 0, .15),
    "log": ("vcsl/SlitDrum__LogDrumLo_MedM_v2_rr1_Sum.wav", None, .5, 60, 0, .25), "log2": ("vcsl/SlitDrum__LogDrumHi_MedM_v2_rr1_Sum.wav", None, .5, 60, 0, .25),
    "slap": ("vcsl/Shaker__Mid_Shaker_Slap_rr1.wav", None, .5, 200, 0, .2),
    "cd4": chime("D4", 3), "ca4": chime("A4", 3), "cc5": chime("C5"), "cd5": chime("D5"), "ce5": chime("E5"), "cf5": chime("Fs5"), "cg5": chime("Gs5"), "ca5": chime("As5"), "cc6": chime("C6"),
    "bell1": ("vcsl/HandBells__HB_1.wav", None, 2.4, 200, 0, 1.4), "bell2": ("vcsl/HandBells__HB_2.wav", None, 1.8, 200, 0, 1), "bell3": ("vcsl/HandBells__HB_3.wav", None, 2, 200, 0, 1.2),
    # Everyday things and nature (Wikimedia), then more instruments (VCSL).
    "twig1": (N % "Snapping_twig", .26, .3, 120, .004, .15), "twig2": (N % "Snapping_twig", 1.8, .3, 120, .004, .15), "dove": (N % "Dove_cooing", 1.0, 1.95, 250, .03, .15), "budgie": (N % "Budgerigar_chirping", 3.08, .36, 900, .02, .1),
    "pot": (N % "Chiming_pottery", .225, 1.8, 150, .003, 1), "pot2": (N % "Chiming_pottery_02", .02, 1.8, 150, .003, 1), "ting": (N % "Ting", .26, 1.6, 150, .003, .9), "glass": (N % "Binging_glass", 10.75, 1.1, 300, .003, .7),
    "koshi": (N % "Windglockenspiel.Koshi", .4, 3.8, 200, .01, 2.2), "bell15": (N % "Striking_a_bell_15cm_large", 15.41, 1.2, 150, .004, .2), "gong2": (N % "Gong_or_bell_vibrant_(short)", .22, 2.2, 60, .01, 1.4), "school": (N % "Old_school_bell_4", 1.36, 2.1, 250, .01, .25),
    "switch": (N % "Clickick_switch", .05, .4, 150, .002, .15), "dip_on": (N % "Dipswitch_on_off", .13, .3, 200, .003, .06), "dip_off": (N % "Dipswitch_on_off", 2.05, .34, 200, .003, .06), "knob": (N % "Metal_rotary_knob", .31, .22, 120, .003, .12), "knob2": (N % "Metal_rotary_knob", 6, .5, 120, .003, .15),
    "pole": (N % "Hitting_wooden_pole", 1.25, .3, 80, .003, .12), "thud": (N % "Hitting_wooden_pole", 3.13, .2, 80, .003, .08), "springbox": (N % "Metal_box_springs_open", .03, .7, 120, .003, .4), "spark": (N % "Cheap_cigarette_lighter", .1, .5, 200, .004, .3),
    "bellows": (N % "Blasebalg_luftpumpe", .05, .8, 150, .03, .2), "steam": (N % "Water_vaporizing_on_hot_stones", .1, 3.2, 150, .05, 2.2), "coin": (N % "Coin_dropped_on_wooden_floor", .84, .85, 200, .003, .3), "scrap": (N % "Coins_dropped_in_metallic_moneybox_0", 2.38, .75, 200, .005, .25),
    "page": (N % "Turning_a_page", 1.35, 1.05, 300, .05, .1), "crumple": (N % "Food_wrapper_crumpling", 2.5, 1.3, 250, .05, .3), "crank": (N % "Winding_a_music_box", 1.24, .42, 200, .01, .05), "box": (N % "Musical_box_la_boheme", 1.95, 3.9, 200, .01, .7),
    "bike": ("nat2/Bicycle-bell-1.wav", 0, 1.3, 300, .005, .6),
    "anvil": (V % "Anvil__Anvil_Hit3_v2_rr1_Mid", None, 1.1, 200, 0, .6), "anvil2": (V % "Anvil__Anvil_Hit2_v2_rr1_Mid", None, 1.1, 200, 0, .6), "drum1": (V % "BrakeDrum__BrakeDrum1_Hammer_v1_rr1_Mid", None, 1.1, 250, 0, .6), "drum2": (V % "BrakeDrum__BrakeDrum2_Hammer1_v1_rr1_Mid", None, 1.1, 250, 0, .6),
    "ratchet": (V % "Ratchet__Ratchet1_Crank_rr1_Mid", None, .3, 200, 0, .15), "ratchet2": (V % "Ratchet__Ratchet2_Crank_v1_rr1_Mid", None, .35, 200, 0, .15), "gong": (V % "Gong1__gong_p", None, 2.6, 50, 0, 1.8),
    "up": (V % "DanTranh__Gliss_Up_Med_mf_1", 0, 3.4, 70, .02, 1.7), "down": (V % "DanTranh__Gliss_Dwn_Med_mf_1", 0, 3.2, 70, .01, 1.8), "rise": (V % "MarkTrees__windchimes_fastAsc1", None, 2, 400, 0, 1.4), "fall": (V % "MarkTrees__windchimes_desc1", 1, 3, 400, .1, 1.6),
    "swell1": (V % "WineGlasses__glass3_As4_Fast_1_Main", 2, 1.5, 200, .35, .8), "swell2": (V % "WineGlasses__glass4_D5_Fast_1_Main", 2, 1.5, 200, .35, .8), "tri": (V % "Triangles__Triangle1_HitFM_v1_rr1_Mid", None, .3, 500, 0, .15), "sleigh": (V % "SleighBells__Sleighbells_Hit_rr1_Mid", None, .8, 400, 0, .4),
    **{f"m{n}": (V % f"Marimba__Marimba_hit_Outrigger_{n}_med_01", None, 1.1, 70, 0, .7) for n in ("F3", "C4", "G4", "B4", "F5")},
    **{f"h{n}": (V % f"ConcertHarp__KSHarp_{n}_mf{3 if n == 'C3' else 1}", None, 2.4, 50, 0, 1.5) for n in ("C3", "G3", "C5", "E5", "G5", "D2", "F2")},
    **{f"d{n}": (V % f"DanTranh__{n}_mf_1", None, 1.7, 70, 0, 1) for n in ("Fs3", "Cs3", "Gs3", "Cs4", "Fs4")},
    **{f"p{n}": (V % f"Psaltery__BowedPsaltery_{n}_Main_Pluck_rr{r}", None, .9, 150, 0, .6) for n, r in (("D4", 1), ("D5", 1), ("Fs5", 3))},
    "bow": (V % "Psaltery__BowedPsaltery_E5_Main_LongBow_rr2", None, 1.3, 200, .05, .6), "dab": (V % "Psaltery__BowedPsaltery_C5_Main_Spic_rr1", None, .25, 200, 0, .15),
    **{f"g{n}": (V % f"Glockenspiel__glock_soft_{n}_01", None, 1.5, 300, 0, 1) for n in ("G5", "C6", "G6")},
    **{f"o{n}": (V % f"Ocarina__ocarina_{n}_staccato0", None, .5, 250, 0, .1) for n in ("D5", "A4", "Fs5")},
}
# How loud the loudest tenth of a second is; no peak goes over .7.
LOUD = {"start": .11, "shut-down": .10, "lock": .06, "unlock": .06, "notification": .09, "urgent": .13, "alarm": .15, "finished": .09, "device-in": .09, "device-out": .08,
        "charger": .07, "battery-low": .11, "screenshot": .07, "volume": .045, "refused": .08, "empty-bin": .07}
# For each set what a sound is, and what plays when: "clip@second*loudness".
SETS = {
    "mix": {"start": "Zither, sweeping up|up@0", "shut-down": "Waves over rocks|tide@0", "lock": "Small switch, off|dip_off@0", "unlock": "Small switch, on|dip_on@0", "notification": "A clay bowl|pot@0", "urgent": "Bicycle bell|bike@0", "alarm": "Magpie-robin|robin@0 robin@1.6 robin@3.2",
            "finished": "An anvil|anvil@0 anvil2@.16*.6", "device-in": "Marimba, up|mC4@0*.8 mG4@.13", "device-out": "Marimba, down|mG4@0*.8 mC4@.13", "charger": "Singing wine glasses|swell1@0 swell2@.12", "battery-low": "A dove|dove@0", "screenshot": "Light switch, twice|switch@0", "volume": "A water drop|mid3@0", "refused": "Knocks on wood|knock1@0*.8 knock2@.16", "empty-bin": "Crumpled wrapper|crumple@0"},
    "forge": {"start": "Bellows, then the anvil|bellows@0*.5 anvil@.72*.8 anvil2@1.02 drum1@1.02*.5", "shut-down": "Hot stone in water|drum2@0*.5 steam@.12", "lock": "A metal knob turned|knob2@0", "unlock": "Metal box springs open|springbox@0", "notification": "Hammer on a brake drum|drum1@0", "urgent": "Three hammer blows|drum2@0 drum2@.17*.8 drum1@.34", "alarm": "Old school bell|school@0 school@2.05",
              "finished": "Two on the anvil|anvil2@0*.7 anvil@.2", "device-in": "Ratchet, then a tap|ratchet@0*.6 anvil@.22*.7", "device-out": "Ratchet|ratchet2@0", "charger": "A lighter's spark|spark@0", "battery-low": "A soft gong|gong@0", "screenshot": "Light switch, twice|switch@0", "volume": "Knob click|knob@0", "refused": "Dull wooden blows|thud@0*.8 thud@.15", "empty-bin": "Coins into a tin|scrap@0"},
    "strings": {"start": "Concert harp, up|hC3@0*.7 hG3@.13*.7 hC5@.26*.8 hE5@.39*.8 hG5@.52", "shut-down": "Concert harp, down|hG5@0*.7 hE5@.15*.7 hC5@.3*.8 hG3@.45*.8 hC3@.6", "lock": "Psaltery, down|pD5@0*.7 pD4@.12", "unlock": "Psaltery, up|pD4@0*.7 pD5@.12", "notification": "Vietnamese zither|dCs4@0*.8 dFs4@.11", "urgent": "Psaltery, three times|pFs5@0 pFs5@.16*.8 pFs5@.32", "alarm": "A music box|box@0",
                "finished": "Zither, sweeping up|up@0", "device-in": "Zither, two notes up|dGs3@0*.8 dCs4@.13", "device-out": "Zither, two notes down|dCs4@0*.8 dGs3@.13", "charger": "A bowed string|bow@0", "battery-low": "Low zither, twice|dFs3@0 dCs3@.28 dFs3@1*.9 dCs3@1.28*.9", "screenshot": "Winding the music box|crank@0", "volume": "A dab of the bow|dab@0", "refused": "Lowest harp strings|hD2@0 hF2@.02*.7", "empty-bin": "Zither, sweeping down|down@0"},
    "glass": {"start": "Koshi wind chime|koshi@0", "shut-down": "Chimes, falling|fall@0", "lock": "Clay bowl|pot2@0", "unlock": "A ting|ting@0", "notification": "A struck glass|glass@0", "urgent": "Glass, three times|glass@0 glass@.17*.8 glass@.34", "alarm": "A brass bell|bell15@0 bell15@.6 bell15@1.2 bell15@2.4 bell15@3",
              "finished": "Chimes, rising|rise@0", "device-in": "Two clay bowls, up|pot2@0*.7 pot@.14", "device-out": "Two clay bowls, down|pot@0*.7 pot2@.14", "charger": "Singing wine glasses|swell1@0 swell2@.12", "battery-low": "A deep gong|gong2@0", "screenshot": "Triangle, held|tri@0*.6 tri@.1", "volume": "Triangle, one tap|tri@0", "refused": "A wooden pole|pole@0*.8 pole@.15", "empty-bin": "A coin on the floor|coin@0"},
    "water": {"start": "Birds at dawn and drops|dawn@0*.75 low1@.35 mid1@.8 high1@1.3*.9", "shut-down": "Waves over rocks|tide@0", "lock": "A twig snaps|twig1@0", "unlock": "Another twig|twig2@0", "notification": "One ringing drop|high1@0", "urgent": "Three quick drops|high1@0 high1@.22*.8 high2@.44", "alarm": "Magpie-robin|robin@0 robin@1.6 robin@3.2", "finished": "Three drops, rising|low2@0*.8 mid1@.17*.9 high1@.36",
              "device-in": "Two drops, up|low1@0 high2@.17", "device-out": "Two drops, down|high2@0*.8 low1@.17", "charger": "A budgerigar|budgie@0", "battery-low": "A dove|dove@0", "screenshot": "Wood blocks|click@0*.7 click@.09", "volume": "A small drop|mid3@0", "refused": "Knocks on wood|knock1@0*.8 knock2@.16", "empty-bin": "Gurgling water|gurgle@0"},
    "wood": {"start": "Kalimba, up|kb3@0*.8 kf4@.2*.8 kb4@.42 kb2@.42*.7", "shut-down": "Kalimba, down|kb4@0*.8 kf4@.2*.8 kb3@.42 kb2@.42*.8", "lock": "A twig snaps|twig1@0", "unlock": "Another twig|twig2@0", "notification": "Kalimba, two notes|kf4@0*.8 kb4@.12", "urgent": "Ocarina|oD5@0 oFs5@.16 oFs5@.42", "alarm": "Kalimba rhythm|kb4@0 kf4@.18 kb4@.36 kb4@1 kf4@1.18 kb4@1.36 kb4@2 kf4@2.18 kb4@2.36",
             "finished": "Marimba run|mC4@0*.8 mG4@.12*.8 mB4@.24*.9 mF5@.36", "device-in": "Log drum, up|log@0*.8 log2@.14", "device-out": "Log drum, down|log2@0*.8 log@.14", "charger": "Ratchet|ratchet@0", "battery-low": "Low marimba|mC4@0 mF3@.26 mC4@.95*.9 mF3@1.21*.9", "screenshot": "Wood blocks|click@0*.7 click@.09", "volume": "Wood block|click@0", "refused": "Knocks on wood|knock1@0*.8 knock2@.16", "empty-bin": "Turning a page|page@0"},
    "bells": {"start": "Hand chimes, up|cd4@0*.8 ca4@.22*.8 cd5@.44 cf5@.7", "shut-down": "Hand chimes, down|cf5@0*.7 cd5@.22*.8 ca4@.44*.8 cd4@.7", "lock": "Triangle, held|tri@0", "unlock": "Triangle, twice|tri@0*.7 tri@.12", "notification": "Small bell from Nepal|bell3@0", "urgent": "Bicycle bell|bike@0", "alarm": "Old school bell|school@0 school@2.05",
              "finished": "Glockenspiel|gG5@0*.7 gC6@.13*.8 gG6@.28*.8", "device-in": "Chimes, up|ca4@0*.8 ce5@.13", "device-out": "Chimes, down|ce5@0*.8 ca4@.13", "charger": "Sleigh bells|sleigh@0", "battery-low": "A soft gong|gong@0", "screenshot": "Light switch, twice|switch@0", "volume": "Claves|clave@0", "refused": "Wooden blows|pole@0*.8 pole@.15", "empty-bin": "A coin on the floor|coin@0"},
}


def clip(name):
    path, at, long, cut, rise, fall = C[name]
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", f"{SRC}/{path}", "-af", f"highpass=f={cut}:p=2,highpass=f={cut}:p=2", "-ac", "2", "-ar", str(SR), "-f", "f32le", "-"], capture_output=True, check=True).stdout
    x = np.frombuffer(raw, np.float32).reshape(-1, 2)
    if at is None:  # where it begins: 5 ms before it is first a twentieth of its loudest
        loud = np.abs(x).max(1)
        at = max(0, np.argmax(loud > loud.max() / 20) / SR - .005)
    x = x[int(at * SR):int((at + long) * SR)].copy()
    n = max(int(rise * SR), 48); x[:n] *= np.linspace(0, 1, n)[:, None]
    n = min(int(fall * SR), len(x)); x[-n:] *= (np.cos(np.linspace(0, np.pi, n))[:, None] + 1) / 2
    return x / np.abs(x).max()


made = {n: clip(n) for n in C}
for kind, sounds in SETS.items():
    os.makedirs(f"{OUT}/{kind}", exist_ok=True)
    for name, line in sounds.items():
        line = line.split("|")[1]
        parts = [(made[p.split("@")[0]], *(float(v) for v in (p.split("@")[1] + "*1").split("*")[:2])) for p in line.split()]
        y = np.zeros((max(int(at * SR) + len(x) for x, at, _ in parts), 2), np.float32)
        for x, at, loud in parts:
            i = int(at * SR); y[i:i + len(x)] += x * loud
        if name == "shut-down":  # the computer waits two seconds for it, no longer
            y = y[:int(1.9 * SR)]; n = min(int(1.1 * SR), len(y)); y[-n:] *= (np.cos(np.linspace(0, np.pi, n))[:, None] + 1) / 2
        tenth = np.sqrt(np.convolve((y ** 2).mean(1), np.ones(SR // 10) / (SR // 10)).max())
        y *= min(LOUD[name] / tenth, .7 / np.abs(y).max())
        for ext, how in (("oga", ["-c:a", "libvorbis", "-q:a", "5"]), ("mp3", ["-c:a", "libmp3lame", "-b:a", "160k"])):
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", str(SR), "-ac", "2", "-i", "-", *how, "-map_metadata", "-1", f"{OUT}/{kind}/{name}.{ext}"], input=y.astype(np.float32).tobytes(), check=True)
        print(f"{kind:6} {name:13} {len(y) / SR:.2f} s  peak {np.abs(y).max():.2f}  rms {np.sqrt((y ** 2).mean()):.3f}")

page = os.path.join(os.path.dirname(os.path.abspath(__file__)), "index.html")
what = {k: {n: v.split("|")[0] for n, v in s.items()} for k, s in SETS.items()}
text = re.sub(r"(?m)^const WHAT=.*$", lambda _: "const WHAT=" + json.dumps(what, ensure_ascii=False) + ";", open(page).read())
open(page, "w").write(text)
for k, s in SETS.items():  # the page asks for one file a set
    open(f"{OUT}/{k}.json", "w").write(json.dumps({n: base64.b64encode(open(f"{OUT}/{k}/{n}.mp3", "rb").read()).decode() for n in s}))
