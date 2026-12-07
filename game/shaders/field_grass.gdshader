shader_type spatial;
render_mode cull_disabled, world_vertex_coords, diffuse_burley, specular_schlick_ggx;

// Meadow grass for the open field's streamed MultiMesh chunks.
//
//   UV.x            a random number per blade, for shade variation
//   UV.y            0 at the root, 1 at the tip
//   COLOR.rgb       the ground tint under this tuft (sRGB), from the MultiMesh
//   COLOR.a         how sun-bleached this tuft is
//
// Wind arrives as gust fronts read from a scrolling noise texture, so you can
// watch a gust cross the field. Tufts shrink into the ground at the edge of
// their draw distance instead of popping, and lean away from the player.

uniform sampler2D wind_tex : repeat_enable, filter_linear;
uniform vec2 wind_dir = vec2(0.82, 0.57);
uniform float wind_speed = 3.4;
// How far a blade tip leans in the hardest gust, as a fraction of its height.
uniform float wind_strength = 0.55;
uniform float fade_start = 60.0;
uniform float fade_end = 80.0;
// The coarse far set grows in over this range, so the chunky tufts that carry
// the distance never stand right in front of the camera. Zero turns it off.
uniform float grow_start = 0.0;
uniform float grow_end = 0.0;
uniform vec3 player_pos = vec3(0.0, -1000.0, 0.0);
uniform vec3 green_tip : source_color = vec3(0.46, 0.56, 0.19);
uniform vec3 dry_tip : source_color = vec3(0.78, 0.68, 0.34);

varying float along;
varying float blade_rand;
varying vec3 ground_tint;
varying float dryness;

void vertex() {
	along = UV.y;
	blade_rand = UV.x;
	ground_tint = pow(COLOR.rgb, vec3(2.2));
	dryness = COLOR.a;

	vec3 root = MODEL_MATRIX[3].xyz;

	// Shrink into the ground toward the edge of the draw distance.
	float dist = distance(root, CAMERA_POSITION_WORLD);
	float keep = 1.0 - smoothstep(fade_start, fade_end, dist);
	if (grow_end > 0.0) {
		keep *= smoothstep(grow_start, grow_end, dist);
	}
	VERTEX = root + (VERTEX - root) * keep;

	// Everything below moves a blade in proportion to its own height, so short
	// grass shivers and tall grass sways instead of both being flattened.
	float h = max(VERTEX.y - root.y, 0.0) * UV.y;

	// Gust fronts travelling downwind, with a quick shiver on top.
	vec2 wuv = (root.xz - wind_dir * TIME * wind_speed) * 0.016;
	float gust = textureLod(wind_tex, wuv, 0.0).r;
	float shiver = sin(TIME * 4.7 + root.x * 1.9 + root.z * 2.6 + UV.x * 6.0);
	float lean = (0.10 + gust * 0.9 + shiver * 0.09 * (0.4 + gust)) * wind_strength;
	VERTEX.xz += wind_dir * lean * h;
	VERTEX.y -= lean * lean * 0.4 * h;

	// Lean away from whoever is wading through.
	vec2 away = root.xz - player_pos.xz;
	float pd = length(away);
	float push = (1.0 - smoothstep(0.25, 1.0, pd)) * step(abs(root.y - player_pos.y), 1.6);
	VERTEX.xz += (away / max(pd, 0.05)) * push * 0.9 * h;
	VERTEX.y -= push * 0.45 * h;

	// Lit as if the whole tuft faced the sky, so blades shade like the ground
	// they grow from and their back faces never go black.
	NORMAL = vec3(0.0, 1.0, 0.0);
}

void fragment() {
	vec3 root_col = ground_tint * 0.42;
	vec3 tip_col = mix(ground_tint * 1.85, mix(green_tip, dry_tip, dryness), 0.4);
	vec3 c = mix(root_col, tip_col, smoothstep(0.0, 0.9, along));
	c *= 0.82 + 0.36 * blade_rand;
	ALBEDO = c;
	ROUGHNESS = 0.78;
	SPECULAR = 0.18;
	METALLIC = 0.0;
	// Thin blades glow when the sun is behind them.
	BACKLIGHT = vec3(0.30, 0.34, 0.10) * along;
}
