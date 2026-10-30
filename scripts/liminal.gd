extends Node2D
## Listen to this algorithm: slowly drifting, voice-led chords.
##
## The music, the sound and the picture are all generated in this script.
## ui.gd only calls the small public API (toggle_pause, new_piece, previous_piece,
## next_chord, set_held, set_mood, set_voices, set_register, voice_at, toggle_mute,
## toggle_solo, unmute_all, set_sleep, parse_seed, seed_link, volume, pace, space,
## tone, scroll_px_per_sec).

signal paused_changed(is_paused: bool)
signal piece_started(new_seed: int)

@export_range(3, 12) var voice_count := 11        # 1 bass + upper voices; set_voices() changes it live
@export var seed_value := 0                       # 0 = new random seed every run
@export var chord_seconds := Vector2(6.0, 9.0)    # min/max time a chord is held
@export var glide_seconds := Vector2(1.5, 3.5)    # min/max length of one glide
@export_range(10.0, 80.0) var scroll_px_per_sec := 28.0   # also the zoom: slower shows more history
@export_range(0.0, 1.0) var volume := 0.6
@export_range(0.5, 2.0) var pace := 1.0           # >1 = faster changes, <1 = slower
@export_range(0.0, 1.0) var space := 0.5:         # reverb size and amount
	set(v):
		space = v
		if reverb:
			reverb.room_size = lerpf(0.82, 0.98, v)
			reverb.wet = lerpf(0.1, 0.6, v)
@export_range(0.0, 1.0) var tone := 0.5           # 0 = pure sine, 1 = more 2nd and 3rd harmonic
@export_range(-5, 5) var register := 0            # semitones the upper voices are shifted; set_register()
@export_enum("Lush", "Dark", "Open", "Dream") var mood := "Lush"   # chord set, see MOODS
@export var title := "Listen to this algorithm"
@export var subtitle := "Liminal"
@export var ui_reserve := 132.0                   # px kept free at the bottom for the bar

const MIX_RATE := 44100.0
const BUFFER_SECONDS := 0.15
const BLOCK := 64                        # audio samples between pitch updates (~1.5 ms)
const FADE_OUT_SECONDS := 0.35
const SLEEP_FADE_SECONDS := 20.0         # the sleep timer's slow fade-out
const MUTE_FADE_SECONDS := 0.25
const MIN_SCROLL := 10.0                 # history is kept for the slowest scroll speed
const VOICE_FADE_SECONDS := 2.5          # a voice being added or removed fades this long
const MAX_VOICES := 12
const BASS_RANGE := Vector2i(34, 46)     # MIDI notes the bass may use
const UPPER_RANGE := Vector2i(48, 84)    # MIDI notes the upper voices may use (C3..C6)
const VIEW_RANGE := Vector2(34.0, 90.0)  # MIDI span mapped bottom → top of the screen

const BG := Color("f7f7f5")
const INK := Color("111111")
const SUB := Color("8c8c8c")
const DIM := Color("111111", 0.2)        # lines of voices that are muted

# Chord sets, each [name, root pitch class (C = 0), intervals above the root].
# Keys 1–8 in ui.gd pick a chord by its place in the current set.
# Give every chord at least 4 pitch classes: with fewer, UPPER_RANGE runs out of
# chord tones and the upper voices are pushed above it, off the top of the view.
const MOODS := {
	"Lush": [
		["Ebmaj9",       3, [0, 4, 7, 11, 14]],
		["Cm11",         0, [0, 3, 7, 10, 14, 17]],
		["Abmaj9#11",    8, [0, 4, 7, 11, 14, 18]],
		["Bb13sus4",    10, [0, 5, 7, 10, 14, 21]],
		["Fm9",          5, [0, 3, 7, 10, 14]],
		["Gm7(11)",      7, [0, 3, 7, 10, 17]],
		["Dbmaj9",       1, [0, 4, 7, 11, 14]],
		["Bbadd9",      10, [0, 4, 7, 14]],
	],
	"Dark": [
		["Cm9",          0, [0, 3, 7, 10, 14]],
		["Abmaj7",       8, [0, 4, 7, 11]],
		["Fm11",         5, [0, 3, 7, 10, 14, 17]],
		["Gm7b5",        7, [0, 3, 6, 10]],
		["Ebmaj7#11",    3, [0, 4, 7, 11, 18]],
		["Dbmaj9",       1, [0, 4, 7, 11, 14]],
		["Bbm9",        10, [0, 3, 7, 10, 14]],
		["G7b9",         7, [0, 4, 7, 10, 13]],
	],
	"Open": [
		["Dsus4(9)",     2, [0, 5, 7, 14]],
		["G6sus2",       7, [0, 2, 7, 9]],
		["A quartal",    9, [0, 5, 10, 15]],
		["E quartal",    4, [0, 5, 10, 15]],
		["Cmaj9(no3)",   0, [0, 7, 11, 14]],
		["Fadd9",        5, [0, 4, 7, 14]],
		["Bb6/9",       10, [0, 4, 7, 9, 14]],
		["Dm11",         2, [0, 3, 7, 10, 17]],
	],
	"Dream": [
		["C9#5#11",      0, [0, 4, 8, 10, 14, 18]],
		["Dmaj7#11",     2, [0, 4, 7, 11, 18]],
		["Ebmaj7#5",     3, [0, 4, 8, 11]],
		["E9#11",        4, [0, 4, 7, 10, 14, 18]],
		["Gmaj9#11",     7, [0, 4, 7, 11, 14, 18]],
		["Bbmaj7#5",    10, [0, 4, 8, 11]],
		["Abmaj13#11",   8, [0, 4, 7, 11, 18, 21]],
		["Db6/9",        1, [0, 4, 7, 9, 14]],
	],
}

