extends CanvasLayer

# The field's HUD, kept to almost nothing: a dot in the middle of the screen, a
# thin stamina line that only shows while you are short of breath, and a
# controls card that fades once you have had time to read it.
#
# It stays invisible until the title screen calls reveal().

const HINT_HOLD := 10.0
const HINT_FADE := 1.5

var player: Node
var canvas: Control
var hint: Label
var revealed := false
var age := 0.0
var bar_alpha := 0.0
var shown_stamina := 1.0

func _ready() -> void:
	player = get_parent().get_node("Player")

	canvas = Control.new()
	canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
	canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas.modulate.a = 0.0
	canvas.draw.connect(_draw_canvas)
	canvas.resized.connect(canvas.queue_redraw)
	add_child(canvas)

	hint = Label.new()
	hint.text = "WASD  move      SHIFT  sprint      SPACE  jump      CTRL / C  crouch      ESC  pause"
	hint.add_theme_font_override("font", UITheme.body())
	hint.add_theme_font_size_override("font_size", 18)
	hint.add_theme_color_override("font_color", UITheme.TEXT)
	hint.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	hint.add_theme_constant_override("shadow_offset_y", 2)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	# Along the top, clear of your hands.
	hint.anchor_left = 0.0
	hint.anchor_right = 1.0
	hint.anchor_top = 0.0
	hint.anchor_bottom = 0.0
	hint.offset_top = 34.0
	hint.offset_bottom = 70.0
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.modulate.a = 0.0
	add_child(hint)

func reveal() -> void:
	if revealed:
		return
	revealed = true
	age = 0.0
	var t: Tween = create_tween()
	t.set_parallel(true)
	t.tween_property(canvas, "modulate:a", 1.0, 1.2).set_delay(0.8)
	t.tween_property(hint, "modulate:a", 1.0, 1.0).set_delay(1.6)

func _process(delta: float) -> void:
	if not revealed:
		return
	if hint != null:
		age += delta
		if age > HINT_HOLD + 2.6:
			hint.modulate.a = clampf(1.0 - (age - HINT_HOLD - 2.6) / HINT_FADE, 0.0, 1.0)
			if hint.modulate.a <= 0.0:
				hint.queue_free()
				hint = null

	var stamina: float = float(player.get("stamina")) / 100.0
	shown_stamina = lerpf(shown_stamina, stamina, 1.0 - exp(-12.0 * delta))
	var wanted: float = 1.0 if stamina < 0.995 else 0.0
	bar_alpha = move_toward(bar_alpha, wanted, delta * (4.0 if wanted > 0.0 else 1.2))
	canvas.queue_redraw()

func _draw_canvas() -> void:
	var size: Vector2 = canvas.size
	var k: float = size.y / 720.0
	var centre: Vector2 = size * 0.5
	canvas.draw_circle(centre, 2.4 * k, Color(0, 0, 0, 0.35))
	canvas.draw_circle(centre, 1.4 * k, Color(1, 1, 1, 0.75))

	if bar_alpha <= 0.01:
		return
	var width: float = 190.0 * k
	var height: float = 3.0 * k
	var origin := Vector2(centre.x - width * 0.5, size.y - 38.0 * k)
	var colour: Color = UITheme.STAMINA
	if bool(player.get("winded")):
		# Spent: the line goes amber until there is enough breath to run again.
		colour = UITheme.WARN
	canvas.draw_rect(Rect2(origin - Vector2(1, 1) * k, Vector2(width + 2.0 * k, height + 2.0 * k)),
		Color(0, 0, 0, 0.45 * bar_alpha))
	canvas.draw_rect(Rect2(origin, Vector2(width * clampf(shown_stamina, 0.0, 1.0), height)),
		Color(colour.r, colour.g, colour.b, 0.9 * bar_alpha))
