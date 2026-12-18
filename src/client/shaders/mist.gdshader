shader_type spatial;
// Ground mist: a thin sheet drawn just above the streets. Two scrolling noises make drifting patches with
// clear air between them; the sheet fades where it meets buildings or the ground, so there are no hard edges.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

uniform sampler2D noise_a : repeat_enable, filter_linear_mipmap;
uniform sampler2D noise_b : repeat_enable, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform vec3 color : source_color = vec3(0.7, 0.72, 0.78);
uniform float density = 0.4;
uniform float scale = 0.012;
uniform vec2 wind = vec2(0.004, 0.0025);
uniform float patchiness = 0.45; // higher = more clear air between patches
uniform float fade_distance = 1.2;

varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 uv = wpos.xz * scale;
	float n = texture(noise_a, uv + TIME * wind).r * 0.65 + texture(noise_b, uv * 2.3 - TIME * wind * 1.6).r * 0.35;
	float a = smoothstep(patchiness, patchiness + 0.3, n) * density;
	float depth = texture(depth_tex, SCREEN_UV).r;
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	float scene_dist = -view.z / view.w;
	a *= clamp((scene_dist + VERTEX.z) / fade_distance, 0.0, 1.0);
	ALBEDO = color;
	ALPHA = clamp(a, 0.0, 1.0);
}
