extends Node3D

# The player's own body: the forearms and hands you see at the bottom of the
# view, and the torso, legs and boots you see when you look down.
#
# Two halves, built from the same blocks as the forest level's hands:
#
#   * The forearms hang off the camera, so they sit where you expect them on
#     screen. They swing with your stride, pump when you sprint, come up when
#     you jump, drag a little behind the mouse, and drop out of sight when you
#     look at the sky.
#   * The torso and legs stand under the camera and turn with the body, not the
#     head. The legs walk in step with the footsteps you hear, because both are
#     driven by the same stride counter on the player.
#
# An upper arm is stretched between each shoulder and its forearm every frame,
# so looking down shows one connected arm rather than hands floating next to a
# chest. Everything casts shadows, plus a head that is only ever a shadow, so
# what the sun throws on the grass in front of you is a whole person.

const HAND := preload("res://scripts/hand_rig.gd")

const HIP_HEIGHT := 0.92
const THIGH := 0.44
const SHIN := 0.40
const LEG := THIGH + SHIN + 0.06
const BODY_BACK := 0.12           # the spine sits behind the eyes
const SHOULDER_UP := 0.44         # above the hips
const SHOULDER_OUT := 0.245

const ARM_REST := Vector3(0.30, -0.40, -0.06)
const ARM_PITCH := 16.0
const ARM_YAW := 8.0
const ARM_ROLL := -58.0           # thumbs most of the way up, the way arms hang

var player: Node
var head: Node3D
var camera: Camera3D

var hips: Node3D
var torso: Node3D
var legs: Array = []              # per side: [hip, knee, ankle]
var arm_pivot: Node3D
var arms: Array[Node3D] = []
var upper_arms: Array[MeshInstance3D] = []

var shown := false
var arms_in := 0.0                # 0 lowered out of view .. 1 in place
var sway := Vector2.ZERO
var drift := 0.0
var clock := 0.0

func _ready() -> void:
	player = get_parent().get_parent()
	head = get_node("../Head") as Node3D
	camera = get_node("../Head/Camera3D") as Camera3D
	_build_body()
	_build_arms()
	set_shown(false)

func set_shown(on: bool) -> void:
	shown = on
	visible = on
	arm_pivot.visible = on
	for upper in upper_arms:
		upper.visible = on
	if on:
		arms_in = 0.0

# ------------------------------------------------------------------- build

func _mat(colour: Color, roughness: float = 0.92) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = colour
	mat.roughness = roughness
	return mat

func _box(parent: Node3D, size: Vector3, at: Vector3, mat: Material, node_name: String) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	var node := MeshInstance3D.new()
	node.name = node_name
	node.mesh = mesh
	node.material_override = mat
	node.position = at
	parent.add_child(node)
	return node

