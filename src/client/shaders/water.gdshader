shader_type spatial;
// «Регионы» water: turquoise shallows at the beach, deep teal in open sea, drifting foam streaks and
// surf lines rolling onto the shore. `shore` holds, per tile, the distance from land (0 beach, 1 open sea).
uniform vec3 color : source_color = vec3(0.04, 0.26, 0.32); // deep water
uniform vec3 shallow : source_color = vec3(0.16, 0.62, 0.56);
uniform vec3 mid : source_color = vec3(0.06, 0.44, 0.46);
uniform vec3 foam_color : source_color = vec3(0.86, 0.94, 0.92);
uniform sampler2D shore : filter_linear;
uniform vec2 map_size = vec2(840.0, 760.0);
uniform sampler2D normal_a : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_b : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D foam_noise : filter_linear_mipmap, repeat_enable;
uniform float scale = 0.035;
uniform vec2 speed_a = vec2(0.012, 0.006);
uniform vec2 speed_b = vec2(-0.008, 0.011);
uniform float normal_depth = 0.45;
uniform vec3 sky_tint : source_color = vec3(0.04, 0.08, 0.1);

void fragment() {
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 suv = wp.xz / map_size + 0.5;
	float depth = 1.0;
	if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0) {
		depth = texture(shore, suv).r;
	}
	vec2 uv = wp.xz * scale;
	vec3 n1 = texture(normal_a, uv + TIME * speed_a).rgb;
	vec3 n2 = texture(normal_b, uv * 1.9 + TIME * speed_b).rgb;
	NORMAL_MAP = normalize(mix(n1, n2, 0.5));
	NORMAL_MAP_DEPTH = normal_depth;

	vec3 c = mix(shallow, mid, smoothstep(0.0, 0.3, depth));
	c = mix(c, color, smoothstep(0.25, 0.9, depth));

	// Foam streaks drifting on the surface (like whitecaps), thicker near the coast.
	float f1 = texture(foam_noise, wp.xz * vec2(0.01, 0.028) + TIME * vec2(0.006, 0.003)).r; // stretched: streaks, not blobs
	float f2 = texture(foam_noise, wp.xz * 0.05 + TIME * vec2(-0.01, 0.007)).r;
	float field = f1 * 0.65 + f2 * 0.35;
	// thin wavy lines along noise contours, plus rare small whitecaps
	float f3 = texture(foam_noise, wp.xz * 0.09 - TIME * vec2(0.004, 0.012)).r;
	float lines = (1.0 - smoothstep(0.0, 0.022, abs(field - 0.56))) * smoothstep(0.42, 0.62, f3);
	float caps = smoothstep(0.74, 0.82, field) * smoothstep(0.5, 0.7, f3);
	float streak = (lines * 0.45 + caps * 0.4) * (0.3 + 0.7 * (1.0 - depth));
	// Surf: lines rolling in towards the beach and a white rim right at the sand.
	float rim = 1.0 - smoothstep(0.0, 0.05, depth);
	float wave = smoothstep(0.75, 1.0, sin(depth * 70.0 - TIME * 1.6 + f2 * 4.0)) * (1.0 - smoothstep(0.03, 0.18, depth));
	float foam = clamp(max(streak * 0.7, max(rim * 0.85, wave * 0.6)) * (0.6 + 0.6 * f2), 0.0, 1.0);

	ALBEDO = mix(c, foam_color, foam);
	METALLIC = 0.0;
	ROUGHNESS = mix(0.12, 0.8, foam);
	SPECULAR = mix(0.6, 0.2, foam);
	float fresnel = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
	EMISSION = sky_tint * (0.6 + 1.2 * fresnel) + c * 0.05;
}
