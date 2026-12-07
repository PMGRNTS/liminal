// Liminal: the music and the sound. Runs on the browser's audio thread as an
// AudioWorklet, so chord changes, the sleep timer and drift keep exact time
// even when the tab is in the background. The page draws from the snapshots
// this posts, and sends commands back (see Engine.handle).
'use strict';

const M = globalThis.Music;
const { MOODS, MOOD_NAMES, WAVES, MAX_VOICES, clamp, lerp, remap, moveToward, posmod, midiToHz } = M;
const TAU = Math.PI * 2;

const BLOCK = 64                    // audio samples between pitch updates (~1.5 ms)
const BUFFER_SECONDS = 0.15;
const FADE_OUT_SECONDS = 0.35;
const SLEEP_FADE_SECONDS = 20;      // the sleep timer's slow fade-out
const MUTE_FADE_SECONDS = 0.25;
const VOICE_FADE_SECONDS = 2.5;     // a voice being added or removed fades this long
const BASS_RANGE = [34, 46];        // MIDI notes the bass may use
const UPPER_RANGE = [48, 84];       // MIDI notes the upper voices may use (C3..C6)
const CHORD_SECONDS = [6, 9];       // min/max time a chord is held
const GLIDE_SECONDS = [1.5, 3.5];   // min/max length of one glide

const WAVE_SWAP_SECONDS = 0.04;     // dip this long when switching, so it never clicks

// Chorus: each voice gets a copy, the pair detuned apart by up to CHORUS_CENTS
// and panned apart by up to CHORUS_PAN. Each voice's spread is scaled by its
// own rate so the beats never fall into step.
const CHORUS_CENTS = 14;
const CHORUS_PAN = 0.35;
const CHORUS_RATES = [1.0, 0.83, 1.17, 0.91, 1.09, 0.77, 1.23, 0.87, 1.13, 0.95, 1.05, 0.8];

// Breath: each voice swells and fades by up to BREATH_DEPTH, following two slow
// sines at its own rate (Hz) and the golden ratio of it.
const BREATH_DEPTH = 0.8;
const BREATH_RATES = [0.031, 0.067, 0.053, 0.089, 0.041, 0.074, 0.059, 0.047, 0.083, 0.037, 0.063, 0.071];

// Pluck: every glide start is a strike. Between chords, one upper voice is
// struck again every PLUCK_EVERY seconds.
const PLUCK_GLIDE = 0.05;           // plucked notes step rather than glide
const PLUCK_EVERY = [0.5, 2.0];
const PLUCK_LIFT = 1.6;             // plucks are quieter on average; make that back up
const PLUCK_SWAP_SECONDS = 0.5;     // Glide ↔ Pluck crossfade

const SNAPSHOT_SECONDS = 1 / 60;    // how often the page hears where things are
const HIDDEN_SNAPSHOT_SECONDS = 0.25;
const REC_CHUNK = 8192;             // frames per recorded chunk sent to the page

// Godot's reverb, ported as is, builds up to several times full scale at large
// Space settings. The wet signal is trimmed, and a limiter catches the rest,
// so nothing ever clips.
const WET_TRIM = 0.5;
const LIMIT = 0.9;                  // the limiter keeps peaks below this
const LIMIT_RELEASE_SECONDS = 1.5;

// ---------------------------------------------------------------- random numbers

// Godot's RandomNumberGenerator (PCG32), so a seed plays the same piece here
// as in the Godot version.
const MASK64 = 0xFFFFFFFFFFFFFFFFn;
const PCG_MULT = 6364136223846793005n;
const PCG_INC = ((1442695040888963407n << 1n) | 1n) & MASK64;

class PCG {
  constructor() { this.seed(12047754176567800795n); }

  seed(s) {
    this.state = 0n;
    this.rand();
    this.state = (this.state + BigInt.asUintN(64, BigInt(s))) & MASK64;
    this.rand();
  }

  rand() {
    const old = this.state;
    this.state = (old * PCG_MULT + PCG_INC) & MASK64;
    const xs = Number((((old >> 18n) ^ old) >> 27n) & 0xFFFFFFFFn);
    const rot = Number(old >> 59n);
    return ((xs >>> rot) | (xs << ((32 - rot) & 31))) >>> 0;
  }

  randi() { return this.rand(); }

  randf() {
    const proto = this.rand();
    if (proto === 0) return 0;
    return Math.fround((this.rand() | 0x80000001) >>> 0) * Math.pow(2, -32 - Math.clz32(proto));
  }

  randfRange(a, b) {
    a = Math.fround(a);
    b = Math.fround(b);
    return Math.fround(Math.fround(this.randf() * Math.fround(b - a)) + a);
  }

  randiRange(a, b) {
    if (a === b) return a;
    const bound = Math.abs(a - b) + 1;
    const threshold = (0x100000000 - bound) % bound;
    for (;;) {
      const r = this.rand();
      if (r >= threshold) return (r % bound) + Math.min(a, b);
    }
  }
}

function randomSeed() {
  let s = 0;
  while (s === 0) s = Math.floor(Math.random() * 0x100000000) >>> 0;
  return s;
}

