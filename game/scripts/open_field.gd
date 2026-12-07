extends Node3D

# Builds the open field the game now starts in: a 256 m square of rolling
# meadow with wind-blown grass, a few lone trees and boulders for scale, and
# hills rising at the edges so the boundary reads as land, not a wall.
# Everything is generated here at load, so the .tscn stays small.

const SIZE := 256.0          # metres across
const RES := 257             # height samples per side (1 m cells)
const HALF := SIZE * 0.5
const SPAWN_FLAT_RADIUS := 14.0
const GRASS_CHUNK := 16.0
const GRASS_PER_M2 := 2.2
const GRASS_VIEW := 60.0
const SEED := 7310

var noise := FastNoiseLite.new()
var detail := FastNoiseLite.new()
var patch := FastNoiseLite.new()
var rng := RandomNumberGenerator.new()

func _ready() -> void:
	noise.seed = SEED
	noise.frequency = 0.0075
	noise.fractal_octaves = 3
	detail.seed = SEED + 1
	detail.frequency = 0.05
	patch.seed = SEED + 2
	patch.frequency = 0.02
	rng.seed = SEED

	_build_ground()
	_build_grass()
	_build_props()
	_build_bounds()

	var player := get_node_or_null("../Player") as Node3D
	if player != null:
		player.global_position = Vector3(0.0, height_at(0.0, 0.0) + 0.05, 0.0)

# ------------------------------------------------------------------ terrain

func height_at(x: float, z: float) -> float:
	var h: float = noise.get_noise_2d(x, z) * 5.0 + detail.get_noise_2d(x, z) * 0.35
	# Flatten a clearing around the spawn.
	var d: float = Vector2(x, z).length()
	var flat: float = smoothstep(SPAWN_FLAT_RADIUS, SPAWN_FLAT_RADIUS + 22.0, d)
	h *= flat
	# Hills climb near the edge to frame the field.
	# A rounded square (superellipse) so the hills meet the corners without a crease.
	var edge: float = pow(pow(absf(x), 6.0) + pow(absf(z), 6.0), 1.0 / 6.0)
	var rim: float = smoothstep(HALF - 40.0, HALF - 4.0, edge)
	h += rim * rim * 16.0
	return h

func _ground_tint(x: float, z: float, h: float) -> Color:
	var meadow := Color(0.27, 0.40, 0.15)
	var lush := Color(0.20, 0.34, 0.11)
	var dry := Color(0.43, 0.44, 0.22)
	var p: float = patch.get_noise_2d(x, z) * 0.5 + 0.5
	var c: Color = lush.lerp(meadow, p)
	c = c.lerp(dry, clampf((p - 0.68) * 3.0, 0.0, 1.0))
	c = c.lerp(Color(0.36, 0.38, 0.24), clampf(h / 18.0, 0.0, 0.5))
	return c

func _build_ground() -> void:
	var heights := PackedFloat32Array()
	heights.resize(RES * RES)
	for j in RES:
		for i in RES:
			var x: float = -HALF + float(i)
			var z: float = -HALF + float(j)
			heights[j * RES + i] = height_at(x, z)

	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	verts.resize(RES * RES)
	normals.resize(RES * RES)
	colors.resize(RES * RES)
	uvs.resize(RES * RES)
	for j in RES:
		for i in RES:
			var idx: int = j * RES + i
			var x: float = -HALF + float(i)
			var z: float = -HALF + float(j)
			var h: float = heights[idx]
			var hl: float = heights[j * RES + maxi(i - 1, 0)]
			var hr: float = heights[j * RES + mini(i + 1, RES - 1)]
			var hd: float = heights[maxi(j - 1, 0) * RES + i]
			var hu: float = heights[mini(j + 1, RES - 1) * RES + i]
			verts[idx] = Vector3(x, h, z)
			normals[idx] = Vector3(hl - hr, 2.0, hd - hu).normalized()
			colors[idx] = _ground_tint(x, z, h)
			uvs[idx] = Vector2(x, z) * 0.25

	var indices := PackedInt32Array()
	indices.resize((RES - 1) * (RES - 1) * 6)
	var k := 0
	for j in RES - 1:
		for i in RES - 1:
			var a: int = j * RES + i
			var b: int = a + 1
			var c: int = a + RES
			var d: int = c + 1
			indices[k] = a; indices[k + 1] = b; indices[k + 2] = c
			indices[k + 3] = b; indices[k + 4] = d; indices[k + 5] = c
			k += 6

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 1.0
	mesh.surface_set_material(0, mat)

	var mi := MeshInstance3D.new()
	mi.name = "GroundMesh"
	mi.mesh = mesh
	add_child(mi)

	var body := StaticBody3D.new()
	body.name = "Ground"
	var shape := HeightMapShape3D.new()
	shape.map_width = RES
	shape.map_depth = RES
	shape.map_data = heights
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	add_child(body)

