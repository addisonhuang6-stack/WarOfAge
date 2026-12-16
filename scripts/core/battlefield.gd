extends RefCounted
## The same mirrored XZ polygons drive rendering and movement for both armies.

var patches: Array[PackedVector2Array] = []
var bounds: Array[Rect2] = []
var infantry_speed := 1.0
var cavalry_speed := 1.0
var objective := Vector3.ZERO
var radius := 0.85


func _init(config: Dictionary) -> void:
	var point: Array = config.get("objective", [0, 0, 0.85])
	objective = Vector3(point[0], 0, point[1])
	radius = point[2]
	infantry_speed = config.get("infantry_speed", 1.0)
	cavalry_speed = config.get("cavalry_speed", 1.0)
	for zone in config.get("zones", []):
		var center := Vector2(zone[0], zone[1])
		var extent := Vector2(zone[2], zone[3])
		var outline := PackedVector2Array()
		var box := Rect2(center, Vector2.ZERO)
		for i in 96:
			var a := TAU * i / 96.0
			var v := Vector2.from_angle(a)
			match config.id:
				"grassland":
					v.y += 0.32 * cos(4.0 * v.x) * signf(center.y)
				"desert":
					v.x *= 1.0 + 0.15 * sin(6.0 * v.y)
					v.y += 0.15 * v.x * v.x
					v.x += signf(center.x) * 0.18 * sin(3.0 * v.y)
				"mountain":
					v *= 0.92 + 0.09 * cos(12 * a) + 0.06 * cos(26 * a) + 0.04 * cos(42 * a)
			var vertex := center + v * extent
			outline.append(vertex)
			box = box.expand(vertex)
		patches.append(outline)
		bounds.append(box)


func speed_at(pos: Vector3, cavalry: bool) -> float:
	var point := Vector2(pos.x, pos.z)
	for i in patches.size():
		if bounds[i].has_point(point) and Geometry2D.is_point_in_polygon(point, patches[i]):
			return cavalry_speed if cavalry else infantry_speed
	return 1.0


func paint(parent: Node3D, biome: String) -> void:
	var material := ShaderMaterial.new()
	material.shader = preload("res://scripts/core/terrain.gdshader")
	material.set_shader_parameter("pattern", ["grassland", "desert", "mountain"].find(biome))
	var mesh := ImmediateMesh.new()
	mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES, material)
	for i in patches.size():
		var polygon := patches[i]
		for index in Geometry2D.triangulate_polygon(polygon):
			var vertex := polygon[index]
			mesh.surface_set_uv((vertex - bounds[i].position) / bounds[i].size)
			mesh.surface_add_vertex(Vector3(vertex.x, 0.005, vertex.y))
	mesh.surface_end()
	var patch := MeshInstance3D.new()
	patch.mesh = mesh
	patch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(patch)
