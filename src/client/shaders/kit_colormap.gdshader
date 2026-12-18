shader_type spatial;
// Kenney city kit colormap with windows that light up at night.
// Window pixels are the kit's blue glass colours; which windows burn is a hash of the world cell,
// so every building gets its own pattern of lit rooms without per-instance data.

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform vec3 light_color : source_color = vec3(1.0, 0.72, 0.4);
uniform float energy = 3.5;
uniform float night = 1.0; // 0 by day, 1 at night: set by the day/night cycle
uniform float on_chance = 0.55;
uniform float glass_dim = 0.3; // unlit glass goes this dark at night
uniform float windows = 1.0; // 0 for kits without windows (roads, cars)

varying vec3 world_pos;

float hash(vec3 p) {
	return fract(sin(dot(p, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
}

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 c = texture(albedo_tex, UV).rgb;
	// Kit glass is blue with green clearly above red; lavender walls and pavements have g ~ r.
	float window = smoothstep(0.05, 0.12, c.g - c.r) * step(c.g + 0.04, c.b) * windows;
	vec3 cell = floor(world_pos * vec3(1.6, 1.4, 1.6));
	float lit = step(hash(cell), on_chance) * (0.55 + 0.45 * hash(cell + 7.13));
	ALBEDO = mix(c, c * glass_dim, window * night);
	ROUGHNESS = mix(0.85, 0.25, window);
	EMISSION = light_color * energy * window * lit * night;
}