# -------------------------------------------------------------------- grass

const GRASS_SHADER := """
shader_type spatial;
render_mode cull_disabled;

uniform vec3 base_color : source_color = vec3(0.12, 0.24, 0.06);
uniform vec3 tip_color : source_color = vec3(0.36, 0.50, 0.17);
uniform float wind_strength = 0.18;
uniform float wind_speed = 1.4;

varying float blade_h;

void vertex() {
	blade_h = UV.y;
	vec3 root = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float gust = sin(TIME * wind_speed + root.x * 0.11 + root.z * 0.07)
		+ 0.5 * sin(TIME * wind_speed * 2.3 + root.x * 0.37 - root.z * 0.21);
	float bend = UV.y * UV.y * wind_strength * (0.6 + 0.4 * gust);
	VERTEX.x += bend;
	VERTEX.z += bend * 0.4;
	// Light the whole tuft as if it faced the sky so the back faces of blades
	// do not go black.
	NORMAL = vec3(0.0, 1.0, 0.0);
}

void fragment() {
	vec3 c = mix(base_color, tip_color * COLOR.rgb, blade_h);
	ALBEDO = c;
	ROUGHNESS = 0.9;
	SPECULAR = 0.15;
	BACKLIGHT = vec3(0.25, 0.3, 0.1) * blade_h;
}
"""

func _grass_tuft_mesh() -> ArrayMesh:
	# Five tapered blades fanned around a point, each three segments tall.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var blades := 5
	for b in blades:
		var ang: float = TAU * float(b) / float(blades) + rng.randf_range(-0.4, 0.4)
		var lean := Vector3(cos(ang), 0.0, sin(ang)) * rng.randf_range(0.04, 0.14)
		var side := Vector3(-sin(ang), 0.0, cos(ang))
		var offset := Vector3(cos(ang), 0.0, sin(ang)) * rng.randf_range(0.02, 0.1)
		var height: float = rng.randf_range(0.32, 0.62)
		var width: float = 0.045
		var prev_l := Vector3.ZERO
		var prev_r := Vector3.ZERO
		var segs := 3
		for s in segs + 1:
			var t: float = float(s) / float(segs)
			var centre: Vector3 = offset + lean * t * t + Vector3.UP * height * t
			var w: float = width * (1.0 - t)
			var l: Vector3 = centre - side * w
			var r: Vector3 = centre + side * w
			if s > 0:
				var t0: float = float(s - 1) / float(segs)
				for v in [[prev_l, t0], [prev_r, t0], [l, t], [prev_r, t0], [r, t], [l, t]]:
					st.set_uv(Vector2(0.0, v[1]))
					st.add_vertex(v[0])
			prev_l = l
			prev_r = r
	return st.commit()

func _build_grass() -> void:
	var mat := ShaderMaterial.new()
	var shader := Shader.new()
	shader.code = GRASS_SHADER
	mat.shader = shader
	var tuft: ArrayMesh = _grass_tuft_mesh()
	tuft.surface_set_material(0, mat)

	var root := Node3D.new()
	root.name = "Grass"
	add_child(root)
	var chunks: int = int(SIZE / GRASS_CHUNK)
	var per_chunk: int = int(GRASS_CHUNK * GRASS_CHUNK * GRASS_PER_M2)
	for cz in chunks:
		for cx in chunks:
			var x0: float = -HALF + float(cx) * GRASS_CHUNK
			var z0: float = -HALF + float(cz) * GRASS_CHUNK
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.mesh = tuft
			mm.instance_count = per_chunk
			var centre := Vector3(x0 + GRASS_CHUNK * 0.5, 0.0, z0 + GRASS_CHUNK * 0.5)
			for n in per_chunk:
				var x: float = x0 + rng.randf() * GRASS_CHUNK
				var z: float = z0 + rng.randf() * GRASS_CHUNK
				var p: float = patch.get_noise_2d(x, z) * 0.5 + 0.5
				var scale: float = rng.randf_range(0.7, 1.25) * lerpf(0.75, 1.3, p)
				var basis := Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(scale, scale, scale))
				var pos := Vector3(x, height_at(x, z) - 0.03, z) - centre
				mm.set_instance_transform(n, Transform3D(basis, pos))
				# Occasional pale or golden tips break up the green.
				var tint := Color(1, 1, 1)
				var roll: float = rng.randf()
				if roll < 0.05:
					tint = Color(1.5, 1.35, 0.6)
				elif roll < 0.12:
					tint = Color(0.8, 0.95, 0.7)
				mm.set_instance_color(n, tint)
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			mmi.position = centre
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.visibility_range_end = GRASS_VIEW
			mmi.visibility_range_end_margin = 12.0
			mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
			root.add_child(mmi)

