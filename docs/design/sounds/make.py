#!/usr/bin/env python3
"""Cuts Forge OS's system sounds out of real recordings (credits.md).

    make.py RECORDINGS OUT      RECORDINGS holds nat/ (Wikimedia) and vcsl/

Nothing is generated: a sound is one or more recorded moments laid one after
the other, with rumble below the sound taken away, fades and a set loudness."""
import os, subprocess, sys
import numpy as np

SR = 48000
SRC, OUT = sys.argv[1:3]
SUI, TIDE, GARDEN = "nat/Suikinkutsu-LS100109.ogg", "nat/Water_over_rocks_as_tide_recedes.ogg", "nat/Birds_chirping_in_a_garden.ogg"
ROBIN, GURGLE, KNOCK, PLOP = "nat/Oriental_magpie-robin_call.ogg", "nat/Water_bubbles_chortling.ogg", "nat/Knocking_on_wood_or_door.ogg", "nat/Emptying_syringe_in_water_fast.ogg"
K = "vcsl/Kalimba__Mbira6_Normal_MainSpirit_%s_vl3_rr2.wav"
H = "vcsl/HandChimes__sus_%s_r01_main.wav"
# name: (file, from second (None: where it begins), length, rumble cut Hz, fade in, fade out)
drop = lambda t, n=.75: (SUI, t - .02, n, 750, .008, .3)
kal = lambda n, long=1.6: (K % n, None, long, 90, 0, .6)
chime = lambda n, long=2.2: (H % n, None, long, 150, 0, 1.2)
C = {
    "low1": drop(13.165, .8), "low2": drop(18.68), "low3": drop(34.75), "low4": drop(15.365),
    "mid1": drop(19.535), "mid2": drop(26.935), "mid3": drop(30.52, .58), "mid4": drop(29.405),
    "high1": drop(35.845), "high2": drop(31.135, .7), "high3": drop(41.51), "high4": drop(42.895),
    "tide": (TIDE, 6, 3.4, 120, .5, 2.2), "dawn": (GARDEN, 127.6, 3.6, 1500, .35, 1.6),
    "robin": (ROBIN, .02, 1.36, 1500, .01, .1), "gurgle": (GURGLE, 6.2, 1.3, 100, .02, .5), "plop": (PLOP, .17, .5, 200, .005, .2),
    "knock1": (KNOCK, .45, .26, 60, .004, .1), "knock2": (KNOCK, .72, .3, 60, .004, .14),
    "kb3": kal("B3_k12"), "kc4": kal("Cs4_k2"), "kd4": kal("Ds4_k13"), "kf4": kal("Fs4_k14"), "kb4": kal("B4_k15"), "kg3": kal("Gs3_k11"), "ka4": kal("A4_k1"), "kf3": kal("Fs3_k10", 2.2), "kb2": kal("B2_k8", 2.6),
    "click": ("vcsl/Woodblock__wood_click3_vl1.wav", None, .22, 150, 0, .1), "clave": ("vcsl/Claves__Claves2_Hit_v1_rr1_Mid.wav", None, .3, 200, 0, .15),
    "log": ("vcsl/SlitDrum__LogDrumLo_MedM_v2_rr1_Sum.wav", None, .5, 60, 0, .25), "log2": ("vcsl/SlitDrum__LogDrumHi_MedM_v2_rr1_Sum.wav", None, .5, 60, 0, .25),
    "slap": ("vcsl/Shaker__Mid_Shaker_Slap_rr1.wav", None, .5, 200, 0, .2),
    "cd4": chime("D4", 3), "ca4": chime("A4", 3), "cc5": chime("C5"), "cd5": chime("D5"), "ce5": chime("E5"), "cf5": chime("Fs5"), "cg5": chime("Gs5"), "ca5": chime("As5"), "cc6": chime("C6"),
    "bell1": ("vcsl/HandBells__HB_1.wav", None, 2.4, 200, 0, 1.4), "bell2": ("vcsl/HandBells__HB_2.wav", None, 1.8, 200, 0, 1), "bell3": ("vcsl/HandBells__HB_3.wav", None, 2, 200, 0, 1.2),
}
# sound: peak; then for each set what plays when: "clip@second*loudness"
PEAK = {"start": .4, "shut-down": .36, "lock": .24, "unlock": .24, "notification": .32, "urgent": .42, "alarm": .5, "finished": .32, "device-in": .32, "device-out": .3,
        "charger": .28, "battery-low": .42, "screenshot": .3, "volume": .2, "refused": .3, "empty-bin": .3}
