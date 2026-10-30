extends Node2D
## Listen to this algorithm: slowly drifting, voice-led chords.
##
## The music, the sound and the picture are all generated in this script.
## ui.gd only calls the small public API (toggle_pause, new_piece, volume, pace).

signal paused_changed(is_paused: bool)

@export var voice_count := 11                     # 1 bass + upper voices (keep ≤ ~12)
@export var seed_value := 0                       # 0 = new random seed every run
@export var chord_seconds := Vector2(6.0, 9.0)    # min/max time a chord is held
@export var glide_seconds := Vector2(1.5, 3.5)    # min/max length of one glide
@export var scroll_px_per_sec := 28.0
@export_range(0.0, 1.0) var volume := 0.6
@export_range(0.5, 2.0) var pace := 1.0           # >1 = faster changes, <1 = slower
@export var title := "Listen to this algorithm"
@export var subtitle := "Liminal"
@export var ui_reserve := 72.0                    # px kept free at the bottom for the bar

const MIX_RATE := 44100.0
const BUFFER_SECONDS := 0.15
const BLOCK := 64                        # audio samples between pitch updates (~1.5 ms)
const FADE_OUT_SECONDS := 0.35
const BASS_RANGE := Vector2i(34, 46)     # MIDI notes the bass may use
const UPPER_RANGE := Vector2i(48, 84)    # MIDI notes the upper voices may use (C3..C6)
const VIEW_RANGE := Vector2(34.0, 88.0)  # MIDI span mapped bottom → top of the screen

const BG := Color("f7f7f5")
const INK := Color("111111")
const SUB := Color("8c8c8c")

# [name, root pitch class (C = 0), intervals above the root]
const CHORDS := [
	["Ebmaj9",     3, [0, 4, 7, 11, 14]],
	["Cm11",       0, [0, 3, 7, 10, 14, 17]],
	["Abmaj9#11",  8, [0, 4, 7, 11, 14, 18]],
	["Bb13sus4",  10, [0, 5, 7, 10, 14, 21]],
	["Fm9",        5, [0, 3, 7, 10, 14]],
	["Gm7(11)",    7, [0, 3, 7, 10, 17]],
	["Dbmaj9",     1, [0, 4, 7, 11, 14]],
	["Bbadd9",    10, [0, 4, 7, 14]],
]

var rng := RandomNumberGenerator.new()
var t := 0.0
var frame := 0
var chord_idx := 0
var next_chord_at := 0.0
var paused := false

# Each voice is a list of glides [start_time, duration, from_midi, to_midi].
# Pitch at any time (past or future) is computed from these, so the audio
# and the drawing always agree.
var segs := []
var base := PackedFloat64Array()   # pitch once all glides have been pruned

# Audio
var player: AudioStreamPlayer
var playback: AudioStreamGeneratorPlayback
var audio_t := 0.0
var phases := PackedFloat64Array()
var incs := PackedFloat64Array()
var amps := PackedFloat64Array()
var pans := PackedFloat64Array()
var fade := 0.0              # current master fade, 0..1
var fade_target := 1.0
var fade_in_seconds := 2.5
var silent_frames := 0       # frames generated at zero gain, used to pause without clicks
var pending_seed := -1       # ≥ 0: restart with this seed once faded out


func _ready() -> void:
	base.resize(voice_count)
	phases.resize(voice_count)
	incs.resize(voice_count)
	amps.resize(voice_count)
	pans.resize(voice_count)
	_setup_audio()
	_start(seed_value if seed_value != 0 else _random_seed())


func _process(delta: float) -> void:
	if not paused:
		t += delta
		frame += 1
		if t >= next_chord_at:
			_change_chord()
		_prune()
	_fill_audio()
	queue_redraw()


# ---------------------------------------------------------------- control (used by ui.gd)

func toggle_pause() -> void:
	set_paused(not paused)


func set_paused(p: bool) -> void:
	if p == paused:
		return
	paused = p
	if paused:
		fade_target = 0.0          # _fill_audio pauses the stream once it is silent
	else:
		audio_t = t                # re-sync sound with the picture
		player.stream_paused = false
		fade_in_seconds = 0.3
		fade_target = 1.0
	paused_changed.emit(paused)


