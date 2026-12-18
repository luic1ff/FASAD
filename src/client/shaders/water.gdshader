shader_type spatial;
// Dark night water: two scrolling normal maps catch the moon and the street lamps.
uniform vec3 color : source_color = vec3(0.02, 0.04, 0.07);
uniform sampler2D normal_a : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_b : hint_normal, filter_linear_mipmap, repeat_enable;
uniform float scale = 0.035;
uniform vec2 speed_a = vec2(0.012, 0.006);
uniform vec2 speed_b = vec2(-0.008, 0.011);
uniform float normal_depth = 0.35;
uniform vec3 sky_tint : source_color = vec3(0.05, 0.08, 0.13); // night sky mirrored at grazing angles

void fragment() {
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 uv = wp.xz * scale;
	vec3 n1 = texture(normal_a, uv + TIME * speed_a).rgb;
	vec3 n2 = texture(normal_b, uv * 1.9 + TIME * speed_b).rgb;
	NORMAL_MAP = normalize(mix(n1, n2, 0.5));
	NORMAL_MAP_DEPTH = normal_depth;
	ALBEDO = color;
	METALLIC = 0.0;
	ROUGHNESS = 0.2;
	SPECULAR = 0.7;
	float fresnel = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
	EMISSION = sky_tint * (0.7 + 1.5 * fresnel);
}
