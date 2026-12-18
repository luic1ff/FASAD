shader_type spatial;
uniform float night = 0.0;
uniform float energy = 2.2;
uniform vec3 light_color : source_color = vec3(1.0, 0.68, 0.32);
varying vec3 world_pos;
void vertex() { world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
void fragment() {
 float lit = step(0.38, fract(sin(dot(floor(world_pos * 3.0), vec3(12.98,78.23,37.7))) * 43758.5));
 ALBEDO = vec3(0.075,0.13,0.14);
 ROUGHNESS = 0.28;
 METALLIC = 0.25;
 EMISSION = light_color * energy * night * lit;
}