// ---------------------------------------------------------------- effects

// Godot's AudioEffectReverb: a Freeverb-style reverb (8 combs, 4 allpasses)
// with a feedback echo in front. One per channel; the right one's delays are
// a little longer, for width.
const COMB_TUNINGS = [0.025306122448979593, 0.026938775510204082, 0.028956916099773241,
  0.03074829931972789, 0.032244897959183672, 0.03380952380952381, 0.035306122448979592,
  0.036666666666666667];
const ALLPASS_TUNINGS = [0.0051020408163265302, 0.007732426303854875, 0.01, 0.012607709750566893];

class Reverb {
  constructor(sr, spreadBase) {
    const extra = Math.round(spreadBase * sr);
    const line = (tuning) => {
      const len = Math.max(5, Math.round(tuning * sr) + extra);
      return { buf: new Float32Array(len), pos: 0, h: 0 };
    };
    this.combs = COMB_TUNINGS.map(line);
    this.allpasses = ALLPASS_TUNINGS.map(line);
    this.echo = new Float32Array(Math.floor(0.5 * sr + 1));
    this.echoPos = 0;
    this.predelay = Math.min(Math.max(Math.round(0.150 * sr), 10), this.echo.length - 1);
    this.predelayFb = 0.4;
    this.sr = sr;
    this.feedback = 0.9;
    this.damp = 0.5;
    this.wet = 0.35;
    this.dry = 0.8;
  }

  set(room, damping, wet, dry) {
    this.feedback = clamp(0.7 + room * 0.28, 0.7, 0.98);
    const d = (damping / 2 + 0.5) ** 2;
    this.damp = Math.exp(-TAU * d * 10000 / this.sr);
    this.wet = wet;
    this.dry = dry;
  }

  process(x) {
    if (this.echoPos >= this.echo.length) this.echoPos = 0;
    let read = this.echoPos - this.predelay;
    if (read < 0) read += this.echo.length;
    const input = this.echo[read] * this.predelayFb + x;
    this.echo[this.echoPos++] = input;

    const fb = this.feedback, damp = this.damp, keep = 1 - damp;
    let out = 0;
    for (let i = 0; i < 8; i++) {
      const c = this.combs[i];
      if (c.pos >= c.buf.length) c.pos = 0;
      let o = c.buf[c.pos] * fb;
      o = o * keep + c.h * damp;          // lowpass in the loop
      c.h = o;
      c.buf[c.pos++] = input + o;
      out += o;
    }
    for (let i = 0; i < 4; i++) {
      const a = this.allpasses[i];
      if (a.pos >= a.buf.length) a.pos = 0;
      const aux = a.buf[a.pos];
      a.buf[a.pos] = 0.7 * aux + out;
      out = aux - 0.7 * a.buf[a.pos++];
    }
    return out * this.wet * 0.6 * WET_TRIM + x * this.dry;
  }
}

// Godot's AudioEffectLowPassFilter: one RBJ biquad.
class LowPass {
  constructor(sr) {
    this.sr = sr;
    this.x1 = this.x2 = this.y1 = this.y2 = 0;
    this.set(20000, 0.6);
  }

  set(cutoff, q) {
    if (cutoff > this.sr / 2) cutoff = this.sr / 2 - 100;
    const w = TAU * cutoff / this.sr;
    const cos = Math.cos(w);
    const alpha = Math.sin(w) / (2 * q);
    const a0 = 1 + alpha;
    this.b0 = (1 - cos) / 2 / a0;
    this.b1 = (1 - cos) / a0;
    this.b2 = this.b0;
    this.a1 = 2 * cos / a0;
    this.a2 = -(1 - alpha) / a0;
  }

  process(x) {
    const y = x * this.b0 + this.x1 * this.b1 + this.x2 * this.b2 + this.y1 * this.a1 + this.y2 * this.a2;
    this.x2 = this.x1;
    this.x1 = x;
    this.y2 = this.y1;
    this.y1 = y;
    return y;
  }
}

/** PolyBLEP correction near a jump at phase 0: ph is 0..1, dn the phase step per sample. */
function blep(ph, dn) {
  if (ph < dn) {
    ph /= dn;
    return ph + ph - ph * ph - 1;
  }
  ph = (ph - 1) / dn;
  return ph * ph + ph + ph + 1;
}

// ---------------------------------------------------------------- engine

