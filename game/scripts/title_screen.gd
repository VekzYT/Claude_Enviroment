extends CanvasLayer

# The title screen, and the hand-over from it into the game.
#
# There is no separate menu scene. The game boots straight into the meadow and
# this layer puts a film over it: a second camera running slow shots of the
# field -- low through the grass, a crane up over the hills, an arc round the
# oak, a walk along the path -- behind letterbox bars, a vignette and a little
# grain, with the title and three buttons set off to one side.
#
# Pressing PLAY dips to black, and you come to lying in the grass. The eyelids
# open on a blurred sky, you sit up, get to your feet, the bars slide away and
# the controls are yours. Any key during the wake-up cuts it short.
#
# Run with `-- --skip-title` to start on your feet, for testing.

const FILM_ASPECT := 2.39
const VIRTUAL_HEIGHT := 720.0
const DIP_IN := 1.5
const DIP_OUT := 1.2

var field: Node
var player: Node
var body: Node
var hud: Node
var pause: Node

var state := "menu"               # menu -> leaving -> waking -> playing
var menu_camera: Camera3D
var lens: CameraAttributesPractical
var shots: Array = []
var shot_index := 0
var shot_time := 0.0
var first_shot := true

var ui: Control
var lids: ColorRect
var grain: ColorRect
var vignette: TextureRect
var fade: ColorRect
var scrim: TextureRect
var bar_top: ColorRect
var bar_bottom: ColorRect
var bars := 1.0                   # 1 letterboxed .. 0 full frame
var menu: Control
var title: Label
var title_font: FontVariation
var buttons: Array[Button] = []
var markers: Array[ColorRect] = []
var caption: Control
var build_label: Label
var settings_panel: Control
var lid_tween: Tween
var focus_tween: Tween
var caption_tween: Tween
var quiet_focus := false

func _ready() -> void:
	var scene: Node = get_parent()
	field = scene.get_node("Field")
	player = scene.get_node("Player")
	body = scene.get_node("Player/Rig/Body")
	hud = scene.get_node("HUD")
	pause = scene.get_node("PauseMenu")

	_build_ui()
	get_viewport().size_changed.connect(_layout)
	_layout()

	if OS.get_cmdline_user_args().has("--skip-title"):
		skip_to_play()
		return

	_build_camera()
	_build_shots()
	_start_shot(0)
	menu_camera.make_current()

	Sound.set_in_menu(true)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	# The pause menu would otherwise answer ESC from behind the title. This
	# node comes after it in the scene, so its own _ready has already run.
	pause.process_mode = Node.PROCESS_MODE_DISABLED
	hud.visible = false
	_title_in()

# Straight to gameplay: no film, no wake-up. Used by tests and --skip-title.
func skip_to_play() -> void:
	state = "playing"
	if menu_camera != null:
		menu_camera.queue_free()
		menu_camera = null
	(player.get_node("Rig/Head/Camera3D") as Camera3D).make_current()
	player.call("snap_camera")
	player.call("set_controls_enabled", true)
	body.call("set_shown", true)
	Sound.set_in_menu(false)
	hud.visible = true
	hud.call("reveal")
	pause.process_mode = Node.PROCESS_MODE_ALWAYS
	bars = 0.0
	menu.visible = false
	scrim.visible = false
	lids.visible = false
	grain.visible = false
	fade.visible = false
	caption.visible = false
	vignette.modulate.a = 0.4
	_layout()

# ---------------------------------------------------------------- the film

func _build_camera() -> void:
	menu_camera = Camera3D.new()
	menu_camera.name = "MenuCamera"
	menu_camera.near = 0.08
	menu_camera.far = 7000.0
	lens = CameraAttributesPractical.new()
	lens.dof_blur_amount = 0.09
	menu_camera.attributes = lens
	add_child(menu_camera)

func _shot(from: Vector3, to: Vector3, look_from: Vector3, look_to: Vector3, fov_from: float,
		fov_to: float, seconds: float, near_focus: float, far_focus: float) -> Dictionary:
	return {
		"from": from, "to": to, "look_from": look_from, "look_to": look_to,
		"fov_from": fov_from, "fov_to": fov_to, "seconds": seconds,
		"near_focus": near_focus, "far_focus": far_focus,
	}

