extends CharacterBody3D

# First-person controller for the open field. It stands on its own -- no
# inventory, weapons or GameState hooks -- so the movement can be tuned without
# touching the forest game's 1500-line player.
#
# Controls: WASD move, Shift sprint, Space jump, Ctrl crouch,
# Ctrl while sprinting to slide, Esc pause, click to grab the mouse again.

const MOUSE_SENSITIVITY := 0.0025

const WALK_SPEED := 4.8
const SPRINT_SPEED := 7.6
const CROUCH_SPEED := 2.4
# How quickly the body reaches the speed the keys ask for. Higher is snappier.
const GROUND_ACCEL := 12.0
const GROUND_DECEL := 14.0
const AIR_ACCEL := 2.5

# Jumping: rising gravity is gentler than falling gravity, so jumps feel floaty
# at the top and land with weight. Letting go of Space early cuts the jump short.
const JUMP_HEIGHT := 1.15
const RISE_GRAVITY := 13.0
const FALL_GRAVITY := 22.0
const JUMP_CUT := 0.45
const MAX_FALL_SPEED := 40.0
# Grace windows: you can still jump just after running off an edge, and a
# Space press just before landing still counts.
const COYOTE_TIME := 0.12
const JUMP_BUFFER := 0.13

const SLIDE_MIN_SPEED := 6.0
const SLIDE_BOOST := 2.6
const SLIDE_FRICTION := 4.0
const SLIDE_MAX_TIME := 1.2
const SLIDE_COOLDOWN := 0.5

const STAND_HEIGHT := 1.8
const CROUCH_HEIGHT := 1.1
const EYE_STAND := 1.62
const EYE_CROUCH := 0.98
const EYE_SLIDE := 0.82

const BASE_FOV := 75.0
const SPRINT_FOV := 83.0
const SLIDE_FOV := 88.0

const BOB_FREQ := 1.9
const BOB_AMP_Y := 0.045
const BOB_AMP_X := 0.03

@onready var head: Node3D = $Head
@onready var camera: Camera3D = $Head/Camera3D
@onready var collider: CollisionShape3D = $CollisionShape3D

var capsule: CapsuleShape3D

var coyote_timer := 0.0
var jump_buffer_timer := 0.0
var jump_held := false
var jumping := false

var crouching := false
var sliding := false
var slide_timer := 0.0
var slide_cooldown := 0.0
var slide_dir := Vector3.ZERO

var bob_time := 0.0
var last_step_index := 0
var land_dip := 0.0
var land_dip_velocity := 0.0
var cam_roll := 0.0
var was_on_floor := true
var spawn_point := Vector3.ZERO

func _ready() -> void:
	# Each player gets its own copy so crouching never resizes a shared resource.
	capsule = (collider.shape as CapsuleShape3D).duplicate() as CapsuleShape3D
	collider.shape = capsule
	_set_body_height(STAND_HEIGHT)
	head.position.y = EYE_STAND
	camera.fov = BASE_FOV
	floor_snap_length = 0.35
	floor_max_angle = deg_to_rad(48.0)
	spawn_point = global_position
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		var sens: float = MOUSE_SENSITIVITY * Settings.mouse_sensitivity
		rotate_y(-event.relative.x * sens)
		head.rotation.x = clampf(head.rotation.x - event.relative.y * sens,
			deg_to_rad(-89.0), deg_to_rad(89.0))
	elif event is InputEventMouseButton and event.pressed:
		if Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED and not get_tree().paused:
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	elif event is InputEventKey and not event.echo and event.physical_keycode == KEY_SPACE:
		# Track Space from its own events so the press and "still held" can
		# never disagree on the frame the jump starts.
		jump_held = event.pressed
		if event.pressed:
			jump_buffer_timer = JUMP_BUFFER

