shader_type spatial;
// Grass tufts and flowers: vertex colour for the blade (dark root, light tip), the per-instance colour
// tints whole tufts, and the tips sway with the wind (COLOR.a = how far a vertex may bend).
render_mode cull_disabled, specular_disabled;

uniform float sway = 0.07;
uniform float speed = 1.4;

varying float tip;
varying vec3 tint;

void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	tip = COLOR.a;
	tint = INSTANCE_CUSTOM.rgb;
	float t = TIME * speed + w.x * 0.35 + w.z * 0.27;
	VERTEX.x += sin(t) * sway * COLOR.a;
	VERTEX.z += cos(t * 0.8) * sway * 0.6 * COLOR.a;
}

void fragment() {
	ALBEDO = COLOR.rgb * tint;
	ROUGHNESS = 0.95;
	BACKLIGHT = vec3(0.25, 0.35, 0.1) * tip;
}