func _ground(x: float, z: float, lift: float) -> Vector3:
	return field.call("ground_point", Vector2(x, z), lift)

func _build_shots() -> void:
	var oak: Vector2 = field.get("OAK_POS")
	var crown: Vector3 = _ground(oak.x, oak.y, 9.5)

	# 1. Down in the grass, creeping toward the oak on its hill. Long lens, the
	#    blades nearest the glass out of focus.
	shots.append(_shot(
		_ground(7.0, -50.0, 0.34), _ground(10.5, -56.5, 0.46),
		crown + Vector3(0, -2.5, 0), crown + Vector3(0, -1.0, 0),
		40.0, 37.0, 17.0, 7.0, 0.0))

	# 2. A crane shot: up out of the meadow until the hills and the treeline
	#    open out, looking into the low sun.
	shots.append(_shot(
		_ground(-44.0, 14.0, 1.1), _ground(-38.0, 8.0, 11.5),
		_ground(4.0, -60.0, 5.0), _ground(14.0, -84.0, 1.0),
		54.0, 50.0, 18.0, 0.0, 0.0))

	# 3. A slow arc round the oak, the sun breaking through the crown.
	var a0 := 0.95
	var a1 := 1.38
	var r := 27.0
	shots.append(_shot(
		_ground(oak.x + sin(a0) * r, oak.y + cos(a0) * r, 1.9),
		_ground(oak.x + sin(a1) * r, oak.y + cos(a1) * r, 2.5),
		crown + Vector3(0, -3.0, 0), crown + Vector3(0, -2.0, 0),
		44.0, 41.0, 18.0, 0.0, 70.0))

	# 4. Along the path at walking height, toward the hill.
	shots.append(_shot(
		_ground(5.4, -17.0, 1.25), _ground(2.6, -29.0, 1.35),
		_ground(-2.0, -52.0, 1.4), _ground(4.0, -70.0, 2.4),
		48.0, 45.0, 17.0, 0.0, 90.0))

	# 5. Low across the flowers with the forest edge standing behind them.
	shots.append(_shot(
		_ground(-58.0, -30.0, 0.55), _ground(-51.0, -33.5, 0.62),
		_ground(-78.0, -58.0, 7.0), _ground(-70.0, -62.0, 7.0),
		36.0, 34.0, 16.0, 5.0, 0.0))

func _start_shot(index: int) -> void:
	shot_index = index % shots.size()
	shot_time = 0.0
	var shot: Dictionary = shots[shot_index]
	var near_focus: float = shot["near_focus"]
	var far_focus: float = shot["far_focus"]
	lens.dof_blur_near_enabled = near_focus > 0.0
	lens.dof_blur_near_distance = maxf(near_focus, 0.5)
	lens.dof_blur_near_transition = maxf(near_focus * 0.8, 0.5)
	lens.dof_blur_far_enabled = far_focus > 0.0
	lens.dof_blur_far_distance = maxf(far_focus, 1.0)
	lens.dof_blur_far_transition = maxf(far_focus * 0.9, 1.0)
	_pose_camera()

func _pose_camera() -> void:
	var shot: Dictionary = shots[shot_index]
	var t: float = clampf(shot_time / float(shot["seconds"]), 0.0, 1.0)
	var at: Vector3 = (shot["from"] as Vector3).lerp(shot["to"], t)
	var target: Vector3 = (shot["look_from"] as Vector3).lerp(shot["look_to"], t)
	menu_camera.look_at_from_position(at, target)
	menu_camera.fov = lerpf(shot["fov_from"], shot["fov_to"], t)