func _build_body() -> void:
	var shirt: StandardMaterial3D = _mat(Color(0.27, 0.30, 0.24))
	var shirt_dark: StandardMaterial3D = _mat(Color(0.22, 0.25, 0.20))
	var trousers: StandardMaterial3D = _mat(Color(0.23, 0.21, 0.18))
	var trousers_dark: StandardMaterial3D = _mat(Color(0.19, 0.175, 0.15))
	var leather: StandardMaterial3D = _mat(Color(0.16, 0.11, 0.07), 0.7)
	var sole: StandardMaterial3D = _mat(Color(0.07, 0.06, 0.05), 0.95)
	var brass: StandardMaterial3D = _mat(Color(0.62, 0.50, 0.26), 0.45)
	brass.metallic = 0.7

	hips = Node3D.new()
	hips.name = "Hips"
	add_child(hips)
	_box(hips, Vector3(0.36, 0.17, 0.22), Vector3(0, 0.0, 0), trousers, "Pelvis")
	_box(hips, Vector3(0.375, 0.05, 0.235), Vector3(0, 0.095, 0), leather, "Belt")
	_box(hips, Vector3(0.06, 0.055, 0.02), Vector3(0, 0.095, -0.123), brass, "Buckle")

	torso = Node3D.new()
	torso.name = "Torso"
	torso.position = Vector3(0, 0.12, 0)
	hips.add_child(torso)
	_box(torso, Vector3(0.375, 0.20, 0.215), Vector3(0, 0.10, 0), shirt, "Waist")
	_box(torso, Vector3(0.42, 0.21, 0.225), Vector3(0, 0.295, 0), shirt, "Chest")
	_box(torso, Vector3(0.54, 0.085, 0.19), Vector3(0, 0.365, 0.008), shirt_dark, "Shoulders")
	# A placket and two pockets, so the chest is not one flat slab when you look down.
	_box(torso, Vector3(0.035, 0.38, 0.012), Vector3(0, 0.20, -0.113), shirt_dark, "Placket")
	_box(torso, Vector3(0.10, 0.085, 0.012), Vector3(-0.115, 0.30, -0.115), shirt_dark, "PocketL")
	_box(torso, Vector3(0.10, 0.085, 0.012), Vector3(0.115, 0.30, -0.115), shirt_dark, "PocketR")
	# Never drawn, only shadowed: without it the player's shadow has no head.
	var skull: MeshInstance3D = _box(torso, Vector3(0.19, 0.24, 0.21), Vector3(0, 0.56, -0.03), shirt, "HeadShadow")
	skull.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	var neck: MeshInstance3D = _box(torso, Vector3(0.10, 0.08, 0.10), Vector3(0, 0.43, 0.0), shirt, "NeckShadow")
	neck.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY

	for i in 2:
		var side: float = -1.0 if i == 0 else 1.0
		var hip := Node3D.new()
		hip.name = "HipL" if i == 0 else "HipR"
		hip.position = Vector3(side * 0.10, -0.02, 0)
		hips.add_child(hip)
		_box(hip, Vector3(0.155, THIGH + 0.02, 0.17), Vector3(0, -THIGH * 0.5, 0), trousers, "Thigh")
		var knee := Node3D.new()
		knee.name = "Knee"
		knee.position = Vector3(0, -THIGH, 0)
		hip.add_child(knee)
		_box(knee, Vector3(0.135, SHIN, 0.15), Vector3(0, -SHIN * 0.5, 0.005), trousers_dark, "Shin")
		var ankle := Node3D.new()
		ankle.name = "Ankle"
		ankle.position = Vector3(0, -SHIN, 0)
		knee.add_child(ankle)
		_box(ankle, Vector3(0.145, 0.105, 0.29), Vector3(0, 0.0, -0.062), leather, "Boot")
		_box(ankle, Vector3(0.15, 0.022, 0.30), Vector3(0, -0.049, -0.062), sole, "Sole")
		# The boot's shaft, covering the join with the trouser leg.
		_box(ankle, Vector3(0.14, 0.13, 0.155), Vector3(0, 0.085, 0.0), leather, "Shaft")
		legs.append([hip, knee, ankle])

func _build_arms() -> void:
	var sleeve: StandardMaterial3D = _mat(Color(0.27, 0.30, 0.24), 0.95)
	arm_pivot = Node3D.new()
	arm_pivot.name = "Arms"
	camera.add_child(arm_pivot)
	for i in 2:
		var arm := Node3D.new()
		arm.name = "ArmL" if i == 0 else "ArmR"
		arm.set_script(HAND)
		arm.set("side", -1.0 if i == 0 else 1.0)
		arm_pivot.add_child(arm)
		arms.append(arm)
		# One unit long; stretched between shoulder and elbow each frame.
		var upper: MeshInstance3D = _box(self, Vector3(0.09, 0.092, 1.0), Vector3.ZERO, sleeve, "UpperArm")
		upper.top_level = true
		upper_arms.append(upper)

# ----------------------------------------------------------------- animate

func _smooth(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)

