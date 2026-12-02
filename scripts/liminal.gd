extends Node2D
## Listen to this algorithm: slowly drifting, voice-led chords.
##
## The music, the sound and the picture are all generated in this script.
## ui.gd only calls the small public API (toggle_pause, new_piece, previous_piece,
## next_chord, set_held, set_mood, set_voices, set_register, set_transpose,
## chord_name, voice_at, toggle_mute, toggle_solo, unmute_all, set_sleep,
## set_drift, set_pluck, toggle_recording, recording_seconds, apply_code, seed_link,
## volume, pace, space, tone, wave, sine_bass, chorus, breath, scroll_px_per_sec).

signal paused_changed(is_paused: bool)
signal piece_started(new_seed: int)
signal settings_changed            # a pasted code or link changed the settings below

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
@export_range(0.0, 1.0) var tone := 0.5:         # Sine: 0 = pure, 1 = more 2nd and 3rd harmonic; others: darker → brighter
	set(v):
		tone = v
		_update_filter()
@export_enum("Sine", "Triangle", "Saw", "Square") var wave := 0   # see WAVES
@export var sine_bass := false                    # the bass stays a sine whatever the wave
@export_range(0.0, 1.0) var chorus := 0.0         # detuned, widened second copy of every voice; 0 = off
@export_range(0.0, 1.0) var breath := 0.0         # slow swells in each voice's loudness; 0 = steady
@export var pluck := false                        # voices strike and fade instead of holding; set_pluck()
@export_range(-5, 5) var register := 0            # semitones the upper voices are shifted; set_register()
@export_range(-5, 6) var transpose := 0           # semitones every mood is moved to another key; set_transpose()
@export_enum("Lush", "Warm", "Sun", "Hymn", "Open", "Float", "Dream", "Dusk", "Frost", "Noir", "Dark")
var mood := "Lush"                                # chord set, see MOODS
@export var title := "Liminal"
@export var subtitle := "--"
@export var ui_reserve := 164.0                   # px kept free at the bottom for the bar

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
	"Warm": [
		["Cmaj9",        0, [0, 4, 7, 11, 14]],
		["Am9",          9, [0, 3, 7, 10, 14]],
		["Fmaj7",        5, [0, 4, 7, 11]],
		["G13sus4",      7, [0, 5, 7, 10, 14, 21]],
		["Em7",          4, [0, 3, 7, 10]],
		["Dm9",          2, [0, 3, 7, 10, 14]],
		["Bbmaj7#11",   10, [0, 4, 7, 11, 18]],
		["F6/9",         5, [0, 4, 7, 9, 14]],
	],
	"Sun": [
		["Dmaj9",        2, [0, 4, 7, 11, 14]],
		["E9",           4, [0, 4, 7, 10, 14]],
		["Bm11",        11, [0, 3, 7, 10, 14, 17]],
		["Gmaj7#11",     7, [0, 4, 7, 11, 18]],
		["F#m7",         6, [0, 3, 7, 10]],
		["Aadd9",        9, [0, 4, 7, 14]],
		["C#m7(11)",     1, [0, 3, 7, 10, 17]],
		["D6/9#11",      2, [0, 4, 9, 14, 18]],
	],
	"Hymn": [
		["Gadd9",        7, [0, 4, 7, 14]],
		["Cadd9",        0, [0, 4, 7, 14]],
		["Dsus4(9)",     2, [0, 5, 7, 14]],
		["Em7",          4, [0, 3, 7, 10]],
		["Am(add9)",     9, [0, 3, 7, 14]],
		["C6",           0, [0, 4, 7, 9]],
		["Bm7",         11, [0, 3, 7, 10]],
		["Fmaj7",        5, [0, 4, 7, 11]],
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
	# Every chord uses only C D E G A, so nothing ever clashes.
	"Float": [
		["C6/9",         0, [0, 2, 4, 7, 9]],
		["Am7(11)",      9, [0, 3, 7, 10, 17]],
		["G6/9sus4",     7, [0, 5, 7, 9, 14]],
		["D9sus4",       2, [0, 5, 7, 10, 14]],
		["Em11(no5)",    4, [0, 3, 10, 17]],
		["A7sus4",       9, [0, 5, 7, 10]],
		["Cadd9",        0, [0, 4, 7, 14]],
		["G6sus2",       7, [0, 2, 7, 9]],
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
	"Dusk": [
		["Dm9",          2, [0, 3, 7, 10, 14]],
		["G9",           7, [0, 4, 7, 10, 14]],
		["Em7(11)",      4, [0, 3, 7, 10, 17]],
		["Cmaj9",        0, [0, 4, 7, 11, 14]],
		["Am7(11)",      9, [0, 3, 7, 10, 17]],
		["Fmaj7#11",     5, [0, 4, 7, 11, 18]],
		["Bbmaj9",      10, [0, 4, 7, 11, 14]],
		["A7sus4",       9, [0, 5, 7, 10]],
	],
	"Frost": [
		["Em(add9)",     4, [0, 3, 7, 14]],
		["Cmaj7#11",     0, [0, 4, 7, 11, 18]],
		["Bsus4(b9)",   11, [0, 5, 7, 13]],
		["Am9",          9, [0, 3, 7, 10, 14]],
		["F#m7b5",       6, [0, 3, 6, 10]],
		["G6/9",         7, [0, 4, 7, 9, 14]],
		["D6sus2",       2, [0, 2, 7, 9]],
		["Em(b6)",       4, [0, 3, 7, 8]],
	],
	"Noir": [
		["Am(maj9)",     9, [0, 3, 7, 11, 14]],
		["Dm9",          2, [0, 3, 7, 10, 14]],
		["E7#9",         4, [0, 4, 7, 10, 15]],
		["Fmaj7#11",     5, [0, 4, 7, 11, 18]],
		["Bm7b5",       11, [0, 3, 6, 10]],
		["E7b13",        4, [0, 4, 10, 20]],
		["Cmaj7#5",      0, [0, 4, 8, 11]],
		["Dm6/9",        2, [0, 3, 7, 9, 14]],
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
}

# Oscillator shapes; `wave` indexes this. Tone means harmonics for Sine and a
# low-pass cutoff for the others.
const WAVES := ["Sine", "Triangle", "Saw", "Square"]
const WAVE_SWAP_SECONDS := 0.04          # dip this long when switching, so it never clicks

# Chorus: each voice gets a copy, the pair detuned apart by up to CHORUS_CENTS
# and panned apart by up to CHORUS_PAN. The two beat against each other; each
# voice's spread is scaled by its own rate so the beats never fall into step.
const CHORUS_CENTS := 14.0
const CHORUS_PAN := 0.35
const CHORUS_RATES := [1.0, 0.83, 1.17, 0.91, 1.09, 0.77, 1.23, 0.87, 1.13, 0.95, 1.05, 0.8]

# Breath: each voice swells and fades by up to BREATH_DEPTH, following two slow
# sines at its own rate (Hz) and the golden ratio of it, so it never repeats exactly.
const BREATH_DEPTH := 0.8
const BREATH_RATES := [0.031, 0.067, 0.053, 0.089, 0.041, 0.074, 0.059, 0.047, 0.083, 0.037, 0.063, 0.071]

# Pluck: every glide start is a strike. A strike rises over PLUCK_ATTACK from
# wherever the last one had faded to, then dies away, low notes more slowly.
# Between chords, one upper voice is struck again every PLUCK_EVERY seconds.
const PLUCK_ATTACK := 0.02
const PLUCK_GLIDE := 0.05                # plucked notes step rather than glide
const PLUCK_DECAY := Vector2(5.0, 1.8)   # seconds to fall to 37%, bass → top
const PLUCK_EVERY := Vector2(0.5, 2.0)
const PLUCK_LIFT := 1.6                  # plucks are quieter on average; make that back up
const PLUCK_SWAP_SECONDS := 0.5          # Glide ↔ Pluck crossfade

const NOTE_NAMES := ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

# Settings a share code or link carries, by the name used in it. Volume and
# scroll are left out: they are about the listener's room and screen, not the piece.
const SHARED := {
	"mood": "mood", "key": "transpose", "wave": "wave", "tone": "tone",
	"chorus": "chorus", "space": "space", "pace": "pace", "voices": "voice_count",
	"bright": "register", "bass": "sine_bass", "breath": "breath", "style": "pluck",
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
var lowpass: AudioEffectLowPassFilter
var playback: AudioStreamGeneratorPlayback
var playing_wave := 0              # the wave being generated; follows `wave` after a short dip
var playing_sine_bass := false     # the same for sine_bass
var wave_dip := 1.0                # 0..1 gain for that dip
var pluck_mix := 0.0               # 0 = Glide, 1 = Pluck; follows `pluck` over PLUCK_SWAP_SECONDS
var next_strike_at := 0.0          # Pluck: when an upper voice is struck again
var recorder: AudioEffectRecord
var rec_started := 0               # Time.get_ticks_msec() when recording began
var audio_t := 0.0
# Oscillators: v is voice v, v + MAX_VOICES its chorus copy.
var phases := PackedFloat64Array()
var incs := PackedFloat64Array()
var amps := PackedFloat64Array()
var osc_pans := PackedFloat64Array()
var pans := PackedFloat64Array()   # per voice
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
var drift_minutes := 0.0     # > 0: move to a neighbouring mood this often
var drift_left := 0.0        # seconds of playing until then
var defaults := {}           # SHARED settings as they started, formatted as in a code
var url_query := ""          # what the page address was last set to (web)


func _ready() -> void:
	voice_count = clampi(voice_count, 3, MAX_VOICES)
	for name in SHARED:
		defaults[name] = _setting(name)
	# In a web build the page address can carry a piece: ?seed=1A2B3C4D&mood=Noir
	var s := seed_value
	if OS.has_feature("web"):
		var code := _parse_code(str(JavaScriptBridge.eval("location.search")))
		if not code[1].is_empty():
			_apply_settings(code[1], false)
			settings_changed.emit()    # ui.gd is ready already, so its controls follow
		if s == 0:
			s = code[0]
	chords = MOODS[mood]
	for a in [base, born, died, pans, gains, muted, mutes]:
		a.resize(MAX_VOICES)
	for a in [phases, incs, amps, osc_pans]:
		a.resize(MAX_VOICES * 2)
	_setup_audio()
	_start(s if s != 0 else _random_seed())


func _process(delta: float) -> void:
	if not paused:
		t += delta
		frame += 1
		if t >= next_chord_at and not held:
			_change_chord()
		if pluck and t >= next_strike_at:
			_strike_one()
		_prune()
		if drift_minutes > 0.0 and not held:
			drift_left -= delta
			if drift_left <= 0.0:
				drift_left = drift_minutes * 60.0
				_drift()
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
	_sync_url()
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
## spread works as in _change_chord: small is quick, 0.45 an ordinary change.
func set_mood(m: String, spread := 0.1) -> void:
	mood = m
	chords = MOODS[m]
	chord_idx = -1
	if paused:
		next_chord_at = t          # change as soon as it plays again
	else:
		_change_chord(spread)


## Strike and fade instead of holding, or go back to gliding. Turning it on
## strikes the chord that is playing.
func set_pluck(on: bool) -> void:
	if on == pluck:
		return
	pluck = on
	if pluck:
		_revoice(1.5)
		next_strike_at = t + PLUCK_EVERY.y


func _strike_one() -> void:
	next_strike_at = t + rng.randf_range(PLUCK_EVERY.x, PLUCK_EVERY.y) / pace
	if voice_count < 2:
		return
	var v := rng.randi_range(1, voice_count - 1)
	var s: Array = segs[v]
	if s.size() > 0 and s[-1][0] > t:
		return                         # already about to be struck; glides must stay in time order
	var p := _target_of(v)
	s.append([t + 0.25, PLUCK_GLIDE, p, p])


## Start or stop recording what is heard, reverb included. Stopping saves a
## WAV file (to Downloads, or as a browser download on the web) and returns
## its name; starting returns "".
func toggle_recording() -> String:
	if not recorder.is_recording_active():
		recorder.set_recording_active(true)
		rec_started = Time.get_ticks_msec()
		return ""
	recorder.set_recording_active(false)
	var wav := recorder.get_recording()
	if wav == null:
		return ""
	var stamp := Time.get_datetime_string_from_system().replace(":", "-").replace("T", " ")
	var file := "liminal %08X %s.wav" % [seed_value, stamp]
	if OS.has_feature("web"):
		wav.save_to_wav("user://recording.wav")
		JavaScriptBridge.download_buffer(FileAccess.get_file_as_bytes("user://recording.wav"), file, "audio/wav")
		return file
	var dir := OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
	var path := (dir if dir != "" else OS.get_user_data_dir()).path_join(file)
	return path if wav.save_to_wav(path) == OK else ""


func recording_seconds() -> float:
	return (Time.get_ticks_msec() - rec_started) / 1000.0 if recorder and recorder.is_recording_active() else -1.0


## Every `minutes` of playing, wander to the mood just before or after this one
## in MOODS (they run bright to dark). 0 turns it off. Hold pauses it.
func set_drift(minutes: float) -> void:
	drift_minutes = minutes
	drift_left = minutes * 60.0


func _drift() -> void:
	var names: Array = MOODS.keys()
	var i := names.find(mood)
	var step := 1 if rng.randi() % 2 == 0 else -1
	if i + step < 0 or i + step >= names.size():
		step = -step
	set_mood(names[i + step], 0.45)
	settings_changed.emit()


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


## Move every mood to another key, -5 to +6 semitones from where MOODS writes it.
func set_transpose(k: int) -> void:
	transpose = clampi(k, -5, 6)
	_revoice()


## A chord's name from MOODS, with its root renamed for the current key.
func chord_name(chord: Array) -> String:
	var name: String = chord[0]
	if transpose == 0:
		return name
	var letters := 2 if name.length() > 1 and name[1] in ["b", "#"] else 1
	return NOTE_NAMES[posmod(chord[1] + transpose, 12)] + name.substr(letters)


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
		phases[v + MAX_VOICES] = PI        # the copy starts half a cycle off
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
	if pluck:
		_glide_to(targets, 2.0)    # nothing sounds until it is struck
		next_strike_at = next_chord_at * 0.5

	fade = 0.0
	fade_in_seconds = 2.5
	fade_target = 0.0 if paused else 1.0
	piece_started.emit(new_seed)


# ---------------------------------------------------------------- seeds

## A seed typed as hex ("1A2B3C4D" or "0x1A2B3C4D"), or 0 if it isn't one.
func parse_seed(text: String) -> int:
	text = text.strip_edges().trim_prefix("0x").trim_prefix("0X")
	if text.length() > 8 or not text.is_valid_hex_number():
		return 0
	return maxi(text.hex_to_int(), 0)


## What to share for this piece: the page link in a web build, else a code
## like "1A2B3C4D mood=Noir wave=Saw". Either carries the seed and every
## SHARED setting that differs from how the app started.
func seed_link() -> String:
	if OS.has_feature("web"):
		return str(JavaScriptBridge.eval("location.href"))
	return " ".join(_code_pairs()).trim_prefix("seed=")


## Play what a code or link describes. A bare seed keeps the current settings;
## a code with any settings resets the ones it leaves out, so it sounds as it
## did for whoever shared it. False if there is nothing to play in it.
func apply_code(text: String) -> bool:
	var code := _parse_code(text)
	var s: int = code[0]
	var settings: Dictionary = code[1]
	if s == 0 and settings.is_empty():
		return false
	if not settings.is_empty():
		_apply_settings(settings, true)
		settings_changed.emit()
	if s != 0:
		new_piece(s)
	return true


## [seed, {name: value}] from a code, a page address or its ?query.
func _parse_code(text: String) -> Array:
	text = text.strip_edges().get_slice("#", 0)
	if "?" in text:
		text = text.get_slice("?", 1)
	var s := 0
	var settings := {}
	for tok in text.replace("&", " ").split(" ", false):
		if not "=" in tok:
			s = maxi(s, parse_seed(tok))
			continue
		var k := tok.get_slice("=", 0).to_lower()
		var v := tok.get_slice("=", 1).uri_decode()
		if k == "seed":
			s = parse_seed(v)
		elif SHARED.has(k):
			settings[k] = v
	return [s, settings]


## "seed=…" and "name=value" for each SHARED setting that differs from its default.
func _code_pairs() -> PackedStringArray:
	var out := PackedStringArray(["seed=%08X" % seed_value])
	for name in SHARED:
		var v := _setting(name)
		if v != defaults[name]:
			out.append("%s=%s" % [name, v])
	return out


## A SHARED setting's current value, written as it is in a code.
func _setting(name: String) -> String:
	match name:
		"mood":
			return mood
		"wave":
			return WAVES[wave]
		"bass":
			return "sine" if sine_bass else "wave"
		"style":
			return "pluck" if pluck else "glide"
	var v = get(SHARED[name])
	if v is float:
		return ("%.2f" % v).rstrip("0").rstrip(".")
	return str(v)


## Set every SHARED setting from a code, using its default where the code has
## none. live = false sets them directly, before anything has started.
func _apply_settings(settings: Dictionary, live: bool) -> void:
	for name in SHARED:
		var v: String = settings.get(name, defaults[name])
		if v.to_lower() == _setting(name).to_lower():
			continue
		match name:
			"mood":
				for m in MOODS:
					if m.to_lower() == v.to_lower():
						if live:
							set_mood(m)
						else:
							mood = m
			"wave":
				for i in WAVES.size():
					if WAVES[i].to_lower() == v.to_lower():
						wave = i
			"bass":
				sine_bass = v.to_lower() == "sine"
			"style":
				if live:
					set_pluck(v.to_lower() == "pluck")
				else:
					pluck = v.to_lower() == "pluck"
			_:
				if not v.is_valid_float():
					continue
				match name:
					"key":
						if live: set_transpose(v.to_int())
						else: transpose = clampi(v.to_int(), -5, 6)
					"voices":
						if live: set_voices(v.to_int())
						else: voice_count = clampi(v.to_int(), 3, MAX_VOICES)
					"bright":
						if live: set_register(v.to_int())
						else: register = clampi(v.to_int(), -5, 5)
					"pace":
						pace = clampf(v.to_float(), 0.5, 2.0)
					_:
						set(SHARED[name], clampf(v.to_float(), 0.0, 1.0))


## In a web build the page address always describes the piece as it sounds
## now (?seed=1A2B3C4D&mood=Noir), so the link can be shared at any moment.
func _sync_url() -> void:
	if not OS.has_feature("web"):
		return
	var q := "?" + "&".join(_code_pairs())
	if q != url_query:
		url_query = q
		JavaScriptBridge.eval("history.replaceState(null, '', '%s')" % q)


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
func _revoice(within := 0.3) -> void:
	if chord_idx >= 0:
		_glide_to(_voice_chord(chord_idx), within)


## Send each voice to its target, each starting at its own moment within
## `within` seconds. With Pluck, every voice is struck, moving or not.
func _glide_to(targets: PackedFloat64Array, within: float) -> void:
	for v in voice_count:
		if not pluck and is_equal_approx(_target_of(v), targets[v]):
			continue                                   # this voice can stay put
		# small offset so the audio, which runs slightly ahead, never jumps
		var start := t + 0.25 + rng.randf_range(0.0, within)
		var glide := rng.randf_range(glide_seconds.x, glide_seconds.y) / pace
		if v == 0:
			glide *= 1.4                                # the bass moves more slowly
		if pluck:
			glide = PLUCK_GLIDE
		segs[v].append([start, glide, pitch_at(v, start), targets[v]])


## Choose a target MIDI note for every voice for the given chord.
func _voice_chord(idx: int) -> PackedFloat64Array:
	var root: int = posmod(chords[idx][1] + transpose, 12)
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


## How loud a plucked voice is at any time, 0..1, from its strikes (glide starts).
func envelope(v: int, time: float) -> float:
	var s: Array = segs[v]
	var i := s.size() - 1
	while i >= 0 and s[i][0] > time:
		i -= 1
	if i < 0:
		return 0.0
	var since: float = time - s[i][0]
	var from := 0.0                    # where the strike before had faded to
	if i > 0:
		from = exp(-(s[i][0] - s[i - 1][0]) / _decay(s[i - 1][3]))
	var rise := lerpf(from, 1.0, minf(since / PLUCK_ATTACK, 1.0))
	return rise * exp(-maxf(since - PLUCK_ATTACK, 0.0) / _decay(s[i][3]))


func _decay(midi: float) -> float:
	return clampf(remap(midi, 36.0, 86.0, PLUCK_DECAY.x, PLUCK_DECAY.y), PLUCK_DECAY.y, PLUCK_DECAY.x)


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

	# Softens Triangle, Saw and Square; Tone sets the cutoff.
	lowpass = AudioEffectLowPassFilter.new()
	lowpass.resonance = 0.6
	playing_wave = wave
	playing_sine_bass = sine_bass
	_update_filter()
	AudioServer.add_bus_effect(0, lowpass)
	AudioServer.add_bus_effect(0, reverb)
	recorder = AudioEffectRecord.new()   # last, so it records the reverb too
	AudioServer.add_bus_effect(0, recorder)

	player.play()
	playback = player.get_stream_playback()


## Sine is left open; the other waves get a cutoff from 500 Hz to 10 kHz.
func _update_filter() -> void:
	if lowpass:
		lowpass.cutoff_hz = 20000.0 if playing_wave == 0 else 500.0 * pow(20.0, tone)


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
			# A wave change dips the sound for a moment and swaps at the bottom.
			if wave != playing_wave or sine_bass != playing_sine_bass:
				wave_dip = maxf(0.0, wave_dip - block_dt / WAVE_SWAP_SECONDS)
				if wave_dip <= 0.0:
					playing_wave = wave
					playing_sine_bass = sine_bass
					_update_filter()
			else:
				wave_dip = minf(1.0, wave_dip + block_dt / WAVE_SWAP_SECONDS)
			var gain := volume * fade * wave_dip
			silent_frames = silent_frames + (end - i) if fade <= 0.0 else 0
			# Divide by the voices that can be heard, but by at least 4, so a solo
			# is clearly louder than it was in the chord without being blaring.
			var heard := 0
			for v in voice_count:
				heard += 1 if audible(v) else 0
			norm = move_toward(norm, maxf(heard, minf(voice_count, 4.0)), block_dt * 12.0)

			# Recompute frequencies once per block; steps this small are inaudible.
			# The copy fades in over the first quarter of the Chorus range, so
			# turning it up from 0 never jumps; the pair is kept at one voice's loudness.
			var copy := clampf(chorus * 4.0, 0.0, 1.0)
			var pair := 1.0 / sqrt(1.0 + copy * copy)
			# Breath dips each voice by half its depth on average; make that back up.
			var depth := breath * BREATH_DEPTH
			var lift := 1.0 / (1.0 - 0.5 * depth)
			pluck_mix = move_toward(pluck_mix, 1.0 if pluck else 0.0, block_dt / PLUCK_SWAP_SECONDS)
			var on := PackedInt32Array()       # oscillators that can be heard
			for v in MAX_VOICES:
				gains[v] = move_toward(gains[v], 1.0 if v < voice_count else 0.0, block_dt / VOICE_FADE_SECONDS)
				mutes[v] = move_toward(mutes[v], 1.0 if audible(v) else 0.0, block_dt / MUTE_FADE_SECONDS)
				if gains[v] <= 0.0 or mutes[v] <= 0.0:
					continue
				on.append(v)
				var midi := pitch_at(v, audio_t)
				var half: float = chorus * CHORUS_CENTS * CHORUS_RATES[v] / 200.0   # semitones each side
				var spread: float = chorus * CHORUS_PAN
				incs[v] = TAU * midi_to_hz(midi - half) * dt
				# higher voices a little quieter so the chord stays warm
				amps[v] = remap(midi, 36.0, 86.0, 1.0, 0.45) * gains[v] * mutes[v] / norm * pair
				if depth > 0.0:
					var rate: float = TAU * BREATH_RATES[v] * audio_t
					var swell := 0.5 + 0.25 * sin(rate + v * 1.7) + 0.25 * sin(rate * 1.618 + v * 2.9)
					amps[v] *= (1.0 - depth * swell) * lift
				if pluck_mix > 0.0:
					amps[v] *= lerpf(1.0, envelope(v, audio_t) * PLUCK_LIFT, pluck_mix)
				osc_pans[v] = clampf(pans[v] - spread, -1.0, 1.0)
				if copy > 0.0:
					var c := v + MAX_VOICES
					on.append(c)
					incs[c] = TAU * midi_to_hz(midi + half) * dt
					amps[c] = amps[v] * copy
					osc_pans[c] = clampf(pans[v] + spread, -1.0, 1.0)

			var h2 := 0.3 * tone
			var h3 := 0.1 * tone
			var bw := 0 if playing_sine_bass else playing_wave
			for k in range(i, end):
				var l := 0.0
				var r := 0.0
				for o in on:
					var y: float
					var w := bw if o == 0 or o == MAX_VOICES else playing_wave   # 0 and MAX_VOICES: the bass
					if w == 0:
						var x := sin(phases[o])
						# Sine plus a little 2nd and 3rd harmonic, built from x alone
						# with Chebyshev identities (cos2φ = 1−2sin²φ, sin3φ = 3sinφ−4sin³φ),
						# so each oscillator needs only one sin() call per sample.
						y = x + h2 * (1.0 - 2.0 * x * x) + h3 * (3.0 * x - 4.0 * x * x * x)
					else:
						var ph: float = phases[o] / TAU            # 0..1 through the cycle
						if w == 1:
							y = 1.0 - 4.0 * absf(ph - 0.5)          # soft enough not to need anti-aliasing
						else:
							# Saw and Square jump, which aliases into a hiss of wrong pitches;
							# PolyBLEP rounds off each jump over one sample.
							var dn: float = incs[o] / TAU
							if w == 2:
								y = 2.0 * ph - 1.0
								if ph < dn or ph > 1.0 - dn:
									y -= _blep(ph, dn)
							else:
								y = 0.6 if ph < 0.5 else -0.6       # quieter: a square is all energy
								if ph < dn or ph > 1.0 - dn:
									y += 0.6 * _blep(ph, dn)
								var ph2 := ph + 0.5 if ph < 0.5 else ph - 0.5
								if ph2 < dn or ph2 > 1.0 - dn:
									y -= 0.6 * _blep(ph2, dn)
					y *= amps[o]
					l += y * (1.0 - osc_pans[o])
					r += y * (1.0 + osc_pans[o])
					var p: float = phases[o] + incs[o]
					phases[o] = p - TAU if p > TAU else p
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


## PolyBLEP correction near a jump at phase 0: ph is 0..1, dn the phase step per sample.
func _blep(ph: float, dn: float) -> float:
	if ph < dn:
		ph /= dn
		return ph + ph - ph * ph - 1.0
	ph = (ph - 1.0) / dn
	return ph * ph + ph + ph + 1.0


# ---------------------------------------------------------------- drawing

## Where the lines are drawn; their right edge is "now".
func _plot(size: Vector2) -> Rect2:
	return Rect2(0.0, size.y * 0.19, size.x * 0.75, size.y * 0.52)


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
		var col := INK if audible(v) else DIM
		var pts := PackedVector2Array()
		var cols := PackedColorArray()                # Pluck: the line fades as the note does
		var x := maxf(0.0, head_x - (t - born[v]) * scroll_px_per_sec)
		var x_end := minf(head_x, head_x - (t - died[v]) * scroll_px_per_sec)
		while x < x_end:
			var past := t - (head_x - x) / scroll_px_per_sec
			pts.append(Vector2(x, _y(pitch_at(v, past), top, bottom)))
			cols.append(_faded(col, v, past))
			x += step
		if v >= voice_count:                          # removed: its line ends where it merged
			var end_t := minf(died[v], t)
			pts.append(Vector2(x_end, _y(pitch_at(v, end_t), top, bottom)))
			cols.append(_faded(col, v, end_t))
			if pts.size() >= 2:
				draw_polyline_colors(pts, cols, 2.2 * k, true)
			continue
		var now := pitch_at(v, t)
		var head := Vector2(head_x, _y(now, top, bottom))
		pts.append(head)
		cols.append(_faded(col, v, t))
		draw_polyline_colors(pts, cols, 2.2 * k, true)
		draw_circle(head, 5.5 * k, cols[-1])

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
		"chord  " + ("%d %s" % [chord_idx + 1, chord_name(chords[chord_idx])] if chord_idx >= 0 else "–")
			+ ("  (held)" if held else ""),
		"Σf  %.1f Hz" % sum_f,
		"f max/min  %.4f" % (f_hi / f_lo),
		"seed  0x%08X" % seed_value,
	]
	for i in right.size():
		draw_string(font, Vector2(0, y0 + i * lh), right[i], HORIZONTAL_ALIGNMENT_RIGHT, size.x - mx, fs, SUB)


func _faded(col: Color, v: int, time: float) -> Color:
	if pluck_mix <= 0.0:
		return col
	return Color(col, col.a * lerpf(1.0, 0.12 + 0.88 * envelope(v, time), pluck_mix))


func _mute_note() -> String:
	if solo >= 0:
		return "  (solo)"
	var n := 0
	for v in voice_count:
		n += muted[v]
	return "  (%d muted)" % n if n > 0 else ""
