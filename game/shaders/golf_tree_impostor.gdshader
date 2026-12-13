shader_type spatial;
render_mode cull_disabled;
// Golf's baked tree atlas. A close view blends four reprojected views on the billboard plane;
// registering their silhouettes on that plane reduces the double outline of an unwarped blend.
// Atlases and local normals use the same bake as the shared impostor.

uniform sampler2D albedo_atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2D normal_atlas : hint_default_white, filter_linear_mipmap, repeat_disable;
uniform float frames = 8.0;
uniform float radius = 4.0;
uniform float centre_up = 4.0;
uniform float alpha_cut = 0.42;
uniform vec3 backlight_color : source_color = vec3(0.55, 0.62, 0.30);
uniform bool frame_reprojection = true;

varying vec2 v_grid;
varying vec3 v_tint;
varying mat3 v_rot;
varying vec4 v_first_pair;
varying vec4 v_second_pair;

vec2 atlas_grid(vec3 local_view) {
	vec3 b = vec3(local_view.x, -local_view.z, local_view.y);
	float s = abs(b.x) + abs(b.y) + b.z;
	vec2 octahedron = vec2(b.x + b.y, b.x - b.y) / s;
	return clamp((octahedron * 0.5 + 0.5) * frames - 0.5, vec2(0.0), vec2(frames - 1.0));
}

vec3 frame_normal(vec2 cell) {
	vec2 p = (cell + 0.5) / frames * 2.0 - 1.0;
	vec2 xy = vec2(p.x + p.y, p.x - p.y) * 0.5;
	return normalize(vec3(xy.x, max(0.0, 1.0 - abs(xy.x) - abs(xy.y)), -xy.y));
}

vec3 billboard_right(vec3 direction) {
	vec3 up = abs(direction.y) > 0.999 ? vec3(0.0, 0.0, -1.0) : vec3(0.0, 1.0, 0.0);
	return normalize(cross(up, direction));
}

vec2 projected_uv(vec3 point, vec2 cell) {
	vec3 direction = frame_normal(cell);
	vec3 right = billboard_right(direction);
	vec3 up = cross(direction, right);
	return vec2(dot(point, right), -dot(point, up)) + 0.5;
}

void vertex() {
	float scale = length(MODEL_MATRIX[0].xyz);
	mat3 rotation = mat3(MODEL_MATRIX[0].xyz, MODEL_MATRIX[1].xyz, MODEL_MATRIX[2].xyz) / scale;
	vec3 centre = MODEL_MATRIX[3].xyz + rotation * vec3(0.0, centre_up * scale, 0.0);
	bool ortho = PROJECTION_MATRIX[3][3] > 0.5;
	vec3 view_world = ortho ? INV_VIEW_MATRIX[2].xyz : normalize(CAMERA_POSITION_WORLD - centre);
	vec3 view_local = transpose(rotation) * view_world;
	view_local.y = max(view_local.y, 0.0);
	view_local = normalize(view_local + vec3(0.0, 0.0001, 0.0));
	vec3 right = billboard_right(view_local);
	vec3 up = cross(view_local, right);
	v_grid = atlas_grid(view_local);
	v_first_pair = vec4(UV, UV);
	v_second_pair = vec4(UV, UV);
	if (frame_reprojection && !ortho) {
		float strength = 1.0 - smoothstep(45.0, 95.0, distance(CAMERA_POSITION_WORLD, centre));
		vec2 first = min(floor(v_grid), vec2(frames - 2.0));
		vec3 point = right * (UV.x - 0.5) - up * (UV.y - 0.5);
		v_first_pair = mix(v_first_pair, vec4(projected_uv(point, first),
			projected_uv(point, first + vec2(1.0, 0.0))), strength);
		v_second_pair = mix(v_second_pair, vec4(projected_uv(point, first + vec2(0.0, 1.0)),
			projected_uv(point, first + vec2(1.0))), strength);
	}
	VERTEX = vec3(0.0, centre_up, 0.0) + (right * VERTEX.x + up * VERTEX.y) * (2.0 * radius);
	NORMAL = view_local;
	v_tint = INSTANCE_CUSTOM.rgb;
	v_rot = rotation;
}

void fragment() {
	vec2 first = min(floor(v_grid), vec2(frames - 2.0));
	vec2 f = v_grid - first;
	vec2 gutter = vec2(frames) / vec2(textureSize(albedo_atlas, 0));
	vec4 colour = vec4(0.0);
	vec4 normal = vec4(0.0);
	float weights = 0.0;
	for (int k = 0; k < 4; k++) {
		vec2 cell = first + vec2(float(k & 1), float(k >> 1));
		float weight = ((k & 1) == 1 ? f.x : 1.0 - f.x) * ((k >> 1) == 1 ? f.y : 1.0 - f.y);
		if (weight < 0.01) {
			continue;
		}
		weights += weight;
		vec2 local = k < 2 ? (k == 0 ? v_first_pair.xy : v_first_pair.zw)
			: (k == 2 ? v_second_pair.xy : v_second_pair.zw);
		if (any(lessThan(local, vec2(0.0))) || any(greaterThan(local, vec2(1.0)))) {
			continue;
		}
		local = clamp(local, gutter, vec2(1.0) - gutter);
		vec2 uv = (vec2(cell.x, frames - 1.0 - cell.y) + local) / frames;
		vec4 a = texture(albedo_atlas, uv);
		vec4 n = texture(normal_atlas, uv);
		float covered = a.a * weight;
		colour += vec4(a.rgb, 1.0) * covered;
		normal += n * covered;
	}
	float coverage = colour.a / max(weights, 0.0001);
	float norm_weight = max(colour.a, 0.0001);
	float leaf = clamp(normal.a / norm_weight, 0.0, 1.0);
	vec3 normal_local = normalize(normal.rgb / norm_weight * 2.0 - 1.0);
	ALBEDO = colour.rgb / norm_weight * mix(vec3(1.0), v_tint, leaf);
	NORMAL = normalize((VIEW_MATRIX * vec4(v_rot * normal_local, 0.0)).xyz);
	ROUGHNESS = mix(0.87, 0.73, leaf);
	SPECULAR = 0.29;
	BACKLIGHT = backlight_color * leaf * 0.54;
	ALPHA = coverage;
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	ALPHA_ANTIALIASING_EDGE = 0.25;
}