class Engine {
  constructor(sr, opts, post) {
    this.sr = sr;
    this.post = post;
    this.rng = new PCG();

    // Settings (a share code carries all but volume).
    this.voice_count = 11;
    this.volume = 0.6;
    this.pace = 1;
    this.space = 0.5;
    this.tone = 0.5;
    this.wave = 0;
    this.sine_bass = false;
    this.chorus = 0;
    this.breath = 0;
    this.pluck = false;
    this.register = 0;
    this.transpose = 0;
    this.mood = 'Lush';

    this.seed_value = 0;
    this.t = 0;
    this.chord_idx = 0;
    this.next_chord_at = 0;
    this.held = false;
    this.paused = false;
    this.history = [];

    // Each voice is a list of glides [start_time, duration, from_midi, to_midi].
    this.segs = [];
    this.base = new Float64Array(MAX_VOICES);
    this.born = new Float64Array(MAX_VOICES);
    this.died = new Float64Array(MAX_VOICES);
    this.pans = new Float64Array(MAX_VOICES);
    this.gains = new Float64Array(MAX_VOICES);
    this.muted = new Uint8Array(MAX_VOICES);
    this.mutes = new Float64Array(MAX_VOICES);
    this.solo = -1;
    // Oscillators: v is voice v, v + MAX_VOICES its chorus copy.
    this.phases = new Float64Array(MAX_VOICES * 2);
    this.incs = new Float64Array(MAX_VOICES * 2);
    this.amps = new Float64Array(MAX_VOICES * 2);
    this.oscPans = new Float64Array(MAX_VOICES * 2);
    this.on = new Int32Array(MAX_VOICES * 2);

    this.playing_wave = 0;
    this.playing_sine_bass = false;
    this.wave_dip = 1;
    this.pluck_mix = 0;
    this.next_strike_at = 0;
    this.audio_t = 0;
    this.norm = 1;
    this.fade = 0;
    this.fade_target = 1;
    this.fade_in_seconds = 2.5;
    this.fade_out_seconds = FADE_OUT_SECONDS;
    this.silent_frames = 0;
    this.stream_paused = false;
    this.pending_seed = -1;
    this.sleep_left = 0;
    this.sleeping = false;
    this.drift_minutes = 0;
    this.drift_left = 0;

    // Talking to the page.
    this.width = opts.width || 540;       // for how much history to keep
    this.visible = true;
    this.since_snapshot = 0;
    this.settings_rev = 0;
    this.segs_rev = 0;
    this.sent_segs_rev = -1;
    this.recording = false;
    this.rec = null;
    this.rec_n = 0;

    this.reverbs = [new Reverb(sr, 0), new Reverb(sr, 0.000521)];
    this.filters = [new LowPass(sr), new LowPass(sr)];
    this.limit_env = LIMIT;
    this.limit_release = Math.exp(-1 / (LIMIT_RELEASE_SECONDS * sr));

    // The page address can carry a piece: ?seed=1A2B3C4D&mood=Noir
    const code = M.parseCode(opts.search || '');
    if (Object.keys(code[1]).length > 0) {
      this.applySettings(code[1], false);
      this.settings_rev++;
    }
    this.playing_wave = this.wave;
    this.playing_sine_bass = this.sine_bass;
    this.updateReverb();
    this.updateFilter();
    this.chords = MOODS[this.mood];
    this.start(code[0] !== 0 ? code[0] : randomSeed());
  }

  // -------------------------------------------------------------- commands from the page

  handle(msg) {
    switch (msg.type) {
      case 'call':
        if (COMMANDS.includes(msg.name)) this[msg.name](...(msg.args || []));
        break;
      case 'set':
        this.setProp(msg.name, msg.value);
        break;
      case 'rec':
        this.setRecording(msg.on);
        break;
      case 'view':
        if (msg.width) this.width = msg.width;
        if (msg.visible !== undefined) this.visible = msg.visible;
        if (this.visible) this.sent_segs_rev = -1;
        break;
    }
    this.snapshot();
  }

  setProp(name, v) {
    switch (name) {
      case 'volume': this.volume = clamp(+v, 0, 1); break;
      case 'pace': this.pace = clamp(+v, 0.5, 2); break;
      case 'space': this.space = clamp(+v, 0, 1); this.updateReverb(); break;
      case 'tone': this.tone = clamp(+v, 0, 1); this.updateFilter(); break;
      case 'chorus': this.chorus = clamp(+v, 0, 1); break;
      case 'breath': this.breath = clamp(+v, 0, 1); break;
      case 'wave': this.wave = posmod(v | 0, WAVES.length); break;
      case 'sine_bass': this.sine_bass = !!v; break;
    }
  }

  toggle_pause() { this.set_paused(!this.paused); }

  set_paused(p) {
    if (p === this.paused) return;
    this.paused = p;
    this.endSleepFade();
    if (this.paused) {
      this.fade_target = 0;             // the stream stops once it is silent
    } else {
      this.audio_t = this.t;            // re-sync sound with the picture
      this.stream_paused = false;
      this.fade_in_seconds = 0.3;
      this.fade_target = 1;
    }
  }

  /** Start a fresh piece. With no argument, a new random seed is picked. */
  new_piece(seed = 0) {
    const h = this.history;
    if (h.length === 0 || h[h.length - 1] !== this.seed_value) h.push(this.seed_value);
    this.goTo(seed !== 0 ? seed : randomSeed());
  }

  previous_piece() {
    if (this.history.length > 0) this.goTo(this.history.pop());
  }

  /** Move to a new chord now. idx picks one from the current set; -1 a random one. */
  next_chord(idx = -1) {
    if (!this.paused && idx < this.chords.length) this.changeChord(0.1, idx);
  }

  set_held(h) {
    this.held = !!h;
    if (!this.held) this.next_chord_at = Math.max(this.next_chord_at, this.t + 1);
  }

