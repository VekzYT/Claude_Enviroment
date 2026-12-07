extends CharacterBody3D

# First-person controller for the open field, tuned to feel like a person on
# foot rather than a camera on wheels.
#
#   WASD      move at a jog; backing up and sidestepping are slower
#   Shift     sprint, forwards only, for as long as your stamina lasts
#   Space     a jump a person could actually make; no steering in the air
#   Ctrl / C  crouch (hold Ctrl, or tap C to stay down)
#
# What makes it feel grounded:
#
#   * Speed builds and bleeds off over a moment instead of snapping, and a
#     sprint has to wind up from a jog.
#   * Hills cost you: slower uphill, a touch quicker down, and climbing while
#     sprinting drains stamina faster.
#   * One gravity, twice Earth's, which is what reads as "weight" on a screen.
#     A jump is half a metre and over in under half a second.
#   * Landing takes speed off and needs a beat before you can jump again, so
#     there is no bunny-hopping across the field.
#   * The body is glued to the ground over crests and dips -- you only leave it
#     when you jump or walk off something.
#
# Physics runs at a fixed 60 Hz. The camera rig is moved every rendered frame
# between the last two physics positions, so the view is smooth on a 144 Hz
# monitor without changing how the movement itself is simulated.

signal woke_up

const MOUSE_SENSITIVITY := 0.0022
const PITCH_LIMIT := deg_to_rad(85.0)

const JOG_SPEED := 3.9
const SPRINT_SPEED := 6.4
const CROUCH_SPEED := 1.7
const BACK_FACTOR := 0.70
const STRAFE_FACTOR := 0.86

const ACCEL := 13.0
const SPRINT_ACCEL := 4.6         # the last stretch from a jog up to a sprint
const DECEL := 15.0
const AIR_ACCEL := 1.2            # barely any steering once your feet leave
const UPHILL_SLOWDOWN := 0.55
const DOWNHILL_BOOST := 0.10

const GRAVITY := 20.0
const JUMP_HEIGHT := 0.52
const JUMP_COOLDOWN := 0.32
const COYOTE_TIME := 0.08
const JUMP_BUFFER := 0.10
const MAX_FALL_SPEED := 50.0

const STAMINA_MAX := 100.0
const SPRINT_DRAIN := 11.0        # per second: about nine seconds flat out
const JUMP_COST := 9.0
const STAMINA_REGEN := 12.0
const REGEN_DELAY := 1.3
const WINDED_UNTIL := 35.0        # once spent, no sprinting until this much is back

const STAND_HEIGHT := 1.8
const CROUCH_HEIGHT := 1.15
const EYE_STAND := 1.62
const EYE_CROUCH := 1.05
# The eyes sit above and ahead of the point the head turns on, as they do on a
# real neck: looking down carries the view forward over your own chest.
const NECK_UP := 0.12
const NECK_FORWARD := 0.08

const BASE_FOV := 72.0
const SPRINT_FOV := 77.0

@onready var rig: Node3D = $Rig
@onready var head: Node3D = $Rig/Head
@onready var camera: Camera3D = $Rig/Head/Camera3D
@onready var collider: CollisionShape3D = $CollisionShape3D

var capsule: CapsuleShape3D
var field: Node = null

# --- state other nodes read (the body, the HUD, the title screen) ---
var controls_enabled := false
var stamina := STAMINA_MAX
var winded := false
var crouching := false
var sprinting := false
var grounded := true
var air_time := 0.0
var stride_phase := 0.0           # advances by PI for every footstep
var move_blend := 0.0             # 0 standing still .. 1 at a jog or faster
var sprint_blend := 0.0
var crouch_blend := 0.0
var air_blend := 0.0
var land_dip := 0.0               # camera spring after a landing, in metres
var exertion := 0.0               # 0 fresh .. 1 spent
var look_delta := Vector2.ZERO    # mouse movement since the body last read it
var waking := false

# --- wake-up pose, tweened by wake_up() ---
var wake_drop := 0.0              # how far below standing eye height
var wake_pitch := 0.0
var wake_roll := 0.0

