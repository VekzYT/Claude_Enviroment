shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Wildflowers for the open field. Same idea as flower.gdshader -- stem below
// the petal line, per-instance colour above it -- plus the shrink-with-distance
// the streamed chunks need so a patch never pops in or out.

uniform vec4 stem_color : source_color = vec4(0.13, 0.24, 0.09, 1.0);
uniform float total_height = 0.30;
uniform float bloom_start = 0.72;
uniform float wind_strength = 0.07;
uniform float wind_speed = 1.9;
uniform float fade_start = 42.0;
uniform float fade_end = 56.0;

varying float h_frac;

void vertex() {
	vec3 root = MODEL_MATRIX[3].xyz;
	h_frac = clamp(VERTEX.y / total_height, 0.0, 1.0);

	float keep = 1.0 - smoothstep(fade_start, fade_end, distance(root, CAMERA_POSITION_WORLD));
	VERTEX *= keep;

	float phase = root.x * 0.31 + root.z * 0.23;
	float sway = sin(TIME * wind_speed + phase) + 0.4 * sin(TIME * wind_speed * 1.8 + phase * 1.4);
	VERTEX.x += sway * wind_strength * h_frac * h_frac;
	VERTEX.z += sway * wind_strength * 0.5 * h_frac * h_frac;
}

void fragment() {
	float petal = step(bloom_start, h_frac);
	ALBEDO = mix(stem_color.rgb, pow(COLOR.rgb, vec3(2.2)), petal);
	ROUGHNESS = 0.85;
	METALLIC = 0.0;
	BACKLIGHT = vec3(0.25) * petal;
}
