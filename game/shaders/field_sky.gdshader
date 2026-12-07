shader_type sky;

// Late-afternoon sky for the open field: a three-stop gradient, a warm wash on
// the side the sun is on, and the sun itself. No TIME in here on purpose -- a
// sky that never changes is only rendered into the reflection map once. The
// moving clouds are a separate mesh (field_clouds.gdshader).

uniform vec3 zenith : source_color = vec3(0.10, 0.22, 0.50);
uniform vec3 mid_sky : source_color = vec3(0.33, 0.50, 0.74);
uniform vec3 horizon : source_color = vec3(0.93, 0.70, 0.48);
uniform vec3 ground : source_color = vec3(0.26, 0.25, 0.18);
uniform vec3 sun_glow : source_color = vec3(1.0, 0.55, 0.22);
uniform float sun_disc_energy = 14.0;

void sky() {
	float y = EYEDIR.y;
	float t = clamp(y, 0.0, 1.0);
	vec3 col = mix(horizon, mid_sky, smoothstep(0.0, 0.20, t));
	col = mix(col, zenith, smoothstep(0.10, 0.80, t));

	float toward = max(dot(EYEDIR, LIGHT0_DIRECTION), 0.0);
	// Warmth pools low in the sky around the sun and thins out overhead.
	float low = 1.0 - smoothstep(0.0, 0.55, t);
	col += sun_glow * (pow(toward, 6.0) * 0.24 * (0.35 + 0.65 * low) + pow(toward, 90.0) * 0.45);

	if (y < 0.0) {
		col = mix(col, ground, smoothstep(0.0, 0.22, -y));
	}

	// The disc is left out of the reflection map: a pinpoint that bright turns
	// into sparkling noise on every rough surface.
	if (LIGHT0_ENABLED && !AT_CUBEMAP_PASS) {
		col += LIGHT0_COLOR * smoothstep(0.99991, 0.99997, toward) * sun_disc_energy;
	}
	COLOR = col;
}
