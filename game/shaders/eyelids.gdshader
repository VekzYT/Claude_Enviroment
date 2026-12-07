shader_type canvas_item;

// Waking up: the picture seen through opening eyelids, out of focus at first.
// Draws the whole screen itself -- the blurred scene inside the opening, black
// outside it -- so it has to sit underneath everything else on its layer.

uniform sampler2D screen : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform float open : hint_range(0.0, 1.0) = 0.0;
uniform float blur : hint_range(0.0, 6.0) = 0.0;
uniform float softness : hint_range(0.01, 0.6) = 0.22;

void fragment() {
	vec3 scene = textureLod(screen, SCREEN_UV, blur).rgb;
	// An almond: widest open in the middle of the screen, pinched at the sides.
	float x = (SCREEN_UV.x - 0.5) * 2.0;
	float gap = open * 2.0 * (1.0 - 0.45 * x * x);
	float d = abs(SCREEN_UV.y - 0.5) * 2.0;
	float lid = smoothstep(gap, gap + softness, d);
	lid = max(lid, 1.0 - smoothstep(0.0, 0.03, open));
	COLOR = vec4(mix(scene, vec3(0.0), lid), 1.0);
}
