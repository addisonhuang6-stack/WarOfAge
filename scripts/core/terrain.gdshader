shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;

uniform int pattern;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float grain = hash(floor(UV * 240.0));
	vec3 tint;
	if (pattern == 0) {
		// Parallel worn tracks with a grass median.
		float track = 1.0 - smoothstep(0.09, 0.21, abs(abs(p.y) - 0.29));
		tint = mix(vec3(0.33, 0.45, 0.11), vec3(0.83, 0.67, 0.32), track);
	} else if (pattern == 1) {
		float ridge = fract(5.0 * p.y + 0.48 * sin(p.x * 4.0 + p.y * 2.0));
		tint = mix(vec3(0.47, 0.16, 0.045), vec3(0.98, 0.61, 0.22), sqrt(ridge));
	} else {
		vec2 tile = p * vec2(12.0, 19.0);
		tile.x += 0.55 * tile.y + 0.48 * sin(tile.y);
		tile.y += 0.36 * sin(tile.x);
		float facet = hash(floor(tile)) * 0.22 + step(fract(tile).x, fract(tile).y) * 0.055;
		tint = vec3(0.025, 0.05, 0.09) + facet + 0.04 * cos(r * 34.0);
	}
	ALBEDO = tint + (grain - 0.5) * 0.08;
	ALPHA = 0.68;
}