# -------------------------------------------------------------------- props

func _build_props() -> void:
	var bark := StandardMaterial3D.new()
	bark.albedo_color = Color(0.30, 0.22, 0.15)
	bark.roughness = 0.95
	var leaves := StandardMaterial3D.new()
	leaves.albedo_color = Color(0.17, 0.30, 0.11)
	leaves.roughness = 0.9
	var stone := StandardMaterial3D.new()
	stone.albedo_color = Color(0.45, 0.45, 0.42)
	stone.roughness = 0.95

	# Lone trees, kept out of the clearing so the first view is open.
	var placed := 0
	var tries := 0
	while placed < 14 and tries < 400:
		tries += 1
		var x: float = rng.randf_range(-HALF + 30.0, HALF - 30.0)
		var z: float = rng.randf_range(-HALF + 30.0, HALF - 30.0)
		if Vector2(x, z).length() < 35.0:
			continue
		_add_tree(Vector3(x, height_at(x, z), z), bark, leaves)
		placed += 1

	for i in 22:
		var x: float = rng.randf_range(-HALF + 20.0, HALF - 20.0)
		var z: float = rng.randf_range(-HALF + 20.0, HALF - 20.0)
		if Vector2(x, z).length() < 18.0:
			continue
		_add_rock(Vector3(x, height_at(x, z), z), rng.randf_range(0.5, 2.2), stone)

func _add_tree(at: Vector3, bark: Material, leaves: Material) -> void:
	var tree := StaticBody3D.new()
	tree.name = "Tree"
	tree.position = at
	var trunk_h: float = rng.randf_range(4.0, 6.5)
	var trunk := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.22
	cyl.bottom_radius = 0.38
	cyl.height = trunk_h
	trunk.mesh = cyl
	trunk.material_override = bark
	trunk.position.y = trunk_h * 0.5
	tree.add_child(trunk)
	for c in 4:
		var blob := MeshInstance3D.new()
		var sph := SphereMesh.new()
		var r: float = rng.randf_range(1.6, 2.6)
		sph.radius = r
		sph.height = r * 1.7
		blob.mesh = sph
		blob.material_override = leaves
		blob.position = Vector3(rng.randf_range(-1.2, 1.2), trunk_h + rng.randf_range(-0.5, 1.4),
			rng.randf_range(-1.2, 1.2))
		tree.add_child(blob)
	var cs := CollisionShape3D.new()
	var shape := CylinderShape3D.new()
	shape.radius = 0.35
	shape.height = trunk_h
	cs.shape = shape
	cs.position.y = trunk_h * 0.5
	tree.add_child(cs)
	add_child(tree)

func _add_rock(at: Vector3, size: float, mat: Material) -> void:
	var rock := StaticBody3D.new()
	rock.name = "Rock"
	rock.position = at
	rock.rotation.y = rng.randf() * TAU
	var mi := MeshInstance3D.new()
	var sph := SphereMesh.new()
	sph.radius = size
	sph.height = size * rng.randf_range(0.9, 1.3)
	sph.radial_segments = 9
	sph.rings = 5
	mi.mesh = sph
	mi.material_override = mat
	mi.scale = Vector3(1.0, rng.randf_range(0.5, 0.8), rng.randf_range(0.7, 1.1))
	rock.add_child(mi)
	# Physics shapes dislike non-uniform scale, so bake the squash into the
	# collision points instead of scaling the shape node.
	var points := PackedVector3Array()
	for p in (sph.get_mesh_arrays()[Mesh.ARRAY_VERTEX] as PackedVector3Array):
		points.append(p * mi.scale)
	var shape := ConvexPolygonShape3D.new()
	shape.points = points
	var cs := CollisionShape3D.new()
	cs.shape = shape
	rock.add_child(cs)
	add_child(rock)

# --------------------------------------------------------------- boundaries

func _build_bounds() -> void:
	# The rim hills already stop most wandering; these catch anyone who climbs.
	var body := StaticBody3D.new()
	body.name = "Bounds"
	for side in 4:
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(SIZE, 80.0, 2.0)
		cs.shape = box
		var edge: float = HALF - 2.0
		match side:
			0: cs.position = Vector3(0.0, 30.0, -edge)
			1: cs.position = Vector3(0.0, 30.0, edge)
			2:
				cs.position = Vector3(-edge, 30.0, 0.0)
				cs.rotation.y = PI * 0.5
			3:
				cs.position = Vector3(edge, 30.0, 0.0)
				cs.rotation.y = PI * 0.5
		body.add_child(cs)
	add_child(body)