func _physics_process(delta: float) -> void:
	var on_floor: bool = is_on_floor()

	coyote_timer = COYOTE_TIME if on_floor else maxf(coyote_timer - delta, 0.0)
	jump_buffer_timer = maxf(jump_buffer_timer - delta, 0.0)
	slide_cooldown = maxf(slide_cooldown - delta, 0.0)

	var input := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_W): input.y -= 1.0
	if Input.is_physical_key_pressed(KEY_S): input.y += 1.0
	if Input.is_physical_key_pressed(KEY_A): input.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D): input.x += 1.0
	input = input.limit_length(1.0)
	var wish_dir: Vector3 = (transform.basis * Vector3(input.x, 0.0, input.y))
	wish_dir.y = 0.0
	if wish_dir.length_squared() > 0.0001:
		wish_dir = wish_dir.normalized()

	var crouch_key: bool = Input.is_physical_key_pressed(KEY_CTRL) \
		or Input.is_physical_key_pressed(KEY_C)
	var sprint_key: bool = Input.is_physical_key_pressed(KEY_SHIFT)
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	var speed: float = horizontal.length()

	# --- slide start / end ---
	if not sliding and crouch_key and not crouching and on_floor \
			and speed >= SLIDE_MIN_SPEED and slide_cooldown <= 0.0:
		sliding = true
		slide_timer = 0.0
		slide_dir = horizontal.normalized()
		var boosted: float = speed + SLIDE_BOOST
		velocity.x = slide_dir.x * boosted
		velocity.z = slide_dir.z * boosted
		speed = boosted
		Sound.play_2d("crouch_up", -10.0)
	if sliding:
		slide_timer += delta
		if not crouch_key or slide_timer > SLIDE_MAX_TIME or speed < CROUCH_SPEED:
			sliding = false
			slide_cooldown = SLIDE_COOLDOWN

	# --- crouch (stays down under a low ceiling) ---
	var want_crouch: bool = crouch_key or sliding
	if want_crouch:
		crouching = true
	elif crouching and _room_to_stand():
		crouching = false
	_set_body_height(CROUCH_HEIGHT if crouching else STAND_HEIGHT)

	# Sprint only counts while pushing forward; in the air it just keeps the
	# speed you took off with.
	var sprinting: bool = sprint_key and not crouching and input.y < 0.0

	# --- horizontal movement ---
	if sliding:
		# Momentum carries the slide; the keys only steer it a little.
		var steer: Vector3 = slide_dir.lerp(wish_dir, 1.0 - exp(-1.5 * delta)) \
			if wish_dir != Vector3.ZERO else slide_dir
		slide_dir = steer.normalized()
		var new_speed: float = maxf(speed - SLIDE_FRICTION * delta, 0.0)
		# Sliding down a slope keeps you going; up a slope slows you faster.
		if on_floor:
			var downhill: float = get_floor_normal().dot(slide_dir)
			new_speed += downhill * 9.0 * delta
		velocity.x = slide_dir.x * new_speed
		velocity.z = slide_dir.z * new_speed
	else:
		var target_speed: float = WALK_SPEED
		if crouching:
			target_speed = CROUCH_SPEED
		elif sprinting:
			target_speed = SPRINT_SPEED
		var target: Vector3 = wish_dir * target_speed
		var rate: float
		if on_floor:
			rate = GROUND_ACCEL if wish_dir != Vector3.ZERO else GROUND_DECEL
		else:
			rate = AIR_ACCEL
		# In the air, never bleed off speed you already had just by holding a key.
		if not on_floor and target.length() < speed and wish_dir != Vector3.ZERO:
			target = wish_dir * speed
		var blended: Vector3 = horizontal.lerp(target, 1.0 - exp(-rate * delta))
		velocity.x = blended.x
		velocity.z = blended.z

	# --- jump ---
	if jump_buffer_timer > 0.0 and coyote_timer > 0.0 and (_room_to_stand() or not crouching):
		velocity.y = sqrt(2.0 * RISE_GRAVITY * JUMP_HEIGHT)
		jump_buffer_timer = 0.0
		coyote_timer = 0.0
		jumping = true
		if sliding:
			sliding = false
			slide_cooldown = SLIDE_COOLDOWN
		Sound.play_2d("jump", -12.0, 0.06)

	# --- gravity ---
	if not on_floor or velocity.y > 0.0:
		if velocity.y > 0.0 and jumping and not jump_held:
			velocity.y *= JUMP_CUT
			jumping = false
		var g: float = RISE_GRAVITY if velocity.y > 0.0 else FALL_GRAVITY
		velocity.y = maxf(velocity.y - g * delta, -MAX_FALL_SPEED)
	if velocity.y <= 0.0:
		jumping = false

	var falling_speed: float = maxf(-velocity.y, 0.0)
	move_and_slide()

	# --- landing ---
	var now_on_floor: bool = is_on_floor()
	if now_on_floor and not was_on_floor and falling_speed > 2.0:
		land_dip_velocity -= clampf(falling_speed * 0.09, 0.0, 1.4)
		if falling_speed > 9.0:
			Sound.play_2d("land_hard", -8.0, 0.05)
		else:
			Sound.play_2d("land_soft", -10.0, 0.05)
	was_on_floor = now_on_floor

	if global_position.y < -40.0:
		global_position = spawn_point
		velocity = Vector3.ZERO

	_update_camera(delta, input, sprinting, now_on_floor)

