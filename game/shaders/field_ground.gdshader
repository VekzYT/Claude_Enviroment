shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// Meadow ground for the open field.
//
// The mesh's vertex colour describes each square metre: RGB is the grass tint
// there (lush in the dips, dry on the crowns) and A is how much grass covers
// it, so the footpath rides in the mesh and follows the hills. The grass blades
// are tinted from the same grid, which is what lets them melt into the ground
// instead of sitting on it as a separate layer.
//
// UVs come from world position, so texels stay square on slopes.

uniform sampler2D grass_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D grass_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D grass_rough : filter_linear_mipmap, repeat_enable, hint_default_white;
uniform sampler2D path_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D path_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D path_rough : filter_linear_mipmap, repeat_enable, hint_default_white;

uniform float grass_tile = 4.5;
uniform float path_tile = 3.2;
uniform float macro_tile = 70.0;
// Average brightness of the grass photo, so laying a tint over it neither
// lightens nor darkens the result.
uniform float grass_mean = 0.244;
uniform vec4 path_tint : source_color = vec4(0.80, 0.74, 0.64, 1.0);
uniform float normal_strength : hint_range(0.0, 3.0) = 0.7;

varying vec3 w_pos;
varying vec3 w_nrm;
varying vec3 tint;
varying float cover;

void vertex() {
	w_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	w_nrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	// Tints are authored as sRGB colours in the script.
	tint = pow(COLOR.rgb, vec3(2.2));
	cover = COLOR.a;
}

void fragment() {
	vec2 uv_g = w_pos.xz / grass_tile;
	vec2 uv_p = w_pos.xz / path_tile;

	// The photo supplies detail, not colour: its brightness modulates the tint.
	vec3 g_tex = texture(grass_albedo, uv_g).rgb;
	float lum = dot(g_tex, vec3(0.2126, 0.7152, 0.0722));
	vec3 g_col = tint * mix(1.0, lum / grass_mean, 0.55);
	// A much larger read of the same photo mottles the meadow so the tiling
	// never shows across an open hillside.
	float macro = texture(grass_albedo, w_pos.xz / macro_tile).g;
	g_col *= mix(0.84, 1.16, smoothstep(0.08, 0.34, macro));

	vec3 p_col = texture(path_albedo, uv_p).rgb * path_tint.rgb;

	// Grass gives way to the path along a ragged line instead of a ruler edge.
	float ragged = texture(grass_albedo, w_pos.xz / 2.7).g;
	float k = smoothstep(0.38, 0.62, cover + (ragged - 0.22) * 0.9);

	ALBEDO = mix(p_col, g_col, k);
	ROUGHNESS = mix(texture(path_rough, uv_p).r, texture(grass_rough, uv_g).r, k);
	SPECULAR = 0.25;
	METALLIC = 0.0;

	// Tangent frame from world +X projected onto the surface, which saves
	// storing tangents on the mesh and never degenerates on walkable ground.
	vec3 nm = mix(texture(path_normal, uv_p).xyz, texture(grass_normal, uv_g).xyz, k) * 2.0 - 1.0;
	vec3 T = normalize(vec3(1.0, 0.0, 0.0) - w_nrm * w_nrm.x);
	vec3 B = normalize(cross(T, w_nrm));
	vec3 pn = normalize(w_nrm + (T * nm.x + B * nm.y) * normal_strength);
	NORMAL = normalize((VIEW_MATRIX * vec4(pn, 0.0)).xyz);
}
