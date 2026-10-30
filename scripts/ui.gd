extends CanvasLayer
## Minimal control bar for liminal.gd: play/pause, new piece, next chord, hold,
## mood, sleep, seed, volume, space, tone, pace, brightness, voices, scroll.
## The bar fades out after a few idle seconds and comes back on mouse or touch.
## Keys: Space = play/pause · N = new piece · B = previous piece · → = next chord
##       1–8 = that chord · ↓ = hold · M = mood · Z = sleep timer · C = copy seed
##       U = unmute all · H = hide/show bar · F = fullscreen
## Mouse: click a line to mute it, Shift+click or right-click to solo it.

@export var idle_hide_seconds := 3.0

const SLEEP_MINUTES := [0, 15, 30, 60]

const INK := Color("111111")
const SUB := Color("8c8c8c")

@onready var main = get_parent()

var bar: PanelContainer
var play_btn: Button
var hold_btn: Button
var mood_btn: Button
var sleep_btn: Button
var sleep_choice := 0              # index into SLEEP_MINUTES
var pointing := false              # the cursor is over a line
var seed_edit: LineEdit
var idle := 0.0
var hidden_by_user := false


func _ready() -> void:
	_build()
	main.paused_changed.connect(_on_paused_changed)
	main.piece_started.connect(func(_s: int): _show_seed())


func _process(delta: float) -> void:
	idle += delta
	var over := bar.get_global_rect().has_point(bar.get_global_mouse_position())
	var want := not hidden_by_user and (idle < idle_hide_seconds or over or seed_edit.has_focus())
	bar.modulate.a = move_toward(bar.modulate.a, 1.0 if want else 0.0, delta * 4.0)
	bar.visible = bar.modulate.a > 0.0

	var on_line: bool = main.voice_at(main.get_global_mouse_position()) >= 0
	if on_line != pointing:
		pointing = on_line
		Input.set_default_cursor_shape(Input.CURSOR_POINTING_HAND if on_line else Input.CURSOR_ARROW)
	if main.sleep_left <= 0.0:
		sleep_choice = 0
	var sleep_text := "Sleep" if main.sleep_left <= 0.0 else "%d min" % ceili(main.sleep_left / 60.0)
	if sleep_btn.text != sleep_text:
		sleep_btn.text = sleep_text


func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion or event is InputEventMouseButton or event is InputEventScreenTouch:
		idle = 0.0
	# a click anywhere else ends seed editing
	var click := event as InputEventMouseButton
	if click and click.pressed and seed_edit.has_focus() \
			and not seed_edit.get_global_rect().has_point(click.position):
		seed_edit.release_focus()


func _unhandled_input(event: InputEvent) -> void:
	var click := event as InputEventMouseButton
	if click and click.pressed and click.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
		var v: int = main.voice_at(main.make_input_local(click).position)
		if v >= 0:
			if click.button_index == MOUSE_BUTTON_RIGHT or click.shift_pressed:
				main.toggle_solo(v)
			else:
				main.toggle_mute(v)
			get_viewport().set_input_as_handled()
		return

	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	match key.keycode:
		KEY_SPACE:
			main.toggle_pause()
		KEY_N:
			main.new_piece()
		KEY_B:
			main.previous_piece()
		KEY_RIGHT:
			main.next_chord()
		KEY_DOWN:
			hold_btn.button_pressed = not hold_btn.button_pressed
		KEY_M:
			_next_mood()
		KEY_Z:
			_next_sleep()
		KEY_U:
			main.unmute_all()
		KEY_C:
			DisplayServer.clipboard_set(main.seed_link())
			seed_edit.text = "Copied"
			get_tree().create_timer(1.0).timeout.connect(_show_seed)
		KEY_H:
			hidden_by_user = not hidden_by_user
		KEY_F:
			var full := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
			DisplayServer.window_set_mode(
				DisplayServer.WINDOW_MODE_WINDOWED if full else DisplayServer.WINDOW_MODE_FULLSCREEN)
		_:
			if key.keycode < KEY_1 or key.keycode > KEY_8:
				return
			main.next_chord(key.keycode - KEY_1)
	idle = 0.0   # briefly show the bar so the change is visible
	get_viewport().set_input_as_handled()