## Start a fresh piece. With no argument, a new random seed is picked.
func new_piece(new_seed := 0) -> void:
	if new_seed == 0:
		new_seed = _random_seed()
	if paused:
		_start(new_seed)
		set_paused(false)
		fade_in_seconds = 2.5
	else:
		pending_seed = new_seed    # fade out first, then restart in _fill_audio
		fade_target = 0.0


func _random_seed() -> int:
	var s := 0
	while s == 0:
		s = randi()
	return s


func _start(new_seed: int) -> void:
	seed_value = new_seed
	rng.seed = new_seed
	t = 0.0
	audio_t = 0.0
	frame = 0
	segs.clear()
	segs.resize(voice_count)
	for v in voice_count:
		segs[v] = []
		# start from an even spread, then snap to the first chord
		base[v] = lerpf(40.0, 80.0, float(v) / (voice_count - 1))
		pans[v] = 0.0 if v == 0 else rng.randf_range(-0.4, 0.4)
		phases[v] = 0.0

	chord_idx = rng.randi() % CHORDS.size()
	var targets := _voice_chord(chord_idx)
	for v in voice_count:
		base[v] = targets[v]
	next_chord_at = rng.randf_range(chord_seconds.x, chord_seconds.y) / pace

	fade = 0.0
	fade_in_seconds = 2.5
	fade_target = 0.0 if paused else 1.0


# ---------------------------------------------------------------- music

## f(n) = 440 · 2^((n − 69) / 12): the formula from the video.
func midi_to_hz(n: float) -> float:
	return 440.0 * pow(2.0, (n - 69.0) / 12.0)


func _change_chord() -> void:
	var next := chord_idx
	while next == chord_idx:
		next = rng.randi() % CHORDS.size()
	chord_idx = next

	var targets := _voice_chord(chord_idx)
	var hold := rng.randf_range(chord_seconds.x, chord_seconds.y) / pace
	for v in voice_count:
		if is_equal_approx(_target_of(v), targets[v]):
			continue                                   # this voice can stay put
		# small offset so the audio, which runs slightly ahead, never jumps
		var start := t + 0.25 + rng.randf_range(0.0, hold * 0.45)
		var glide := rng.randf_range(glide_seconds.x, glide_seconds.y) / pace
		if v == 0:
			glide *= 1.4                                # the bass moves more slowly
		segs[v].append([start, glide, pitch_at(v, start), targets[v]])
	next_chord_at = t + hold


## Choose a target MIDI note for every voice for the given chord.
func _voice_chord(idx: int) -> PackedFloat64Array:
	var root: int = CHORDS[idx][1]
	var pcs := {}
	for iv in CHORDS[idx][2]:
		pcs[(root + iv) % 12] = true

	var out := PackedFloat64Array()
	out.resize(voice_count)

	# Bass: the root, in whichever octave is closest to where the bass is now.
	var cur_bass := _target_of(0)
	var best := BASS_RANGE.x
	var best_d := INF
	for m in range(BASS_RANGE.x, BASS_RANGE.y + 1):
		if m % 12 == root and absf(float(m) - cur_bass) < best_d:
			best_d = absf(float(m) - cur_bass)
			best = m
	out[0] = best

	# Upper voices: any chord tone in range, with the least total movement.
	var cands := []
	for m in range(UPPER_RANGE.x, UPPER_RANGE.y + 1):
		if pcs.has(m % 12):
			cands.append(m)
	var cur := []
	for v in range(1, voice_count):
		cur.append(_target_of(v))
	var picked := _min_motion(cur, cands)
	for i in picked.size():
		out[i + 1] = picked[i]
	return out


