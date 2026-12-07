extends Node3D

# Builds the meadow the game opens in.
#
# A 300 m clearing of small rolling hills ringed by forest, in late-afternoon
# light: a footpath winds from where you wake up, over the hill with the big
# oak, and off into the trees. Everything is generated here at load from one
# seed, so the scene file stays tiny and the field rebuilds identically.
#
# What lives in this file:
#
#   terrain    a height grid (1 m cells), the mesh in 64 m tiles, collision
#   surfacing  a per-metre tint and grass-cover grid shared by ground and grass
#   grass      MultiMesh chunks streamed in around whichever camera is active
#   planting   trees, forest edge, bushes, boulders and wildflowers
#   sky        sun, sky shader, cloud deck, fog and the Environment
#
# The tree, bark, bush, rock and flower meshes are the forest level's own --
# see _build_planting().

const SEED := 7310

const SIZE := 384.0
const RES := 385                  # height samples per side
const HALF := SIZE * 0.5
const TILE := 64                  # ground mesh tile, in cells

# The open meadow runs out to MEADOW_RADIUS; the invisible wall stands just
# inside the first row of trunks, so the edge of the world is "the forest is
# too thick here" rather than a pane of glass in an empty field.
const MEADOW_RADIUS := 150.0
const WALL_RADIUS := 161.0

const SPAWN := Vector2(0.0, 0.0)
const SPAWN_LOOK_AT := Vector2(16.0, -90.0)
const OAK_HILL := Vector2(34.0, -92.0)
const OAK_POS := Vector2(37.5, -95.5)

# Direction *towards* the sun. Low and ahead-left of the spawn view, so you
# wake up looking into the light with the oak's shadow reaching toward you.
const SUN_DIR := Vector3(-0.30, 0.36, -0.88)

# Hills and hollows placed by hand on top of the noise: [centre, height, spread].
const KNOLLS := [
	[Vector2(34.0, -92.0), 8.0, 25.0],
	[Vector2(-78.0, -34.0), 5.5, 21.0],
	[Vector2(68.0, 44.0), 4.5, 19.0],
	[Vector2(-40.0, 72.0), -3.0, 26.0],
	[Vector2(-24.0, -122.0), 3.5, 17.0],
	[Vector2(96.0, -40.0), 4.0, 20.0],
]

# The path runs the whole way across, forest to forest, passing a few steps to
# the right of where you wake up.
const PATH_POINTS := [
	Vector2(6.0, 190.0), Vector2(9.0, 150.0), Vector2(2.0, 112.0), Vector2(8.0, 74.0),
	Vector2(3.0, 40.0), Vector2(5.5, 16.0), Vector2(4.5, -4.0),
	Vector2(6.0, -22.0), Vector2(-5.0, -44.0), Vector2(2.0, -66.0),
	Vector2(19.0, -80.0), Vector2(32.0, -88.0), Vector2(44.0, -100.0), Vector2(38.0, -120.0),
	Vector2(22.0, -138.0), Vector2(14.0, -160.0), Vector2(10.0, -190.0),
]
const PATH_HALF_WIDTH := 0.9

const GRASS_CHUNK := 16.0
const GRASS_NEAR_END := 34.0      # the dense, fine-bladed set
const GRASS_FAR_END := 86.0       # the thinner, coarser set that carries the distance
const GRASS_CARPET_END := 15.0    # short fine grass that fills in right around you
const GRASS_CARPET_CELLS := 44    # ~7.5 per square metre, but only on the nearest few chunks
const GRASS_NEAR_CELLS := 24      # tufts per chunk side: ~2.2 per square metre
const GRASS_FAR_CELLS := 18       # ~1.3 per square metre
const FLOWER_TRIES := 110

const FLOWER_COLORS: Array[Color] = [
	Color(1.00, 1.00, 0.94), Color(1.00, 0.84, 0.22), Color(0.80, 0.62, 0.95),
	Color(0.95, 0.38, 0.30), Color(0.98, 0.72, 0.82),
]

const FOREST_SCRIPT := preload("res://scripts/forest_scatter.gd")

var heights := PackedFloat32Array()
var tints := PackedColorArray()   # rgb: grass tint (sRGB), a: grass cover 0..1
var path_dist := PackedFloat32Array()

var broad := FastNoiseLite.new()
var hills := FastNoiseLite.new()
var fine := FastNoiseLite.new()
var patch := FastNoiseLite.new()
var moist := FastNoiseLite.new()
var bloom := FastNoiseLite.new()
var bloom_kind := FastNoiseLite.new()
var rng := RandomNumberGenerator.new()

var sun: DirectionalLight3D
var environment: Environment

var grass_carpet_mesh: ArrayMesh
var grass_carpet_mat: ShaderMaterial
var carpets: Dictionary = {}      # Vector2i -> MultiMeshInstance3D
var carpet_pending: Array[Vector2i] = []
var grass_near_mesh: ArrayMesh
var grass_far_mesh: ArrayMesh
var grass_near_mat: ShaderMaterial
var grass_far_mat: ShaderMaterial
var flower_mesh: Mesh
var flower_mat: ShaderMaterial
var grass_root: Node3D
var chunks: Dictionary = {}       # Vector2i -> Node3D
var pending: Array[Vector2i] = []
var last_focus := Vector3(INF, 0.0, 0.0)

var motes: GPUParticles3D
var player: Node3D

func _ready() -> void:
	add_to_group("field")
	rng.seed = SEED
	_setup_noise()
	_build_heights()
	_build_path_grid()
	_build_tints()
	_build_ground()
	_build_sky()
	_build_clouds()
	_build_planting()
	_build_grass_resources()
	_build_bounds()
	_build_motes()
	_build_wind_bed()

	player = get_node_or_null("../Player") as Node3D
	if player != null:
		player.global_position = spawn_position()
		player.rotation.y = spawn_yaw()

func spawn_position() -> Vector3:
	return Vector3(SPAWN.x, height_at(SPAWN.x, SPAWN.y) + 0.02, SPAWN.y)

# Yaw that faces the player from the spawn toward the oak hill.
func spawn_yaw() -> float:
	var d: Vector2 = SPAWN_LOOK_AT - SPAWN
	return atan2(-d.x, -d.y)

func ground_point(p: Vector2, lift: float = 0.0) -> Vector3:
	return Vector3(p.x, height_at(p.x, p.y) + lift, p.y)

# ------------------------------------------------------------------- noise

func _setup_noise() -> void:
	var table := [
		[broad, 0, 0.0058, 2], [hills, 1, 0.021, 2], [fine, 2, 0.11, 1],
		[patch, 3, 0.019, 3], [moist, 4, 0.0065, 2], [bloom, 5, 0.028, 2],
		[bloom_kind, 6, 0.011, 1],
	]
	for row in table:
		var n: FastNoiseLite = row[0]
		n.seed = SEED + int(row[1]) * 101
		n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n.frequency = float(row[2])
		n.fractal_octaves = int(row[3])

# ----------------------------------------------------------------- terrain

