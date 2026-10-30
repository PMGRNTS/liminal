extends CanvasLayer
## Minimal control bar for liminal.gd: play/pause, new piece, volume, pace.
## The bar fades out after a few idle seconds and comes back on mouse or touch.
## Keys: Space = play/pause · N = new piece · H = hide/show bar · F = fullscreen

@export var idle_hide_seconds := 3.0

const INK := Color("111111")
const SUB := Color("8c8c8c")

@onready var main = get_parent()

var bar: PanelContainer
var play_btn: Button
var idle := 0.0
var hidden_by_user := false


func _ready() -> void:
	_build()
	main.paused_changed.connect(_on_paused_changed)


func _process(delta: float) -> void:
	idle += delta
	var over := bar.get_global_rect().has_point(bar.get_global_mouse_position())
	var want := not hidden_by_user and (idle < idle_hide_seconds or over)
	bar.modulate.a = move_toward(bar.modulate.a, 1.0 if want else 0.0, delta * 4.0)
	bar.visible = bar.modulate.a > 0.0


func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion or event is InputEventMouseButton or event is InputEventScreenTouch:
		idle = 0.0


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	match key.keycode:
		KEY_SPACE:
			main.toggle_pause()
		KEY_N:
			main.new_piece()
		KEY_H:
			hidden_by_user = not hidden_by_user
		KEY_F:
			var full := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
			DisplayServer.window_set_mode(
				DisplayServer.WINDOW_MODE_WINDOWED if full else DisplayServer.WINDOW_MODE_FULLSCREEN)
		_:
			return
	idle = 0.0   # briefly show the bar so the change is visible
	get_viewport().set_input_as_handled()


func _on_paused_changed(is_paused: bool) -> void:
	play_btn.text = "Play" if is_paused else "Pause"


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
	strip.offset_top = -64.0
	strip.offset_bottom = -12.0
	strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(strip)

	bar = PanelContainer.new()
	strip.add_child(bar)

	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	bar.add_child(row)

	play_btn = _button("Pause", "Space", func(): main.toggle_pause())
	play_btn.custom_minimum_size.x = 64
	row.add_child(play_btn)
	row.add_child(_button("New", "N: new piece with a new seed", func(): main.new_piece()))
	row.add_child(_label("Vol"))
	row.add_child(_slider(0.0, 1.0, 0.01, main.volume, func(v: float): main.volume = v))
	row.add_child(_label("Pace"))
	row.add_child(_slider(0.5, 2.0, 0.05, main.pace, func(v: float): main.pace = v))


func _button(text: String, tip: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.focus_mode = Control.FOCUS_NONE   # so Space never "clicks" a focused button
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
	s.custom_minimum_size = Vector2(84, 0)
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

	var states := {"normal": 0.05, "hover": 0.10, "pressed": 0.16, "disabled": 0.03}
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