var coyote := 0.0
var jump_buffer := 0.0
var jump_cooldown := 0.0
var land_slow := 0.0
var regen_wait := 0.0
var crouch_toggle := false
var was_on_floor := true
var land_velocity := 0.0
var breath_clock := 0.0
var cam_roll := 0.0
var last_step := 0
var prev_position := Vector3.ZERO
var curr_position := Vector3.ZERO
var spawn_point := Vector3.ZERO
var wake_tween: Tween = null

func _ready() -> void:
	# Each player gets its own copy so crouching never resizes a shared resource.
	capsule = (collider.shape as CapsuleShape3D).duplicate() as CapsuleShape3D
	collider.shape = capsule
	_set_body_height(STAND_HEIGHT)
	camera.fov = BASE_FOV
	floor_snap_length = 0.45
	floor_max_angle = deg_to_rad(42.0)
	# Slopes are slowed by hand in _physics_process; the engine's own version
	# on top of that would count every hill twice.
	floor_constant_speed = true
	# The rig follows the body by hand (see _process), so it must not also
	# inherit the body's position, or it would move twice.
	rig.top_level = true
	field = get_tree().get_first_node_in_group("field")
	spawn_point = global_position
	snap_camera()

func set_controls_enabled(on: bool) -> void:
	controls_enabled = on
	if on:
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

# Call after moving the player by hand, so the camera does not glide there.
func snap_camera() -> void:
	prev_position = global_position
	curr_position = global_position
	spawn_point = global_position
	rig.global_position = global_position
	rig.global_rotation = Vector3(0.0, global_rotation.y, 0.0)

func _unhandled_input(event: InputEvent) -> void:
	if waking:
		# Anything pressed during the wake-up hurries it along.
		if (event is InputEventKey or event is InputEventMouseButton) and event.is_pressed() \
				and not event.is_echo():
			skip_wake()
		return
	if not controls_enabled:
		return
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		var sens: float = MOUSE_SENSITIVITY * Settings.mouse_sensitivity
		rotate_y(-event.relative.x * sens)
		head.rotation.x = clampf(head.rotation.x - event.relative.y * sens, -PITCH_LIMIT, PITCH_LIMIT)
		look_delta += event.relative * sens
	elif event is InputEventMouseButton and event.pressed:
		if Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED and not get_tree().paused:
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.physical_keycode == KEY_SPACE:
			jump_buffer = JUMP_BUFFER
		elif event.physical_keycode == KEY_C:
			crouch_toggle = not crouch_toggle

# ----------------------------------------------------------------- physics