var rng := RandomNumberGenerator.new()
var t := 0.0
var frame := 0
var chords: Array                  # the current mood's chord set
var chord_idx := 0                 # -1 = none yet in this set
var next_chord_at := 0.0
var held := false                  # true = stay on this chord until told otherwise
var paused := false
var history: Array[int] = []       # seeds of earlier pieces, for previous_piece()

# Each voice is a list of glides [start_time, duration, from_midi, to_midi].
# Pitch at any time (past or future) is computed from these, so the audio
# and the drawing always agree.
var segs := []
var base := PackedFloat64Array()   # pitch once all glides have been pruned
# Arrays are MAX_VOICES long; voices 0..voice_count-1 are playing. A voice is
# drawn between its born and died times, so a removed one can finish its line.
var born := PackedFloat64Array()
var died := PackedFloat64Array()

# Audio
var player: AudioStreamPlayer
var reverb: AudioEffectReverb
var playback: AudioStreamGeneratorPlayback
var audio_t := 0.0
var phases := PackedFloat64Array()
var incs := PackedFloat64Array()
var amps := PackedFloat64Array()
var pans := PackedFloat64Array()
var gains := PackedFloat64Array()  # per-voice fade, 0..1, for adding and removing voices
var norm := 1.0                    # voice count the mix is divided by, eased when it changes
var muted := PackedByteArray()     # 1 = muted by a click on its line
var mutes := PackedFloat64Array()  # per-voice mute fade, 0..1
var solo := -1                     # ≥ 0: only this voice plays
var fade := 0.0              # current master fade, 0..1
var fade_target := 1.0
var fade_in_seconds := 2.5
var silent_frames := 0       # frames generated at zero gain, used to pause without clicks
var pending_seed := -1       # ≥ 0: restart with this seed once faded out
var fade_out_seconds := FADE_OUT_SECONDS
var sleep_left := 0.0        # seconds of playing before the sleep fade; 0 = no timer
var sleeping := false        # fading out for the sleep timer


func _ready() -> void:
	chords = MOODS[mood]
	voice_count = clampi(voice_count, 3, MAX_VOICES)
	for a in [base, born, died, phases, incs, amps, pans, gains, muted, mutes]:
		a.resize(MAX_VOICES)
	_setup_audio()
	var s := seed_value if seed_value != 0 else _url_seed()
	_start(s if s != 0 else _random_seed())


func _process(delta: float) -> void:
	if not paused:
		t += delta
		frame += 1
		if t >= next_chord_at and not held:
			_change_chord()
		_prune()
		if sleep_left > 0.0:
			sleep_left -= delta
			if sleep_left <= 0.0:
				sleep_left = 0.0
				sleeping = true
				fade_out_seconds = SLEEP_FADE_SECONDS
				fade_target = 0.0
	if sleeping and fade <= 0.0:
		set_paused(true)
	_fill_audio()
	queue_redraw()


# ---------------------------------------------------------------- control (used by ui.gd)

func toggle_pause() -> void:
	set_paused(not paused)