  /** Switch to another chord set; the music moves into it now. */
  set_mood(m, spread = 0.1) {
    if (!MOODS[m]) return;
    this.mood = m;
    this.chords = MOODS[m];
    this.chord_idx = -1;
    if (this.paused) this.next_chord_at = this.t;   // change as soon as it plays again
    else this.changeChord(spread);
  }

  set_pluck(on) {
    on = !!on;
    if (on === this.pluck) return;
    this.pluck = on;
    if (this.pluck) {
      this.revoice(1.5);
      this.next_strike_at = this.t + PLUCK_EVERY[1];
    }
  }

  strikeOne() {
    this.next_strike_at = this.t + this.rng.randfRange(PLUCK_EVERY[0], PLUCK_EVERY[1]) / this.pace;
    if (this.voice_count < 2) return;
    const v = this.rng.randiRange(1, this.voice_count - 1);
    const s = this.segs[v];
    if (s.length > 0 && s[s.length - 1][0] > this.t) return;   // glides must stay in time order
    const p = this.targetOf(v);
    s.push([this.t + 0.25, PLUCK_GLIDE, p, p]);
    this.segs_rev++;
  }

  /** Every `minutes` of playing, wander to a neighbouring mood. 0 turns it off. */
  set_drift(minutes) {
    this.drift_minutes = +minutes || 0;
    this.drift_left = this.drift_minutes * 60;
  }

  drift() {
    const i = MOOD_NAMES.indexOf(this.mood);
    let step = this.rng.randi() % 2 === 0 ? 1 : -1;
    if (i + step < 0 || i + step >= MOOD_NAMES.length) step = -step;
    this.set_mood(MOOD_NAMES[i + step], 0.45);
    this.settings_rev++;
  }

  /** Add or remove upper voices while playing. */
  set_voices(n) {
    n = clamp(n | 0, 3, MAX_VOICES);
    if (n === this.voice_count) return;
    const old = this.voice_count;
    this.voice_count = n;
    for (let v = old; v < n; v++) {
      this.segs[v] = [];
      this.base[v] = this.pitchAt(old - 1, this.t);
      this.born[v] = this.t;
      this.died[v] = Infinity;
      this.pans[v] = this.rng.randfRange(-0.4, 0.4);
      this.muted[v] = 0;
      this.mutes[v] = 1;
    }
    if (this.solo >= n) this.solo = -1;
    this.revoice();
    const dest = this.targetOf(n - 1);
    for (let v = n; v < old; v++) {
      const start = this.t + 0.25;
      const glide = GLIDE_SECONDS[1] / this.pace;
      this.segs[v].push([start, glide, this.pitchAt(v, start), dest]);
      this.died[v] = start + glide;
    }
    this.segs_rev++;
  }

  set_register(r) {
    this.register = clamp(r | 0, -5, 5);
    this.revoice();
  }

  set_transpose(k) {
    this.transpose = clamp(k | 0, -5, 6);
    this.revoice();
  }

  audible(v) { return this.muted[v] === 0 && (this.solo < 0 || this.solo === v); }

  toggle_mute(v) { if (v >= 0 && v < MAX_VOICES) this.muted[v] = 1 - this.muted[v]; }

  toggle_solo(v) { this.solo = this.solo === v ? -1 : v; }

  unmute_all() {
    this.muted.fill(0);
    this.solo = -1;
  }

  /** After `minutes` of playing, fade out slowly and pause. 0 turns it off. */
  set_sleep(minutes) {
    this.sleep_left = (+minutes || 0) * 60;
    if (this.sleeping && !this.paused && this.pending_seed < 0) this.fade_target = 1;
    this.endSleepFade();
  }

  endSleepFade() {
    this.sleeping = false;
    this.fade_out_seconds = FADE_OUT_SECONDS;
  }

  goTo(seed) {
    this.endSleepFade();
    if (this.paused) {
      this.start(seed);
      this.set_paused(false);
      this.fade_in_seconds = 2.5;
    } else {
      this.pending_seed = seed;         // fade out first, then restart
      this.fade_target = 0;
    }
  }

  start(seed) {
    const rng = this.rng;
    this.seed_value = seed;
    rng.seed(seed);
    this.t = 0;
    this.audio_t = 0;
    this.segs = [];
    for (let v = 0; v < MAX_VOICES; v++) {
      this.segs.push([]);
      this.phases[v] = 0;
      this.phases[v + MAX_VOICES] = Math.PI;   // the copy starts half a cycle off
      const on = v < this.voice_count;
      this.born[v] = on ? -Infinity : Infinity;
      this.died[v] = on ? Infinity : -Infinity;
      this.gains[v] = on ? 1 : 0;
      this.mutes[v] = 1;
    }
    this.muted.fill(0);
    this.solo = -1;
    this.norm = this.voice_count;
    for (let v = 0; v < this.voice_count; v++) {
      // start from an even spread, then snap to the first chord
      this.base[v] = lerp(40, 80, v / (this.voice_count - 1));
      this.pans[v] = v === 0 ? 0 : rng.randfRange(-0.4, 0.4);
    }

    this.chord_idx = rng.randi() % this.chords.length;
    const targets = this.voiceChord(this.chord_idx);
    for (let v = 0; v < this.voice_count; v++) this.base[v] = targets[v];
    this.next_chord_at = rng.randfRange(CHORD_SECONDS[0], CHORD_SECONDS[1]) / this.pace;
    if (this.pluck) {
      this.glideTo(targets, 2.0);       // nothing sounds until it is struck
      this.next_strike_at = this.next_chord_at * 0.5;
    }

    this.fade = 0;
    this.fade_in_seconds = 2.5;
    this.fade_target = this.paused ? 0 : 1;
    this.segs_rev++;
  }

