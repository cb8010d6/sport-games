shader_type spatial;
render_mode depth_draw_always, cull_disabled;
// World-space ripples bend the reflected sky and direct highlights without moving the water
// plane seen by golf physics. The coast has a longer swell and more foam than its ponds.

uniform vec4 deep_color : source_color = vec4(0.026, 0.13, 0.16, 1.0);
uniform vec4 shallow_color : source_color = vec4(0.13, 0.35, 0.32, 1.0);
uniform vec4 foam_color : source_color = vec4(0.83, 0.90, 0.87, 1.0);
uniform float clear_depth = 2.2;
uniform float wave_size = 1.0;
uniform float wave_strength = 1.0;
uniform float shore_foam = 0.25;
uniform bool fine_ripples = true;
uniform sampler2D scene_depth : hint_depth_texture, filter_nearest;

varying vec3 wpos;

vec2 slope(vec2 p, vec2 direction, float frequency, float speed) {
	float frequency_at_scale = frequency / wave_size;
	float phase = dot(p, direction) * frequency_at_scale - TIME * speed;
	float attenuation = 1.0 - smoothstep(0.20, 0.72, fwidth(phase));
	return direction * cos(phase) * attenuation;
}

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = wpos.xz;
	vec2 grad = slope(p, vec2(0.94, 0.342), 0.65, 0.84) * 0.11;
	grad += slope(p, vec2(-0.41, 0.912), 1.18, 1.10) * 0.083;
	if (fine_ripples) {
		grad += slope(p, vec2(0.782, -0.623), 3.4, 1.53) * 0.063;
		grad += slope(p, vec2(0.25, 0.968), 5.2, 2.05) * 0.046;
	}
	vec3 water_normal = normalize(vec3(-grad.x * wave_strength, 1.0, -grad.y * wave_strength));
	NORMAL = normalize((VIEW_MATRIX * vec4(water_normal, 0.0)).xyz);
	float facing = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	float reflection = pow(1.0 - facing, 3.0);

	float raw_depth = texture(scene_depth, SCREEN_UV).r;
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, raw_depth);
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	ndc.z = raw_depth * 2.0 - 1.0;
#endif
	vec4 view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	float depth = max(VERTEX.z - view.z / max(view.w, 0.00001), 0.0);
	float depth_tint = 1.0 - exp(-depth / clear_depth);
	vec3 colour = mix(shallow_color.rgb, deep_color.rgb, depth_tint);
	float bank = 1.0 - smoothstep(0.05, 1.15, depth);
	float lace = sin(p.x * 1.31 + sin(p.y * 1.14) - TIME * 1.6) * 0.5 + 0.5;
	float foam = shore_foam * bank * smoothstep(0.38, 0.91, lace);

	ALBEDO = mix(colour * (0.86 + reflection * 0.27), foam_color.rgb, foam);
	ROUGHNESS = mix(0.12, 0.058, reflection) + foam * 0.40;
	SPECULAR = 0.54;
	ALPHA = clamp(0.42 + depth_tint * 0.48 + reflection * 0.19 + foam, 0.0, 1.0);
}
