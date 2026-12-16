extends SceneTree

var failures := 0
var checks := 0

func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, description: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(description)


func click(pos: Vector2, pressed: bool, alt := false, shift := false) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = pos
	event.pressed = pressed
	event.alt_pressed = alt
	event.shift_pressed = shift
	return event


func key(b, code: Key) -> void:
	var event := InputEventKey.new()
	event.pressed = true
	event.keycode = code
	b._unhandled_input(event)


func test_controls(b) -> void:
	var cursor := Vector2(810, 330)
	var anchor: Vector3 = b._mouse_to_ground(cursor)
	b._zoom_camera(0.8, cursor)
	b._update_camera(1.0)
	check(anchor.distance_to(b._mouse_to_ground(cursor)) < 0.001, "Zoom anchor")
	b._pan_camera(Vector2(40, 20))
	check(anchor.distance_to(b._mouse_to_ground(cursor + Vector2(40, 20))) < 0.001, "Pan scale")
	key(b, KEY_Q)
	check(b.selected_units.size() == 70 and not b._actions.charge.disabled, "Select all")
	var unit = b.units_by_id[0]
	var origin: Vector2 = b.camera.unproject_position(unit.position)
	b._unhandled_input(click(origin - Vector2(8, 8), true, true))
	b._unhandled_input(click(origin + Vector2(8, 8), false))
	check(b.selected_units == [unit] and b._actions.charge.disabled, "Replace selection with Alt")
	var settings = root.get_node("GameSettings")
	settings.set_paused(true)
	var end := cursor + Vector2(13, 2)
	b._unhandled_input(click(cursor, true))
	b._unhandled_input(click(end, false))
	check(unit.move_points.back().distance_to(b._mouse_to_ground(end)) < 0.001, "Exact short drag")
	var before: Vector3 = unit.position
	unit._physics_process(0.0)
	b._process(0.0)
	check(unit.position == before and b._path_mesh.get_surface_count() > 0, "Paused order preview")
	settings.set_paused(false)
	key(b, KEY_H)
	check(unit.move_points.is_empty(), "Halt")
	b._unhandled_input(click(cursor, true))
	key(b, KEY_ESCAPE)
	b._unhandled_input(click(end, false))
	check(unit.move_points.is_empty() and b.selected_units.size() == 1, "Cancel drag")
	var cavalry = b.units_by_id[50]
	var double := click(b.camera.unproject_position(cavalry.position), true)
	double.double_click = true
	b._unhandled_input(double)
	check(b.selected_units.size() == 20 and cavalry.is_selected, "Double-click type")
	key(b, KEY_F1)
	check(b.instruction_label.visible, "Help")
	key(b, KEY_G)
	check(is_equal_approx(b._camera_target_position.z, b.terrain.objective.z), "Objective focus")
	for u in [unit, cavalry]:
		u.position = Vector3(-5, 0, 0)
		u.move_points.assign([Vector3(-4, 0, 0)])
		for tick in 65:
			u._follow_path(1.0 / 60.0)
		check(u.move_points.is_empty() and is_equal_approx(u.position.x, -4.0), "Short movement")


func test_capture(b) -> void:
	var ally = b.units_by_id[0]
	var enemy = b.units_by_id[70]
	var center: Vector3 = b.terrain.objective
	ally.global_position = center
	b._enemy_ai_enabled = false
	b._physics_process(8.0)
	check(is_equal_approx(b.point.progress, 8.0), "Hold")
	enemy.global_position = center
	b._physics_process(5.0)
	check(is_equal_approx(b.point.progress, 8.0) and b.point.status() == "contested", "Contest")
	enemy.global_position = Vector3.RIGHT * 4
	ally.global_position = Vector3.LEFT * 4
	b._physics_process(2.0)
	check(is_equal_approx(b.point.progress, 6.0), "Decay")
	enemy.global_position = center
	b._physics_process(1.0)
	check(is_equal_approx(b.point.progress, -1.0), "Turnover")
	b._physics_process(0.0)
	check(is_equal_approx(b.point.progress, -1.0), "Pause")
	b._physics_process(19.0)
	check(b._battle_over and b._battle_result == 1 and b._captured, "Enemy objective victory")
	check(not ally.is_physics_processing() and b._survivors.get("spearman") == 50, "Frozen results")


func run() -> void:
	var world = root.get_node("WorldState")
	world.start_new_game()
	var macro = load("res://scenes/macro_map.tscn").instantiate()
	root.add_child(macro)
	check(is_equal_approx(macro._march_speed(Vector2(0.3, 0.25)), 0.7), "Mountain march")
	check(is_equal_approx(macro._march_speed(Vector2(0.27, 0.7)), 0.85), "Desert march")
	var army = world.get_dot("p1")
	macro.selected_dot_id = "p1"
	army.target = Vector2.ZERO
	key(macro, KEY_H)
	check(army.target == null, "World halt")
	macro.free()
	for biome in ["grassland", "desert", "mountain"]:
		world.begin_engagement("p1", "e1", biome)
		var b = load("res://scenes/battle.tscn").instantiate()
		root.add_child(b)
		var terrain = b.terrain
		var zone: Array = b.current_map.zones[0]
		var pos := Vector3(zone[0], 0, zone[1])
		check(is_equal_approx(terrain.speed_at(pos, false), b.current_map.infantry_speed), biome + " infantry")
		check(is_equal_approx(terrain.speed_at(pos, true), b.current_map.cavalry_speed), biome + " cavalry")
		check(is_equal_approx(terrain.speed_at(terrain.objective, true), 1.0), biome + " clear point")
		b._enemy_ai_step()
		check(b.units_by_id[70].move_points.back().distance_to(terrain.objective) < terrain.radius, "AI objective")
		check(b.units_by_id[120].move_points.back().x < 0, "AI independent movement")
		test_controls(b)
		test_capture(b)
		b.free()
	world.begin_engagement("p1", "e1", "grassland")
	var victory = load("res://scenes/battle.tscn").instantiate()
	root.add_child(victory)
	victory.units_by_id[0].position = victory.terrain.objective
	victory._physics_process(20.0)
	check(victory._captured and victory._battle_result == 0, "Player objective victory")
	world.resolve_battle("player", victory._survivors)
	check(world.get_dot("e1").is_empty() and world.headcount(world.get_dot("p1").roster) == 70, "Surrender result")
	victory.free()
	print("Battle checks: ", checks, " failures: ", failures)
	quit(1 if failures else 0)