  // -------------------------------------------------------------- share codes

  /** Shared settings as a share code names them. */
  settings() {
    return {
      mood: this.mood, key: this.transpose, wave: this.wave, tone: this.tone,
      chorus: this.chorus, space: this.space, pace: this.pace, voices: this.voice_count,
      bright: this.register, bass: this.sine_bass, breath: this.breath, style: this.pluck,
    };
  }

  /** Play what a code or link describes. A bare seed keeps the current settings;
   *  a code with any settings resets the ones it leaves out. */
  apply_code(text) {
    const [seed, settings] = M.parseCode(String(text));
    if (seed === 0 && Object.keys(settings).length === 0) return;
    if (Object.keys(settings).length > 0) {
      this.applySettings(settings, true);
      this.settings_rev++;
    }
    if (seed !== 0) this.new_piece(seed);
  }

  /** Set every shared setting from a code, using its default where the code has
   *  none. live = false sets them directly, before anything has started. */
  applySettings(settings, live) {
    const now = this.settings();
    for (const name of M.SHARED) {
      const v = name in settings ? settings[name] : M.formatSetting(name, M.DEFAULTS[name]);
      const lv = v.toLowerCase();
      if (lv === M.formatSetting(name, now[name]).toLowerCase()) continue;
      switch (name) {
        case 'mood': {
          const m = MOOD_NAMES.find((x) => x.toLowerCase() === lv);
          if (m) {
            if (live) this.set_mood(m);
            else this.mood = m;
          }
          break;
        }
        case 'wave': {
          const i = WAVES.findIndex((x) => x.toLowerCase() === lv);
          if (i >= 0) this.wave = i;
          break;
        }
        case 'bass':
          this.sine_bass = lv === 'sine';
          break;
        case 'style':
          if (live) this.set_pluck(lv === 'pluck');
          else this.pluck = lv === 'pluck';
          break;
        default: {
          if (!/^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/.test(v.trim())) break;
          const n = parseInt(v, 10) || 0;
          const f = parseFloat(v);
          switch (name) {
            case 'key':
              if (live) this.set_transpose(n);
              else this.transpose = clamp(n, -5, 6);
              break;
            case 'voices':
              if (live) this.set_voices(n);
              else this.voice_count = clamp(n, 3, MAX_VOICES);
              break;
            case 'bright':
              if (live) this.set_register(n);
              else this.register = clamp(n, -5, 5);
              break;
            default:
              this.setProp(name, f);
          }
        }
      }
    }
  }

  // -------------------------------------------------------------- music

  /** spread: how much of the hold time the voices' glide starts are spread over.
   *  idx: the chord to move to, or -1 for a random one other than the current. */
  changeChord(spread = 0.45, idx = -1) {
    let next = idx;
    if (next < 0) {
      next = this.chord_idx;
      while (next === this.chord_idx) next = this.rng.randi() % this.chords.length;
    }
    this.chord_idx = next;
    const targets = this.voiceChord(this.chord_idx);
    const hold = this.rng.randfRange(CHORD_SECONDS[0], CHORD_SECONDS[1]) / this.pace;
    this.glideTo(targets, hold * spread);
    this.next_chord_at = this.t + hold;
  }

  /** Re-voice the current chord, after the voice count or register changed. */
  revoice(within = 0.3) {
    if (this.chord_idx >= 0) this.glideTo(this.voiceChord(this.chord_idx), within);
  }

  /** Send each voice to its target, each starting at its own moment within
   *  `within` seconds. With Pluck, every voice is struck, moving or not. */
  glideTo(targets, within) {
    for (let v = 0; v < this.voice_count; v++) {
      if (!this.pluck && Math.abs(this.targetOf(v) - targets[v]) < 1e-5) continue;
      // small offset so a change never jumps
      const start = this.t + 0.25 + this.rng.randfRange(0, within);
      let glide = this.rng.randfRange(GLIDE_SECONDS[0], GLIDE_SECONDS[1]) / this.pace;
      if (v === 0) glide *= 1.4;                     // the bass moves more slowly
      if (this.pluck) glide = PLUCK_GLIDE;
      this.segs[v].push([start, glide, this.pitchAt(v, start), targets[v]]);
    }
    this.segs_rev++;
  }