func _physics_process(delta: float) -> void:
	prev_position = curr_position
	var on_floor: bool = is_on_floor()

	jump_buffer = maxf(jump_buffer - delta, 0.0)
	jump_cooldown = maxf(jump_cooldown - delta, 0.0)
	land_slow = maxf(land_slow - delta, 0.0)
	if on_floor:
		coyote = COYOTE_TIME
		air_time = 0.0
	else:
		coyote = maxf(coyote - delta, 0.0)
		air_time += delta

	var input := Vector2.ZERO
	var want_sprint := false
	var want_crouch := false
	if controls_enabled:
		if Input.is_physical_key_pressed(KEY_W): input.y -= 1.0
		if Input.is_physical_key_pressed(KEY_S): input.y += 1.0
		if Input.is_physical_key_pressed(KEY_A): input.x -= 1.0
		if Input.is_physical_key_pressed(KEY_D): input.x += 1.0
		want_sprint = Input.is_physical_key_pressed(KEY_SHIFT)
		if want_sprint:
			crouch_toggle = false
		want_crouch = Input.is_physical_key_pressed(KEY_CTRL) or crouch_toggle
	input = input.limit_length(1.0)

	# --- stance ---
	if want_crouch and not crouching:
		crouching = true
		Sound.play_2d("crouch_down", -16.0)
	elif not want_crouch and crouching and _room_to_stand():
		crouching = false
		Sound.play_2d("crouch_up", -16.0)
	_set_body_height(CROUCH_HEIGHT if crouching else STAND_HEIGHT)

	var wish: Vector3 = global_transform.basis * Vector3(input.x, 0.0, input.y)
	wish.y = 0.0
	if wish.length_squared() > 0.0001:
		wish = wish.normalized()
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	var speed: float = horizontal.length()

	# --- sprint: forwards, upright, and only while there is breath for it ---
	var pushing_forward: bool = input.y < -0.5 and absf(input.x) < 0.6
	if on_floor:
		sprinting = want_sprint and pushing_forward and not crouching and not winded and stamina > 0.0
	elif not want_sprint:
		sprinting = false

	# --- how fast the legs are being asked to go ---
	var top: float = JOG_SPEED
	if crouching:
		top = CROUCH_SPEED
	elif sprinting:
		top = SPRINT_SPEED
	if input != Vector2.ZERO:
		var n: Vector2 = input.normalized()
		var fwd: float = maxf(-n.y, 0.0)
		var back: float = maxf(n.y, 0.0)
		top *= fwd * fwd + back * back * BACK_FACTOR + n.x * n.x * STRAFE_FACTOR
	var grade := 0.0
	if on_floor and wish != Vector3.ZERO:
		var fn: Vector3 = get_floor_normal()
		# Metres climbed per metre travelled in the direction you are pushing.
		grade = -(fn.x * wish.x + fn.z * wish.z) / maxf(fn.y, 0.3)
		top *= 1.0 - clampf(grade, 0.0, 0.8) * UPHILL_SLOWDOWN + clampf(-grade, 0.0, 0.4) * DOWNHILL_BOOST
	if land_slow > 0.0:
		top *= 0.55

	if on_floor:
		var rate: float = DECEL
		if wish != Vector3.ZERO:
			rate = ACCEL
			if top > JOG_SPEED and speed > JOG_SPEED * 0.92 and horizontal.dot(wish) > 0.0:
				rate = SPRINT_ACCEL
		horizontal = horizontal.move_toward(wish * top, rate * delta)
	elif wish != Vector3.ZERO:
		# A nudge, never a push: you cannot gain speed or turn around mid-air.
		horizontal = (horizontal + wish * AIR_ACCEL * delta).limit_length(maxf(speed, 1.0))
	velocity.x = horizontal.x
	velocity.z = horizontal.z

	# --- jump ---
	if jump_buffer > 0.0 and coyote > 0.0 and jump_cooldown <= 0.0:
		jump_buffer = 0.0
		if crouching:
			# From a crouch, the first press just stands you up.
			crouch_toggle = false
		else:
			var spring: float = 1.0 if stamina >= JUMP_COST else 0.8
			velocity.y = sqrt(2.0 * GRAVITY * JUMP_HEIGHT) * spring
			coyote = 0.0
			on_floor = false
			stamina = maxf(stamina - JUMP_COST, 0.0)
			regen_wait = REGEN_DELAY
			Sound.play_2d("jump", -14.0, 0.06)

	# --- gravity: off while standing on something, so crests cannot launch you ---
	if on_floor and velocity.y <= 0.0:
		velocity.y = 0.0
	else:
		velocity.y = maxf(velocity.y - GRAVITY * delta, -MAX_FALL_SPEED)

	var fall_speed: float = maxf(-velocity.y, 0.0)
	var was_airborne_for: float = air_time
	move_and_slide()

	var now_on_floor: bool = is_on_floor()
	if now_on_floor and not was_on_floor and (was_airborne_for > 0.12 or fall_speed > 3.0):
		_land(fall_speed)
	was_on_floor = now_on_floor
	grounded = now_on_floor

	_update_stamina(delta, grade, Vector2(velocity.x, velocity.z).length())

	if global_position.y < -60.0:
		global_position = spawn_point
		velocity = Vector3.ZERO
		snap_camera()
	curr_position = global_position

func _land(fall_speed: float) -> void:
	land_velocity -= clampf(fall_speed * 0.10, 0.15, 1.5)
	jump_cooldown = JUMP_COOLDOWN
	if fall_speed > 4.0:
		# Coming down hard costs momentum and a moment to gather yourself.
		var keep: float = clampf(1.0 - (fall_speed - 4.0) * 0.07, 0.45, 1.0)
		velocity.x *= keep
		velocity.z *= keep
		land_slow = clampf((fall_speed - 4.0) * 0.05, 0.0, 0.45)
	if fall_speed > 8.0:
		Sound.play_2d("land_hard", -8.0, 0.05)
	else:
		Sound.play_2d("land_soft", -12.0, 0.05)