func _process(delta: float) -> void:
	if menu_camera == null or state == "waking" or state == "playing":
		return
	shot_time += delta
	var seconds: float = shots[shot_index]["seconds"]
	if shot_time >= seconds:
		first_shot = false
		_start_shot(shot_index + 1)
		seconds = shots[shot_index]["seconds"]
	_pose_camera()
	if state == "menu":
		# Each shot comes up out of black and goes back into it.
		var rise: float = clampf(shot_time / (3.0 if first_shot else DIP_IN), 0.0, 1.0)
		var fall: float = clampf((seconds - shot_time) / DIP_OUT, 0.0, 1.0)
		var light: float = minf(rise, fall)
		fade.color.a = 1.0 - light * light * (3.0 - 2.0 * light)

# ------------------------------------------------------------------ layout

func _full(node: Control) -> void:
	node.set_anchors_preset(Control.PRESET_FULL_RECT)
	node.mouse_filter = Control.MOUSE_FILTER_IGNORE

func _label(text: String, font: Font, size: int, colour: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", font)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", colour)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l

func _tracked(base: Font, spacing: int, weight: int = 0) -> FontVariation:
	var fv := FontVariation.new()
	fv.base_font = base
	fv.spacing_glyph = spacing
	if weight > 0:
		var ts: TextServer = TextServerManager.get_primary_interface()
		fv.variation_opentype = {ts.name_to_tag("wght"): weight}
	return fv

func _build_ui() -> void:
	# Everything is laid out on a 720-unit-tall canvas and scaled to the window,
	# so the title is the same size on screen at 720p and at 4K.
	ui = Control.new()
	ui.name = "UI"
	ui.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.theme = UITheme.menu_theme()
	add_child(ui)

	lids = ColorRect.new()
	_full(lids)
	var lid_mat := ShaderMaterial.new()
	lid_mat.shader = load("res://shaders/eyelids.gdshader")
	lids.material = lid_mat
	lids.visible = false
	ui.add_child(lids)

	vignette = TextureRect.new()
	_full(vignette)
	vignette.texture = UITheme.vignette_texture(Color(0, 0, 0, 0.78), 0.34, 1.05, 1.7)
	vignette.stretch_mode = TextureRect.STRETCH_SCALE
	vignette.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ui.add_child(vignette)

	grain = ColorRect.new()
	_full(grain)
	var grain_mat := ShaderMaterial.new()
	grain_mat.shader = load("res://shaders/film_grain.gdshader")
	grain_mat.set_shader_parameter("strength", 0.024)
	grain.material = grain_mat
	ui.add_child(grain)

	fade = ColorRect.new()
	_full(fade)
	fade.color = Color(0, 0, 0, 1)
	ui.add_child(fade)

	# A shadow down the left of the frame, so the title reads over a bright sky
	# without needing a panel behind it.
	scrim = TextureRect.new()
	var ramp := Gradient.new()
	ramp.set_color(0, Color(0, 0, 0, 0.50))
	ramp.set_color(1, Color(0, 0, 0, 0.0))
	ramp.interpolation_mode = Gradient.GRADIENT_INTERPOLATE_CUBIC
	var ramp_tex := GradientTexture2D.new()
	ramp_tex.gradient = ramp
	ramp_tex.width = 256
	ramp_tex.height = 4
	scrim.texture = ramp_tex
	scrim.stretch_mode = TextureRect.STRETCH_SCALE
	scrim.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	scrim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(scrim)

	bar_top = ColorRect.new()
	bar_top.color = Color.BLACK
	bar_top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(bar_top)
	bar_bottom = ColorRect.new()
	bar_bottom.color = Color.BLACK
	bar_bottom.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(bar_bottom)

	_build_menu()
	_build_caption()

	build_label = _label("BUILD %s" % _version(), _tracked(UITheme.body_light(), 3), 13, UITheme.TEXT_FAINT)
	build_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	ui.add_child(build_label)

	settings_panel = (load("res://scenes/settings_panel.tscn") as PackedScene).instantiate() as Control
	settings_panel.visible = false
	ui.add_child(settings_panel)
	settings_panel.connect("back_pressed", _on_settings_back)

