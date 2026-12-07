class_name RSTableTennisCourt
extends Node3D
## Placeholder world for two maps. Table dimensions match the flight model in metres.

const MAPS := [
	{"name": "俱乐部训练馆", "en": "Club Training Hall", "desc": "室内乒乓球训练场"},
	{"name": "比赛场馆", "en": "Competition Arena", "desc": "室内乒乓球比赛场"},
]

const NET_THICKNESS := 0.015 ## m of rendered mesh
const LINE_WIDTH := 0.020 ## m
const RACKET_HEIGHT := 1.06 ## m above the floor
const STANCE_DEPTH := 1.77 ## m from the net

var ball: MeshInstance3D
var _rackets: Array[Node3D] = []


func build(index: int) -> void:
	var width := RSBallFlight.TABLE_SIZE.x
	var length := RSBallFlight.TABLE_SIZE.y
	var top := RSBallFlight.TABLE_HEIGHT
	var net_height := RSBallFlight.TABLE_NET_HEIGHT
	var table := _material(Color("#23426e") if index == 0 else Color("#294065"))
	var floor_mat := _material(Color("#6a4f3e") if index == 0 else Color("#293447"))
	var frame := _material(Color("#252e34"))
	var white := _material(Color("#e5ebee"))
	var net := _material(Color(0.14, 0.17, 0.22, 0.55))
	net.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var thickness := RSTableTennisMatch.TABLE_THICKNESS
	_box(Vector3(8.0, 0.10, 9.0), Vector3(0.0, -0.05, 0.0), floor_mat)
	_box(Vector3(width, thickness, length), Vector3(0.0, top - thickness * 0.5, 0.0), table)
	for sign_x in [-1.0, 1.0]:
		_box(Vector3(LINE_WIDTH, 0.002, length), Vector3(sign_x * (width - LINE_WIDTH) * 0.5, top + 0.001, 0.0), white)
		for sign_z in [-1.0, 1.0]:
			_box(Vector3(0.055, top, 0.055), Vector3(sign_x * width * 0.34, top * 0.5, sign_z * length * 0.33), frame)
	for sign_z in [-1.0, 1.0]:
		_box(Vector3(width, 0.002, LINE_WIDTH), Vector3(0.0, top + 0.001, sign_z * (length - LINE_WIDTH) * 0.5), white)
	_box(Vector3(LINE_WIDTH * 0.5, 0.002, length), Vector3(0.0, top + 0.001, 0.0), white)
	_box(Vector3(RSBallFlight.TABLE_NET_HALF * 2.0, net_height, NET_THICKNESS),
		Vector3(0.0, top + net_height * 0.5, 0.0), net)
	_box(Vector3(RSBallFlight.TABLE_NET_HALF * 2.0, 0.012, NET_THICKNESS),
		Vector3(0.0, top + net_height - 0.006, 0.0), white)
	for player in 4:
		var paddle := Node3D.new()
		paddle.position = Vector3(0.0, RACKET_HEIGHT, STANCE_DEPTH * RSTableTennisMatch.side_sign(player))
		add_child(paddle)
		var blade := CylinderMesh.new()
		blade.top_radius = 0.082
		blade.bottom_radius = blade.top_radius
		blade.height = 0.015
		blade.radial_segments = 20
		var model := MeshInstance3D.new()
		model.mesh = blade
		model.rotation.x = PI * 0.5
		model.material_override = _material(RSTeams.color(RSTableTennisRules.side_of(player)))
		paddle.add_child(model)
		_rackets.append(paddle)
	var sphere := SphereMesh.new()
	var radius := RSBallFlight.ball_table_tennis().radius
	sphere.radius = radius
	sphere.height = radius * 2.0
	ball = MeshInstance3D.new()
	ball.mesh = sphere
	ball.material_override = _material(Color("#ffcd72"))
	add_child(ball)
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color("#18202a")
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("#dce9fc")
	environment.ambient_light_energy = 0.65
	RSSettings.environment(environment)
	var world := WorldEnvironment.new()
	world.environment = environment
	add_child(world)
	var lamp := DirectionalLight3D.new()
	lamp.rotation_degrees = Vector3(-59.0, -27.0, 0.0)
	lamp.light_energy = 1.35
	RSSettings.sun_shadows(lamp)
	add_child(lamp)


func sync(match_state: RSTableTennisMatch) -> void:
	ball.position = match_state.render_ball()
	for player in _rackets.size():
		var paddle := _rackets[player]
		paddle.visible = player < match_state.runners.size()
		if paddle.visible:
			paddle.position.x = match_state.runners[player]
			paddle.rotation.z = 0.20 * RSTableTennisMatch.side_sign(player) if match_state.can_receive(player) else 0.0


static func _material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.77
	return material


func _box(size: Vector3, at: Vector3, material: Material) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	var part := MeshInstance3D.new()
	part.mesh = mesh
	part.position = at
	part.material_override = material
	add_child(part)