  /** Choose a target MIDI note for every voice for the given chord. */
  voiceChord(idx) {
    const chord = this.chords[idx];
    const root = posmod(chord[1] + this.transpose, 12);
    const pcs = new Set(chord[2].map((iv) => (root + iv) % 12));
    const out = new Float64Array(this.voice_count);

    // Bass: the root, in whichever octave is closest to where the bass is now.
    const curBass = this.targetOf(0);
    let best = BASS_RANGE[0];
    let bestD = Infinity;
    for (let m = BASS_RANGE[0]; m <= BASS_RANGE[1]; m++) {
      if (m % 12 === root && Math.abs(m - curBass) < bestD) {
        bestD = Math.abs(m - curBass);
        best = m;
      }
    }
    out[0] = best;

    // Upper voices: any chord tone above the bass and in range (shifted by
    // register), with the least total movement.
    const cands = [];
    let n = Math.max(UPPER_RANGE[0] + this.register, best + 1);
    while (n <= UPPER_RANGE[1] + this.register || cands.length < this.voice_count - 1) {
      if (pcs.has(n % 12)) cands.push(n);
      n++;
    }
    const cur = [];
    for (let v = 1; v < this.voice_count; v++) cur.push(this.targetOf(v));
    const picked = minMotion(cur, cands);
    for (let i = 0; i < picked.length; i++) out[i + 1] = picked[i];
    return out;
  }

  /** Where a voice will end up once its scheduled glides finish. */
  targetOf(v) {
    const s = this.segs[v];
    return s.length > 0 ? s[s.length - 1][3] : this.base[v];
  }

  pitchAt(v, time) { return M.pitchAt(this.segs[v], this.base[v], time); }

  /** Drop glides that have scrolled off the left edge. */
  prune() {
    const horizon = this.t - (this.width * 0.75) / M.MIN_SCROLL - 1;
    for (let v = 0; v < MAX_VOICES; v++) {
      const s = this.segs[v];
      while (s.length > 0 && s[0][0] + s[0][1] < horizon) {
        this.base[v] = s[0][3];
        s.shift();
        this.segs_rev++;
      }
    }
  }

  // -------------------------------------------------------------- time

  /** What Godot's _process did once a frame; here once per audio block. */
  tick(delta) {
    if (!this.paused) {
      this.t += delta;
      if (this.t >= this.next_chord_at && !this.held) this.changeChord();
      if (this.pluck && this.t >= this.next_strike_at) this.strikeOne();
      this.prune();
      if (this.drift_minutes > 0 && !this.held) {
        this.drift_left -= delta;
        if (this.drift_left <= 0) {
          this.drift_left = this.drift_minutes * 60;
          this.drift();
        }
      }
      if (this.sleep_left > 0) {
        this.sleep_left -= delta;
        if (this.sleep_left <= 0) {
          this.sleep_left = 0;
          this.sleeping = true;
          this.fade_out_seconds = SLEEP_FADE_SECONDS;
          this.fade_target = 0;
        }
      }
    }
    if (this.sleeping && this.fade <= 0) this.set_paused(true);
  }

  // -------------------------------------------------------------- sound

  updateReverb() {
    // A large, soft reverb accounts for a lot of the "sublime" sound.
    for (const r of this.reverbs) r.set(lerp(0.82, 0.98, this.space), 0.4, lerp(0.1, 0.6, this.space), 0.8);
  }

  /** Sine is left open; the other waves get a cutoff from 500 Hz to 10 kHz. */
  updateFilter() {
    const cutoff = this.playing_wave === 0 ? 20000 : 500 * Math.pow(20, this.tone);
    for (const f of this.filters) f.set(cutoff, 0.6);
  }

  /** Fill one block of output. */
  render(L, R) {
    const n = L.length;
    this.tick(n / this.sr);
    if (this.stream_paused) {
      L.fill(0);
      R.fill(0);
    } else {
      for (let i = 0; i < n; i += BLOCK) this.renderBlock(L, R, i, Math.min(i + BLOCK, n));
    }

    if (this.fade <= 0 && this.fade_target <= 0) {
      if (this.pending_seed >= 0) {
        const s = this.pending_seed;
        this.pending_seed = -1;
        this.start(s);
      } else if (this.paused && this.silent_frames >= this.sr * BUFFER_SECONDS) {
        this.stream_paused = true;      // nothing to hear until it plays again
      }
    }

    if (this.recording) this.record(L, R);
    this.since_snapshot += n / this.sr;
    if (this.since_snapshot >= (this.visible ? SNAPSHOT_SECONDS : HIDDEN_SNAPSHOT_SECONDS)) this.snapshot();
  }

