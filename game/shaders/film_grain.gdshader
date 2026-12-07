shader_type canvas_item;

// A whisper of moving grain over the title screen. Each frame draws fresh
// noise in mid-grey at a few percent alpha, which is enough to take the
// digital cleanness off a slow camera move.

uniform float strength : hint_range(0.0, 0.3) = 0.06;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void fragment() {
	vec2 cell = floor(FRAGCOORD.xy / 1.5);
	float n = hash(cell + fract(TIME * 7.13) * 91.7);
	COLOR = vec4(vec3(step(0.5, n)), abs(n - 0.5) * 2.0 * strength);
}