func _update_camera(delta: float, input: Vector2, sprinting: bool, on_floor: bool) -> void:
	var horizontal_speed: float = Vector2(velocity.x, velocity.z).length()

	# Eye height follows stance smoothly instead of snapping.
	var eye: float = EYE_STAND
	if sliding:
		eye = EYE_SLIDE
	elif crouching:
		eye = EYE_CROUCH

	# Landing dip: a little spring that pushes the view down and lets it recover.
	land_dip_velocity += (-land_dip * 120.0 - land_dip_velocity * 14.0) * delta
	land_dip += land_dip_velocity * delta
	land_dip = clampf(land_dip, -0.35, 0.1)

	# Head bob and footsteps share one clock so steps land on the low point.
	var bob := Vector2.ZERO
	if on_floor and horizontal_speed > 0.6 and not sliding:
		bob_time += delta * horizontal_speed * BOB_FREQ / WALK_SPEED * TAU * 0.5
		var amp: float = clampf(horizontal_speed / WALK_SPEED, 0.0, 1.5)
		if crouching:
			amp *= 0.5
		bob.y = sin(bob_time * 2.0) * BOB_AMP_Y * amp
		bob.x = cos(bob_time) * BOB_AMP_X * amp
		var step_index: int = int(floor((bob_time * 2.0 + PI * 0.5) / TAU))
		if step_index != last_step_index:
			last_step_index = step_index
			var vol: float = -14.0 if crouching else (-7.0 if sprinting else -10.0)
			Sound.play_step("grass", global_position, vol)
	else:
		# Ease back to centre when you stop.
		bob_time = lerpf(bob_time, round(bob_time / PI) * PI, 1.0 - exp(-8.0 * delta))

	head.position.y = lerpf(head.position.y, eye, 1.0 - exp(-12.0 * delta))
	camera.position = Vector3(bob.x, bob.y + land_dip, 0.0)

	# Lean a touch into strafes, more into slides.
	var target_roll: float = -input.x * deg_to_rad(1.6)
	if sliding:
		target_roll = deg_to_rad(-4.0)
	cam_roll = lerpf(cam_roll, target_roll, 1.0 - exp(-8.0 * delta))
	camera.rotation.z = cam_roll

	var target_fov: float = BASE_FOV
	if sliding:
		target_fov = SLIDE_FOV
	elif sprinting and horizontal_speed > WALK_SPEED + 0.5:
		target_fov = SPRINT_FOV
	camera.fov = lerpf(camera.fov, target_fov, 1.0 - exp(-7.0 * delta))

func _set_body_height(h: float) -> void:
	if is_equal_approx(capsule.height, h):
		return
	capsule.height = h
	collider.position.y = h * 0.5

# True if a full-height body would fit here: checks the space between the
# crouched head and a standing head.
func _room_to_stand() -> bool:
	if not crouching:
		return true
	var shape := SphereShape3D.new()
	shape.radius = capsule.radius * 0.95
	var params := PhysicsShapeQueryParameters3D.new()
	params.shape = shape
	params.exclude = [get_rid()]
	params.transform = Transform3D(Basis(), global_position + Vector3.UP * (STAND_HEIGHT - shape.radius))
	return get_world_3d().direct_space_state.intersect_shape(params, 1).is_empty()