func _on_paused_changed(is_paused: bool) -> void:
	play_btn.text = "Play" if is_paused else "Pause"


func _next_mood() -> void:
	var names: Array = main.MOODS.keys()
	main.set_mood(names[(names.find(main.mood) + 1) % names.size()])
	_show_mood()


func _next_sleep() -> void:
	sleep_choice = (sleep_choice + 1) % SLEEP_MINUTES.size()
	main.set_sleep(SLEEP_MINUTES[sleep_choice])


func _show_mood() -> void:
	mood_btn.text = main.mood
	var tip := "M: next mood"
	var chords: Array = main.MOODS[main.mood]   # main.chords is not set yet on the first call
	for i in chords.size():
		tip += "\n%d  %s" % [i + 1, chords[i][0]]
	mood_btn.tooltip_text = tip


func _show_seed() -> void:
	if not seed_edit.has_focus():
		seed_edit.text = "%08X" % main.seed_value


func _on_seed_submitted(text: String) -> void:
	var s: int = main.parse_seed(text)
	seed_edit.release_focus()
	if s != 0:
		main.new_piece(s)


# ---------------------------------------------------------------- layout

func _build() -> void:
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = _make_theme()
	add_child(root)

	# A strip along the bottom edge that centres the bar horizontally.
	var strip := CenterContainer.new()
	strip.anchor_left = 0.0
	strip.anchor_right = 1.0
	strip.anchor_top = 1.0
	strip.anchor_bottom = 1.0
	strip.offset_top = -124.0
	strip.offset_bottom = -12.0
	strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(strip)

	bar = PanelContainer.new()
	strip.add_child(bar)

	var rows := VBoxContainer.new()
	bar.add_child(rows)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	rows.add_child(row)

	play_btn = _button("Pause", "Space", func(): main.toggle_pause())
	play_btn.custom_minimum_size.x = 64
	row.add_child(play_btn)
	row.add_child(_button("New", "N: new piece with a new seed · B: previous piece", func(): main.new_piece()))
	row.add_child(_button("Next", "→: next chord now · 1–8: that chord", func(): main.next_chord()))
	hold_btn = _button("Hold", "↓: stay on this chord", Callable())
	hold_btn.toggle_mode = true
	hold_btn.toggled.connect(func(on: bool): main.set_held(on))
	row.add_child(hold_btn)
	mood_btn = _button("", "", _next_mood)
	row.add_child(mood_btn)
	_show_mood()
	sleep_btn = _button("Sleep", "Z: fade out and pause after 15, 30 or 60 minutes", _next_sleep)
	sleep_btn.custom_minimum_size.x = 64
	row.add_child(sleep_btn)
	seed_edit = LineEdit.new()
	seed_edit.max_length = 10
	seed_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	seed_edit.custom_minimum_size.x = 96
	seed_edit.select_all_on_focus = true
	seed_edit.tooltip_text = "Seed: type one and press Enter · C: copy it"
	seed_edit.text_submitted.connect(_on_seed_submitted)
	seed_edit.focus_exited.connect(_show_seed)
	seed_edit.gui_input.connect(func(e: InputEvent):
		if e.is_action_pressed("ui_cancel"):
			seed_edit.release_focus())
	row.add_child(seed_edit)

	row = HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	rows.add_child(row)
	# sound
	row.add_child(_label("Vol"))
	row.add_child(_slider(0.0, 1.0, 0.01, main.volume, func(v: float): main.volume = v))
	row.add_child(_label("Space"))
	row.add_child(_slider(0.0, 1.0, 0.01, main.space, func(v: float): main.space = v))
	row.add_child(_label("Tone"))
	row.add_child(_slider(0.0, 1.0, 0.01, main.tone, func(v: float): main.tone = v))

	# music and picture
	row = HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	rows.add_child(row)
	row.add_child(_label("Pace"))
	row.add_child(_slider(0.5, 2.0, 0.05, main.pace, func(v: float): main.pace = v))
	row.add_child(_label("Bright"))
	row.add_child(_slider(-5, 5, 1, main.register, func(v: float): main.set_register(int(v))))
	row.add_child(_label("Voices"))
	row.add_child(_slider(3, main.MAX_VOICES, 1, main.voice_count, func(v: float): main.set_voices(int(v))))
	row.add_child(_label("Scroll"))
	row.add_child(_slider(main.MIN_SCROLL, 80.0, 1.0, main.scroll_px_per_sec, func(v: float): main.scroll_px_per_sec = v))