  renderBlock(L, R, i0, i1) {
    const dt = 1 / this.sr;
    const blockDt = (i1 - i0) * dt;
    const vc = this.voice_count;

    if (this.fade < this.fade_target) this.fade = Math.min(this.fade_target, this.fade + blockDt / this.fade_in_seconds);
    else if (this.fade > this.fade_target) this.fade = Math.max(this.fade_target, this.fade - blockDt / this.fade_out_seconds);
    // A wave change dips the sound for a moment and swaps at the bottom.
    if (this.wave !== this.playing_wave || this.sine_bass !== this.playing_sine_bass) {
      this.wave_dip = Math.max(0, this.wave_dip - blockDt / WAVE_SWAP_SECONDS);
      if (this.wave_dip <= 0) {
        this.playing_wave = this.wave;
        this.playing_sine_bass = this.sine_bass;
        this.updateFilter();
      }
    } else {
      this.wave_dip = Math.min(1, this.wave_dip + blockDt / WAVE_SWAP_SECONDS);
    }
    const gain = this.volume * this.fade * this.wave_dip;
    this.silent_frames = this.fade <= 0 ? this.silent_frames + (i1 - i0) : 0;
    // Divide by the voices that can be heard, but by at least 4, so a solo is
    // clearly louder than it was in the chord without being blaring.
    let heard = 0;
    for (let v = 0; v < vc; v++) heard += this.audible(v) ? 1 : 0;
    this.norm = moveToward(this.norm, Math.max(heard, Math.min(vc, 4)), blockDt * 12);

    // Frequencies once per block; steps this small are inaudible. The copy fades
    // in over the first quarter of the Chorus range, so turning it up never jumps.
    const copy = clamp(this.chorus * 4, 0, 1);
    const pair = 1 / Math.sqrt(1 + copy * copy);
    // Breath dips each voice by half its depth on average; make that back up.
    const depth = this.breath * BREATH_DEPTH;
    const lift = 1 / (1 - 0.5 * depth);
    this.pluck_mix = moveToward(this.pluck_mix, this.pluck ? 1 : 0, blockDt / PLUCK_SWAP_SECONDS);
    const at = this.audio_t;
    const { incs, amps, oscPans, phases, pans, gains, mutes, on } = this;
    let count = 0;                     // oscillators that can be heard
    for (let v = 0; v < MAX_VOICES; v++) {
      gains[v] = moveToward(gains[v], v < vc ? 1 : 0, blockDt / VOICE_FADE_SECONDS);
      mutes[v] = moveToward(mutes[v], this.audible(v) ? 1 : 0, blockDt / MUTE_FADE_SECONDS);
      if (gains[v] <= 0 || mutes[v] <= 0) continue;
      on[count++] = v;
      const midi = this.pitchAt(v, at);
      const half = this.chorus * CHORUS_CENTS * CHORUS_RATES[v] / 200;   // semitones each side
      const spread = this.chorus * CHORUS_PAN;
      incs[v] = TAU * midiToHz(midi - half) * dt;
      // higher voices a little quieter so the chord stays warm
      amps[v] = remap(midi, 36, 86, 1, 0.45) * gains[v] * mutes[v] / this.norm * pair;
      if (depth > 0) {
        const rate = TAU * BREATH_RATES[v] * at;
        const swell = 0.5 + 0.25 * Math.sin(rate + v * 1.7) + 0.25 * Math.sin(rate * 1.618 + v * 2.9);
        amps[v] *= (1 - depth * swell) * lift;
      }
      if (this.pluck_mix > 0) amps[v] *= lerp(1, M.envelope(this.segs[v], at) * PLUCK_LIFT, this.pluck_mix);
      oscPans[v] = clamp(pans[v] - spread, -1, 1);
      if (copy > 0) {
        const c = v + MAX_VOICES;
        on[count++] = c;
        incs[c] = TAU * midiToHz(midi + half) * dt;
        amps[c] = amps[v] * copy;
        oscPans[c] = clamp(pans[v] + spread, -1, 1);
      }
    }

    const h2 = 0.3 * this.tone;
    const h3 = 0.1 * this.tone;
    const pw = this.playing_wave;
    const bw = this.playing_sine_bass ? 0 : pw;
    const [revL, revR] = this.reverbs;
    const [lpL, lpR] = this.filters;
    const rel = this.limit_release;
    let env = this.limit_env;
    for (let k = i0; k < i1; k++) {
      let l = 0;
      let r = 0;
      for (let j = 0; j < count; j++) {
        const o = on[j];
        const w = o === 0 || o === MAX_VOICES ? bw : pw;   // 0 and MAX_VOICES: the bass
        let y;
        if (w === 0) {
          const x = Math.sin(phases[o]);
          // Sine plus a little 2nd and 3rd harmonic, built from x alone
          // (cos2φ = 1−2sin²φ, sin3φ = 3sinφ−4sin³φ): one sin() per sample.
          y = x + h2 * (1 - 2 * x * x) + h3 * (3 * x - 4 * x * x * x);
        } else {
          const ph = phases[o] / TAU;    // 0..1 through the cycle
          if (w === 1) {
            y = 1 - 4 * Math.abs(ph - 0.5);
          } else {
            // Saw and Square jump, which aliases; PolyBLEP rounds off each jump.
            const dn = incs[o] / TAU;
            if (w === 2) {
              y = 2 * ph - 1;
              if (ph < dn || ph > 1 - dn) y -= blep(ph, dn);
            } else {
              y = ph < 0.5 ? 0.6 : -0.6;    // quieter: a square is all energy
              if (ph < dn || ph > 1 - dn) y += 0.6 * blep(ph, dn);
              const ph2 = ph < 0.5 ? ph + 0.5 : ph - 0.5;
              if (ph2 < dn || ph2 > 1 - dn) y -= 0.6 * blep(ph2, dn);
            }
          }
        }
        y *= amps[o];
        l += y * (1 - oscPans[o]);
        r += y * (1 + oscPans[o]);
        const p = phases[o] + incs[o];
        phases[o] = p > TAU ? p - TAU : p;
      }
      // soft clip, then the bus: low-pass, reverb, limiter
      const yl = revL.process(lpL.process(Math.tanh(l * gain)));
      const yr = revR.process(lpR.process(Math.tanh(r * gain)));
      const peak = Math.max(Math.abs(yl), Math.abs(yr));
      env = peak > env ? peak : LIMIT + (env - LIMIT) * rel;
      const lg = env > LIMIT ? LIMIT / env : 1;
      L[k] = yl * lg;
      R[k] = yr * lg;
    }
    this.limit_env = env;
    this.audio_t += blockDt;
  }