func _build_menu() -> void:
	menu = Control.new()
	menu.name = "Menu"
	menu.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(menu)

	title_font = _tracked(UITheme.display(), 30, 300)
	title = _label("SYFON", title_font, 112, Color(0.95, 0.93, 0.86))
	title.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.22))
	title.add_theme_constant_override("shadow_offset_x", 0)
	title.add_theme_constant_override("shadow_offset_y", 2)
	title.add_theme_constant_override("shadow_outline_size", 8)
	title.position = Vector2(0, 0)
	menu.add_child(title)

	var rule := ColorRect.new()
	rule.name = "Rule"
	rule.color = UITheme.ACCENT
	rule.position = Vector2(6, 160)
	rule.size = Vector2(46, 2)
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	menu.add_child(rule)

	var subtitle: Label = _label("QUARRY", _tracked(UITheme.body_bold(), 11), 20, Color(0.96, 0.76, 0.36))
	subtitle.name = "Subtitle"
	subtitle.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.5))
	subtitle.add_theme_constant_override("shadow_outline_size", 6)
	subtitle.position = Vector2(66, 148)
	menu.add_child(subtitle)

	var tagline: Label = _label("Ten days to stock the cabin. Then they come.",
		_tracked(UITheme.body_light(), 1), 19, Color(0.86, 0.86, 0.80, 0.82))
	tagline.name = "Tagline"
	tagline.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.5))
	tagline.add_theme_constant_override("shadow_outline_size", 6)
	tagline.position = Vector2(6, 184)
	menu.add_child(tagline)

	var names := ["PLAY", "SETTINGS", "QUIT"]
	var actions: Array[Callable] = [_on_play_pressed, _on_settings_pressed, _on_quit_pressed]
	var button_font: FontVariation = _tracked(UITheme.display(), 7, 400)
	var empty := StyleBoxEmpty.new()
	for i in names.size():
		var marker := ColorRect.new()
		marker.color = UITheme.ACCENT
		marker.position = Vector2(6, 268 + i * 46 + 19)
		marker.size = Vector2(0, 2)
		marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
		menu.add_child(marker)
		markers.append(marker)

		var b := Button.new()
		b.text = names[i]
		b.flat = true
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.focus_mode = Control.FOCUS_ALL
		b.add_theme_font_override("font", button_font)
		b.add_theme_font_size_override("font_size", 25)
		for style in ["normal", "hover", "pressed", "focus", "disabled"]:
			b.add_theme_stylebox_override(style, empty)
		b.add_theme_color_override("font_color", Color(0.90, 0.90, 0.84, 0.70))
		b.add_theme_color_override("font_hover_color", Color(1.0, 0.97, 0.88, 1.0))
		b.add_theme_color_override("font_focus_color", Color(1.0, 0.97, 0.88, 1.0))
		b.add_theme_color_override("font_pressed_color", UITheme.ACCENT)
		b.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.35))
		b.add_theme_constant_override("outline_size", 5)
		b.position = Vector2(6, 268 + i * 46)
		b.size = Vector2(240, 40)
		b.pressed.connect(actions[i])
		# Hovering moves the keyboard focus too, so only one entry is ever lit.
		b.mouse_entered.connect(b.grab_focus)
		b.focus_entered.connect(_highlight.bind(i, true))
		b.focus_exited.connect(_highlight.bind(i, false))
		menu.add_child(b)
		buttons.append(b)
	for i in buttons.size():
		buttons[i].focus_neighbor_top = buttons[(i + buttons.size() - 1) % buttons.size()].get_path()
		buttons[i].focus_neighbor_bottom = buttons[(i + 1) % buttons.size()].get_path()

func _build_caption() -> void:
	caption = Control.new()
	caption.name = "Caption"
	caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	caption.modulate.a = 0.0
	ui.add_child(caption)
	var day: Label = _label("DAY ONE", _tracked(UITheme.display(), 12, 300), 34, Color(0.95, 0.93, 0.86))
	day.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.5))
	day.add_theme_constant_override("shadow_outline_size", 10)
	caption.add_child(day)
	var place: Label = _label("THE MEADOW  ·  LATE AFTERNOON", _tracked(UITheme.body_bold(), 6), 16, UITheme.ACCENT)
	place.position = Vector2(2, 50)
	caption.add_child(place)