func _update_stamina(delta: float, grade: float, speed: float) -> void:
	if sprinting and speed > JOG_SPEED + 0.3:
		stamina -= SPRINT_DRAIN * (1.0 + clampf(grade, 0.0, 0.6) * 1.6) * delta
		regen_wait = REGEN_DELAY
	else:
		regen_wait = maxf(regen_wait - delta, 0.0)
		if regen_wait <= 0.0:
			# Standing still gets your breath back quicker than jogging on.
			stamina += STAMINA_REGEN * (1.5 if speed < 0.5 else 1.0) * delta
	stamina = clampf(stamina, 0.0, STAMINA_MAX)
	if stamina <= 0.0 and not winded:
		winded = true
		sprinting = false
		Sound.play_2d("winded", -9.0, 0.03)
	elif winded and stamina >= WINDED_UNTIL:
		winded = false

func _set_body_height(h: float) -> void:
	if is_equal_approx(capsule.height, h):
		return
	capsule.height = h
	collider.position.y = h * 0.5

# True if a full-height body would fit here: checks the space a standing head
# would move up into.
func _room_to_stand() -> bool:
	var shape := SphereShape3D.new()
	shape.radius = capsule.radius * 0.95
	var params := PhysicsShapeQueryParameters3D.new()
	params.shape = shape
	params.exclude = [get_rid()]
	params.transform = Transform3D(Basis(), global_position + Vector3.UP * (STAND_HEIGHT - shape.radius))
	return get_world_3d().direct_space_state.intersect_shape(params, 1).is_empty()

# ------------------------------------------------------------------ camera

func _process(delta: float) -> void:
	# Slide the rig between the last two physics positions. Turning is applied
	# straight away: mouse look should never wait for a physics tick.
	rig.global_position = prev_position.lerp(curr_position, Engine.get_physics_interpolation_fraction())
	rig.global_rotation = Vector3(0.0, global_rotation.y, 0.0)

	var speed: float = Vector2(velocity.x, velocity.z).length()
	var ease_fast: float = 1.0 - exp(-10.0 * delta)
	var ease_slow: float = 1.0 - exp(-5.0 * delta)
	move_blend = lerpf(move_blend, clampf(speed / JOG_SPEED, 0.0, 1.0) if grounded else 0.0, ease_fast)
	if grounded:
		sprint_blend = lerpf(sprint_blend,
			clampf((speed - JOG_SPEED) / (SPRINT_SPEED - JOG_SPEED), 0.0, 1.0), ease_slow)
	crouch_blend = lerpf(crouch_blend, 1.0 if crouching else 0.0, 1.0 - exp(-9.0 * delta))
	air_blend = lerpf(air_blend, 0.0 if grounded else 1.0, 1.0 - exp(-12.0 * delta))
	exertion = lerpf(exertion, 1.0 - stamina / STAMINA_MAX, 1.0 - exp(-2.0 * delta))

	# Stride: the faster you go, the longer the step, the way legs really work.
	if grounded and speed > 0.35:
		var step_length: float = 0.55 + 0.21 * speed
		if crouching:
			step_length *= 0.75
		stride_phase += speed * delta / step_length * PI
		var step: int = int(stride_phase / PI)
		if step != last_step:
			last_step = step
			_footstep(speed)

	# Landing: a damped spring that dips the view and lets it recover.
	land_velocity += (-land_dip * 140.0 - land_velocity * 16.0) * delta
	land_dip = clampf(land_dip + land_velocity * delta, -0.32, 0.06)

	var crouch_ease: float = crouch_blend * crouch_blend * (3.0 - 2.0 * crouch_blend)
	var eye: float = lerpf(EYE_STAND, EYE_CROUCH, crouch_ease) - wake_drop

	# Head bob. The low point lands on each footfall and the head sways toward
	# whichever foot is planted; all of it stays small enough to feel, not see.
	var bob_scale: float = move_blend * lerpf(1.0, 0.55, crouch_blend)
	var bob_y: float = -cos(stride_phase * 2.0) * lerpf(0.016, 0.040, sprint_blend) * bob_scale
	var bob_x: float = sin(stride_phase) * lerpf(0.010, 0.020, sprint_blend) * bob_scale
	var bob_pitch: float = cos(stride_phase * 2.0) * deg_to_rad(lerpf(0.12, 0.38, sprint_blend)) * bob_scale
	var bob_roll: float = sin(stride_phase) * deg_to_rad(lerpf(0.25, 0.65, sprint_blend)) * bob_scale

	# Breathing: barely there when rested, heavy when you have run yourself out.
	breath_clock += delta * lerpf(1.5, 3.4, exertion)
	var breath: float = sin(breath_clock) * lerpf(0.0022, 0.011, exertion * exertion)

	# A slight lean into sidesteps.
	var side_speed: float = velocity.dot(global_transform.basis.x)
	cam_roll = lerpf(cam_roll, -side_speed / JOG_SPEED * deg_to_rad(1.1), 1.0 - exp(-8.0 * delta))

	head.position = Vector3(0.0, eye - NECK_UP, 0.0)
	camera.position = Vector3(bob_x, NECK_UP + bob_y + land_dip + breath, -NECK_FORWARD)
	camera.rotation = Vector3(bob_pitch + wake_pitch + land_dip * 0.25, 0.0, cam_roll + bob_roll + wake_roll)
	camera.fov = lerpf(camera.fov, lerpf(BASE_FOV, SPRINT_FOV, sprint_blend), 1.0 - exp(-6.0 * delta))