# The height the noise and the hand-placed hills give at a point. Only used to
# fill the grid; everything else asks height_at(), which reads the grid.
func _raw_height(x: float, z: float) -> float:
	var h: float = broad.get_noise_2d(x, z) * 3.0 + hills.get_noise_2d(x, z) * 2.3 \
		+ fine.get_noise_2d(x, z) * 0.10
	for k in KNOLLS:
		var c: Vector2 = k[0]
		var spread: float = k[2]
		var d2: float = (x - c.x) * (x - c.x) + (z - c.y) * (z - c.y)
		h += float(k[1]) * exp(-d2 / (2.0 * spread * spread))
	# A calm patch to wake up on: the hills are damped, not flattened.
	var from_spawn: float = Vector2(x - SPAWN.x, z - SPAWN.y).length()
	h *= lerpf(0.3, 1.0, smoothstep(5.0, 32.0, from_spawn))
	# The ground climbs a little as it runs in under the trees.
	var r: float = Vector2(x, z).length()
	h += smoothstep(MEADOW_RADIUS - 12.0, HALF + 30.0, r) * 6.0
	return h

func _build_heights() -> void:
	heights.resize(RES * RES)
	for j in RES:
		var z: float = -HALF + float(j)
		var row: int = j * RES
		for i in RES:
			heights[row + i] = _raw_height(-HALF + float(i), z)

func _grid_index(x: float, z: float) -> int:
	var ix: int = clampi(int(round(x + HALF)), 0, RES - 1)
	var iz: int = clampi(int(round(z + HALF)), 0, RES - 1)
	return iz * RES + ix

# Ground height anywhere on the field, bilinear between grid samples.
func height_at(x: float, z: float) -> float:
	var fx: float = clampf(x + HALF, 0.0, SIZE - 0.001)
	var fz: float = clampf(z + HALF, 0.0, SIZE - 0.001)
	var ix: int = int(fx)
	var iz: int = int(fz)
	var tx: float = fx - float(ix)
	var tz: float = fz - float(iz)
	var i: int = iz * RES + ix
	return lerpf(lerpf(heights[i], heights[i + 1], tx),
		lerpf(heights[i + RES], heights[i + RES + 1], tx), tz)

func normal_at(x: float, z: float) -> Vector3:
	return Vector3(height_at(x - 1.0, z) - height_at(x + 1.0, z), 2.0,
		height_at(x, z - 1.0) - height_at(x, z + 1.0)).normalized()

# ------------------------------------------------------------------- path

# The footpath as a smooth curve through PATH_POINTS, sampled every half metre.
func path_samples() -> PackedVector2Array:
	var out := PackedVector2Array()
	var n: int = PATH_POINTS.size()
	for i in n - 1:
		var p0: Vector2 = PATH_POINTS[maxi(i - 1, 0)]
		var p1: Vector2 = PATH_POINTS[i]
		var p2: Vector2 = PATH_POINTS[i + 1]
		var p3: Vector2 = PATH_POINTS[mini(i + 2, n - 1)]
		var steps: int = maxi(2, int(p1.distance_to(p2) * 2.0))
		for s in steps:
			var t: float = float(s) / float(steps)
			out.append(p1.cubic_interpolate(p2, p0, p3, t))
	out.append(PATH_POINTS[n - 1])
	return out

# Distance from every grid cell to the path, so "how close is the path" is one
# array read for the tinting, the grass and the planting.
func _build_path_grid() -> void:
	path_dist.resize(RES * RES)
	path_dist.fill(99.0)
	var reach := 6
	for p in path_samples():
		var cx: int = int(round(p.x + HALF))
		var cz: int = int(round(p.y + HALF))
		for dz in range(-reach, reach + 1):
			var iz: int = cz + dz
			if iz < 0 or iz >= RES:
				continue
			for dx in range(-reach, reach + 1):
				var ix: int = cx + dx
				if ix < 0 or ix >= RES:
					continue
				var d: float = Vector2(float(ix) - HALF, float(iz) - HALF).distance_to(p)
				var i: int = iz * RES + ix
				if d < path_dist[i]:
					path_dist[i] = d

func path_distance(x: float, z: float) -> float:
	return path_dist[_grid_index(x, z)]

# --------------------------------------------------------------- surfacing

func _build_tints() -> void:
	tints.resize(RES * RES)
	var lush := Color(0.17, 0.33, 0.09)
	var meadow := Color(0.27, 0.41, 0.12)
	var dry := Color(0.47, 0.47, 0.19)
	var shade := Color(0.13, 0.22, 0.08)
	for j in RES:
		var z: float = -HALF + float(j)
		for i in RES:
			var x: float = -HALF + float(i)
			var idx: int = j * RES + i
			var p: float = patch.get_noise_2d(x, z) * 0.5 + 0.5
			var m: float = moist.get_noise_2d(x, z) * 0.5 + 0.5
			# Crowns of the small hills dry out; the dips between them stay green.
			var crown: float = clampf(hills.get_noise_2d(x, z) * 0.9 + 0.5, 0.0, 1.0)
			var c: Color = lush.lerp(meadow, smoothstep(0.2, 0.75, p * 0.55 + crown * 0.45))
			c = c.lerp(dry, smoothstep(0.58, 0.92, m * 0.45 + crown * 0.4 + p * 0.25) * 0.8)

			var cover: float = smoothstep(PATH_HALF_WIDTH, PATH_HALF_WIDTH + 1.5,
				path_dist[idx] + fine.get_noise_2d(x * 2.0, z * 2.0) * 0.5)
			# Under the trees the grass thins and darkens.
			var r: float = Vector2(x, z).length()
			var wooded: float = smoothstep(MEADOW_RADIUS + 2.0, MEADOW_RADIUS + 22.0, r)
			c = c.lerp(shade, wooded * 0.8)
			cover *= lerpf(1.0, 0.45, wooded)
			tints[idx] = Color(c.r, c.g, c.b, cover)

func tint_at(x: float, z: float) -> Color:
	return tints[_grid_index(x, z)]

