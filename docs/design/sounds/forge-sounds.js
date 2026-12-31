// Forge OS's system sounds, made from numbers: nothing is recorded or borrowed.
// The page (index.html) plays them; `node forge-sounds.js VOICE FOLDER` writes
// the same samples as WAV files.
const RATE = 48000;

// A voice: partials are [times the note, loudness, how long against the first].
const VOICES = {
  water: { name: 'Still water', about: 'Round drops, like the desktop itself', attack: .004, ring: .55, drop: .07, tap: 0, room: .34,
    partials: [[1, 1, 1], [2, .22, .6], [3.01, .07, .4]] },
  metal: { name: 'Anvil', about: 'A small struck bar, clear and bright', attack: .001, ring: .85, drop: 0, tap: .05, room: .24,
    partials: [[1, 1, 1], [2.756, .3, .45], [5.404, .1, .2]] },
  wood: { name: 'Workbench', about: 'A soft mallet on wood, short and dry', attack: .001, ring: .2, drop: 0, tap: .16, room: .13,
    partials: [[1, 1, 1], [3.93, .22, .3], [9.2, .05, .12]] },
};

// A sound: notes are [seconds in, MIDI note, loudness, ring]; air is a breath of
// noise [seconds in, length, from Hz, to Hz, loudness]. level is its peak.
const SOUNDS = {
  'start': { name: 'Sign in', group: 'Session', level: .42, notes: [[0, 62, .8, 1.6], [.14, 69, .8, 1.6], [.28, 74, .9, 1.8], [.46, 78, 1, 2.6]] },
  'shut-down': { name: 'Shut down and restart', group: 'Session', level: .36, notes: [[0, 78, .8, 1.2], [.15, 74, .8, 1.4], [.3, 69, .8, 1.6], [.48, 62, .9, 2.4]] },
  'lock': { name: 'Lock', group: 'Session', level: .24, notes: [[0, 81, .7, .6], [.08, 74, 1, .8]] },
  'unlock': { name: 'Unlock', group: 'Session', level: .24, notes: [[0, 74, .7, .6], [.08, 81, 1, .8]] },
  'notification': { name: 'Notification', group: 'Messages', level: .32, notes: [[0, 78, .8, .9], [.1, 85, 1, 1.2]] },
  'urgent': { name: 'Important notification', group: 'Messages', level: .42, notes: [[0, 81, 1, .5], [.13, 81, .9, .5], [.26, 86, 1, 1.3]] },
  'alarm': { name: 'Alarm and timer', group: 'Messages', level: .5, notes: [0, .75, 1.5].flatMap(t => [[t, 81, 1, .7], [t + .12, 78, .8, .7], [t + .24, 86, 1, .9]]) },
  'finished': { name: 'Finished (an update, a long copy)', group: 'Messages', level: .32, notes: [[0, 74, .8, .8], [.11, 78, .8, .8], [.22, 81, .9, .9], [.33, 86, 1, 1.4]] },
  'device-in': { name: 'Device connected', group: 'Devices', level: .32, notes: [[0, 67, .9, .7], [.11, 74, 1, 1]] },
  'device-out': { name: 'Device removed', group: 'Devices', level: .3, notes: [[0, 74, .9, .7], [.11, 67, 1, 1]] },
  'charger': { name: 'Charger plugged in', group: 'Devices', level: .28, notes: [[0, 62, .8, .7], [.07, 69, .8, .8], [.14, 78, 1, 1.1]] },
  'battery-low': { name: 'Battery almost empty', group: 'Devices', level: .42, notes: [[0, 66, 1, .8], [.24, 62, 1, 1], [.7, 66, .9, .8], [.94, 62, .9, 1.4]] },
  'screenshot': { name: 'Screenshot', group: 'Small ones', level: .3, notes: [[.07, 88, .25, .3]], air: [[0, .035, 5200, 2600, 1], [.065, .05, 3800, 1500, .8]] },
  'volume': { name: 'Volume step', group: 'Small ones', level: .2, notes: [[0, 79, 1, .22]] },
  'refused': { name: 'Not possible', group: 'Small ones', level: .3, notes: [[0, 57, 1, .4], [.11, 56, 1, .5]] },
  'empty-bin': { name: 'Bin emptied', group: 'Small ones', level: .26, notes: [[.24, 62, .5, .4]], air: [[0, .3, 3200, 500, 1]] },
};