SETS = {
    "water": {"start": "dawn@0*.75 low1@.35 mid1@.8 high1@1.3*.9", "shut-down": "tide@0*.8 high3@.1*.8 mid2@.5*.8 low1@1", "lock": "mid1@0*.7 low3@.13", "unlock": "low3@0*.7 mid1@.13",
              "notification": "high1@0", "urgent": "high1@0 high1@.22*.8 high2@.44", "alarm": "robin@0 robin@1.6 robin@3.2", "finished": "low2@0*.8 mid1@.17*.9 high1@.36", "device-in": "low1@0 high2@.17", "device-out": "high2@0*.8 low1@.17",
              "charger": "low4@0*.8 mid4@.12", "battery-low": "low1@0 low3@.3 low1@1*.9 low3@1.3*.9", "screenshot": "click@0*.7 click@.09", "volume": "mid3@0", "refused": "knock1@0*.8 knock2@.16", "empty-bin": "gurgle@0"},
    "wood": {"start": "kb3@0*.8 kf4@.2*.8 kb4@.42 kb2@.42*.7", "shut-down": "kb4@0*.8 kf4@.2*.8 kb3@.42 kb2@.42*.8", "lock": "kf4@0*.6 kb3@.11", "unlock": "kb3@0*.6 kf4@.11",
             "notification": "kf4@0*.8 kb4@.12", "urgent": "kb4@0 kb4@.17*.8 kf4@.34 kb4@.51", "alarm": "kb4@0 kf4@.18 kb4@.36 kb4@1 kf4@1.18 kb4@1.36 kb4@2 kf4@2.18 kb4@2.36", "finished": "kb3@0*.8 kd4@.13*.8 kf4@.26*.9 kb4@.4", "device-in": "log@0*.8 log2@.14", "device-out": "log2@0*.8 log@.14",
             "charger": "kg3@0*.8 kd4@.1", "battery-low": "kc4@0 kg3@.26 kc4@.95*.9 kg3@1.21*.9", "screenshot": "click@0*.7 click@.09", "volume": "click@0", "refused": "knock1@0*.8 knock2@.16", "empty-bin": "slap@0"},
    "bells": {"start": "cd4@0*.8 ca4@.22*.8 cd5@.44 cf5@.7", "shut-down": "cf5@0*.7 cd5@.22*.8 ca4@.44*.8 cd4@.7", "lock": "cf5@0*.6 cd5@.12", "unlock": "cd5@0*.6 cf5@.12",
              "notification": "bell3@0", "urgent": "bell1@0 bell1@.3*.9", "alarm": "bell1@0 bell1@.35 bell1@.7 bell1@1.6 bell1@1.95 bell1@2.3", "finished": "cd5@0*.7 cf5@.14*.8 cc6@.3*.8", "device-in": "ca4@0*.8 ce5@.13", "device-out": "ce5@0*.8 ca4@.13",
              "charger": "cd5@0*.7 cf5@.1", "battery-low": "cf5@0 cd5@.3 cf5@1.1*.9 cd5@1.4*.9", "screenshot": "clave@0*.6 clave@.09", "volume": "clave@0", "refused": "log2@0*.8 log@.15", "empty-bin": "slap@0"},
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
        parts = [(made[p.split("@")[0]], *(float(v) for v in (p.split("@")[1] + "*1").split("*")[:2])) for p in line.split()]
        y = np.zeros((max(int(at * SR) + len(x) for x, at, _ in parts), 2), np.float32)
        for x, at, loud in parts:
            i = int(at * SR); y[i:i + len(x)] += x * loud
        y *= PEAK[name] / np.abs(y).max()
        for ext, how in (("oga", ["-c:a", "libvorbis", "-q:a", "5"]), ("mp3", ["-c:a", "libmp3lame", "-b:a", "160k"])):
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", str(SR), "-ac", "2", "-i", "-", *how, "-map_metadata", "-1", f"{OUT}/{kind}/{name}.{ext}"], input=y.astype(np.float32).tobytes(), check=True)
        print(f"{kind:6} {name:13} {len(y) / SR:.2f} s  rms {np.sqrt((y ** 2).mean()):.3f}")