func _process(delta: float) -> void:
	if not shown:
		return
	clock += delta
	arms_in = minf(arms_in + delta * 1.6, 1.0)

	var phase: float = player.stride_phase
	var move: float = player.move_blend
	var sprint: float = player.sprint_blend
	var crouch: float = _smooth(player.crouch_blend)
	var air: float = player.air_blend
	var land: float = clampf(-float(player.land_dip), 0.0, 0.3)
	var exertion: float = player.exertion
	var pitch: float = head.rotation.x
	var c: float = cos(phase)
	var s: float = sin(phase)

	# ---- legs: right foot lands at phase 0, left at PI, and so on ----
	var swing: float = deg_to_rad(lerpf(24.0, 38.0, sprint)) * move * lerpf(1.0, 0.45, crouch)
	var lift: float = deg_to_rad(lerpf(40.0, 78.0, sprint)) * move
	# Absorbing a landing: the knees give and the hips come down with them.
	var give: float = acos(clampf(1.0 - land * 0.8 / (THIGH + SHIN), 0.0, 1.0))
	var fold_thigh: float = deg_to_rad(72.0) * crouch + deg_to_rad(16.0) * air + give
	var fold_knee: float = deg_to_rad(118.0) * crouch + deg_to_rad(34.0) * air + give * 2.0
	for i in 2:
		var side: float = -1.0 if i == 0 else 1.0
		var hip: Node3D = legs[i][0]
		var knee: Node3D = legs[i][1]
		var ankle: Node3D = legs[i][2]
		var thigh_angle: float = c * side * swing + fold_thigh
		# The knee bends while that leg is the one swinging through.
		var knee_angle: float = maxf(-s * side, 0.0) * lift + fold_knee
		hip.rotation.x = thigh_angle
		knee.rotation.x = -knee_angle
		# Keep the sole near level, toes a little up as the heel comes down.
		ankle.rotation.x = -(thigh_angle - knee_angle) * 0.82

	# The standing leg is straight, so the hips have to drop as it angles away
	# from vertical or the foot would lift off the ground.
	var stride_drop: float = minf(LEG * (1.0 - cos(c * swing)), 0.07)
	hips.position = Vector3(
		s * 0.012 * move,
		lerpf(HIP_HEIGHT, 0.47, crouch) - stride_drop - land * 0.8,
		lerpf(BODY_BACK, 0.20, crouch))
	hips.rotation.y = c * deg_to_rad(5.0) * move
	torso.rotation = Vector3(
		-deg_to_rad(5.0 * sprint + 9.0 * crouch),
		-c * deg_to_rad(9.0) * move,
		0.0)

	# ---- forearms ----
	var look: Vector2 = player.look_delta
	player.look_delta = Vector2.ZERO
	# They trail the view by a few degrees and catch up, which is most of what
	# makes them feel attached to you instead of painted on the screen.
	sway = (sway + look * 0.32).limit_length(deg_to_rad(7.0))
	sway = sway.lerp(Vector2.ZERO, 1.0 - exp(-9.0 * delta))
	var side_speed: float = (player.velocity as Vector3).dot(player.global_transform.basis.x)
	drift = lerpf(drift, side_speed, 1.0 - exp(-7.0 * delta))
	# Looking up, the arms stay down by your sides rather than reaching for the sky.
	arm_pivot.rotation = Vector3(-maxf(pitch, 0.0) * 0.6 + sway.y, sway.x, -drift * 0.006)
	arm_pivot.position = Vector3(-drift * 0.004, 0.0, 0.0)

	var breath: float = sin(clock * lerpf(1.5, 3.4, exertion)) * lerpf(0.003, 0.010, exertion)
	var hidden: float = 1.0 - _smooth(arms_in)
	var grip: float = clampf(0.14 + 0.6 * sprint + 0.2 * air, 0.0, 1.0)
	for i in 2:
		var side: float = -1.0 if i == 0 else 1.0
		# Arms swing against the legs: left arm forward as the right foot lands.
		var swing_arm: float = -c * side * move
		var pos := Vector3(ARM_REST.x * side, ARM_REST.y, ARM_REST.z)
		var rot := Vector3(deg_to_rad(ARM_PITCH), deg_to_rad(ARM_YAW) * side, deg_to_rad(ARM_ROLL) * side)
		pos.z -= swing_arm * lerpf(0.024, 0.055, sprint)
		pos.y += swing_arm * lerpf(0.010, 0.036, sprint)
		rot.x += swing_arm * deg_to_rad(lerpf(3.0, 11.0, sprint))
		# Running carriage: elbows bent tighter, fists up.
		pos.y += 0.018 * sprint
		rot.x += deg_to_rad(7.0) * sprint
		rot.z += deg_to_rad(-22.0) * side * sprint
		# Off the ground the arms come up and out for balance; on landing they
		# drop with the rest of you.
		pos.y += 0.05 * air - land * 0.55 - 0.012 * crouch + breath
		pos.x += 0.03 * side * air
		rot.x += deg_to_rad(9.0) * air - land * 0.9
		pos.y -= hidden * 0.42
		rot.x -= hidden * deg_to_rad(30.0)
		var arm: Node3D = arms[i]
		arm.position = pos
		arm.rotation = rot
		arm.call("set_grip", grip)

		# Upper arm: from the shoulder on the torso to wherever that elbow is.
		var shoulder: Vector3 = torso.global_transform * Vector3(SHOULDER_OUT * side, SHOULDER_UP - 0.12, 0.0)
		var elbow: Vector3 = arm.global_position
		var span: Vector3 = elbow - shoulder
		var length: float = maxf(span.length(), 0.05)
		var b: Basis = Basis.looking_at(span / length, global_transform.basis.x)
		b.z *= length + 0.04
		upper_arms[i].global_transform = Transform3D(b, shoulder + span * 0.5)
