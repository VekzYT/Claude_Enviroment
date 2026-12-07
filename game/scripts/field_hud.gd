extends CanvasLayer

# Crosshair and a controls card that fades out once you start moving around.

const HINT_HOLD := 9.0
const HINT_FADE := 1.5

var hint: Label
var age := 0.0

func _ready() -> void:
	var cross := Control.new()
	cross.set_anchors_preset(Control.PRESET_FULL_RECT)
	cross.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cross.draw.connect(func() -> void:
		var c: Vector2 = cross.size * 0.5
		cross.draw_circle(c, 2.6, Color(0, 0, 0, 0.45))
		cross.draw_circle(c, 1.6, Color(1, 1, 1, 0.85))
	)
	cross.resized.connect(cross.queue_redraw)
	add_child(cross)

	hint = Label.new()
	hint.text = "WASD  move     SHIFT  sprint     SPACE  jump     CTRL  crouch\n" \
		+ "CTRL while sprinting  slide     ESC  pause"
	hint.add_theme_font_override("font", UITheme.body())
	hint.add_theme_font_size_override("font_size", 18)
	hint.add_theme_color_override("font_color", UITheme.TEXT)
	hint.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	hint.add_theme_constant_override("shadow_offset_y", 2)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	hint.anchor_left = 0.0
	hint.anchor_right = 1.0
	hint.anchor_top = 1.0
	hint.anchor_bottom = 1.0
	hint.offset_top = -110.0
	hint.offset_bottom = -36.0
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(hint)

func _process(delta: float) -> void:
	if hint == null:
		return
	age += delta
	if age > HINT_HOLD:
		hint.modulate.a = clampf(1.0 - (age - HINT_HOLD) / HINT_FADE, 0.0, 1.0)
		if hint.modulate.a <= 0.0:
			hint.queue_free()
			hint = null