func _build_ground() -> void:
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/field_ground.gdshader") as Shader
	for slot in ["albedo", "normal", "rough"]:
		mat.set_shader_parameter("grass_" + slot, load("res://textures/grass_%s.jpg" % slot))
		mat.set_shader_parameter("path_" + slot, load("res://textures/path_%s.jpg" % slot))

	var ground := Node3D.new()
	ground.name = "Ground"
	add_child(ground)

	var tiles: int = (RES - 1) / TILE
	var side: int = TILE + 1
	for tj in tiles:
		for ti in tiles:
			var verts := PackedVector3Array()
			var normals := PackedVector3Array()
			var colors := PackedColorArray()
			verts.resize(side * side)
			normals.resize(side * side)
			colors.resize(side * side)
			for j in side:
				var gj: int = tj * TILE + j
				for i in side:
					var gi: int = ti * TILE + i
					var g: int = gj * RES + gi
					var hl: float = heights[gj * RES + maxi(gi - 1, 0)]
					var hr: float = heights[gj * RES + mini(gi + 1, RES - 1)]
					var hd: float = heights[maxi(gj - 1, 0) * RES + gi]
					var hu: float = heights[mini(gj + 1, RES - 1) * RES + gi]
					var v: int = j * side + i
					verts[v] = Vector3(-HALF + float(gi), heights[g], -HALF + float(gj))
					normals[v] = Vector3(hl - hr, 2.0, hd - hu).normalized()
					colors[v] = tints[g]
			var indices := PackedInt32Array()
			indices.resize(TILE * TILE * 6)
			var k := 0
			for j in TILE:
				for i in TILE:
					var a: int = j * side + i
					var b: int = a + 1
					var c: int = a + side
					var d: int = c + 1
					indices[k] = a
					indices[k + 1] = b
					indices[k + 2] = c
					indices[k + 3] = b
					indices[k + 4] = d
					indices[k + 5] = c
					k += 6
			var arrays := []
			arrays.resize(Mesh.ARRAY_MAX)
			arrays[Mesh.ARRAY_VERTEX] = verts
			arrays[Mesh.ARRAY_NORMAL] = normals
			arrays[Mesh.ARRAY_COLOR] = colors
			arrays[Mesh.ARRAY_INDEX] = indices
			var mesh := ArrayMesh.new()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			mesh.surface_set_material(0, mat)
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			ground.add_child(mi)

	var body := StaticBody3D.new()
	body.name = "GroundBody"
	var shape := HeightMapShape3D.new()
	shape.map_width = RES
	shape.map_depth = RES
	shape.map_data = heights
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	add_child(body)

# --------------------------------------------------------------------- sky

func _noise_texture(seed_value: int, frequency: float, octaves: int, size: int) -> ImageTexture:
	var n := FastNoiseLite.new()
	n.seed = seed_value
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = frequency
	n.fractal_octaves = octaves
	var img: Image = n.get_seamless_image(size, size)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)

func _build_sky() -> void:
	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	add_child(sun)
	sun.look_at_from_position(SUN_DIR.normalized() * 100.0, Vector3.ZERO, Vector3.UP)
	sun.light_color = Color(1.0, 0.80, 0.58)
	sun.light_energy = 1.5
	sun.light_angular_distance = 0.4
	sun.shadow_enabled = true
	sun.shadow_blur = 1.4
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 150.0
	sun.directional_shadow_blend_splits = true

	var sky_mat := ShaderMaterial.new()
	sky_mat.shader = load("res://shaders/field_sky.gdshader") as Shader
	var sky := Sky.new()
	sky.sky_material = sky_mat

	environment = Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_sky_contribution = 1.0
	environment.ambient_light_energy = 0.8
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.tonemap_exposure = 0.95
	environment.tonemap_white = 6.0
	environment.ssao_enabled = true
	environment.ssao_radius = 0.8
	environment.ssao_intensity = 1.4
	environment.glow_enabled = true
	environment.glow_intensity = 0.55
	environment.glow_bloom = 0.06
	environment.glow_hdr_threshold = 1.1
	# Haze that takes its colour from the sky behind it, so the far treeline
	# sinks into the horizon and warms up toward the sun.
	environment.fog_enabled = true
	environment.fog_light_color = Color(0.84, 0.70, 0.54)
	environment.fog_sun_scatter = 0.25
	environment.fog_density = 0.0011
	environment.fog_aerial_perspective = 0.7
	environment.fog_sky_affect = 0.0
	environment.adjustment_enabled = true
	environment.adjustment_contrast = 1.06
	environment.adjustment_saturation = 1.08

	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = environment
	add_child(we)

func _build_clouds() -> void:
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/field_clouds.gdshader") as Shader
	mat.set_shader_parameter("noise_tex", _noise_texture(SEED + 900, 0.007, 5, 512))
	mat.set_shader_parameter("sun_xz", Vector2(SUN_DIR.x, SUN_DIR.z))
	var plane := PlaneMesh.new()
	plane.size = Vector2(13000.0, 13000.0)
	plane.material = mat
	var mi := MeshInstance3D.new()
	mi.name = "Clouds"
	mi.mesh = plane
	mi.position.y = 620.0
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 1000.0
	add_child(mi)

# ---------------------------------------------------------------- planting

# One MultiMesh's worth of instances, gathered before it is committed.
class Batch:
	var mesh: Mesh
	var material: Material
	var shadows := true
	var xf: Array[Transform3D] = []
	var col: Array[Color] = []