func set_paused(p: bool) -> void:
	if p == paused:
		return
	paused = p
	_end_sleep_fade()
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
	if history.is_empty() or history.back() != seed_value:
		history.append(seed_value)
	_go_to(new_seed if new_seed != 0 else _random_seed())


## Go back to the piece before this one.
func previous_piece() -> void:
	if not history.is_empty():
		_go_to(history.pop_back())


## Move to a new chord now instead of waiting for the next change.
## idx picks a chord from the current set; -1 picks one at random.
func next_chord(idx := -1) -> void:
	if not paused and idx < chords.size():
		_change_chord(0.1, idx)


## Stay on the current chord (next_chord still works) or carry on as usual.
func set_held(h: bool) -> void:
	held = h
	if not held:
		next_chord_at = maxf(next_chord_at, t + 1.0)   # don't jump the moment it is let go


## Switch to another chord set from MOODS; the music moves into it now.
func set_mood(m: String) -> void:
	mood = m
	chords = MOODS[m]
	chord_idx = -1
	if paused:
		next_chord_at = t          # change as soon as it plays again
	else:
		_change_chord(0.1)


## Add or remove upper voices while playing. A new voice splits off the top
## line; a removed one glides into the line below it and fades out.
func set_voices(n: int) -> void:
	n = clampi(n, 3, MAX_VOICES)
	if n == voice_count:
		return
	var old := voice_count
	voice_count = n
	for v in range(old, n):
		segs[v] = []
		base[v] = pitch_at(old - 1, t)
		born[v] = t
		died[v] = INF
		pans[v] = rng.randf_range(-0.4, 0.4)
		muted[v] = 0
		mutes[v] = 1.0
	if solo >= n:
		solo = -1
	_revoice()
	var dest := _target_of(n - 1)
	for v in range(n, old):
		var start := t + 0.25
		var glide := glide_seconds.y / pace
		segs[v].append([start, glide, pitch_at(v, start), dest])
		died[v] = start + glide


## Shift the upper voices up (brighter) or down (darker) by up to 5 semitones.
func set_register(r: int) -> void:
	register = clampi(r, -5, 5)
	_revoice()


## The playing voice whose line passes nearest a point on screen, or -1.
func voice_at(pos: Vector2) -> int:
	var size := get_viewport_rect().size
	var plot := _plot(size)
	var time := t - maxf(plot.end.x - pos.x, 0.0) / scroll_px_per_sec
	var best := -1
	var best_d := 12.0 * size.x / 540.0
	for v in voice_count:
		if time < born[v]:
			continue
		var d := absf(_y(pitch_at(v, time), plot.position.y, plot.end.y) - pos.y)
		if d < best_d:
			best_d = d
			best = v
	return best


## Whether a voice can be heard: not muted, and not silenced by a solo.
func audible(v: int) -> bool:
	return muted[v] == 0 and (solo < 0 or solo == v)


func toggle_mute(v: int) -> void:
	muted[v] = 1 - muted[v]


func toggle_solo(v: int) -> void:
	solo = -1 if solo == v else v


func unmute_all() -> void:
	muted.fill(0)
	solo = -1


## After `minutes` of playing, fade out slowly and pause. 0 turns it off.
func set_sleep(minutes: float) -> void:
	sleep_left = minutes * 60.0
	if sleeping and not paused and pending_seed < 0:
		fade_target = 1.0          # called off during the fade
	_end_sleep_fade()


func _end_sleep_fade() -> void:
	sleeping = false
	fade_out_seconds = FADE_OUT_SECONDS


func _go_to(new_seed: int) -> void:
	_end_sleep_fade()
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
	segs.resize(MAX_VOICES)
	for v in MAX_VOICES:
		segs[v] = []
		phases[v] = 0.0
		var on := v < voice_count
		born[v] = -INF if on else INF
		died[v] = INF if on else -INF
		gains[v] = 1.0 if on else 0.0
		mutes[v] = 1.0
	muted.fill(0)
	solo = -1
	norm = voice_count
	for v in voice_count:
		# start from an even spread, then snap to the first chord
		base[v] = lerpf(40.0, 80.0, float(v) / (voice_count - 1))
		pans[v] = 0.0 if v == 0 else rng.randf_range(-0.4, 0.4)

	chord_idx = rng.randi() % chords.size()
	var targets := _voice_chord(chord_idx)
	for v in voice_count:
		base[v] = targets[v]
	next_chord_at = rng.randf_range(chord_seconds.x, chord_seconds.y) / pace

	fade = 0.0
	fade_in_seconds = 2.5
	fade_target = 0.0 if paused else 1.0
	if OS.has_feature("web"):
		JavaScriptBridge.eval("history.replaceState(null, '', '?seed=%08X')" % new_seed)
	piece_started.emit(new_seed)