  // -------------------------------------------------------------- recording

  setRecording(on) {
    if (on && !this.recording) {
      this.rec = new Int16Array(REC_CHUNK * 2);
      this.rec_n = 0;
    } else if (!on && this.recording) {
      this.flushRecording();
      this.post({ type: 'recdone' });
    }
    this.recording = !!on;
  }

  record(L, R) {
    for (let k = 0; k < L.length; k++) {
      const i = this.rec_n * 2;
      this.rec[i] = Math.round(clamp(L[k], -1, 1) * 32767);
      this.rec[i + 1] = Math.round(clamp(R[k], -1, 1) * 32767);
      if (++this.rec_n === REC_CHUNK) this.flushRecording();
    }
  }

  flushRecording() {
    if (!this.rec || this.rec_n === 0) return;
    const chunk = this.rec.slice(0, this.rec_n * 2);
    this.post({ type: 'rec', data: chunk }, [chunk.buffer]);
    this.rec_n = 0;
  }

  // -------------------------------------------------------------- telling the page

  snapshot() {
    this.since_snapshot = 0;
    const st = {
      type: 'state', t: this.t, paused: this.paused, held: this.held, seed: this.seed_value,
      voiceCount: this.voice_count, chordIdx: this.chord_idx, solo: this.solo,
      pluckMix: this.pluck_mix, sleepLeft: this.sleep_left, sleeping: this.sleeping,
      volume: this.volume, settingsRev: this.settings_rev, settings: this.settings(),
      base: Array.from(this.base), born: Array.from(this.born), died: Array.from(this.died),
      muted: Array.from(this.muted),
    };
    if (this.visible && this.sent_segs_rev !== this.segs_rev) {
      st.segs = this.segs;
      this.sent_segs_rev = this.segs_rev;
    }
    this.post(st);
  }
}

/** Give each voice (ordered low → high) its own chord tone, keeping them in
 *  rising order so lines never cross, and minimise the total number of
 *  semitones moved. Dynamic programming, O(voices × candidates). */
function minMotion(cur, cands) {
  const k = cur.length;
  const m = cands.length;
  const cost = new Float64Array(k * m).fill(Infinity);
  const back = new Int32Array(k * m).fill(-1);
  for (let j = 0; j < m; j++) cost[j] = Math.abs(cands[j] - cur[0]);
  for (let i = 1; i < k; i++) {
    let runBest = Infinity;
    let runJ = -1;
    for (let j = 1; j < m; j++) {
      const prev = cost[(i - 1) * m + j - 1];
      if (prev < runBest) {
        runBest = prev;
        runJ = j - 1;
      }
      if (runJ >= 0) {
        cost[i * m + j] = runBest + Math.abs(cands[j] - cur[i]);
        back[i * m + j] = runJ;
      }
    }
  }
  let jj = 0;
  for (let j = 0; j < m; j++) if (cost[(k - 1) * m + j] < cost[(k - 1) * m + jj]) jj = j;
  const out = new Array(k);
  for (let i = k - 1; i >= 0; i--) {
    out[i] = cands[jj];
    jj = back[i * m + jj];
  }
  return out;
}

const COMMANDS = ['toggle_pause', 'set_paused', 'new_piece', 'previous_piece', 'next_chord',
  'set_held', 'set_mood', 'set_pluck', 'set_drift', 'set_voices', 'set_register',
  'set_transpose', 'toggle_mute', 'toggle_solo', 'unmute_all', 'set_sleep', 'apply_code'];

// ---------------------------------------------------------------- worklet

if (typeof AudioWorkletProcessor !== 'undefined') {
  class LiminalProcessor extends AudioWorkletProcessor {
    constructor(options) {
      super();
      const port = this.port;
      this.engine = new Engine(sampleRate, options.processorOptions || {},
        (msg, transfer) => port.postMessage(msg, transfer || []));
      port.onmessage = (e) => this.engine.handle(e.data);
      this.engine.snapshot();
    }

    process(inputs, outputs) {
      const out = outputs[0];
      const L = out[0];
      const R = out[1] || new Float32Array(L.length);
      this.engine.render(L, R);
      return true;
    }
  }
  registerProcessor('liminal', LiminalProcessor);
} else {
  globalThis.LiminalEngine = Engine;     // for tests outside a browser
}