func _version() -> String:
	var file := FileAccess.open("res://VERSION", FileAccess.READ)
	if file == null:
		return "?"
	return file.get_as_text().strip_edges()

func _layout() -> void:
	var window: Vector2 = get_viewport().get_visible_rect().size
	var k: float = window.y / VIRTUAL_HEIGHT
	var width: float = window.x / k
	ui.scale = Vector2(k, k)
	ui.position = Vector2.ZERO
	ui.size = Vector2(width, VIRTUAL_HEIGHT)

	# Bars only as deep as it takes to reach 2.39:1; on an ultrawide, none.
	var bar: float = maxf((VIRTUAL_HEIGHT - width / FILM_ASPECT) * 0.5, 0.0) * bars
	bar_top.position = Vector2(0, -2)
	bar_top.size = Vector2(width, bar + 2.0)
	bar_bottom.position = Vector2(0, VIRTUAL_HEIGHT - bar)
	bar_bottom.size = Vector2(width, bar + 2.0)

	scrim.position = Vector2.ZERO
	scrim.size = Vector2(width * 0.55, VIRTUAL_HEIGHT)
	menu.position = Vector2(width * 0.075, VIRTUAL_HEIGHT * 0.5 - 215.0)
	caption.position = Vector2(width * 0.075, VIRTUAL_HEIGHT - bar - 118.0)
	build_label.position = Vector2(width - 260.0 - width * 0.03, VIRTUAL_HEIGHT - 34.0)
	build_label.size = Vector2(260, 20)

func _set_bars(value: float) -> void:
	bars = value
	_layout()

# -------------------------------------------------------------------- menu

func _title_in() -> void:
	# The title arrives the way a film's does: letters drifting together as it
	# comes up, then the rest following a beat later.
	title.modulate.a = 0.0
	var rest: Array[CanvasItem] = []
	for child in menu.get_children():
		if child != title:
			(child as CanvasItem).modulate.a = 0.0
			rest.append(child)
	var t: Tween = create_tween()
	t.set_parallel(true)
	t.tween_property(title, "modulate:a", 1.0, 2.6).set_delay(1.0)
	t.tween_method(_set_title_spacing, 78.0, 30.0, 4.6).set_delay(1.0) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	var delay := 3.0
	for item in rest:
		t.tween_property(item, "modulate:a", 1.0, 0.9).set_delay(delay)
		delay += 0.12
	# Keyboard focus lands on PLAY as the buttons appear, without the hover tick.
	get_tree().create_timer(3.1).timeout.connect(func() -> void:
		if state == "menu" and not settings_panel.visible and get_viewport().gui_get_focus_owner() == null:
			quiet_focus = true
			buttons[0].grab_focus()
			quiet_focus = false)

func _set_title_spacing(value: float) -> void:
	title_font.spacing_glyph = int(round(value))

func _highlight(index: int, on: bool) -> void:
	var t: Tween = create_tween()
	t.tween_property(markers[index], "size:x", 26.0 if on else 0.0, 0.16) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	var b: Button = buttons[index]
	var t2: Tween = create_tween()
	t2.tween_property(b, "position:x", 44.0 if on else 6.0, 0.16) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	if on and state == "menu" and not quiet_focus:
		Sound.play_ui("ui_hover", -10.0)

func _on_settings_pressed() -> void:
	if state != "menu":
		return
	Sound.play_ui("ui_click", -5.0)
	menu.visible = false
	settings_panel.visible = true

func _on_settings_back() -> void:
	settings_panel.visible = false
	menu.visible = true
	buttons[1].grab_focus()

func _on_quit_pressed() -> void:
	if state != "menu":
		return
	get_tree().quit()

func _unhandled_input(event: InputEvent) -> void:
	if state == "menu" and settings_panel.visible and event is InputEventKey \
			and event.pressed and event.keycode == KEY_ESCAPE:
		_on_settings_back()
		get_viewport().set_input_as_handled()