# ---------------------------------------------------------------- seeds

## A seed typed as hex ("1A2B3C4D" or "0x1A2B3C4D"), or 0 if it isn't one.
func parse_seed(text: String) -> int:
	text = text.strip_edges().trim_prefix("0x").trim_prefix("0X")
	if text.length() > 8 or not text.is_valid_hex_number():
		return 0
	return maxi(text.hex_to_int(), 0)


## What to share for this piece: the page link in a web build, else the seed.
func seed_link() -> String:
	if OS.has_feature("web"):
		return str(JavaScriptBridge.eval("location.href"))
	return "0x%08X" % seed_value


## In a web build the seed lives in the page address (?seed=1A2B3C4D),
## so a piece can be shared as a link.
func _url_seed() -> int:
	if not OS.has_feature("web"):
		return 0
	return parse_seed(str(JavaScriptBridge.eval("new URLSearchParams(location.search).get('seed') || ''")))


# ---------------------------------------------------------------- music

## f(n) = 440 · 2^((n − 69) / 12): the formula from the video.
func midi_to_hz(n: float) -> float:
	return 440.0 * pow(2.0, (n - 69.0) / 12.0)


## spread: how much of the hold time the voices' glide starts are spread over.
## idx: the chord to move to, or -1 for a random one other than the current.
func _change_chord(spread := 0.45, idx := -1) -> void:
	var next := idx
	if next < 0:
		next = chord_idx
		while next == chord_idx:
			next = rng.randi() % chords.size()
	chord_idx = next

	var targets := _voice_chord(chord_idx)
	var hold := rng.randf_range(chord_seconds.x, chord_seconds.y) / pace
	_glide_to(targets, hold * spread)
	next_chord_at = t + hold


## Re-voice the current chord, after the voice count or register changed.
func _revoice() -> void:
	if chord_idx >= 0:
		_glide_to(_voice_chord(chord_idx), 0.3)


## Send each voice to its target, each starting at its own moment within
## `within` seconds.
func _glide_to(targets: PackedFloat64Array, within: float) -> void:
	for v in voice_count:
		if is_equal_approx(_target_of(v), targets[v]):
			continue                                   # this voice can stay put
		# small offset so the audio, which runs slightly ahead, never jumps
		var start := t + 0.25 + rng.randf_range(0.0, within)
		var glide := rng.randf_range(glide_seconds.x, glide_seconds.y) / pace
		if v == 0:
			glide *= 1.4                                # the bass moves more slowly
		segs[v].append([start, glide, pitch_at(v, start), targets[v]])


## Choose a target MIDI note for every voice for the given chord.
func _voice_chord(idx: int) -> PackedFloat64Array:
	var root: int = chords[idx][1]
	var pcs := {}
	for iv in chords[idx][2]:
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

	# Upper voices: any chord tone above the bass and in range (shifted by
	# register), with the least total movement. If that leaves fewer tones than
	# voices, the range is stretched upward until each voice has its own.
	var cands := []
	var n := maxi(UPPER_RANGE.x + register, best + 1)
	while n <= UPPER_RANGE.y + register or cands.size() < voice_count - 1:
		if pcs.has(n % 12):
			cands.append(n)
		n += 1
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
	var horizon := t - (get_viewport_rect().size.x * 0.75) / MIN_SCROLL - 1.0
	for v in MAX_VOICES:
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
	reverb = AudioEffectReverb.new()
	reverb.damping = 0.4
	reverb.spread = 1.0
	reverb.dry = 0.8
	space = space                  # sets room_size and wet
	AudioServer.add_bus_effect(0, reverb)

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
				fade = maxf(fade_target, fade - block_dt / fade_out_seconds)
			var gain := volume * fade
			silent_frames = silent_frames + (end - i) if fade <= 0.0 else 0
			# Divide by the voices that can be heard, but by at least 4, so a solo
			# is clearly louder than it was in the chord without being blaring.
			var heard := 0
			for v in voice_count:
				heard += 1 if audible(v) else 0
			norm = move_toward(norm, maxf(heard, minf(voice_count, 4.0)), block_dt * 12.0)

			# Recompute frequencies once per block; steps this small are inaudible.
			var on := PackedInt32Array()       # voices that can be heard
			for v in MAX_VOICES:
				gains[v] = move_toward(gains[v], 1.0 if v < voice_count else 0.0, block_dt / VOICE_FADE_SECONDS)
				mutes[v] = move_toward(mutes[v], 1.0 if audible(v) else 0.0, block_dt / MUTE_FADE_SECONDS)
				if gains[v] <= 0.0 or mutes[v] <= 0.0:
					continue
				on.append(v)
				var midi := pitch_at(v, audio_t)
				incs[v] = TAU * midi_to_hz(midi) * dt
				# higher voices a little quieter so the chord stays warm
				amps[v] = remap(midi, 36.0, 86.0, 1.0, 0.45) * gains[v] * mutes[v] / norm

			var h2 := 0.3 * tone
			var h3 := 0.1 * tone
			for k in range(i, end):
				var l := 0.0
				var r := 0.0
				for v in on:
					var x := sin(phases[v])
					# Sine plus a little 2nd and 3rd harmonic, built from x alone
					# with Chebyshev identities (cos2φ = 1−2sin²φ, sin3φ = 3sinφ−4sin³φ),
					# so each voice needs only one sin() call per sample.
					var y: float = amps[v] * (x + h2 * (1.0 - 2.0 * x * x) + h3 * (3.0 * x - 4.0 * x * x * x))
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