function render(voiceId, soundId) {
  const v = VOICES[voiceId], s = SOUNDS[soundId], air = s.air || [];
  const end = Math.max(...s.notes.map(n => n[0] + n[3] * v.ring * 1.6), ...air.map(a => a[0] + a[1])) + .35 + v.room;
  const dry = new Float32Array(Math.ceil(end * RATE));
  let seed = 7;
  const noise = () => ((seed = (seed * 16807) % 2147483647) / 1073741823.5) - 1;
  for (const [at, midi, loud, ring] of s.notes) {
    const hz = 440 * 2 ** ((midi - 69) / 12), from = Math.floor(at * RATE);
    for (const [times, amp, long] of v.partials) {
      if (hz * times > 16000) continue;
      const fade = ring * v.ring * long / 3;
      let phase = 0;
      for (let i = 0; from + i < dry.length; i++) {
        const t = i / RATE, level = Math.exp(-t / fade);
        if (level < .0004) break;
        phase += 2 * Math.PI * hz * times * (1 - v.drop * Math.exp(-t / .014)) / RATE;
        dry[from + i] += Math.sin(phase) * amp * loud * level * Math.min(1, t / v.attack);
      }
    }
    let low = 0;
    for (let i = 0; v.tap && i < RATE * .012; i++) {
      low += (noise() - low) * .35;
      dry[from + i] += low * v.tap * loud * 3 * Math.exp(-i / RATE / .003);
    }
  }
  for (const [at, length, high, lowHz, loud] of air) {
    const n = Math.floor(length * RATE), from = Math.floor(at * RATE);
    let band = 0, low = 0;
    for (let i = 0; i < n; i++) {
      const p = i / n, f = 2 * Math.sin(Math.PI * high * (lowHz / high) ** p / RATE);
      low += f * band;
      band += f * (noise() - low - .9 * band);
      dry[from + i] += band * loud * Math.min(1, p * 12) * (1 - p) ** 1.5;
    }
  }
  // A small room: four echoes that feed themselves, two that blur them; the two
  // ears hear slightly different lengths.
  const ears = [0, 23].map(spread => {
    const wet = new Float32Array(dry.length);
    for (const d of [1557, 1617, 1491, 1422]) {
      const line = new Float32Array(d + spread);
      let p = 0, soft = 0;
      for (let i = 0; i < dry.length; i++) {
        const y = line[p];
        soft += (y - soft) * .55;
        line[p] = dry[i] + soft * .76;
        p = (p + 1) % line.length;
        wet[i] += y / 4;
      }
    }
    for (const d of [225, 556]) {
      const line = new Float32Array(d + spread);
      let p = 0;
      for (let i = 0; i < wet.length; i++) {
        const y = line[p], x = wet[i];
        line[p] = x + y * .5;
        wet[i] = y - x * .5;
        p = (p + 1) % line.length;
      }
    }
    return wet.map((w, i) => dry[i] + w * v.room);
  });
  const peak = Math.max(...ears.map(e => e.reduce((a, x) => Math.max(a, Math.abs(x)), 0)));
  const tail = RATE * .08;
  return ears.map(e => e.map((x, i) => x * s.level / peak * Math.min(1, (e.length - i) / tail)));
}

if (typeof module !== 'undefined') {
  module.exports = { RATE, VOICES, SOUNDS, render };
  if (require.main === module) {
    const fs = require('fs'), [voice, folder] = process.argv.slice(2);
    fs.mkdirSync(folder, { recursive: true });
    for (const id of Object.keys(SOUNDS)) {
      const [l, r] = render(voice, id), b = Buffer.alloc(44 + l.length * 4);
      b.write('RIFF', 0); b.writeUInt32LE(36 + l.length * 4, 4); b.write('WAVEfmt ', 8);
      b.writeUInt32LE(16, 16); b.writeUInt16LE(1, 20); b.writeUInt16LE(2, 22); b.writeUInt32LE(RATE, 24);
      b.writeUInt32LE(RATE * 4, 28); b.writeUInt16LE(4, 32); b.writeUInt16LE(16, 34); b.write('data', 36); b.writeUInt32LE(l.length * 4, 40);
      l.forEach((x, i) => { b.writeInt16LE(Math.round(x * 32767), 44 + i * 4); b.writeInt16LE(Math.round(r[i] * 32767), 46 + i * 4); });
      fs.writeFileSync(`${folder}/${id}.wav`, b);
    }
  }
}
