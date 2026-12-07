// Liminal: the picture and the controls. The music itself runs on the audio
// thread (synth.js); this draws what it reports and sends it commands.
'use strict';
(function () {
  const M = window.Music;
  const { MOODS, MOOD_NAMES, WAVES, MAX_VOICES, clamp } = M;

  const TITLE = 'Liminal';
  const SUBTITLE = '--';
  const BG = '#f7f7f5';
  const INK = '17, 17, 17';
  const SUB = '#8c8c8c';
  const DIM = 0.2;                           // alpha of lines of voices that are muted
  const FONT = '"Open Sans", system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif';
  const VIEW_RANGE = [34, 90];               // MIDI span mapped bottom → top of the plot
  const IDLE_HIDE_SECONDS = 3;
  const SLEEP_MINUTES = [0, 15, 30, 60];
  const DRIFT_MINUTES = [0, 3, 10, 30];
  const TOUCH_HOLD_MS = 600;                 // a control just changed here ignores the engine this long

  const $ = (id) => document.getElementById(id);
  const canvas = $('view');
  const g = canvas.getContext('2d');
  const bar = $('bar');
  const playBtn = $('play');
  const holdBtn = $('hold');
  const recBtn = $('rec');
  const sleepBtn = $('sleep');
  const seedEdit = $('seed');
  const moodBtn = $('mood');
  const driftBtn = $('drift');
  const waveBtn = $('wave');
  const bassBtn = $('bass');
  const pluckBtn = $('pluck');
  const sliders = {};
  for (const el of document.querySelectorAll('input[type="range"]')) sliders[el.dataset.key] = el;

  let W = 0, H = 0, k = 1, barH = 0;
  let audio = null;                          // AudioContext, once started
  let node = null;
  let starting = false;
  let failed = '';

  let S = null;                              // the engine's latest snapshot
  let segs = [];                             // its glides, sent only when they change
  let recvAt = 0;
  let viewT = 0;
  let lastNow = 0;
  let frame = 0;
  let shownSeed = -1;
  let shownPaused = null;
  let urlQuery = '';

  let scroll = 28;                           // px per second; also the zoom
  let driftChoice = 0;
  let sleepChoice = 0;
  let idle = 0;
  let overBar = false;
  let hiddenByUser = false;
  let pointing = false;
  const touched = {};                        // control → when the listener last changed it
  let flashUntil = 0;                        // the seed field shows a message until then

  let recState = 'off';                      // off, on, stopping
  let recStart = 0;
  let recChunks = [];
  let recTimer = 0;

  bar.classList.add('off');

  // -------------------------------------------------------------- starting

  // Browsers keep audio silent until the first click or key press, so that
  // starts everything.
  async function start() {
    if (audio || starting) return;
    starting = true;
    try {
      // iOS: play even with the ringer switch on silent.
      if (navigator.audioSession) navigator.audioSession.type = 'playback';
    } catch (e) { /* not supported */ }
    try {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) throw new Error('This browser has no Web Audio.');
      audio = new AC({ latencyHint: 'playback' });
      const resumed = audio.resume();       // inside the click, as Safari wants
      if (!audio.audioWorklet) throw new Error('This browser cannot run AudioWorklet. Try a current Chrome, Firefox or Safari.');
      await audio.audioWorklet.addModule('music.js');
      await audio.audioWorklet.addModule('synth.js');
      node = new AudioWorkletNode(audio, 'liminal', {
        numberOfInputs: 0,
        numberOfOutputs: 1,
        outputChannelCount: [2],
        processorOptions: { search: location.search, width: W },
      });
      node.port.onmessage = onMessage;
      node.connect(audio.destination);
      await resumed;
      bar.classList.remove('off');
      barH = bar.offsetHeight;
      idle = 0;
      sendView();
    } catch (err) {
      failed = (err && err.message) || String(err);
      if (location.protocol === 'file:') failed = 'Open this page through a web server, not as a file (see the README).';
      console.error(err);
      audio = null;
      node = null;
    }
    starting = false;
  }

  /** After an interruption (a phone call, iOS locking), the next touch resumes. */
  function wake() {
    if (audio && audio.state !== 'running' && audio.state !== 'closed') audio.resume();
  }

  const call = (name, ...args) => node && node.port.postMessage({ type: 'call', name, args });
  const set = (name, value) => node && node.port.postMessage({ type: 'set', name, value });

  function sendView() {
    if (node) node.port.postMessage({ type: 'view', width: W, visible: !document.hidden });
  }

  function onMessage(e) {
    const d = e.data;
    if (d.type === 'state') {
      if (d.segs) segs = d.segs;
      S = d;
      recvAt = performance.now();
      if (d.seed !== shownSeed) {
        shownSeed = d.seed;
        frame = 0;
        showSeed();
      }
      if (d.paused !== shownPaused) {
        shownPaused = d.paused;
        playBtn.textContent = d.paused ? 'Play' : 'Pause';
      }
    } else if (d.type === 'rec') {
      if (recState !== 'off') recChunks.push(d.data);
    } else if (d.type === 'recdone') {
      if (recState === 'stopping') saveRecording();
    }
  }

  // -------------------------------------------------------------- the engine's state, read here

  const audible = (v) => S.muted[v] === 0 && (S.solo < 0 || S.solo === v);
  const pitchAt = (v, time) => M.pitchAt(segs[v] || [], S.base[v], time);
  const seedText = () => M.hex8(S ? S.seed : 0);

  /** The page address always describes the piece as it sounds now, so the
   *  link can be shared at any moment. */
  function syncUrl() {
    if (!S) return;
    const q = '?' + M.codePairs(S.seed, S.settings).join('&');
    if (q !== urlQuery) {
      urlQuery = q;
      history.replaceState(null, '', q);
    }
  }

  // -------------------------------------------------------------- controls

  const recent = (name) => performance.now() - (touched[name] || 0) < TOUCH_HOLD_MS;
  const touch = (name) => { touched[name] = performance.now(); };

  function setPressed(btn, on) {
    const v = on ? 'true' : 'false';
    if (btn.getAttribute('aria-pressed') !== v) btn.setAttribute('aria-pressed', v);
  }

  function setText(el, text) {
    if (el.textContent !== text) el.textContent = text;
  }

  function fill(el) {
    const p = ((el.value - el.min) / (el.max - el.min)) * 100;
    el.style.setProperty('--p', p + '%');
  }

  /** Show what the engine has now, after a code, a key, or drift changed it. */
  function syncControls() {
    if (!S) return;
    const s = S.settings;
    const values = {
      key: s.key, bright: s.bright, voices: s.voices, tone: s.tone, chorus: s.chorus,
      space: s.space, breath: s.breath, pace: s.pace, volume: S.volume, scroll,
    };
    for (const name in sliders) {
      if (recent(name)) continue;
      const el = sliders[name];
      if (+el.value !== values[name]) {
        el.value = values[name];
        fill(el);
      }
    }
    if (!recent('mood')) showMood(s.mood, s.key);
    if (!recent('wave')) setText(waveBtn, WAVES[s.wave]);
    if (!recent('bass')) setPressed(bassBtn, s.bass);
    if (!recent('pluck')) setPressed(pluckBtn, s.style);
    if (!recent('hold')) setPressed(holdBtn, S.held);

    if (S.sleepLeft <= 0 && !S.sleeping && !recent('sleep')) sleepChoice = 0;
    setText(sleepBtn, S.sleepLeft > 0 ? Math.ceil(S.sleepLeft / 60) + ' min' : 'Sleep');
    if (recState === 'on') {
      const sec = (performance.now() - recStart) / 1000;
      setText(recBtn, '● ' + Math.floor(sec / 60) + ':' + String(Math.floor(sec) % 60).padStart(2, '0'));
    } else {
      setText(recBtn, 'Rec');
    }
  }

  function showMood(mood, key) {
    setText(moodBtn, mood);
    let tip = 'M: next mood · Shift+M: previous';
    MOODS[mood].forEach((c, i) => { tip += '\n' + (i + 1) + '  ' + M.chordName(c, key); });
    if (moodBtn.title !== tip) moodBtn.title = tip;
  }

  function showSeed() {
    if (document.activeElement !== seedEdit && performance.now() >= flashUntil) seedEdit.value = seedText();
  }

  function flash(text, seconds) {
    seedEdit.value = text;
    flashUntil = performance.now() + seconds * 1000;
    setTimeout(showSeed, seconds * 1000 + 20);
  }

  function nextMood(step) {
    if (!S) return;
    const names = MOOD_NAMES;
    const m = names[M.posmod(names.indexOf(S.settings.mood) + step, names.length)];
    call('set_mood', m);
    S.settings.mood = m;
    touch('mood');
    showMood(m, S.settings.key);
  }

  function nextWave() {
    if (!S) return;
    const w = (S.settings.wave + 1) % WAVES.length;
    set('wave', w);
    S.settings.wave = w;
    touch('wave');
    setText(waveBtn, WAVES[w]);
  }

  function toggle(btn, name, apply) {
    const on = btn.getAttribute('aria-pressed') !== 'true';
    setPressed(btn, on);
    touch(name);
    apply(on);
  }

  const toggleHold = () => toggle(holdBtn, 'hold', (on) => call('set_held', on));
  const toggleBass = () => toggle(bassBtn, 'bass', (on) => set('sine_bass', on));
  const togglePluck = () => toggle(pluckBtn, 'pluck', (on) => call('set_pluck', on));

  function nextDrift() {
    driftChoice = (driftChoice + 1) % DRIFT_MINUTES.length;
    call('set_drift', DRIFT_MINUTES[driftChoice]);
    setText(driftBtn, driftChoice === 0 ? 'Drift' : 'Drift ' + DRIFT_MINUTES[driftChoice]);
  }

  function nextSleep() {
    sleepChoice = (sleepChoice + 1) % SLEEP_MINUTES.length;
    touch('sleep');
    call('set_sleep', SLEEP_MINUTES[sleepChoice]);
  }

  function transpose(step) {
    if (!S) return;
    const key = clamp(S.settings.key + step, -5, 6);
    call('set_transpose', key);
    S.settings.key = key;
    showMood(S.settings.mood, key);
  }

  function copyLink() {
    syncUrl();
    const done = () => flash('Copied', 1);
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(location.href).then(done, () => flash('Not copied', 1));
    } else {
      flash('Not copied', 1);
    }
  }

  function toggleFullscreen() {
    const d = document;
    if (d.fullscreenElement || d.webkitFullscreenElement) {
      (d.exitFullscreen || d.webkitExitFullscreen).call(d);
    } else {
      const el = d.documentElement;
      const req = el.requestFullscreen || el.webkitRequestFullscreen;
      if (req) req.call(el);
    }
  }

  // -------------------------------------------------------------- recording

  /** Record what is heard, reverb included; stopping saves a WAV file. */
  function toggleRecording() {
    if (!node) return;
    if (recState === 'off') {
      recState = 'on';
      recChunks = [];
      recStart = performance.now();
      node.port.postMessage({ type: 'rec', on: true });
    } else if (recState === 'on') {
      recState = 'stopping';
      node.port.postMessage({ type: 'rec', on: false });
      recTimer = setTimeout(saveRecording, 1500);   // in case the audio thread is stalled
    }
  }

  function saveRecording() {
    clearTimeout(recTimer);
    if (recState === 'off') return;
    recState = 'off';
    let frames = 0;
    for (const c of recChunks) frames += c.length / 2;
    if (frames === 0) return;
    const sr = audio.sampleRate;
    const head = new DataView(new ArrayBuffer(44));
    const str = (at, s) => { for (let i = 0; i < s.length; i++) head.setUint8(at + i, s.charCodeAt(i)); };
    str(0, 'RIFF');
    head.setUint32(4, 36 + frames * 4, true);
    str(8, 'WAVE');
    str(12, 'fmt ');
    head.setUint32(16, 16, true);
    head.setUint16(20, 1, true);              // PCM
    head.setUint16(22, 2, true);              // stereo
    head.setUint32(24, sr, true);
    head.setUint32(28, sr * 4, true);
    head.setUint16(32, 4, true);
    head.setUint16(34, 16, true);
    str(36, 'data');
    head.setUint32(40, frames * 4, true);
    const blob = new Blob([head.buffer, ...recChunks], { type: 'audio/wav' });
    recChunks = [];

    const d = new Date();
    const p2 = (n) => String(n).padStart(2, '0');
    const stamp = `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} ${p2(d.getHours())}-${p2(d.getMinutes())}-${p2(d.getSeconds())}`;
    const name = `liminal ${seedText()} ${stamp}.wav`;
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = name;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 60000);
    recBtn.title = 'R: record what you hear to a WAV file\nLast saved: ' + name;
    flash('Saved', 1.5);
  }

  // -------------------------------------------------------------- wiring

  const clicks = {
    play: () => call('toggle_pause'),
    new: () => call('new_piece'),
    next: () => call('next_chord'),
    hold: toggleHold,
    rec: toggleRecording,
    sleep: nextSleep,
    mood: () => nextMood(1),
    drift: nextDrift,
    wave: nextWave,
    bass: toggleBass,
    pluck: togglePluck,
  };
  for (const id in clicks) {
    const btn = $(id);
    btn.addEventListener('mousedown', (e) => e.preventDefault());   // never take focus, so Space never "clicks" it
    btn.addEventListener('click', () => { clicks[id](); idle = 0; });
  }

  for (const name in sliders) {
    const el = sliders[name];
    el.addEventListener('input', () => {
      const v = +el.value;
      touch(name);
      fill(el);
      switch (name) {
        case 'key': call('set_transpose', v); if (S) showMood(S.settings.mood, v); break;
        case 'bright': call('set_register', v); break;
        case 'voices': call('set_voices', v); break;
        case 'scroll': scroll = v; break;
        default: set(name, v);
      }
    });
    // Keys belong to the shortcuts, not to a slider left focused.
    el.addEventListener('pointerup', () => el.blur());
    el.addEventListener('change', () => el.blur());
  }
  sliders.scroll.value = scroll;
  for (const name in sliders) fill(sliders[name]);

  // Select everything on focus, and keep it selected through the click's mouseup.
  let keepSelection = false;
  seedEdit.addEventListener('focus', () => { seedEdit.select(); keepSelection = true; });
  seedEdit.addEventListener('mouseup', (e) => {
    if (keepSelection) e.preventDefault();
    keepSelection = false;
  });
  seedEdit.addEventListener('blur', () => { flashUntil = 0; showSeed(); });
  seedEdit.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      const text = seedEdit.value;
      seedEdit.blur();
      call('apply_code', text);
    } else if (e.key === 'Escape') {
      seedEdit.blur();
    }
  });

  bar.addEventListener('pointerenter', () => { overBar = true; });
  bar.addEventListener('pointerleave', () => { overBar = false; });

  window.addEventListener('pointerdown', (e) => {
    idle = 0;
    if (!audio) {
      start();
      return;
    }
    wake();
    if (document.activeElement === seedEdit && e.target !== seedEdit) seedEdit.blur();
  }, true);

  // Click a line to mute it; Shift+click or right-click to solo it.
  canvas.addEventListener('pointerdown', (e) => {
    if (!S || !audio || (e.button !== 0 && e.button !== 2)) return;
    const v = voiceAt(e.clientX, e.clientY);
    if (v < 0) return;
    if (e.button === 2 || e.shiftKey) call('toggle_solo', v);
    else call('toggle_mute', v);
  });
  canvas.addEventListener('contextmenu', (e) => e.preventDefault());

  window.addEventListener('pointermove', (e) => {
    idle = 0;
    if (e.target !== canvas || !S) return;
    const on = voiceAt(e.clientX, e.clientY) >= 0;
    if (on !== pointing) {
      pointing = on;
      canvas.style.cursor = on ? 'pointer' : '';
    }
  });

  window.addEventListener('keydown', (e) => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;   // leave the browser's shortcuts alone
    if (!audio) {
      if (e.key !== 'Tab' && e.key !== 'Escape') start();
      return;
    }
    wake();
    if (document.activeElement === seedEdit) return;
    if (e.repeat) {
      if (e.code === 'Space' || e.key.startsWith('Arrow')) e.preventDefault();
      return;
    }
    let handled = true;
    const code = e.code;
    const digit = /^(Digit|Numpad)([1-8])$/.exec(code);
    if (code === 'Space' || e.key === ' ') call('toggle_pause');
    else if (code === 'ArrowRight') call('next_chord');
    else if (code === 'ArrowDown') toggleHold();
    else if (code === 'BracketLeft') transpose(-1);
    else if (code === 'BracketRight') transpose(1);
    else if (digit) call('next_chord', +digit[2] - 1);
    else {
      switch (e.key.toLowerCase()) {
        case 'n': call('new_piece'); break;
        case 'b': call('previous_piece'); break;
        case 'm': nextMood(e.shiftKey ? -1 : 1); break;
        case 'w': if (e.shiftKey) toggleBass(); else nextWave(); break;
        case 'd': nextDrift(); break;
        case 'p': togglePluck(); break;
        case 'r': toggleRecording(); break;
        case 'z': nextSleep(); break;
        case 'u': call('unmute_all'); break;
        case 'c': copyLink(); break;
        case 'h': hiddenByUser = !hiddenByUser; break;
        case 'f': toggleFullscreen(); break;
        default: handled = false;
      }
    }
    if (handled) {
      e.preventDefault();
      idle = 0;                                       // briefly show the bar so the change is visible
    }
  }, true);

  document.addEventListener('visibilitychange', sendView);

  function resize() {
    const dpr = window.devicePixelRatio || 1;
    W = window.innerWidth;
    H = window.innerHeight;
    canvas.width = Math.round(W * dpr);
    canvas.height = Math.round(H * dpr);
    g.setTransform(dpr, 0, 0, dpr, 0, 0);
    k = clamp(Math.min(W / 540, H / 960), 0.8, 2);
    barH = bar.offsetHeight;
    sendView();
  }
  window.addEventListener('resize', resize);
  if (window.ResizeObserver) new ResizeObserver(() => { barH = bar.offsetHeight; }).observe(bar);
  resize();

  // -------------------------------------------------------------- drawing

  /** Where things go: the footer sits above the bar, the plot above that.
   *  The plot's right edge is "now". */
  function layout() {
    const lh = 20 * k;
    const reserve = (barH > 0 ? barH + 12 : 164 * k) + 8;
    const y0 = H - reserve - 3 * lh;                // baseline of the first footer line
    const top = H * 0.19;
    const bottom = Math.max(top + 60, Math.min(H * 0.71, y0 - 13 * k - lh));
    return { lh, y0, top, bottom, right: W * 0.75 };
  }

  const yOf = (midi, P) => P.bottom + (P.top - P.bottom) * ((midi - VIEW_RANGE[0]) / (VIEW_RANGE[1] - VIEW_RANGE[0]));

  /** The playing voice whose line passes nearest a point on screen, or -1. */
  function voiceAt(x, y) {
    const P = layout();
    const time = viewT - Math.max(P.right - x, 0) / scroll;
    let best = -1;
    let bestD = 12 * k;
    for (let v = 0; v < S.voiceCount; v++) {
      if (time < S.born[v]) continue;
      const d = Math.abs(yOf(pitchAt(v, time), P) - y);
      if (d < bestD) {
        bestD = d;
        best = v;
      }
    }
    return best;
  }

  function text(str, x, y, size, color, align) {
    g.font = `${Math.round(size)}px ${FONT}`;
    g.fillStyle = color;
    g.textAlign = align || 'left';
    g.fillText(str, x, y);
  }

  /** Pluck: the line fades as the note does. */
  function faded(alpha, v, time) {
    if (S.pluckMix <= 0) return alpha;
    return alpha * M.lerp(1, 0.12 + 0.88 * M.envelope(segs[v] || [], time), S.pluckMix);
  }

  function strokeLine(pts, alphas, width) {
    g.lineWidth = width;
    g.lineJoin = 'round';
    g.lineCap = 'round';
    if (S.pluckMix <= 0) {
      g.strokeStyle = `rgba(${INK}, ${alphas[0]})`;
      g.beginPath();
      g.moveTo(pts[0], pts[1]);
      for (let i = 2; i < pts.length; i += 2) g.lineTo(pts[i], pts[i + 1]);
      g.stroke();
      return;
    }
    for (let i = 2; i < pts.length; i += 2) {
      g.strokeStyle = `rgba(${INK}, ${alphas[i / 2 - 1]})`;
      g.beginPath();
      g.moveTo(pts[i - 2], pts[i - 1]);
      g.lineTo(pts[i], pts[i + 1]);
      g.stroke();
    }
  }

  function draw() {
    g.fillStyle = BG;
    g.fillRect(0, 0, W, H);
    g.textBaseline = 'alphabetic';
    text(TITLE, W / 2, H * 0.09, 34 * k, '#111', 'center');
    text(SUBTITLE, W / 2, H * 0.125, 16 * k, SUB, 'center');
    const P = layout();

    if (!S) {
      const msg = failed || (audio ? 'starting…' : 'click or press a key to listen');
      text(msg, W / 2, (P.top + P.bottom) / 2, 14 * k, SUB, 'center');
      return;
    }

    const t = viewT;
    const headX = P.right;
    const step = 4;
    const lw = 2.2 * k;
    let sumF = 0;
    let fLo = Infinity;
    let fHi = 0;
    let lastLabelY = Infinity;

    for (let v = 0; v < MAX_VOICES; v++) {
      const born = S.born[v];
      const died = S.died[v];
      if (born > t || died < t - headX / scroll) continue;   // not on screen
      const col = audible(v) ? 1 : DIM;
      const pts = [];
      const alphas = [];
      let x = Math.max(0, headX - (t - born) * scroll);
      const xEnd = Math.min(headX, headX - (t - died) * scroll);
      while (x < xEnd) {
        const past = t - (headX - x) / scroll;
        pts.push(x, yOf(pitchAt(v, past), P));
        alphas.push(faded(col, v, past));
        x += step;
      }
      if (v >= S.voiceCount) {                          // removed: its line ends where it merged
        const endT = Math.min(died, t);
        pts.push(xEnd, yOf(pitchAt(v, endT), P));
        alphas.push(faded(col, v, endT));
        if (pts.length >= 4) strokeLine(pts, alphas, lw);
        continue;
      }
      const now = pitchAt(v, t);
      const hy = yOf(now, P);
      pts.push(headX, hy);
      alphas.push(faded(col, v, t));
      if (pts.length >= 4) strokeLine(pts, alphas, lw);
      g.fillStyle = `rgba(${INK}, ${alphas[alphas.length - 1]})`;
      g.beginPath();
      g.arc(headX, hy, 5.5 * k, 0, Math.PI * 2);
      g.fill();

      const f = M.midiToHz(now);
      sumF += f;
      fLo = Math.min(fLo, f);
      fHi = Math.max(fHi, f);
      // Hide a label when it would overlap the previous one.
      if (Math.abs(hy - lastLabelY) > 14 * k) {
        text(f.toFixed(2) + ' Hz', headX + 22 * k, hy + 5 * k, 12 * k, SUB);
        lastLabelY = hy;
      }
    }

    // footer, kept clear of the control bar
    const fs = 13 * k;
    const mx = 24 * k;
    let muteNote = '';
    if (S.solo >= 0) {
      muteNote = '  (solo)';
    } else {
      let n = 0;
      for (let v = 0; v < S.voiceCount; v++) n += S.muted[v];
      if (n > 0) muteNote = `  (${n} muted)`;
    }
    const tm = t < 0 ? 0 : t;
    const left = [
      ['f(n) = 440·2^((n-69)/12)', ''],
      ['voices', S.voiceCount + muteNote],
      ['t', String(Math.floor(tm / 60)).padStart(2, '0') + ':' + (tm % 60).toFixed(2).padStart(5, '0')],
      ['frame', String(frame).padStart(5, '0')],
    ];
    if (S.sleepLeft > 0 || S.sleeping) {
      const sl = S.sleepLeft;
      left[3] = ['sleep', S.sleeping ? 'fading' : Math.floor(sl / 60) + ':' + String(Math.floor(sl) % 60).padStart(2, '0')];
    }
    left.forEach((row, i) => {
      text(row[0], mx, P.y0 + i * P.lh, fs, SUB);
      text(row[1], mx + 70 * k, P.y0 + i * P.lh, fs, SUB);
    });
    const s = S.settings;
    const chords = MOODS[s.mood];
    const right = [
      'chord  ' + (S.chordIdx >= 0 && S.chordIdx < chords.length
        ? (S.chordIdx + 1) + ' ' + M.chordName(chords[S.chordIdx], s.key) : '–') + (S.held ? '  (held)' : ''),
      'Σf  ' + sumF.toFixed(1) + ' Hz',
      'f max/min  ' + (fHi / fLo).toFixed(4),
      'seed  0x' + seedText(),
    ];
    right.forEach((row, i) => text(row, W - mx, P.y0 + i * P.lh, fs, SUB, 'right'));
  }

  // -------------------------------------------------------------- every frame

  function loop(now) {
    requestAnimationFrame(loop);
    const dt = Math.min((now - lastNow) / 1000, 0.1);
    lastNow = now;
    idle += dt;

    if (S) {
      // The engine's clock, carried forward between snapshots and held back
      // by the output latency, so the line heads match what is heard.
      const lat = Math.min((audio.baseLatency || 0) + (audio.outputLatency || 0), 0.3);
      const est = S.t + (S.paused ? 0 : Math.min((now - recvAt) / 1000, 0.25) - lat);
      if (S.paused) {
        if (Math.abs(est - viewT) > 1) viewT = est;
      } else if (Math.abs(est - viewT) > 0.3) {
        viewT = est;
      } else {
        viewT += dt + (est - viewT - dt) * 0.1;
      }
      if (!S.paused) frame++;
      syncControls();
      syncUrl();
    }

    const want = !hiddenByUser && (idle < IDLE_HIDE_SECONDS || overBar || document.activeElement === seedEdit);
    bar.classList.toggle('idle', !want);
    draw();
  }
  requestAnimationFrame(loop);
})();
