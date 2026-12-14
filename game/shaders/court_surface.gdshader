shader_type spatial;
// Shared court floor (RSCourtLines.material): a scanned PBR base (RSPbr maps, anti-tiled the same
// way as pbr_surface), an optional coat of court paint, and painted lines drawn analytically from
// a list of segments so they stay crisp at any distance. Paint and lines are worn and dirtied by
// noise; `tape` turns the lines into clay-court tape lying on the surface with mud at its edges.
// Court coordinates: metres, origin at the court centre, +X along the long side. The mesh is a
// PlaneMesh of size `plane_size` with UVs 0..1 across it, so p = UV * plane_size - plane_size / 2.

uniform sampler2D albedo_tex : source_color, hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float size_m = 3.0;            // the base texture covers this many metres
uniform vec2 plane_size = vec2(1.0);   // metres covered by UV 0..1
uniform vec4 coat_col : source_color = vec4(0.0); // court paint; a = 0 leaves the base bare
uniform vec4 line_col : source_color = vec4(0.95, 0.95, 0.92, 1.0);
uniform float line_w = 0.05;           // metres
uniform float wear = 1.0;              // 0 = fresh paint
uniform float tape = 0.0;              // 0..1, clay-court tape lines
uniform int seg_count = 0;
uniform vec4 segs[64];                 // (ax, az, bx, bz) per segment, court coordinates
uniform int thin_from = 64;            // segments from this index on use thin_w (table centre line)
uniform float thin_w = 0.003;          // metres

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

float seg(vec2 p, vec2 a, vec2 b) {
	vec2 pa = p - a;
	vec2 ba = b - a;
	float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
	return length(pa - ba * h);
}

void fragment() {
	vec2 p = UV * plane_size - plane_size * 0.5;

	// Base: two samples, the second rotated and rescaled, blended through low-frequency noise.
	const float c = 0.7986;
	const float s = 0.6018;
	mat2 rot = mat2(vec2(c, s), vec2(-s, c));
	vec2 uv = p / size_m;
	vec2 uv2 = rot * uv * 0.83 + vec2(0.37, 0.61);
	float w2 = smoothstep(0.35, 0.65, vnoise(p * 0.11 + 3.1));
	vec3 base = mix(texture(albedo_tex, uv).rgb, texture(albedo_tex, uv2).rgb, w2);
	vec3 n1 = texture(normal_tex, uv).rgb * 2.0 - 1.0;
	vec3 n2 = texture(normal_tex, uv2).rgb * 2.0 - 1.0;
	n2.xy = transpose(rot) * n2.xy;
	vec3 nrm = normalize(mix(n1, n2, w2));
	vec3 orm = mix(texture(orm_tex, uv).rgb, texture(orm_tex, uv2).rgb, w2);
	float macro = vnoise(p * 0.05) * 0.6 + vnoise(p * 0.21) * 0.4;
	base *= 0.9 + macro * 0.2;

	// Distance to the nearest line edge (negative inside a line).
	float d = 1e3;
	for (int i = 0; i < min(seg_count, 64); i++) {
		float half_w = (i >= thin_from ? thin_w : line_w) * 0.5;
		d = min(d, seg(p, segs[i].xy, segs[i].zw) - half_w);
	}
	float aa = max(fwidth(p.x), fwidth(p.y)) * 0.75;
	float line = 1.0 - smoothstep(-aa, aa, d);

	// Wear: paint is scuffed through in patches; dirt greys it a little everywhere.
	float scuff = vnoise(p * 2.3) * 0.5 + vnoise(p * 9.0) * 0.35 + vnoise(p * 37.0) * 0.15;
	float dirt = smoothstep(0.45, 0.8, vnoise(p * 0.7 + 11.0)) * wear;
	float coat = coat_col.a * smoothstep(0.2, 0.26, scuff + 0.1 - 0.12 * wear);
	vec3 painted = coat_col.rgb * (0.82 + 0.25 * dot(base, vec3(0.33)));
	vec3 alb = mix(base, painted, coat);
	float line_keep = line * smoothstep(0.22, 0.3, scuff + 0.12 - 0.08 * wear);

	// Tape lies on the surface: slightly brighter, with mud creeping in from its edges.
	float edge_mud = tape * (1.0 - smoothstep(0.0, line_w * 0.35, -d)) * smoothstep(0.3, 0.7, vnoise(p * 40.0));
	vec3 lc = line_col.rgb * (0.9 + 0.1 * macro) * (1.0 + 0.08 * tape);
	lc = mix(lc, base * 0.85, edge_mud * 0.7);
	alb = mix(alb, lc, line_keep);
	alb *= 1.0 - dirt * 0.12;

	float cov = max(coat, line_keep);
	ALBEDO = alb;
	ROUGHNESS = clamp(mix(orm.g, mix(0.62, mix(0.5, 0.42, tape), line_keep), cov), 0.04, 1.0);
	METALLIC = 0.0;
	SPECULAR = mix(0.4, 0.5, cov);
	AO = orm.r;
	AO_LIGHT_AFFECT = 0.4;
	NORMAL_MAP = normalize(mix(nrm, vec3(0.0, 0.0, 1.0), cov * 0.65)) * 0.5 + 0.5;
}