## Give each voice (ordered low → high) its own chord tone, keeping them in
## rising order so lines never cross, and minimise the total number of
## semitones moved. Dynamic programming, O(voices × candidates).
func _min_motion(cur: Array, cands: Array) -> Array:
	var k := cur.size()
	var m := cands.size()
	var cost := PackedFloat64Array()
	cost.resize(k * m)
	cost.fill(INF)
	var back := PackedInt32Array()
	back.resize(k * m)
	back.fill(-1)

	for j in m:
		cost[j] = absf(float(cands[j]) - float(cur[0]))
	for i in range(1, k):
		var run_best := INF
		var run_j := -1
		for j in range(1, m):
			var prev: float = cost[(i - 1) * m + j - 1]
			if prev < run_best:
				run_best = prev
				run_j = j - 1
			if run_j >= 0:
				cost[i * m + j] = run_best + absf(float(cands[j]) - float(cur[i]))
				back[i * m + j] = run_j

	var jj := 0
	for j in m:
		if cost[(k - 1) * m + j] < cost[(k - 1) * m + jj]:
			jj = j
	var out := []
	out.resize(k)
	for i in range(k - 1, -1, -1):
		out[i] = cands[jj]
		jj = back[i * m + jj]
	return out


## Where a voice will end up once its scheduled glides finish.
func _target_of(v: int) -> float:
	var s: Array = segs[v]
	return s[-1][3] if s.size() > 0 else base[v]


## A voice's pitch (as a fractional MIDI note) at any time.
func pitch_at(v: int, time: float) -> float:
	var s: Array = segs[v]
	for i in range(s.size() - 1, -1, -1):
		var g: Array = s[i]
		if time >= g[0]:
			var u: float = (time - g[0]) / g[1]
			if u >= 1.0:
				return g[3]
			u = u * u * u * (u * (u * 6.0 - 15.0) + 10.0)   # smootherstep easing
			return lerpf(g[2], g[3], u)
	return s[0][2] if s.size() > 0 else base[v]


## Drop glides that have scrolled off the left edge.
func _prune() -> void:
	var horizon := t - (get_viewport_rect().size.x * 0.75) / scroll_px_per_sec - 1.0
	for v in voice_count:
		var s: Array = segs[v]
		while s.size() > 0 and s[0][0] + s[0][1] < horizon:
			base[v] = s[0][3]
			s.pop_front()


# ---------------------------------------------------------------- audio

func _setup_audio() -> void:
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = MIX_RATE
	gen.buffer_length = BUFFER_SECONDS
	player = AudioStreamPlayer.new()
	player.stream = gen
	add_child(player)

	# A large, soft reverb accounts for a lot of the "sublime" sound.
	var rev := AudioEffectReverb.new()
	rev.room_size = 0.9
	rev.damping = 0.4
	rev.spread = 1.0
	rev.dry = 0.8
	rev.wet = 0.35
	AudioServer.add_bus_effect(0, rev)

	player.play()
	playback = player.get_stream_playback()


func _fill_audio() -> void:
	if playback == null or player.stream_paused:
		return
	var n := playback.get_frames_available()
	if n > 0:
		var buf := PackedVector2Array()
		buf.resize(n)
		var dt := 1.0 / MIX_RATE
		var i := 0
		while i < n:
			var end := mini(i + BLOCK, n)
			var block_dt := (end - i) * dt

			if fade < fade_target:
				fade = minf(fade_target, fade + block_dt / fade_in_seconds)
			elif fade > fade_target:
				fade = maxf(fade_target, fade - block_dt / FADE_OUT_SECONDS)
			var gain := volume * fade
			silent_frames = silent_frames + (end - i) if fade <= 0.0 else 0

			# Recompute frequencies once per block; steps this small are inaudible.
			for v in voice_count:
				var midi := pitch_at(v, audio_t)
				incs[v] = TAU * midi_to_hz(midi) * dt
				# higher voices a little quieter so the chord stays warm
				amps[v] = remap(midi, 36.0, 86.0, 1.0, 0.45) / voice_count

			for k in range(i, end):
				var l := 0.0
				var r := 0.0
				for v in voice_count:
					var x := sin(phases[v])
					# Sine plus a little 2nd and 3rd harmonic, built from x alone
					# with Chebyshev identities (cos2φ = 1−2sin²φ, sin3φ = 3sinφ−4sin³φ),
					# so each voice needs only one sin() call per sample.
					var y: float = amps[v] * (x + 0.15 * (1.0 - 2.0 * x * x) + 0.05 * (3.0 * x - 4.0 * x * x * x))
					l += y * (1.0 - pans[v])
					r += y * (1.0 + pans[v])
					var p: float = phases[v] + incs[v]
					phases[v] = p - TAU if p > TAU else p
				buf[k] = Vector2(tanh(l * gain), tanh(r * gain))   # soft clip
			audio_t += block_dt
			i = end
		playback.push_buffer(buf)

	if fade <= 0.0 and fade_target <= 0.0:
		if pending_seed >= 0:
			var s := pending_seed
			pending_seed = -1
			_start(s)
		elif paused and silent_frames >= int(MIX_RATE * BUFFER_SECONDS):
			# The whole queued buffer is silent now, so pausing cannot click.
			player.stream_paused = true