# --------------------------------------------------------- into the game

func _on_play_pressed() -> void:
	if state != "menu":
		return
	state = "leaving"
	Sound.play_ui("ui_click", -5.0)
	GameState.reset()
	for b in buttons:
		b.disabled = true
		b.release_focus()
	var t: Tween = create_tween()
	t.set_parallel(true)
	t.tween_property(menu, "modulate:a", 0.0, 0.7)
	t.tween_property(scrim, "modulate:a", 0.0, 0.7)
	t.tween_property(build_label, "modulate:a", 0.0, 0.7)
	t.tween_property(fade, "color:a", 1.0, 1.3).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.chain().tween_interval(0.5)
	t.chain().tween_callback(_enter_world)

func _enter_world() -> void:
	state = "waking"
	menu.visible = false
	scrim.visible = false
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	Sound.set_in_menu(false)

	(player.get_node("Rig/Head/Camera3D") as Camera3D).make_current()
	menu_camera.queue_free()
	menu_camera = null
	player.call("lie_down")
	player.call("snap_camera")
	player.connect("woke_up", _on_woke_up, CONNECT_ONE_SHOT)

	# From here the eyelids are what hides the picture.
	lids.visible = true
	var mat: ShaderMaterial = lids.material
	mat.set_shader_parameter("open", 0.0)
	mat.set_shader_parameter("blur", 4.5)
	fade.color.a = 0.0

	var t: Tween = create_tween()
	lid_tween = t
	t.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	# Two heavy blinks, then they stay open.
	t.tween_interval(0.5)
	t.tween_method(_set_lids, 0.0, 0.20, 0.55)
	t.tween_method(_set_lids, 0.20, 0.03, 0.30)
	t.tween_interval(0.25)
	t.tween_callback(func() -> void: player.call("wake_up"))
	t.tween_method(_set_lids, 0.03, 0.42, 0.60)
	t.tween_method(_set_lids, 0.42, 0.10, 0.22)
	t.tween_method(_set_lids, 0.10, 1.0, 1.3)
	focus_tween = create_tween()
	focus_tween.tween_interval(1.4)
	focus_tween.tween_method(_set_blur, 4.5, 0.0, 3.2).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)

	var words: Tween = create_tween()
	caption_tween = words
	words.tween_interval(3.4)
	words.tween_property(caption, "modulate:a", 1.0, 1.2)
	words.tween_interval(2.6)
	words.tween_property(caption, "modulate:a", 0.0, 1.4)

func _set_lids(value: float) -> void:
	(lids.material as ShaderMaterial).set_shader_parameter("open", value)

func _set_blur(value: float) -> void:
	(lids.material as ShaderMaterial).set_shader_parameter("blur", value)

func _on_woke_up() -> void:
	state = "playing"
	for running in [lid_tween, focus_tween]:
		if running != null:
			(running as Tween).kill()
	# If the wake-up was cut short the caption may not have had its turn yet.
	if caption_tween != null and caption_tween.is_running() and caption.modulate.a < 0.99:
		caption_tween.kill()
		create_tween().tween_property(caption, "modulate:a", 0.0, 0.5)
	body.call("set_shown", true)
	hud.visible = true
	hud.call("reveal")
	pause.process_mode = Node.PROCESS_MODE_ALWAYS

	var t: Tween = create_tween()
	t.set_parallel(true)
	t.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	var open_now: float = (lids.material as ShaderMaterial).get_shader_parameter("open")
	var blur_now: float = (lids.material as ShaderMaterial).get_shader_parameter("blur")
	t.tween_method(_set_lids, open_now, 1.0, 0.35)
	t.tween_method(_set_blur, blur_now, 0.0, 0.35)
	t.tween_method(_set_bars, bars, 0.0, 1.5).set_delay(0.2)
	t.tween_property(grain, "modulate:a", 0.0, 1.5)
	t.tween_property(vignette, "modulate:a", 0.4, 1.5)
	t.chain().tween_callback(func() -> void:
		lids.visible = false
		grain.visible = false
		fade.visible = false)