func _button(text: String, tip: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.focus_mode = Control.FOCUS_NONE   # so Space never "clicks" a focused button
	if action.is_valid():
		b.pressed.connect(action)
	return b


func _label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


func _slider(lo: float, hi: float, step: float, value: float, on_change: Callable) -> HSlider:
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = value
	s.custom_minimum_size = Vector2(64, 0)
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	s.focus_mode = Control.FOCUS_NONE
	s.value_changed.connect(on_change)
	return s


# ---------------------------------------------------------------- look

func _make_theme() -> Theme:
	var th := Theme.new()
	th.default_font_size = 13

	var panel := StyleBoxFlat.new()
	panel.bg_color = Color(1, 1, 1, 0.92)
	panel.border_color = Color(0, 0, 0, 0.08)
	panel.set_border_width_all(1)
	panel.set_corner_radius_all(14)
	panel.content_margin_left = 12.0
	panel.content_margin_right = 12.0
	panel.content_margin_top = 8.0
	panel.content_margin_bottom = 8.0
	th.set_stylebox("panel", "PanelContainer", panel)
	th.set_constant("separation", "HBoxContainer", 10)
	th.set_constant("separation", "VBoxContainer", 6)

	var states := {"normal": 0.05, "hover": 0.10, "pressed": 0.16, "hover_pressed": 0.16, "disabled": 0.03}
	for state in states:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0, 0, states[state])
		sb.set_corner_radius_all(8)
		sb.content_margin_left = 10.0
		sb.content_margin_right = 10.0
		sb.content_margin_top = 4.0
		sb.content_margin_bottom = 4.0
		th.set_stylebox(state, "Button", sb)
	th.set_stylebox("focus", "Button", StyleBoxEmpty.new())
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		th.set_color(c, "Button", INK)
	th.set_color("font_color", "Label", SUB)

	var field := StyleBoxFlat.new()
	field.bg_color = Color(0, 0, 0, 0.05)
	field.set_corner_radius_all(8)
	field.content_margin_left = 8.0
	field.content_margin_right = 8.0
	field.content_margin_top = 4.0
	field.content_margin_bottom = 4.0
	th.set_stylebox("normal", "LineEdit", field)
	var editing := field.duplicate() as StyleBoxFlat
	editing.border_color = Color(0, 0, 0, 0.3)
	editing.set_border_width_all(1)
	th.set_stylebox("focus", "LineEdit", editing)
	th.set_color("font_color", "LineEdit", INK)
	th.set_color("font_selected_color", "LineEdit", INK)
	th.set_color("caret_color", "LineEdit", INK)
	th.set_color("selection_color", "LineEdit", Color(0, 0, 0, 0.15))

	var track := StyleBoxFlat.new()
	track.bg_color = Color(0, 0, 0, 0.12)
	track.set_corner_radius_all(2)
	track.content_margin_top = 2.0
	track.content_margin_bottom = 2.0
	th.set_stylebox("slider", "HSlider", track)
	var filled := track.duplicate() as StyleBoxFlat
	filled.bg_color = INK
	th.set_stylebox("grabber_area", "HSlider", filled)
	th.set_stylebox("grabber_area_highlight", "HSlider", filled)
	var dot := _dot_texture(7, INK)
	th.set_icon("grabber", "HSlider", dot)
	th.set_icon("grabber_highlight", "HSlider", dot)
	return th


## A small anti-aliased filled circle, used as the slider handle.
func _dot_texture(r: int, col: Color) -> ImageTexture:
	var d := r * 2
	var img := Image.create(d, d, false, Image.FORMAT_RGBA8)
	for y in d:
		for x in d:
			var dist := Vector2(x + 0.5 - r, y + 0.5 - r).length()
			img.set_pixel(x, y, Color(col, clampf(r - dist, 0.0, 1.0)))
	return ImageTexture.create_from_image(img)
