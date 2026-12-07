shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;

// A drifting cloud deck on one huge plane high above the field. Unshaded, so it
// costs almost nothing and leaves the sky's reflection map alone. Each cloud is
// brighter on the side facing the sun, worked out by comparing the cloud
// density here with the density a little way toward the sun.

uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;
uniform vec3 lit_color : source_color = vec3(1.0, 0.90, 0.76);
uniform vec3 shade_color : source_color = vec3(0.60, 0.58, 0.70);
uniform vec2 sun_xz = vec2(-0.3, -0.9);
uniform float coverage : hint_range(0.0, 1.0) = 0.50;
uniform float softness : hint_range(0.01, 0.5) = 0.20;
uniform vec2 drift = vec2(0.0045, 0.0018);
uniform float scale = 0.00017;
uniform float fade_near = 2200.0;
uniform float fade_far = 5200.0;

varying vec3 w_pos;

float density(vec2 uv) {
	float n = texture(noise_tex, uv + TIME * drift).r * 0.62;
	n += texture(noise_tex, uv * 2.9 - TIME * drift * 1.7).r * 0.28;
	n += texture(noise_tex, uv * 7.3 + TIME * drift * 2.6).r * 0.10;
	return n;
}

void vertex() {
	w_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 uv = w_pos.xz * scale;
	float d = density(uv);
	float body = smoothstep(coverage, coverage + softness, d);

	float sunward = density(uv + normalize(sun_xz) * 0.018);
	float light = clamp(0.55 + (d - sunward) * 5.0, 0.0, 1.0);
	// Thin edges let the light through.
	light = mix(1.0, light, smoothstep(0.0, 0.7, body));

	float dist = length(w_pos.xz - CAMERA_POSITION_WORLD.xz);
	float fade = 1.0 - smoothstep(fade_near, fade_far, dist);

	ALBEDO = mix(shade_color, lit_color, light);
	ALPHA = body * fade * 0.94;
}
