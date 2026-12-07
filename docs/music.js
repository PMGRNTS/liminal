// Liminal: what the page and the audio thread share. Chord sets, the pitch and
// pluck curves, and share codes. Loaded as a plain script by the page and as a
// module by the AudioWorklet, so it only sets globalThis.Music.
(function (g) {
  'use strict';

  // Chord sets, each [name, root pitch class (C = 0), intervals above the root].
  // Keys 1–8 pick a chord by its place in the current set. Every chord has at
  // least 4 pitch classes, so the upper voices never run out of chord tones.
  const MOODS = {
    Lush: [
      ['Ebmaj9', 3, [0, 4, 7, 11, 14]],
      ['Cm11', 0, [0, 3, 7, 10, 14, 17]],
      ['Abmaj9#11', 8, [0, 4, 7, 11, 14, 18]],
      ['Bb13sus4', 10, [0, 5, 7, 10, 14, 21]],
      ['Fm9', 5, [0, 3, 7, 10, 14]],
      ['Gm7(11)', 7, [0, 3, 7, 10, 17]],
      ['Dbmaj9', 1, [0, 4, 7, 11, 14]],
      ['Bbadd9', 10, [0, 4, 7, 14]],
    ],
    Warm: [
      ['Cmaj9', 0, [0, 4, 7, 11, 14]],
      ['Am9', 9, [0, 3, 7, 10, 14]],
      ['Fmaj7', 5, [0, 4, 7, 11]],
      ['G13sus4', 7, [0, 5, 7, 10, 14, 21]],
      ['Em7', 4, [0, 3, 7, 10]],
      ['Dm9', 2, [0, 3, 7, 10, 14]],
      ['Bbmaj7#11', 10, [0, 4, 7, 11, 18]],
      ['F6/9', 5, [0, 4, 7, 9, 14]],
    ],
    Sun: [
      ['Dmaj9', 2, [0, 4, 7, 11, 14]],
      ['E9', 4, [0, 4, 7, 10, 14]],
      ['Bm11', 11, [0, 3, 7, 10, 14, 17]],
      ['Gmaj7#11', 7, [0, 4, 7, 11, 18]],
      ['F#m7', 6, [0, 3, 7, 10]],
      ['Aadd9', 9, [0, 4, 7, 14]],
      ['C#m7(11)', 1, [0, 3, 7, 10, 17]],
      ['D6/9#11', 2, [0, 4, 9, 14, 18]],
    ],
    Hymn: [
      ['Gadd9', 7, [0, 4, 7, 14]],
      ['Cadd9', 0, [0, 4, 7, 14]],
      ['Dsus4(9)', 2, [0, 5, 7, 14]],
      ['Em7', 4, [0, 3, 7, 10]],
      ['Am(add9)', 9, [0, 3, 7, 14]],
      ['C6', 0, [0, 4, 7, 9]],
      ['Bm7', 11, [0, 3, 7, 10]],
      ['Fmaj7', 5, [0, 4, 7, 11]],
    ],
    Open: [
      ['Dsus4(9)', 2, [0, 5, 7, 14]],
      ['G6sus2', 7, [0, 2, 7, 9]],
      ['A quartal', 9, [0, 5, 10, 15]],
      ['E quartal', 4, [0, 5, 10, 15]],
      ['Cmaj9(no3)', 0, [0, 7, 11, 14]],
      ['Fadd9', 5, [0, 4, 7, 14]],
      ['Bb6/9', 10, [0, 4, 7, 9, 14]],
      ['Dm11', 2, [0, 3, 7, 10, 17]],
    ],
    // Every chord uses only C D E G A, so nothing ever clashes.
    Float: [
      ['C6/9', 0, [0, 2, 4, 7, 9]],
      ['Am7(11)', 9, [0, 3, 7, 10, 17]],
      ['G6/9sus4', 7, [0, 5, 7, 9, 14]],
      ['D9sus4', 2, [0, 5, 7, 10, 14]],
      ['Em11(no5)', 4, [0, 3, 10, 17]],
      ['A7sus4', 9, [0, 5, 7, 10]],
      ['Cadd9', 0, [0, 4, 7, 14]],
      ['G6sus2', 7, [0, 2, 7, 9]],
    ],
    Dream: [
      ['C9#5#11', 0, [0, 4, 8, 10, 14, 18]],
      ['Dmaj7#11', 2, [0, 4, 7, 11, 18]],
      ['Ebmaj7#5', 3, [0, 4, 8, 11]],
      ['E9#11', 4, [0, 4, 7, 10, 14, 18]],
      ['Gmaj9#11', 7, [0, 4, 7, 11, 14, 18]],
      ['Bbmaj7#5', 10, [0, 4, 8, 11]],
      ['Abmaj13#11', 8, [0, 4, 7, 11, 18, 21]],
      ['Db6/9', 1, [0, 4, 7, 9, 14]],
    ],
    Dusk: [
      ['Dm9', 2, [0, 3, 7, 10, 14]],
      ['G9', 7, [0, 4, 7, 10, 14]],
      ['Em7(11)', 4, [0, 3, 7, 10, 17]],
      ['Cmaj9', 0, [0, 4, 7, 11, 14]],
      ['Am7(11)', 9, [0, 3, 7, 10, 17]],
      ['Fmaj7#11', 5, [0, 4, 7, 11, 18]],
      ['Bbmaj9', 10, [0, 4, 7, 11, 14]],
      ['A7sus4', 9, [0, 5, 7, 10]],
    ],
    Frost: [
      ['Em(add9)', 4, [0, 3, 7, 14]],
      ['Cmaj7#11', 0, [0, 4, 7, 11, 18]],
      ['Bsus4(b9)', 11, [0, 5, 7, 13]],
      ['Am9', 9, [0, 3, 7, 10, 14]],
      ['F#m7b5', 6, [0, 3, 6, 10]],
      ['G6/9', 7, [0, 4, 7, 9, 14]],
      ['D6sus2', 2, [0, 2, 7, 9]],
      ['Em(b6)', 4, [0, 3, 7, 8]],
    ],
    Noir: [
      ['Am(maj9)', 9, [0, 3, 7, 11, 14]],
      ['Dm9', 2, [0, 3, 7, 10, 14]],
      ['E7#9', 4, [0, 4, 7, 10, 15]],
      ['Fmaj7#11', 5, [0, 4, 7, 11, 18]],
      ['Bm7b5', 11, [0, 3, 6, 10]],
      ['E7b13', 4, [0, 4, 10, 20]],
      ['Cmaj7#5', 0, [0, 4, 8, 11]],
      ['Dm6/9', 2, [0, 3, 7, 9, 14]],
    ],
    Dark: [
      ['Cm9', 0, [0, 3, 7, 10, 14]],
      ['Abmaj7', 8, [0, 4, 7, 11]],
      ['Fm11', 5, [0, 3, 7, 10, 14, 17]],
      ['Gm7b5', 7, [0, 3, 6, 10]],
      ['Ebmaj7#11', 3, [0, 4, 7, 11, 18]],
      ['Dbmaj9', 1, [0, 4, 7, 11, 14]],
      ['Bbm9', 10, [0, 3, 7, 10, 14]],
      ['G7b9', 7, [0, 4, 7, 10, 13]],
    ],
  };
  const MOOD_NAMES = Object.keys(MOODS);   // bright to dark

  const WAVES = ['Sine', 'Triangle', 'Saw', 'Square'];
  const NOTE_NAMES = ['C', 'Db', 'D', 'Eb', 'E', 'F', 'F#', 'G', 'Ab', 'A', 'Bb', 'B'];
  const MAX_VOICES = 12;
  const MIN_SCROLL = 10;                  // history is kept for the slowest scroll speed
  const PLUCK_ATTACK = 0.02;
  const PLUCK_DECAY = [5.0, 1.8];         // seconds to fall to 37%, bass → top

  // Settings a share code or link carries, by the name used in it, in the
  // order they are written. Volume and scroll are left out: they are about
  // the listener's room and screen, not the piece.
  const SHARED = ['mood', 'key', 'wave', 'tone', 'chorus', 'space', 'pace', 'voices',
    'bright', 'bass', 'breath', 'style'];
  const FLOATS = { tone: 1, chorus: 1, space: 1, pace: 1, breath: 1 };
  const DEFAULTS = {
    mood: 'Lush', key: 0, wave: 0, tone: 0.5, chorus: 0, space: 0.5, pace: 1,
    voices: 11, bright: 0, bass: false, breath: 0, style: false,
  };

  const lerp = (a, b, u) => a + (b - a) * u;
  const inverseLerp = (a, b, v) => (v - a) / (b - a);
  const remap = (v, i0, i1, o0, o1) => lerp(o0, o1, inverseLerp(i0, i1, v));
  const clamp = (v, lo, hi) => (v < lo ? lo : v > hi ? hi : v);
  const moveToward = (from, to, d) => (Math.abs(to - from) <= d ? to : from + Math.sign(to - from) * d);
  const posmod = (a, n) => ((a % n) + n) % n;

  /** f(n) = 440 · 2^((n − 69) / 12) */
  const midiToHz = (n) => 440 * Math.pow(2, (n - 69) / 12);

  /**
   * A voice's pitch (as a fractional MIDI note) at any time. segs is the
   * voice's list of glides [start, duration, from, to]; base its pitch once
   * every glide has been pruned.
   */
  function pitchAt(segs, base, time) {
    for (let i = segs.length - 1; i >= 0; i--) {
      const s = segs[i];
      if (time >= s[0]) {
        let u = (time - s[0]) / s[1];
        if (u >= 1) return s[3];
        u = u * u * u * (u * (u * 6 - 15) + 10);   // smootherstep easing
        return s[2] + (s[3] - s[2]) * u;
      }
    }
    return segs.length > 0 ? segs[0][2] : base;
  }

  function decay(midi) {
    return clamp(remap(midi, 36, 86, PLUCK_DECAY[0], PLUCK_DECAY[1]), PLUCK_DECAY[1], PLUCK_DECAY[0]);
  }

  /** How loud a plucked voice is at any time, 0..1, from its strikes (glide starts). */
  function envelope(segs, time) {
    let i = segs.length - 1;
    while (i >= 0 && segs[i][0] > time) i--;
    if (i < 0) return 0;
    const since = time - segs[i][0];
    let from = 0;                       // where the strike before had faded to
    if (i > 0) from = Math.exp(-(segs[i][0] - segs[i - 1][0]) / decay(segs[i - 1][3]));
    const rise = lerp(from, 1, Math.min(since / PLUCK_ATTACK, 1));
    return rise * Math.exp(-Math.max(since - PLUCK_ATTACK, 0) / decay(segs[i][3]));
  }

  /** A chord's name, with its root renamed for the current key. */
  function chordName(chord, transpose) {
    const name = chord[0];
    if (transpose === 0) return name;
    const letters = name.length > 1 && (name[1] === 'b' || name[1] === '#') ? 2 : 1;
    return NOTE_NAMES[posmod(chord[1] + transpose, 12)] + name.slice(letters);
  }

  const hex8 = (n) => (n >>> 0).toString(16).toUpperCase().padStart(8, '0');

  /** A seed typed as hex ("1A2B3C4D" or "0x1A2B3C4D"), or 0 if it isn't one. */
  function parseSeed(text) {
    text = text.trim();
    if (text.startsWith('0x') || text.startsWith('0X')) text = text.slice(2);
    if (text.length > 8 || !/^[+-]?[0-9a-fA-F]+$/.test(text)) return 0;
    return Math.max(parseInt(text, 16), 0);
  }

  function uriDecode(s) {
    try { return decodeURIComponent(s.replace(/\+/g, ' ')); } catch (e) { return s; }
  }

  /** [seed, {name: value}] from a code, a page address or its ?query. */
  function parseCode(text) {
    text = text.trim().split('#')[0];
    if (text.includes('?')) text = text.split('?')[1];
    let seed = 0;
    const settings = {};
    for (const tok of text.split(/[\s&]+/)) {
      if (!tok) continue;
      if (!tok.includes('=')) {
        seed = Math.max(seed, parseSeed(tok));
        continue;
      }
      const parts = tok.split('=');
      const k = parts[0].toLowerCase();
      const v = uriDecode(parts[1]);
      if (k === 'seed') seed = parseSeed(v);
      else if (SHARED.includes(k)) settings[k] = v;
    }
    return [seed, settings];
  }

  /** A shared setting's value, written as it is in a code. */
  function formatSetting(name, v) {
    switch (name) {
      case 'mood': return v;
      case 'wave': return WAVES[v];
      case 'bass': return v ? 'sine' : 'wave';
      case 'style': return v ? 'pluck' : 'glide';
    }
    if (FLOATS[name]) return v.toFixed(2).replace(/0+$/, '').replace(/\.$/, '');
    return String(v);
  }

  /** "seed=…" and "name=value" for each shared setting that differs from its default. */
  function codePairs(seed, settings) {
    const out = ['seed=' + hex8(seed)];
    for (const name of SHARED) {
      const v = formatSetting(name, settings[name]);
      if (v !== formatSetting(name, DEFAULTS[name])) out.push(name + '=' + v);
    }
    return out;
  }

  g.Music = {
    MOODS, MOOD_NAMES, WAVES, NOTE_NAMES, MAX_VOICES, MIN_SCROLL, SHARED, FLOATS, DEFAULTS,
    lerp, inverseLerp, remap, clamp, moveToward, posmod, midiToHz,
    pitchAt, envelope, decay, chordName, hex8, parseSeed, parseCode, formatSetting, codePairs,
  };
})(globalThis);
