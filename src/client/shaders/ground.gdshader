shader_type spatial;
// «Регионы» ground: the per-tile colour map, softened, with grass-like grain at two scales so the
// land reads as a lawn and fields instead of flat pixels. Water texels are transparent (alpha < 0.5).
render_mode cull_back;

uniform sampler2D tiles : source_color, filter_linear;
uniform sampler2D tiles_sharp : source_color, filter_nearest;
uniform sampler2D noise : repeat_enable, filter_linear_mipmap;
uniform float detail_scale = 0.045;
uniform float macro_scale = 0.004;
uniform float detail_amount = 0.16;
uniform float macro_amount = 0.12;

varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (texture(tiles, UV).a < 0.5) { // linear alpha: a smooth coastline instead of tile steps
		discard;
	}
	vec3 c = texture(tiles, UV).rgb;
	float fine = texture(noise, wpos.xz * detail_scale).r;
	float blades = texture(noise, wpos.xz * detail_scale * 4.0 + vec2(0.37, 0.11)).r;
	float macro = texture(noise, wpos.xz * macro_scale).r;
	c *= 1.0 + (fine - 0.5) * detail_amount + (blades - 0.5) * detail_amount * 0.6;
	c *= 1.0 + (macro - 0.5) * macro_amount * 2.0;
	// Warmer, drier patches on the large scale: meadows are never one flat green.
	c = mix(c, c * vec3(1.08, 1.02, 0.82), smoothstep(0.55, 0.8, macro) * 0.5);
	ALBEDO = c;
	ROUGHNESS = 1.0;
	SPECULAR = 0.2;
}