# ---------------------------------------------------------------- drawing

func _y(midi: float, top: float, bottom: float) -> float:
	return lerpf(bottom, top, inverse_lerp(VIEW_RANGE.x, VIEW_RANGE.y, midi))


func _draw() -> void:
	var size := get_viewport_rect().size
	var k := size.x / 540.0
	var font := ThemeDB.fallback_font
	draw_rect(Rect2(Vector2.ZERO, size), BG)

	draw_string(font, Vector2(0, size.y * 0.09), title,
		HORIZONTAL_ALIGNMENT_CENTER, size.x, int(34 * k), INK)
	draw_string(font, Vector2(0, size.y * 0.125), subtitle,
		HORIZONTAL_ALIGNMENT_CENTER, size.x, int(16 * k), SUB)

	var head_x := size.x * 0.75
	var top := size.y * 0.22
	var bottom := size.y * 0.77
	var step := 4.0
	var sum_f := 0.0
	var f_lo := INF
	var f_hi := 0.0
	var last_label_y := INF

	for v in voice_count:
		var pts := PackedVector2Array()
		var x := 0.0
		while x < head_x:
			var past := t - (head_x - x) / scroll_px_per_sec
			pts.append(Vector2(x, _y(pitch_at(v, past), top, bottom)))
			x += step
		var now := pitch_at(v, t)
		var head := Vector2(head_x, _y(now, top, bottom))
		pts.append(head)
		draw_polyline(pts, INK, 2.2 * k, true)
		draw_circle(head, 5.5 * k, INK)

		var f := midi_to_hz(now)
		sum_f += f
		f_lo = minf(f_lo, f)
		f_hi = maxf(f_hi, f)
		# Hide a label when it would overlap the previous one, as the video does.
		if absf(head.y - last_label_y) > 14.0 * k:
			draw_string(font, head + Vector2(22, 5) * k, "%.2f Hz" % f,
				HORIZONTAL_ALIGNMENT_LEFT, -1, int(12 * k), SUB)
			last_label_y = head.y

	# footer, kept clear of the control bar
	var fs := int(13 * k)
	var lh := 20.0 * k
	var y0 := size.y - (ui_reserve + 8.0) * k - 3.0 * lh
	var mx := 24.0 * k
	var left := [
		["f(n) = 440·2^((n-69)/12)", ""],
		["voices", str(voice_count)],
		["t", "%02d:%05.2f" % [int(t / 60.0), fmod(t, 60.0)]],
		["frame", "%05d" % frame],
	]
	for i in left.size():
		draw_string(font, Vector2(mx, y0 + i * lh), left[i][0], HORIZONTAL_ALIGNMENT_LEFT, -1, fs, SUB)
		draw_string(font, Vector2(mx + 70 * k, y0 + i * lh), left[i][1], HORIZONTAL_ALIGNMENT_LEFT, -1, fs, SUB)
	var right := [
		"chord  " + CHORDS[chord_idx][0],
		"Σf  %.1f Hz" % sum_f,
		"f max/min  %.4f" % (f_hi / f_lo),
		"seed  0x%08X" % seed_value,
	]
	for i in right.size():
		draw_string(font, Vector2(0, y0 + i * lh), right[i], HORIZONTAL_ALIGNMENT_RIGHT, size.x - mx, fs, SUB)