## Where the lines are drawn; their right edge is "now".
func _plot(size: Vector2) -> Rect2:
	return Rect2(0.0, size.y * 0.22, size.x * 0.75, size.y * 0.55)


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

	var plot := _plot(size)
	var head_x := plot.end.x
	var top := plot.position.y
	var bottom := plot.end.y
	var step := 4.0
	var sum_f := 0.0
	var f_lo := INF
	var f_hi := 0.0
	var last_label_y := INF

	for v in MAX_VOICES:
		if born[v] > t or died[v] < t - head_x / scroll_px_per_sec:
			continue                                  # not on screen
		var pts := PackedVector2Array()
		var x := maxf(0.0, head_x - (t - born[v]) * scroll_px_per_sec)
		var x_end := minf(head_x, head_x - (t - died[v]) * scroll_px_per_sec)
		while x < x_end:
			var past := t - (head_x - x) / scroll_px_per_sec
			pts.append(Vector2(x, _y(pitch_at(v, past), top, bottom)))
			x += step
		if v >= voice_count:                          # removed: its line ends where it merged
			pts.append(Vector2(x_end, _y(pitch_at(v, minf(died[v], t)), top, bottom)))
			if pts.size() >= 2:
				draw_polyline(pts, INK if audible(v) else DIM, 2.2 * k, true)
			continue
		var now := pitch_at(v, t)
		var head := Vector2(head_x, _y(now, top, bottom))
		pts.append(head)
		var col := INK if audible(v) else DIM
		draw_polyline(pts, col, 2.2 * k, true)
		draw_circle(head, 5.5 * k, col)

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
		["voices", str(voice_count) + _mute_note()],
		["t", "%02d:%05.2f" % [int(t / 60.0), fmod(t, 60.0)]],
		["frame", "%05d" % frame],
	]
	if sleep_left > 0.0 or sleeping:
		left[3] = ["sleep", "fading" if sleeping else "%d:%02d" % [int(sleep_left / 60.0), int(sleep_left) % 60]]
	for i in left.size():
		draw_string(font, Vector2(mx, y0 + i * lh), left[i][0], HORIZONTAL_ALIGNMENT_LEFT, -1, fs, SUB)
		draw_string(font, Vector2(mx + 70 * k, y0 + i * lh), left[i][1], HORIZONTAL_ALIGNMENT_LEFT, -1, fs, SUB)
	var right := [
		"chord  " + ("%d %s" % [chord_idx + 1, chords[chord_idx][0]] if chord_idx >= 0 else "–")
			+ ("  (held)" if held else ""),
		"Σf  %.1f Hz" % sum_f,
		"f max/min  %.4f" % (f_hi / f_lo),
		"seed  0x%08X" % seed_value,
	]
	for i in right.size():
		draw_string(font, Vector2(0, y0 + i * lh), right[i], HORIZONTAL_ALIGNMENT_RIGHT, size.x - mx, fs, SUB)


func _mute_note() -> String:
	if solo >= 0:
		return "  (solo)"
	var n := 0
	for v in voice_count:
		n += muted[v]
	return "  (%d muted)" % n if n > 0 else ""