func _commit(batch: Batch, node_name: String, parent: Node3D) -> void:
	if batch.xf.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = batch.mesh
	mm.instance_count = batch.xf.size()
	for i in batch.xf.size():
		mm.set_instance_transform(i, batch.xf[i])
		mm.set_instance_color(i, batch.col[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.name = node_name
	mmi.multimesh = mm
	mmi.material_override = batch.material
	if not batch.shadows:
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mmi)

func _lean(max_tilt: float) -> Basis:
	var tilt_dir: float = rng.randf_range(0.0, TAU)
	return Basis(Vector3(cos(tilt_dir), 0.0, sin(tilt_dir)), rng.randf_range(0.0, max_tilt)) \
		* Basis(Vector3.UP, rng.randf_range(0.0, TAU))

func _scaled(rot: Basis, s: Vector3) -> Basis:
	return rot * Basis.IDENTITY.scaled(s)

func _build_planting() -> void:
	# The forest level already knows how to build convincing trees, bushes,
	# boulders and flowers out of code. Rather than copy three hundred lines of
	# mesh building, this borrows its script as a library: an instance that is
	# never added to the scene, so its _ready (which would scatter a whole
	# forest) never runs, and only the mesh and material makers are called.
	var lib: Node3D = FOREST_SCRIPT.new()

	var bark: Material = lib._bark_material(Color(0.70, 0.65, 0.58, 1.0), Vector2(1.0, 2.4), 0.95)
	var trunks: Array[Batch] = []
	for v in lib.TRUNK_VARIANTS:
		var b := Batch.new()
		b.mesh = lib._trunk_variant_mesh(v)
		b.material = bark
		trunks.append(b)

	var leaf_bases: Array[Color] = [
		Color(0.185, 0.265, 0.128), Color(0.205, 0.285, 0.125), Color(0.168, 0.246, 0.120),
		Color(0.198, 0.278, 0.138), Color(0.176, 0.256, 0.124),
	]
	var leaf_tips: Array[Color] = [
		Color(0.370, 0.460, 0.205), Color(0.405, 0.490, 0.212), Color(0.345, 0.435, 0.198),
		Color(0.390, 0.478, 0.225), Color(0.378, 0.466, 0.210),
	]
	var crowns: Array[Batch] = []
	for v in lib.BROADLEAF_VARIANTS:
		var b := Batch.new()
		b.mesh = lib._broadleaf_crown_mesh(v)
		b.material = lib._leaf_material(leaf_bases[v], leaf_tips[v], 1.0,
			0.085 + float(v) * 0.006, 1.05 + float(v) * 0.07, 0.055)
		crowns.append(b)

	var fir_bases: Array[Color] = [
		Color(0.130, 0.215, 0.118), Color(0.150, 0.245, 0.132), Color(0.118, 0.196, 0.112),
		Color(0.168, 0.265, 0.142), Color(0.140, 0.228, 0.124),
	]
	var fir_tips: Array[Color] = [
		Color(0.270, 0.380, 0.180), Color(0.300, 0.415, 0.198), Color(0.245, 0.345, 0.168),
		Color(0.330, 0.440, 0.215), Color(0.285, 0.395, 0.190),
	]
	var firs: Array[Batch] = []
	var fir_aspect: Array[float] = []
	for v in lib.CONIFER_VARIANTS:
		var b := Batch.new()
		b.mesh = lib._conifer_canopy_mesh(v)
		b.material = lib._leaf_material(fir_bases[v], fir_tips[v], lib.CONIFER_ASPECT[v],
			0.05 + float(v) * 0.008, 0.85 + float(v) * 0.06, 0.030)
		firs.append(b)
		fir_aspect.append(lib.CONIFER_ASPECT[v])

	var bushes := Batch.new()
	bushes.mesh = lib._deform(lib._sphere_source(10, 6), 0.34, 1.9, 6614, 0.85)
	bushes.material = lib._foliage_material(Color(0.150, 0.250, 0.105, 1.0),
		Color(0.330, 0.440, 0.170, 1.0), 1.0, 0.07, 1.35)
	bushes.shadows = false

	var rock_mat: Material = lib._rock_material()
	var rocks: Array[Batch] = []
	for spec in [[10, 6, 0.38, 1.5, 1201, 0.72], [9, 5, 0.46, 2.2, 4409, 0.60], [11, 7, 0.32, 1.1, 8836, 0.82]]:
		var b := Batch.new()
		b.mesh = lib._deform(lib._sphere_source(spec[0], spec[1]), spec[2], spec[3], spec[4], spec[5])
		b.material = rock_mat
		rocks.append(b)

	lib.free()

	var solid := StaticBody3D.new()
	solid.name = "Solid"
	add_child(solid)

	# --- the oak on the hill, and the meadow's own trees ---
	_plant_broadleaf(OAK_POS, 18.0, trunks, crowns, solid, true)

	var groves := [
		[Vector2(-55.0, -72.0), 5], [Vector2(72.0, -18.0), 4], [Vector2(-92.0, 22.0), 4],
		[Vector2(42.0, 82.0), 5], [Vector2(-28.0, 112.0), 4], [Vector2(98.0, 72.0), 3],
		[Vector2(-112.0, -78.0), 3], [Vector2(-8.0, -104.0), 3],
	]
	var meadow_trees: Array[Vector2] = []
	for g in groves:
		var centre: Vector2 = g[0]
		for _i in int(g[1]):
			var a: float = rng.randf_range(0.0, TAU)
			meadow_trees.append(centre + Vector2(cos(a), sin(a)) * sqrt(rng.randf()) * 11.0)
	for _i in 10:
		var a: float = rng.randf_range(0.0, TAU)
		meadow_trees.append(Vector2(cos(a), sin(a)) * rng.randf_range(40.0, MEADOW_RADIUS - 14.0))
	for p in meadow_trees:
		if p.distance_to(SPAWN) < 30.0 or path_distance(p.x, p.y) < 5.0 \
				or p.distance_to(OAK_POS) < 16.0:
			continue
		_plant_broadleaf(p, rng.randf_range(7.5, 12.5), trunks, crowns, solid, false)
		# Now and then a bush keeps a tree company.
		if rng.randf() < 0.6:
			var a: float = rng.randf_range(0.0, TAU)
			_plant_bush(p + Vector2(cos(a), sin(a)) * rng.randf_range(2.0, 4.5), bushes, 1.0)

	# --- the forest edge: two tight rows, then a thinner stand behind them ---
	for row in [[WALL_RADIUS + 3.0, 4.4], [WALL_RADIUS + 10.0, 6.2]]:
		var radius: float = row[0]
		var count: int = int(TAU * radius / float(row[1]))
		for i in count:
			var a: float = TAU * (float(i) + rng.randf_range(-0.3, 0.3)) / float(count)
			var p := Vector2(cos(a), sin(a)) * (radius + rng.randf_range(-2.2, 2.2))
			# Leave the gap where the path goes into the trees.
			if path_distance(p.x, p.y) > 2.6:
				_plant_forest_tree(p, trunks, crowns, firs, fir_aspect)
	for _i in 1500:
		var p := Vector2(rng.randf_range(-HALF + 3.0, HALF - 3.0), rng.randf_range(-HALF + 3.0, HALF - 3.0))
		var depth: float = p.length() - WALL_RADIUS
		if depth < 15.0 or rng.randf() > lerpf(0.55, 0.3, clampf((depth - 15.0) / 60.0, 0.0, 1.0)) \
				or path_distance(p.x, p.y) < 2.6:
			continue
		_plant_forest_tree(p, trunks, crowns, firs, fir_aspect)
	# Undergrowth along the edge closes the gaps between the trunks.
	var bush_count: int = int(TAU * WALL_RADIUS / 2.3)
	for i in bush_count:
		var a: float = TAU * (float(i) + rng.randf_range(-0.4, 0.4)) / float(bush_count)
		var p := Vector2(cos(a), sin(a)) * (WALL_RADIUS + rng.randf_range(-3.5, 3.0))
		if path_distance(p.x, p.y) > 2.2:
			_plant_bush(p, bushes, 1.5)

	# --- boulders, mostly in small groups ---
	for _g in 16:
		var a: float = rng.randf_range(0.0, TAU)
		var centre := Vector2(cos(a), sin(a)) * rng.randf_range(24.0, MEADOW_RADIUS - 6.0)
		for _i in rng.randi_range(1, 4):
			var b: float = rng.randf_range(0.0, TAU)
			var p: Vector2 = centre + Vector2(cos(b), sin(b)) * rng.randf_range(0.0, 4.5)
			if path_distance(p.x, p.y) < 2.5 or p.distance_to(SPAWN) < 12.0:
				continue
			_plant_rock(p, rng.randf_range(0.35, 1.9), rocks, solid)

	var planting := Node3D.new()
	planting.name = "Planting"
	add_child(planting)
	for i in trunks.size():
		_commit(trunks[i], "Trunks%d" % i, planting)
	for i in crowns.size():
		_commit(crowns[i], "Crowns%d" % i, planting)
	for i in firs.size():
		_commit(firs[i], "Firs%d" % i, planting)
	for i in rocks.size():
		_commit(rocks[i], "Rocks%d" % i, planting)
	_commit(bushes, "Bushes", planting)

# A meadow tree. The forest's crown meshes are a few hundred leaf cards each,
# which is right for a tree seen among a thousand others but turns into a
# handful of giant leaves when one crown is scaled up to fill a big tree. So a
# tree here is several small crowns clustered into one canopy, each on its own
# limb, and the oak on the hill is simply a bigger cluster.
func _plant_broadleaf(p: Vector2, h: float, trunks: Array[Batch], crowns: Array[Batch],
		solid: StaticBody3D, hero: bool) -> void:
	var base := Vector3(p.x, height_at(p.x, p.y) - 0.1, p.y)
	var radius: float = (0.13 + h * 0.016) * (1.45 if hero else 1.0)
	var rot: Basis = _lean(0.0 if hero else 0.06)
	var trunk_h: float = h * (0.40 if hero else 0.48)
	var shade: float = rng.randf_range(0.55, 0.8)
	var bark_tint := Color(shade, shade * 0.92, shade * 0.82)
	var tv: int = rng.randi() % trunks.size()
	trunks[tv].xf.append(Transform3D(_scaled(rot, Vector3(radius, trunk_h, radius)),
		base + rot * Vector3(0.0, trunk_h * 0.5, 0.0)))
	trunks[tv].col.append(bark_tint)

	var canopy: float = h * (0.46 if hero else rng.randf_range(0.27, 0.36))
	var fork: Vector3 = Vector3(0.0, trunk_h * 0.92, 0.0)
	var leaf: float = rng.randf_range(0.82, 1.12)
	var warm: float = rng.randf_range(0.0, 0.7)
	var leaf_tint := Color(leaf * (0.9 + warm * 0.3), leaf, leaf * 0.72)

	# Where each lobe of the canopy sits, relative to the base: [offset, radius].
	var lobes: Array = []
	if hero:
		lobes.append([Vector3(0.0, trunk_h + canopy * 0.62, 0.0), canopy * 0.42])
		for i in 6:
			var a: float = TAU * float(i) / 6.0 + rng.randf_range(-0.25, 0.25)
			lobes.append([Vector3(cos(a) * canopy * 0.56, trunk_h + canopy * rng.randf_range(0.28, 0.42),
				sin(a) * canopy * 0.56), canopy * rng.randf_range(0.36, 0.42)])
		for i in 6:
			var a: float = TAU * (float(i) + 0.5) / 6.0 + rng.randf_range(-0.25, 0.25)
			lobes.append([Vector3(cos(a) * canopy * 0.86, trunk_h + canopy * rng.randf_range(0.02, 0.14),
				sin(a) * canopy * 0.86), canopy * rng.randf_range(0.28, 0.34)])
	else:
		lobes.append([Vector3(0.0, trunk_h + canopy * 0.62, 0.0), canopy * 0.62])
		var around: int = rng.randi_range(3, 4)
		var turn: float = rng.randf_range(0.0, TAU)
		for i in around:
			var a: float = turn + TAU * float(i) / float(around) + rng.randf_range(-0.3, 0.3)
			lobes.append([Vector3(cos(a) * canopy * 0.55, trunk_h + canopy * rng.randf_range(0.18, 0.42),
				sin(a) * canopy * 0.55), canopy * rng.randf_range(0.5, 0.6)])

	for lobe in lobes:
		var at: Vector3 = lobe[0]
		var lr: float = lobe[1]
		var cv: int = rng.randi() % crowns.size()
		var v: float = rng.randf_range(0.9, 1.1)
		crowns[cv].xf.append(Transform3D(
			_scaled(Basis(Vector3.UP, rng.randf_range(0.0, TAU)), Vector3(lr * 2.0, lr * 1.8, lr * 2.0)),
			base + rot * at))
		crowns[cv].col.append(Color(leaf_tint.r * v, leaf_tint.g * v, leaf_tint.b * v))
		# The limb that carries it. Limbs leave the trunk at different heights
		# and bow upward on the way out, so from underneath the tree reads as
		# branches rather than spokes on a wheel.
		var reach: Vector3 = at - fork
		var flat: float = Vector2(reach.x, reach.z).length()
		if flat > 0.5:
			var start := Vector3(0.0, trunk_h * rng.randf_range(0.60, 0.97), 0.0)
			var tip: Vector3 = at - Vector3(0.0, lr * 0.3, 0.0)
			var side := Vector3(-reach.z, 0.0, reach.x).normalized() * rng.randf_range(-0.12, 0.12) * flat
			var elbow: Vector3 = start.lerp(tip, 0.5) + Vector3(0.0, flat * 0.17, 0.0) + side
			_limb(trunks[tv], base, rot, start, elbow, radius * 0.36, bark_tint)
			_limb(trunks[tv], base, rot, elbow, tip, radius * 0.25, bark_tint)
		elif hero:
			# The leader: the trunk carrying on up into the top of the crown.
			_limb(trunks[tv], base, rot, fork, at, radius * 0.55, bark_tint)

	var shape := CylinderShape3D.new()
	shape.radius = radius * 1.05
	shape.height = 8.0
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.position = base + Vector3(0.0, 3.5, 0.0)
	solid.add_child(cs)

# One straight length of branch between two points given relative to the base.
func _limb(batch: Batch, base: Vector3, rot: Basis, from: Vector3, to: Vector3, r: float, tint: Color) -> void:
	var span: Vector3 = to - from
	var length: float = span.length()
	if length < 0.05:
		return
	var limb_rot := Basis(Quaternion(Vector3.UP, span / length))
	batch.xf.append(Transform3D(_scaled(rot * limb_rot, Vector3(r, length * 1.06, r)),
		base + rot * (from + span * 0.5)))
	batch.col.append(tint)

func _plant_forest_tree(p: Vector2, trunks: Array[Batch], crowns: Array[Batch],
		firs: Array[Batch], fir_aspect: Array[float]) -> void:
	if absf(p.x) > HALF - 2.0 or absf(p.y) > HALF - 2.0:
		return
	var base := Vector3(p.x, height_at(p.x, p.y) - 0.1, p.y)
	var rot: Basis = _lean(0.05)
	var tv: int = rng.randi() % trunks.size()
	var shade: float = rng.randf_range(0.6, 0.95)
	if rng.randf() < 0.66:
		var h: float = rng.randf_range(11.0, 22.0)
		var radius: float = 0.10 + h * 0.013
		# Stops short of the tip, so the leader is foliage and not a bare pole.
		trunks[tv].xf.append(Transform3D(_scaled(rot, Vector3(radius, h * 0.9, radius)),
			base + rot * Vector3(0.0, h * 0.45, 0.0)))
		trunks[tv].col.append(Color(shade, shade * 0.97, shade * 0.92))
		var cv: int = rng.randi() % firs.size()
		var bottom: float = h * rng.randf_range(0.14, 0.26)
		# One uniform scale: stretching a canopy in Y alone turns every leaf
		# card in it into a vertical shard.
		var s: float = (h - bottom) / fir_aspect[cv]
		var leaf: float = rng.randf_range(0.78, 1.18)
		firs[cv].xf.append(Transform3D(
			_scaled(rot * Basis(Vector3.UP, rng.randf_range(0.0, TAU)), Vector3(s, s, s)),
			base + rot * Vector3(0.0, bottom, 0.0)))
		firs[cv].col.append(Color(leaf * 0.94, leaf, leaf * 0.88))
	else:
		var h: float = rng.randf_range(9.0, 15.0)
		var radius: float = 0.13 + h * 0.016
		var trunk_h: float = h * 0.5
		trunks[tv].xf.append(Transform3D(_scaled(rot, Vector3(radius, trunk_h, radius)),
			base + rot * Vector3(0.0, trunk_h * 0.5, 0.0)))
		trunks[tv].col.append(Color(shade, shade * 0.92, shade * 0.82))
		var cv: int = rng.randi() % crowns.size()
		var cr: float = h * rng.randf_range(0.28, 0.36)
		var leaf: float = rng.randf_range(0.7, 1.1)
		crowns[cv].xf.append(Transform3D(
			_scaled(rot * Basis(Vector3.UP, rng.randf_range(0.0, TAU)), Vector3(cr * 2.0, cr * 2.0, cr * 2.0)),
			base + rot * Vector3(0.0, trunk_h + cr * 0.55, 0.0)))
		crowns[cv].col.append(Color(leaf * 0.95, leaf, leaf * 0.72))

func _plant_bush(p: Vector2, bushes: Batch, size: float) -> void:
	if path_distance(p.x, p.y) < 2.0:
		return
	var w: float = rng.randf_range(1.0, 2.6) * size
	var hgt: float = w * rng.randf_range(0.5, 0.85)
	var b: Basis = Basis(Vector3.UP, rng.randf_range(0.0, TAU)) * Basis(Vector3.RIGHT, rng.randf_range(-0.12, 0.12))
	bushes.xf.append(Transform3D(_scaled(b, Vector3(w, hgt, w)),
		Vector3(p.x, height_at(p.x, p.y) + hgt * 0.38, p.y)))
	var shade: float = rng.randf_range(0.6, 1.15)
	bushes.col.append(Color(shade * 0.93, shade, shade * 0.84))

func _plant_rock(p: Vector2, s: float, rocks: Array[Batch], solid: StaticBody3D) -> void:
	var which: int = rng.randi() % rocks.size()
	var rot := Basis(Vector3.UP, rng.randf_range(0.0, TAU))
	rot = rot * Basis(Vector3.RIGHT, rng.randf_range(-0.3, 0.3))
	rot = rot * Basis(Vector3.FORWARD, rng.randf_range(-0.3, 0.3))
	var scale3 := Vector3(s * rng.randf_range(0.85, 1.5), s * rng.randf_range(0.6, 1.0), s * rng.randf_range(0.85, 1.45))
	# Sunk a little, so boulders sit in the ground rather than on it.
	var xf := Transform3D(_scaled(rot, scale3), Vector3(p.x, height_at(p.x, p.y) + scale3.y * 0.22, p.y))
	rocks[which].xf.append(xf)
	var shade: float = rng.randf_range(0.9, 1.3)
	rocks[which].col.append(Color(shade, shade, shade * 1.02))

	# Collision is the rock's own outline: its vertices, moved into place.
	# (Scaling a collision shape unevenly is not something physics supports.)
	var points := PackedVector3Array()
	for v in (rocks[which].mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array):
		points.append(xf * v)
	var shape := ConvexPolygonShape3D.new()
	shape.points = points
	var cs := CollisionShape3D.new()
	cs.shape = shape
	solid.add_child(cs)

# ------------------------------------------------------------------- grass

# A fan of tapered blades. UV.x is a random number per blade and UV.y runs
# root to tip; field_grass.gdshader reads both.
func _tuft_mesh(blades: int, segs: int, h_min: float, h_max: float, half_width: float,
		spread: float, seed_value: int) -> ArrayMesh:
	var r := RandomNumberGenerator.new()
	r.seed = seed_value
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	for b in blades:
		var ang: float = TAU * (float(b) + r.randf_range(-0.35, 0.35)) / float(blades)
		var out := Vector3(cos(ang), 0.0, sin(ang))
		var side := Vector3(-sin(ang), 0.0, cos(ang))
		var root: Vector3 = out * r.randf_range(0.01, spread)
		var h: float = r.randf_range(h_min, h_max)
		var lean: float = r.randf_range(0.10, 0.34) * h
		var w: float = half_width * r.randf_range(0.8, 1.25)
		var shade: float = r.randf()
		var first: int = verts.size()
		for s in segs:
			var t: float = float(s) / float(segs)
			var c: Vector3 = root + out * lean * t * t + Vector3.UP * h * t
			var hw: float = w * (1.0 - 0.5 * t)
			verts.append(c - side * hw)
			verts.append(c + side * hw)
			uvs.append(Vector2(shade, t))
			uvs.append(Vector2(shade, t))
		verts.append(root + out * lean + Vector3.UP * h)
		uvs.append(Vector2(shade, 1.0))
		for s in segs - 1:
			var a: int = first + s * 2
			indices.append_array(PackedInt32Array([a, a + 1, a + 2, a + 1, a + 3, a + 2]))
		var last: int = first + (segs - 1) * 2
		indices.append_array(PackedInt32Array([last, last + 1, last + 2]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh

# A thin stem with a small six-petalled bloom on top, tipped toward one side so
# a patch of them (each turned a different way) never lines up. The shader
# colours everything above the petal line from the instance colour.
func _flower_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var stem_top := 0.24
	for axis in [Vector3.RIGHT, Vector3.BACK]:
		var w: Vector3 = axis * 0.005
		for v in [-w, w, w + Vector3.UP * stem_top, -w, w + Vector3.UP * stem_top, -w + Vector3.UP * stem_top]:
			st.add_vertex(v)
	var tilt := Basis(Vector3.BACK, deg_to_rad(24.0))
	var centre := Vector3(0.0, 0.252, 0.0)
	for i in 6:
		var a0: float = TAU * float(i) / 6.0
		var a1: float = TAU * float(i + 1) / 6.0
		st.add_vertex(centre)
		st.add_vertex(centre + tilt * Vector3(cos(a0) * 0.034, 0.016, sin(a0) * 0.034))
		st.add_vertex(centre + tilt * Vector3(cos(a1) * 0.034, 0.016, sin(a1) * 0.034))
	st.generate_normals()
	return st.commit()

func _grass_material(fade_start: float, fade_end: float, wind_tex: Texture2D) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/field_grass.gdshader") as Shader
	mat.set_shader_parameter("wind_tex", wind_tex)
	mat.set_shader_parameter("fade_start", fade_start)
	mat.set_shader_parameter("fade_end", fade_end)
	return mat

func _build_grass_resources() -> void:
	var wind_tex: ImageTexture = _noise_texture(SEED + 500, 0.012, 3, 128)
	grass_carpet_mesh = _tuft_mesh(7, 2, 0.10, 0.27, 0.010, 0.17, SEED + 10)
	grass_near_mesh = _tuft_mesh(8, 3, 0.16, 0.40, 0.011, 0.08, SEED + 11)
	grass_far_mesh = _tuft_mesh(5, 2, 0.22, 0.42, 0.028, 0.08, SEED + 12)
	grass_carpet_mat = _grass_material(GRASS_CARPET_END - 6.0, GRASS_CARPET_END, wind_tex)
	grass_near_mat = _grass_material(GRASS_NEAR_END - 11.0, GRASS_NEAR_END, wind_tex)
	grass_far_mat = _grass_material(GRASS_FAR_END - 20.0, GRASS_FAR_END, wind_tex)
	grass_far_mat.set_shader_parameter("grow_start", 12.0)
	grass_far_mat.set_shader_parameter("grow_end", 26.0)
	flower_mesh = _flower_mesh()
	flower_mat = ShaderMaterial.new()
	flower_mat.shader = load("res://shaders/field_flower.gdshader") as Shader
	flower_mat.set_shader_parameter("total_height", 0.30)
	flower_mat.set_shader_parameter("bloom_start", 0.82)
	grass_root = Node3D.new()
	grass_root.name = "Grass"
	add_child(grass_root)

# Fills one MultiMesh buffer with tufts on a jittered grid -- even coverage with
# no bald patches and no clumps -- skipping wherever the cover grid says the
# ground is bare. Returns the packed buffer: 12 floats of transform and 4 of
# colour per tuft, which is one call to hand over instead of two per instance.
func _tuft_buffer(r: RandomNumberGenerator, x0: float, z0: float, cells: int,
		centre: Vector3, size_boost: float) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(cells * cells * 16)
	var n := 0
	var step: float = GRASS_CHUNK / float(cells)
	for j in cells:
		for i in cells:
			var x: float = x0 + (float(i) + r.randf()) * step
			var z: float = z0 + (float(j) + r.randf()) * step
			var tint: Color = tints[_grid_index(x, z)]
			if r.randf() > tint.a * tint.a:
				continue
			var yaw: float = r.randf() * TAU
			# Greener ground grows taller grass.
			var s: float = r.randf_range(0.75, 1.3) * size_boost * lerpf(1.25, 0.85, clampf(tint.r * 2.4, 0.0, 1.0))
			var sy: float = s * r.randf_range(0.8, 1.3)
			var c: float = cos(yaw) * s
			var sn: float = sin(yaw) * s
			var v: float = r.randf_range(0.86, 1.14)
			var o: int = n * 16
			buf[o] = c
			buf[o + 1] = 0.0
			buf[o + 2] = sn
			buf[o + 3] = x - centre.x
			buf[o + 4] = 0.0
			buf[o + 5] = sy
			buf[o + 6] = 0.0
			buf[o + 7] = height_at(x, z) - 0.03 - centre.y
			buf[o + 8] = -sn
			buf[o + 9] = 0.0
			buf[o + 10] = c
			buf[o + 11] = z - centre.z
			buf[o + 12] = tint.r * v
			buf[o + 13] = tint.g * v
			buf[o + 14] = tint.b * v
			# A few tufts in every patch have gone to straw.
			buf[o + 15] = r.randf_range(0.7, 1.0) if r.randf() < 0.07 else r.randf_range(0.0, 0.3)
			n += 1
	buf.resize(n * 16)
	return buf

func _add_multimesh(parent: Node3D, mesh: Mesh, material: Material, buf: PackedFloat32Array,
		range_end: float) -> MultiMeshInstance3D:
	var count: int = buf.size() / 16
	if count == 0:
		return null
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = mesh
	mm.instance_count = count
	mm.buffer = buf
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = material
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The shader has already shrunk everything to nothing by this distance;
	# this just stops the chunk being drawn at all beyond it.
	mmi.visibility_range_end = range_end + GRASS_CHUNK
	parent.add_child(mmi)
	return mmi

func _flower_buffer(r: RandomNumberGenerator, x0: float, z0: float, centre: Vector3) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(FLOWER_TRIES * 16)
	var n := 0
	for _t in FLOWER_TRIES:
		var x: float = x0 + r.randf() * GRASS_CHUNK
		var z: float = z0 + r.randf() * GRASS_CHUNK
		var f: float = bloom.get_noise_2d(x, z)
		# Wildflowers come in drifts: nothing at all across most of the field.
		if f < 0.12 or r.randf() > (f - 0.12) * 3.2:
			continue
		if Vector2(x, z).length() > MEADOW_RADIUS + 4.0 or tints[_grid_index(x, z)].a < 0.9:
			continue
		# One species to a drift, with the odd stray.
		var kind: int = clampi(int((bloom_kind.get_noise_2d(x, z) * 0.5 + 0.5) * 3.9), 0, 2)
		if r.randf() < 0.12:
			kind = r.randi() % FLOWER_COLORS.size()
		var col: Color = FLOWER_COLORS[kind]
		var s: float = r.randf_range(1.0, 1.9)
		var yaw: float = r.randf() * TAU
		var c: float = cos(yaw) * s
		var sn: float = sin(yaw) * s
		var v: float = r.randf_range(0.85, 1.1)
		var o: int = n * 16
		buf[o] = c
		buf[o + 1] = 0.0
		buf[o + 2] = sn
		buf[o + 3] = x - centre.x
		buf[o + 4] = 0.0
		buf[o + 5] = s
		buf[o + 6] = 0.0
		buf[o + 7] = height_at(x, z) - centre.y
		buf[o + 8] = -sn
		buf[o + 9] = 0.0
		buf[o + 10] = c
		buf[o + 11] = z - centre.z
		buf[o + 12] = col.r * v
		buf[o + 13] = col.g * v
		buf[o + 14] = col.b * v
		buf[o + 15] = 1.0
		n += 1
	buf.resize(n * 16)
	return buf

func _build_chunk(key: Vector2i) -> void:
	var x0: float = float(key.x) * GRASS_CHUNK
	var z0: float = float(key.y) * GRASS_CHUNK
	var mid := Vector2(x0 + GRASS_CHUNK * 0.5, z0 + GRASS_CHUNK * 0.5)
	var centre := Vector3(mid.x, height_at(mid.x, mid.y), mid.y)
	var r := RandomNumberGenerator.new()
	r.seed = hash(key) + SEED
	var node := Node3D.new()
	node.position = centre
	_add_multimesh(node, grass_far_mesh, grass_far_mat,
		_tuft_buffer(r, x0, z0, GRASS_FAR_CELLS, centre, 1.2), GRASS_FAR_END)
	_add_multimesh(node, grass_near_mesh, grass_near_mat,
		_tuft_buffer(r, x0, z0, GRASS_NEAR_CELLS, centre, 1.0), GRASS_NEAR_END)
	_add_multimesh(node, flower_mesh, flower_mat, _flower_buffer(r, x0, z0, centre), 56.0)
	grass_root.add_child(node)
	chunks[key] = node

# The carpet is far too dense to keep for every chunk in view, so it is added
# to a chunk only once the camera is nearly on top of it.
func _build_carpet(key: Vector2i) -> void:
	if not chunks.has(key) or carpets.has(key):
		return
	var node: Node3D = chunks[key]
	var r := RandomNumberGenerator.new()
	r.seed = hash(key) + SEED + 77
	carpets[key] = _add_multimesh(node, grass_carpet_mesh, grass_carpet_mat,
		_tuft_buffer(r, float(key.x) * GRASS_CHUNK, float(key.y) * GRASS_CHUNK,
			GRASS_CARPET_CELLS, node.position, 1.0), GRASS_CARPET_END)

# Works out which chunks should exist around a point: queues the missing ones,
# nearest first, and frees the ones left behind.
func _refresh_chunks(focus: Vector3) -> void:
	last_focus = focus
	var here := Vector2(focus.x, focus.z)
	var reach: float = GRASS_FAR_END + GRASS_CHUNK
	var cx: int = int(floor(focus.x / GRASS_CHUNK))
	var cz: int = int(floor(focus.z / GRASS_CHUNK))
	var span: int = int(ceil(reach / GRASS_CHUNK))
	var limit: int = int(HALF / GRASS_CHUNK)
	var wanted: Array[Vector2i] = []
	for dz in range(-span, span + 1):
		for dx in range(-span, span + 1):
			var key := Vector2i(cx + dx, cz + dz)
			if key.x < -limit or key.x >= limit or key.y < -limit or key.y >= limit:
				continue
			if _chunk_mid(key).distance_to(here) > reach:
				continue
			if not chunks.has(key):
				wanted.append(key)
	# Farthest first, so popping from the back builds the nearest chunk next.
	wanted.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return _chunk_mid(a).distance_squared_to(here) > _chunk_mid(b).distance_squared_to(here))
	pending = wanted

	var drop: float = reach + GRASS_CHUNK * 2.0
	carpet_pending.clear()
	for key in chunks.keys():
		var d: float = _chunk_mid(key).distance_to(here)
		if d > drop:
			(chunks[key] as Node).queue_free()
			chunks.erase(key)
			carpets.erase(key)
		elif d > GRASS_CARPET_END + GRASS_CHUNK * 2.5 and carpets.has(key):
			if carpets[key] != null:
				(carpets[key] as Node).queue_free()
			carpets.erase(key)
		elif d < GRASS_CARPET_END + GRASS_CHUNK and not carpets.has(key):
			carpet_pending.append(key)
	for key in wanted:
		if _chunk_mid(key).distance_to(here) < GRASS_CARPET_END + GRASS_CHUNK:
			carpet_pending.append(key)

func _chunk_mid(key: Vector2i) -> Vector2:
	return Vector2((float(key.x) + 0.5) * GRASS_CHUNK, (float(key.y) + 0.5) * GRASS_CHUNK)

func _process(_delta: float) -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null:
		return
	var focus: Vector3 = cam.global_position
	if focus.distance_to(last_focus) > 30.0:
		# The first frame, or a cut to a new shot: fill the whole view at once
		# rather than letting the meadow grow in around the camera.
		_refresh_chunks(focus)
		while not pending.is_empty():
			_build_chunk(pending.pop_back())
		while not carpet_pending.is_empty():
			_build_carpet(carpet_pending.pop_back())
	elif focus.distance_squared_to(last_focus) > 9.0:
		_refresh_chunks(focus)
	# One piece of work a frame keeps the streaming invisible.
	if not pending.is_empty():
		_build_chunk(pending.pop_back())
	elif not carpet_pending.is_empty():
		_build_carpet(carpet_pending.pop_back())

	if player != null:
		var at: Vector3 = player.global_position
		grass_carpet_mat.set_shader_parameter("player_pos", at)
		grass_near_mat.set_shader_parameter("player_pos", at)
		grass_far_mat.set_shader_parameter("player_pos", at)
	if motes != null:
		motes.global_position = focus

# ------------------------------------------------------------------ bounds

func _build_bounds() -> void:
	var body := StaticBody3D.new()
	body.name = "Bounds"
	var segments := 44
	var length: float = TAU * WALL_RADIUS / float(segments) * 1.08
	for i in segments:
		var a: float = TAU * float(i) / float(segments)
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(length, 60.0, 3.0)
		cs.shape = box
		cs.position = Vector3(cos(a) * (WALL_RADIUS + 1.5), 25.0, sin(a) * (WALL_RADIUS + 1.5))
		cs.rotation.y = PI * 0.5 - a
		body.add_child(cs)
	add_child(body)

# ------------------------------------------------------------- atmosphere

# Pollen and dust drifting through the light around the camera.
func _build_motes() -> void:
	var gradient := Gradient.new()
	gradient.set_color(0, Color(1, 1, 1, 0))
	gradient.set_color(1, Color(1, 1, 1, 0))
	gradient.add_point(0.2, Color(1, 1, 1, 1))
	gradient.add_point(0.8, Color(1, 1, 1, 1))
	var ramp := GradientTexture1D.new()
	ramp.gradient = gradient

	var process := ParticleProcessMaterial.new()
	process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	process.emission_box_extents = Vector3(13.0, 2.6, 13.0)
	process.direction = Vector3(0.82, 0.1, 0.57)
	process.spread = 35.0
	process.initial_velocity_min = 0.15
	process.initial_velocity_max = 0.55
	process.gravity = Vector3(0.0, 0.03, 0.0)
	process.scale_min = 0.6
	process.scale_max = 1.6
	process.color = Color(1.0, 0.90, 0.68, 0.55)
	process.color_ramp = ramp

	var dot_gradient := Gradient.new()
	dot_gradient.set_color(0, Color(1, 1, 1, 1))
	dot_gradient.set_color(1, Color(1, 1, 1, 0))
	var dot := GradientTexture2D.new()
	dot.gradient = dot_gradient
	dot.fill = GradientTexture2D.FILL_RADIAL
	dot.fill_from = Vector2(0.5, 0.5)
	dot.fill_to = Vector2(1.0, 0.5)
	dot.width = 32
	dot.height = 32

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.vertex_color_use_as_albedo = true
	mat.albedo_texture = dot
	mat.disable_fog = true
	var quad := QuadMesh.new()
	quad.size = Vector2(0.028, 0.028)
	quad.material = mat

	motes = GPUParticles3D.new()
	motes.name = "Motes"
	motes.amount = 260
	motes.lifetime = 9.0
	motes.preprocess = 9.0
	motes.local_coords = false
	motes.process_material = process
	motes.draw_pass_1 = quad
	motes.visibility_aabb = AABB(Vector3(-20, -8, -20), Vector3(40, 16, 40))
	motes.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(motes)

# Open ground has its own sound: wind, under whatever else is playing.
func _build_wind_bed() -> void:
	var stream: AudioStream = Sound.streams.get("amb_wind")
	if stream == null:
		return
	var p := AudioStreamPlayer.new()
	p.name = "Wind"
	p.stream = stream
	p.bus = "SFX"
	p.volume_db = -21.0
	p.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(p)
	p.play()