func _footstep(speed: float) -> void:
	var surface := "grass"
	if field != null and float(field.call("path_distance", global_position.x, global_position.z)) < 1.3:
		surface = "dirt"
	var volume: float = lerpf(-15.0, -6.5, clampf(speed / SPRINT_SPEED, 0.0, 1.0))
	if crouching:
		volume -= 5.0
	Sound.play_step(surface, global_position, volume)

# ----------------------------------------------------------------- wake-up

# Puts the view flat on its back in the grass, looking up. wake_up() then gets
# the player to their feet.
func lie_down() -> void:
	waking = true
	controls_enabled = false
	head.rotation.x = 0.0
	wake_drop = EYE_STAND - 0.26
	wake_pitch = deg_to_rad(72.0)
	wake_roll = deg_to_rad(-10.0)

func wake_up() -> void:
	if wake_tween != null:
		wake_tween.kill()
	var t: Tween = create_tween()
	wake_tween = t
	t.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	# Lie there a moment, head rolling toward level as you come round.
	t.tween_property(self, "wake_roll", deg_to_rad(-3.0), 1.8)
	# Sit up.
	t.tween_property(self, "wake_pitch", deg_to_rad(-6.0), 1.7)
	t.parallel().tween_property(self, "wake_drop", EYE_STAND - 0.92, 1.7)
	t.parallel().tween_property(self, "wake_roll", 0.0, 1.4)
	t.tween_interval(0.3)
	# Lean forward, get the feet under you, and stand.
	t.tween_property(self, "wake_pitch", deg_to_rad(-16.0), 0.55)
	t.parallel().tween_property(self, "wake_drop", EYE_STAND - 1.08, 0.55)
	t.tween_property(self, "wake_drop", 0.0, 1.15)
	t.parallel().tween_property(self, "wake_pitch", 0.0, 1.25)
	t.tween_callback(_finish_wake)

func skip_wake() -> void:
	if not waking:
		return
	if wake_tween != null:
		wake_tween.kill()
	var t: Tween = create_tween()
	wake_tween = t
	t.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.tween_property(self, "wake_drop", 0.0, 0.7)
	t.parallel().tween_property(self, "wake_pitch", 0.0, 0.7)
	t.parallel().tween_property(self, "wake_roll", 0.0, 0.5)
	t.tween_callback(_finish_wake)

func _finish_wake() -> void:
	if not waking:
		return
	waking = false
	wake_drop = 0.0
	wake_pitch = 0.0
	wake_roll = 0.0
	set_controls_enabled(true)
	woke_up.emit()
