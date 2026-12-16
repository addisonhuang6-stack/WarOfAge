class_name BattleController
extends Node3D
## 单机战斗场景控制器：搭建世界与 UI、生成双方单位、处理玩家输入、驱动敌方 AI。
## 所有玩家操作（移动）都封装为 Command，经 EventBus 下发（命令模式）。

const Battlefield = preload("res://scripts/core/battlefield.gd")
const ControlPoint = preload("res://scripts/battle/control_point.gd")
const SETUP_PATH := "res://data/battle_setup.json"
const UNIT_DATA_DIR := "res://data/units/"
const CAMERA_ZOOM_MIN := 3.0
const CAMERA_ZOOM_MAX := 14.0
const CAMERA_BOUNDS_MIN := Vector2(-9.0, -6.0)
const CAMERA_BOUNDS_MAX := Vector2(9.0, 6.0)
const CAMERA_POSITION_SMOOTH := 16.0
const CAMERA_ZOOM_SMOOTH := 16.0
const CAMERA_KEYBOARD_SMOOTH := 9.0

var camera: Camera3D
var _camera_target_size: float = 5.0
var _camera_target_position := Vector3(0.0, 10.0, 0.0)
var _camera_base_position := Vector3(0.0, 10.0, 0.0)
var _camera_keyboard_velocity := Vector2.ZERO
var _camera_clock := 0
var _last_group := -1
var _last_group_time := 0
var _camera_shake_time: float = 0.0
var _camera_shake_strength: float = 0.0
var _camera_shake_phase: float = 0.0
var _last_hit_sound_msec: int = -1000
var _last_death_sound_msec: int = -1000
var canvas_layer: CanvasLayer
var selection_box: Control
var instruction_label: Label
var hint: Label
var _actions := {}
var _command_row: HBoxContainer
var status_label: Label
var map_label: Label
var result_label: Label
var return_hint_label: Label
var speed_label: Label
var pause_label: Label
var ui_font: SystemFont
var environment: Environment
var ground_mesh: MeshInstance3D
var terrain: Battlefield
var point := ControlPoint.new()
var point_label: Label
var _captured := false
var current_map: Dictionary = {}
var _decor_root: Node3D

var unit_types: Dictionary = {}
var units_by_id: Dictionary = {}
var selected_units: Array[UnitBase] = []
var next_unit_id: int = 0
var regiment_size: int = 10
var player_regiments: Array[Regiment] = []
var enemy_regiments: Array[Regiment] = []
var regiments_by_id: Dictionary = {}
var regiment_cards: Dictionary = {}
var card_bar: HBoxContainer
var _card_timer: float = 0.0

var _drawing_path: bool = false
var _path_preview: PackedVector2Array = PackedVector2Array()
var _drag_path_world: Array[Vector3] = []
var _box_selecting: bool = false
var _box_select_start: Vector2 = Vector2.ZERO
var _box_select_current: Vector2 = Vector2.ZERO
var _box_shift: bool = false
var _press_position: Vector2 = Vector2.ZERO
var _panning: bool = false
var _enemy_ai_enabled: bool = false
var _ai_timer: float = 0.5
var _survivors := {}
var _deployed := [0, 0]
var _battle_over: bool = false
var _battle_result: int = -1
var control_groups: Dictionary = {}
var _drawing_defense_line: bool = false
var _defense_line_start := Vector3.ZERO
var _defense_line_current := Vector3.ZERO
var _pressed_unit: UnitBase = null
var _press_shift: bool = false
var _selected_on_press: bool = false
var _path_mesh: ImmediateMesh
var _path_lines: MeshInstance3D
var _path_timer: float = 0.0


func _ready() -> void:
	GameSettings.set_paused(false)
	_setup_world()
	_setup_ui()
	_load_unit_data()
	_apply_map()
	_spawn_armies()
	_build_regiment_cards()

	EventBus.unit_died.connect(_on_unit_died)
	EventBus.unit_attacked.connect(_on_unit_attacked)
	EventBus.battle_ended.connect(_on_battle_ended)
	EventBus.charge_dust.connect(_on_charge_dust)
	EventBus.charge_impact.connect(_on_charge_impact)

	_update_hud()
	GameSettings.changed.connect(_update_speed_hud)
	_update_speed_hud()


# Camera and pointer feedback use wall time, including while orders are paused.
func _process(_delta: float) -> void:
	var now := Time.get_ticks_usec()
	var dt := clampf((now - _camera_clock) / 1000000.0, 0.0, 0.05)
	_camera_clock = now
	_handle_keyboard_pan(dt)
	_update_camera(dt)
	_path_timer -= dt
	if _path_timer <= 0.0:
		_path_timer = 0.1
		_update_path_lines()
		_update_point_label()

	_card_timer -= dt
	if _card_timer <= 0.0:
		_card_timer = 0.2
		_update_regiment_cards()
	selection_box.queue_redraw()


func _physics_process(delta: float) -> void:
	if not _battle_over and delta > 0.0 and terrain != null:
		var holder := point.update(units_by_id, terrain.objective, terrain.radius, delta)
		if holder >= 0:
			_captured = true
			_battle_over = true
			EventBus.battle_ended.emit(holder)
	if _battle_over or not _enemy_ai_enabled or delta <= 0.0:
		return
	_ai_timer -= delta
	if _ai_timer <= 0.0:
		_ai_timer = 1.2
		_enemy_ai_step()


func _setup_world() -> void:
	camera = Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	var viewport_size := get_viewport().get_visible_rect().size
	camera.size = clampf(13.4 * viewport_size.y / maxf(viewport_size.x, 1), 7.4, CAMERA_ZOOM_MAX)
	camera.position = Vector3(0.0, 10.0, 0.0)
	camera.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	add_child(camera)
	_camera_target_size = camera.size
	_camera_target_position = camera.position
	_camera_base_position = camera.position

	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-65.0, -35.0, 0.0)
	add_child(light)

	environment = Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.11, 0.12, 0.13)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.85, 0.85, 0.85)
	environment.ambient_light_energy = 0.7
	var world_env := WorldEnvironment.new()
	world_env.environment = environment
	add_child(world_env)

	ground_mesh = MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(28.0, 18.0)
	var material := StandardMaterial3D.new()
	material.albedo_texture = load("res://assets/ground.png")
	material.texture_repeat = true
	material.uv1_scale = Vector3(14.0, 9.0, 1.0)
	ground_mesh.mesh = plane
	ground_mesh.material_override = material
	add_child(ground_mesh)

	_decor_root = Node3D.new()
	add_child(_decor_root)

	_path_lines = MeshInstance3D.new()
	_path_mesh = ImmediateMesh.new()
	_path_lines.mesh = _path_mesh
	var path_material := StandardMaterial3D.new()
	path_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	path_material.vertex_color_use_as_albedo = true
	path_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	path_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_path_lines.material_override = path_material
	add_child(_path_lines)


func _setup_ui() -> void:
	canvas_layer = CanvasLayer.new()
	add_child(canvas_layer)

	selection_box = Control.new()
	selection_box.set_anchors_preset(Control.PRESET_FULL_RECT)
	selection_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	selection_box.draw.connect(_draw_selection_box)
	canvas_layer.add_child(selection_box)

	ui_font = SystemFont.new()
	ui_font.font_names = PackedStringArray(["PingFang SC", "Hiragino Sans GB", "Noto Sans CJK SC", "Helvetica"])

	var header := ColorRect.new()
	header.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	header.offset_bottom = 74
	header.color = Color("101a22eb")
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas_layer.add_child(header)
	status_label = _make_label(Vector2(20, 10), 17)
	map_label = _make_label(Vector2(20, 40), 15)
	map_label.modulate = Color("addbf5")
	hint = _make_label(Vector2.ZERO, 15)
	hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	hint.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hint.offset_top = 12
	hint.text = GameSettings.t("battle.quick")
	instruction_label = _make_label(Vector2(16, 84), 15)
	instruction_label.text = GameSettings.t("battle.instructions") + "\n" + GameSettings.t("battle.counter")
	instruction_label.visible = false
	var backdrop := StyleBoxFlat.new()
	backdrop.bg_color = Color("101a22ed")
	backdrop.set_content_margin_all(12)
	backdrop.set_corner_radius_all(6)
	instruction_label.add_theme_stylebox_override("normal", backdrop)
	_build_commands()
	point_label = _make_label(Vector2.ZERO, 16)
	point_label.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	point_label.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	point_label.offset_right = -16
	point_label.offset_top = 12
	point_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	point_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	result_label = _make_label(Vector2(12.0, 128.0), 30)
	result_label.visible = false
	return_hint_label = _make_label(Vector2(12.0, 168.0), 17)
	return_hint_label.text = GameSettings.t("battle.return_hint")
	return_hint_label.modulate = Color(0.8, 0.86, 0.9)
	return_hint_label.visible = false

	speed_label = Label.new()
	speed_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	speed_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	speed_label.offset_top = 40
	_style_overlay_label(speed_label, 15, Color(0.85, 0.88, 0.92))
	canvas_layer.add_child(speed_label)

	pause_label = Label.new()
	pause_label.anchor_left = 0.5
	pause_label.anchor_right = 0.5
	pause_label.anchor_top = 0.5
	pause_label.anchor_bottom = 0.5
	pause_label.offset_left = -120.0
	pause_label.offset_right = 120.0
	pause_label.offset_top = -44.0
	pause_label.offset_bottom = 44.0
	pause_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pause_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	pause_label.text = GameSettings.t("hud.pause")
	pause_label.visible = false
	_style_overlay_label(pause_label, 36, Color(1.0, 0.86, 0.35))
	canvas_layer.add_child(pause_label)


func _build_commands() -> void:
	_command_row = HBoxContainer.new()
	_command_row.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_command_row.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_command_row.offset_top = -163
	_command_row.offset_bottom = -130
	_command_row.add_theme_constant_override("separation", 5)
	canvas_layer.add_child(_command_row)
	var commands := {
		"all": _select_all, "focus": _focus_selection, "halt": _issue_halt,
		"charge": _issue_charge, "point": _focus_point, "help": _toggle_help,
	}
	for action in commands:
		var button := Button.new()
		button.text = GameSettings.t("action." + action)
		button.focus_mode = Control.FOCUS_NONE
		button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button.add_theme_font_override("font", ui_font)
		button.add_theme_font_size_override("font_size", 14)
		button.custom_minimum_size.x = 105
		for state in ["normal", "hover", "pressed", "disabled"]:
			var style := StyleBoxFlat.new()
			style.bg_color = {"normal": Color("172632"), "hover": Color("235478"),
				"pressed": Color("1379a8"), "disabled": Color("1c2832cc")}[state]
			style.set_corner_radius_all(4)
			style.content_margin_left = 12
			style.content_margin_right = 12
			button.add_theme_stylebox_override(state, style)
		button.pressed.connect(commands[action])
		_command_row.add_child(button)
		_actions[action] = button


func _select_all() -> void:
	selected_units.clear()
	for regiment in player_regiments:
		selected_units.append_array(regiment.alive_units(units_by_id))
	_refresh_selection()


func _focus_point() -> void:
	if terrain != null:
		_camera_target_position = Vector3(terrain.objective.x, camera.position.y, terrain.objective.z)
		_camera_keyboard_velocity = Vector2.ZERO


func _toggle_help() -> void:
	instruction_label.visible = not instruction_label.visible


func _style_overlay_label(label: Label, font_size: int, color: Color) -> void:
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_override("font", ui_font)
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.8))
	label.add_theme_constant_override("outline_size", 5)


func _handle_keyboard_pan(delta: float) -> void:
	var direction := Vector2.ZERO
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		direction.x -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		direction.x += 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		direction.y -= 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		direction.y += 1.0
	if direction.length_squared() > 1.0:
		direction = direction.normalized()
	var target_velocity := direction * _camera_target_size * 0.75
	var blend := 1.0 - exp(-CAMERA_KEYBOARD_SMOOTH * delta)
	_camera_keyboard_velocity = _camera_keyboard_velocity.lerp(target_velocity, blend)
	_camera_target_position.x = clampf(
		_camera_target_position.x + _camera_keyboard_velocity.x * delta,
		CAMERA_BOUNDS_MIN.x,
		CAMERA_BOUNDS_MAX.x
	)
	_camera_target_position.z = clampf(
		_camera_target_position.z + _camera_keyboard_velocity.y * delta,
		CAMERA_BOUNDS_MIN.y,
		CAMERA_BOUNDS_MAX.y
	)


func _update_camera(delta: float) -> void:
	if camera == null:
		return
	var position_blend := 1.0 - exp(-CAMERA_POSITION_SMOOTH * delta)
	var zoom_blend := 1.0 - exp(-CAMERA_ZOOM_SMOOTH * delta)
	_camera_base_position = _camera_base_position.lerp(_camera_target_position, position_blend)
	camera.size = lerpf(camera.size, _camera_target_size, zoom_blend)
	camera.position = _camera_base_position
	if _camera_shake_time <= 0.0:
		_camera_shake_strength = 0.0
		return
	_camera_shake_time = maxf(_camera_shake_time - delta, 0.0)
	_camera_shake_phase += delta * 62.0
	var fade := clampf(_camera_shake_time / 0.16, 0.0, 1.0)
	var amount := _camera_shake_strength * fade
	camera.position += Vector3(
		sin(_camera_shake_phase * 1.7) * amount,
		0.0,
		cos(_camera_shake_phase * 2.3) * amount
	)


func _update_speed_hud() -> void:
	if speed_label == null:
		return
	var speed_value := GameSettings.game_speed
	var speed_text := ""
	if is_equal_approx(speed_value, 0.25):
		speed_text = "0.25×"
	elif is_equal_approx(speed_value, round(speed_value)):
		speed_text = "%d×" % int(round(speed_value))
	else:
		speed_text = "%.1f×" % speed_value
	var text := (GameSettings.t("hud.speed") % speed_text) + " · " + GameSettings.t("hud.speed_hint")
	if GameSettings.paused:
		text = GameSettings.t("hud.pause") + " · " + text
	speed_label.text = text
	pause_label.visible = GameSettings.paused


func _make_label(position: Vector2, font_size: int) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.position = position
	label.add_theme_font_override("font", ui_font)
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", Color(0.92, 0.94, 0.96))
	label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.75))
	label.add_theme_constant_override("outline_size", 4)
	canvas_layer.add_child(label)
	return label


func _load_unit_data() -> void:
	var dir := DirAccess.open(UNIT_DATA_DIR)
	if dir == null:
		push_error("无法读取单位数据目录 %s" % UNIT_DATA_DIR)
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".json"):
			continue
		var unit_data := UnitData.load_from_file(UNIT_DATA_DIR + file_name)
		if unit_data != null:
			unit_types[String(unit_data.id)] = unit_data


func _spawn_armies() -> void:
	var file := FileAccess.open(SETUP_PATH, FileAccess.READ)
	if file == null:
		push_error("无法读取战斗配置 %s" % SETUP_PATH)
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if not (parsed is Dictionary):
		push_error("战斗配置不是有效的 JSON 对象")
		return
	_enemy_ai_enabled = GameSettings.ai_enabled
	regiment_size = maxi(int(parsed.get("regiment_size", 10)), 1)
	_spawn_groups(parsed.get("player", []), 0)
	_spawn_groups(parsed.get("enemy", []), 1)
	_build_regiments()


func _spawn_groups(groups: Variant, team_id: int) -> void:
	if not (groups is Array):
		return
	var side := "player" if team_id == 0 else "enemy"
	var army := WorldState.get_dot(WorldState.pending_engagement.get(side, ""))
	var remaining: Dictionary = army.get("roster", {}).duplicate()
	for group in groups:
		if not (group is Dictionary):
			continue
		var type_name := str(group.get("type", ""))
		var count := int(group.get("count", 0))
		if army.has("roster"):
			count = mini(count, remaining.get(type_name, 0))
			remaining[type_name] = int(remaining.get(type_name, 0)) - count
		if count <= 0 or not unit_types.has(type_name):
			continue
		var origin_data: Array = group.get("origin", [0.0, 0.0, 0.0])
		var direction_data: Array = group.get("direction", [0.0, 0.0, 1.0])
		var step := float(group.get("step", 1.0))
		var columns := maxi(int(group.get("columns", 1)), 1)
		var column_step := float(group.get("column_step", 0.0))
		var column_dir_data: Array = group.get("column_direction", [0.0, 0.0, 0.0])
		var origin := Vector3(float(origin_data[0]), 0.0, float(origin_data[2]))
		var direction := Vector3(float(direction_data[0]), 0.0, float(direction_data[2])).normalized()
		var column_direction := Vector3(float(column_dir_data[0]), 0.0, float(column_dir_data[2]))
		for i in range(count):
			var row := int(i / columns)
			var column := i % columns
			var offset := direction * (step * float(row)) + column_direction * (column_step * float(column))
			_spawn_unit(type_name, team_id, origin + offset)


func _spawn_unit(type_name: String, team_id: int, position: Vector3) -> void:
	var unit := UnitBase.new()
	unit.terrain = terrain
	unit.data = unit_types[type_name]
	_deployed[team_id] += 1
	unit.player_id = team_id
	unit.instance_id = next_unit_id
	next_unit_id += 1
	unit.position = position
	add_child(unit)
	units_by_id[unit.instance_id] = unit


func _build_regiments() -> void:
	player_regiments.clear()
	enemy_regiments.clear()
	regiments_by_id.clear()
	for team_id in [0, 1]:
		var team_regiments: Array[Regiment] = []
		for type_name in ["spearman", "light_cavalry"]:
			var type_units: Array[UnitBase] = []
			for unit_id in range(next_unit_id):
				if not units_by_id.has(unit_id):
					continue
				var unit: UnitBase = units_by_id[unit_id]
				if unit.player_id == team_id and unit.data.id == StringName(type_name):
					type_units.append(unit)
			var index := 0
			while index < type_units.size():
				var regiment := Regiment.new()
				regiment.id = "%s_%s_%d" % ["player" if team_id == 0 else "enemy", type_name, int(index / regiment_size) + 1]
				regiment.player_id = team_id
				regiment.unit_type_id = StringName(type_name)
				regiment.icon_shape = type_units[index].data.shape
				regiment.max_unit_hp = type_units[index].max_hp
				regiment.display_name = "%s %s" % [
					GameSettings.t("card." + type_name),
					_roman_numeral(int(index / regiment_size) + 1),
				]
				var end_index := mini(index + regiment_size, type_units.size())
				for unit_index in range(index, end_index):
					regiment.unit_ids.append(type_units[unit_index].instance_id)
				team_regiments.append(regiment)
				regiments_by_id[regiment.id] = regiment
				index += regiment_size
		if team_id == 0:
			player_regiments = team_regiments
		else:
			enemy_regiments = team_regiments


func _roman_numeral(value: int) -> String:
	var numerals := ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"]
	return numerals[value - 1] if value >= 1 and value <= numerals.size() else str(value)


func _build_regiment_cards() -> void:
	if card_bar != null:
		card_bar.queue_free()
	card_bar = HBoxContainer.new()
	card_bar.anchor_left = 0.5
	card_bar.anchor_right = 0.5
	card_bar.anchor_top = 1.0
	card_bar.anchor_bottom = 1.0
	card_bar.offset_left = -480.0
	card_bar.offset_right = 480.0
	card_bar.offset_top = -122.0
	card_bar.offset_bottom = -36.0
	card_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	card_bar.add_theme_constant_override("separation", 8)
	canvas_layer.add_child(card_bar)
	regiment_cards.clear()
	for regiment in player_regiments:
		var card := RegimentCard.new()
		card.setup(regiment, ui_font, Color(0.25, 0.68, 1.0), regiment.display_name)
		card.clicked.connect(_on_regiment_card_clicked)
		card_bar.add_child(card)
		regiment_cards[regiment.id] = card
	_update_regiment_cards()
func _apply_map() -> void:
	var generator := MapGenerator.new()
	generator.load_maps()
	var preferred_map := GameSettings.selected_map
	if not WorldState.pending_engagement.is_empty():
		var encounter_map := str(WorldState.pending_engagement.get("map", ""))
		if not encounter_map.is_empty():
			preferred_map = encounter_map
	current_map = generator.pick_map(preferred_map)
	if current_map.is_empty():
		return
	generator.apply(current_map, ground_mesh, environment, _decor_root, randi())
	terrain = Battlefield.new(current_map)
	terrain.paint(_decor_root, current_map.id)
	_update_point_label()
	if map_label != null:
		map_label.text = _localized_map_text()


func _localized_map_text() -> String:
	if current_map.is_empty():
		return ""
	var names: Variant = current_map.get("name", {})
	var map_name := str(current_map.get("id", ""))
	if names is Dictionary:
		var name_dict: Dictionary = names
		map_name = str(name_dict.get(GameSettings.language, name_dict.get("en", map_name)))
	return GameSettings.t("battle.map") % map_name + "  ·  " + GameSettings.t("terrain." + current_map.id) % [
		roundi(terrain.infantry_speed * 100), roundi(terrain.cavalry_speed * 100)]


func _select_single(unit: UnitBase) -> void:
	var regiment := _regiment_for_unit(unit)
	if regiment != null:
		selected_units = regiment.alive_units(units_by_id)
	else:
		selected_units = [unit]
	_refresh_selection()


func _toggle_select(unit: UnitBase) -> void:
	var regiment := _regiment_for_unit(unit)
	if regiment != null:
		var units := regiment.alive_units(units_by_id)
		var all_selected := true
		for member in units:
			if not (member in selected_units):
				all_selected = false
				break
		for member in units:
			if all_selected:
				selected_units.erase(member)
			elif not (member in selected_units):
				selected_units.append(member)
	elif unit in selected_units:
		selected_units.erase(unit)
	else:
		selected_units.append(unit)
	_refresh_selection()


func _clear_selection() -> void:
	selected_units.clear()
	_refresh_selection()


func _refresh_selection() -> void:
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if is_instance_valid(unit):
			unit.is_selected = unit in selected_units
	EventBus.selection_changed.emit(selected_units.size())
	_update_hud()
	_update_regiment_cards()
	if selection_box != null:
		selection_box.queue_redraw()


func _regiment_for_unit(unit: UnitBase) -> Regiment:
	if unit == null:
		return null
	for regiment in player_regiments:
		if unit.instance_id in regiment.unit_ids:
			return regiment
	return null


func _regiment_selected(regiment: Regiment) -> bool:
	var units := regiment.alive_units(units_by_id)
	if units.is_empty():
		return false
	for unit in units:
		if not (unit in selected_units):
			return false
	return true


func _on_regiment_card_clicked(regiment_id: String, additive: bool) -> void:
	var value: Variant = regiments_by_id.get(regiment_id)
	if not (value is Regiment):
		return
	var regiment: Regiment = value
	var units := regiment.alive_units(units_by_id)
	if units.is_empty():
		return
	if additive:
		var all_selected := _regiment_selected(regiment)
		for unit in units:
			if all_selected:
				selected_units.erase(unit)
			elif not (unit in selected_units):
				selected_units.append(unit)
	else:
		selected_units = units
	_refresh_selection()
	GameSettings.play_click()


func _update_regiment_cards() -> void:
	for regiment_id in regiment_cards:
		var card: RegimentCard = regiment_cards[regiment_id]
		var value: Variant = regiments_by_id.get(regiment_id)
		if not (value is Regiment):
			continue
		var regiment: Regiment = value
		var soldiers := regiment.alive_units(units_by_id)
		card.set_status(
			soldiers.size(),
			regiment.hp_fraction(units_by_id),
			_regiment_selected(regiment),
			_regiment_activity(soldiers)
		)


## Show contact first, even when only the leading rank is fighting.
func _regiment_activity(soldiers: Array[UnitBase]) -> String:
	if soldiers.is_empty():
		return ""
	var charging := false
	var advancing := false
	var moving := false
	for soldier in soldiers:
		if soldier.in_contact_combat():
			return GameSettings.t("order.melee")
		charging = charging or soldier.is_charging
		advancing = advancing or soldier.attack_moving
		moving = moving or not soldier.move_points.is_empty()
	if charging:
		return GameSettings.t("order.charge")
	if advancing:
		return GameSettings.t("order.advance")
	if moving:
		return GameSettings.t("order.march")
	return GameSettings.t("order.hold")


func _box_select(from: Vector2, to: Vector2, additive: bool) -> void:
	var rect := Rect2(from, to - from).abs()
	var found: Array[UnitBase] = []
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if not is_instance_valid(unit) or unit.hp <= 0.0 or unit.player_id != 0:
			continue
		var center := camera.unproject_position(unit.global_position)
		if rect.has_point(center):
			found.append(unit)
	if additive:
		for unit in found:
			if not (unit in selected_units):
				selected_units.append(unit)
	else:
		selected_units = found
	_refresh_selection()


func _pick_unit(screen_position: Vector2) -> UnitBase:
	var best: UnitBase = null
	var best_distance := 12.0
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if not is_instance_valid(unit) or unit.hp <= 0.0 or unit.player_id != 0:
			continue
		var center := camera.unproject_position(unit.global_position)
		var distance := screen_position.distance_to(center)
		if distance < best_distance:
			best = unit
			best_distance = distance
	return best


func _mouse_to_ground(screen_position: Vector2) -> Vector3:
	var origin := camera.project_ray_origin(screen_position)
	var direction := camera.project_ray_normal(screen_position)
	if absf(direction.y) < 0.0001:
		return Vector3.ZERO
	var t := -origin.y / direction.y
	return origin + direction * t


func _clamp_camera() -> void:
	_camera_target_position.x = clampf(_camera_target_position.x, CAMERA_BOUNDS_MIN.x, CAMERA_BOUNDS_MAX.x)
	_camera_target_position.z = clampf(_camera_target_position.z, CAMERA_BOUNDS_MIN.y, CAMERA_BOUNDS_MAX.y)


func _zoom_camera(factor: float, cursor: Vector2) -> void:
	var size := get_viewport().get_visible_rect().size
	var offset := (cursor - size * 0.5) / maxf(size.y, 1.0)
	var previous := _camera_target_size
	_camera_target_size = clampf(previous * factor, CAMERA_ZOOM_MIN, CAMERA_ZOOM_MAX)
	_camera_target_position += Vector3(offset.x, 0, offset.y) * (previous - _camera_target_size)
	_clamp_camera()


func _pan_camera(screen_delta: Vector2) -> void:
	var units_per_pixel := camera.size / maxf(get_viewport().get_visible_rect().size.y, 1.0)
	_camera_target_position += Vector3(-screen_delta.x, 0.0, -screen_delta.y) * units_per_pixel
	_clamp_camera()
	_camera_base_position = _camera_target_position
	camera.position = _camera_base_position


func _focus_selection() -> void:
	if selected_units.is_empty():
		return
	var center := Vector3.ZERO
	for unit in selected_units:
		center += unit.global_position
	center /= selected_units.size()
	_camera_target_position = Vector3(center.x, camera.position.y, center.z)
	_camera_keyboard_velocity = Vector2.ZERO
	_clamp_camera()


func _issue_move(points: Array[Vector3], order: StringName = &"move") -> void:
	if points.is_empty() or selected_units.is_empty():
		return
	_issue_move_for_units(selected_units, points, 0, order)


## 为每个单位生成带自身阵型偏移的移动命令，转弯时保持相对队列。
func _issue_move_for_units(units: Array[UnitBase], points: Array[Vector3], command_player_id: int, order: StringName = &"move") -> void:
	if points.is_empty() or units.is_empty():
		return
	var valid_units: Array[UnitBase] = []
	var centroid := Vector3.ZERO
	for unit in units:
		if is_instance_valid(unit) and unit.hp > 0.0:
			valid_units.append(unit)
			centroid += unit.global_position
	if valid_units.is_empty():
		return
	centroid /= float(valid_units.size())
	var center: Vector3 = Vector3(points.back().x, 0.0, points.back().z)
	var forward := center - centroid
	if points.size() >= 2:
		var tail_direction: Vector3 = points.back() - points[points.size() - 2]
		if tail_direction.length() > 0.01:
			forward = tail_direction
	var slots := _formation_slots(valid_units.size(), center, forward, _average_radius(valid_units))
	var tick := Engine.get_process_frames()
	for i in range(valid_units.size()):
		var unit := valid_units[i]
		var offset := slots[i] - center
		var waypoints: Array[Vector3] = []
		for point in points:
			waypoints.append(Vector3(point.x + offset.x, 0.0, point.z + offset.z))
		var command := Command.new()
		command.type = order
		command.player_id = command_player_id
		command.unit_ids.assign([unit.instance_id])
		command.waypoints.assign(waypoints)
		command.target_position = waypoints.back()
		command.tick = tick
		tick += 1
		EventBus.command_issued.emit(command)
	if command_player_id == 0:
		_path_timer = 0.0
		_card_timer = 0.0
		var color := Color.CORAL if order == &"attack_move" else Color(0.35, 0.82, 1.0, 0.9)
		_show_command_pulse(center, color, 0.18 + _average_radius(valid_units) * 2.0)
		GameSettings.play_move_confirm(0.86 if order == &"attack_move" else 1.0)


func _average_radius(units: Array[UnitBase]) -> float:
	var total := 0.0
	var count := 0
	for unit in units:
		if is_instance_valid(unit):
			total += unit.radius
			count += 1
	return total / float(maxi(count, 1))


func _formation_slots(count: int, center: Vector3, forward: Vector3, average_radius: float) -> Array[Vector3]:
	var slots: Array[Vector3] = []
	if count <= 0:
		return slots
	var columns := int(ceil(sqrt(float(count))))
	var rows := int(ceil(float(count) / float(columns)))
	var spacing := maxf(average_radius * 3.0, 0.16)
	var flat_forward := Vector3(forward.x, 0.0, forward.z)
	if flat_forward.length() < 0.001:
		flat_forward = Vector3.RIGHT
	flat_forward = flat_forward.normalized()
	var right := Vector3(-flat_forward.z, 0.0, flat_forward.x)
	for i in range(count):
		var row := int(i / columns)
		var column := i % columns
		var lateral := (float(column) - (float(columns) - 1.0) * 0.5) * spacing
		var depth := (float(row) - (float(rows) - 1.0) * 0.5) * spacing
		slots.append(center + right * lateral - flat_forward * depth)
	return slots


func _issue_halt() -> void:
	_path_timer = 0.0
	_card_timer = 0.0
	if selected_units.is_empty():
		return
	var command := Command.new()
	command.type = &"halt"
	command.player_id = 0
	command.tick = Engine.get_process_frames()
	var center := Vector3.ZERO
	for unit in selected_units:
		command.unit_ids.append(unit.instance_id)
		center += unit.global_position
	EventBus.command_issued.emit(command)
	_show_command_pulse(center / float(selected_units.size()), Color.WHITE, 0.24)
	GameSettings.play_move_confirm(0.62)


func _issue_charge() -> void:
	_path_timer = 0.0
	_card_timer = 0.0
	var unit_ids: Array[int] = []
	var center := Vector3.ZERO
	var count := 0
	for unit in selected_units:
		if is_instance_valid(unit) and float(unit.data.get_stat(&"charge_max_speed", 0.0)) > 0.0:
			unit_ids.append(unit.instance_id)
			center += unit.global_position
			count += 1
	if unit_ids.is_empty():
		return
	center /= float(count)
	var command := Command.new()
	command.type = &"charge"
	command.player_id = 0
	command.unit_ids = unit_ids
	command.tick = Engine.get_process_frames()
	EventBus.command_issued.emit(command)
	_show_command_pulse(center, Color(1.0, 0.66, 0.2, 0.95), 0.28)
	GameSettings.play_move_confirm(0.72)


func _select_same_type() -> void:
	if selected_units.is_empty():
		return
	var type_id: StringName = selected_units[0].data.id
	var same_type: Array[UnitBase] = []
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if is_instance_valid(unit) and unit.hp > 0.0 and unit.player_id == 0 and unit.data.id == type_id:
			same_type.append(unit)
	if same_type.is_empty():
		return
	selected_units = same_type
	_refresh_selection()


func _assign_control_group(index: int) -> void:
	if selected_units.is_empty():
		return
	var unit_ids: Array[int] = []
	for unit in selected_units:
		if is_instance_valid(unit):
			unit_ids.append(unit.instance_id)
	control_groups[index] = unit_ids
	GameSettings.play_click()


func _select_control_group(index: int) -> void:
	var stored: Variant = control_groups.get(index, [])
	if not (stored is Array):
		return
	var chosen: Array[UnitBase] = []
	for raw_id in stored:
		var unit_id := int(raw_id)
		if not units_by_id.has(unit_id):
			continue
		var unit: UnitBase = units_by_id[unit_id]
		if is_instance_valid(unit) and unit.hp > 0.0:
			chosen.append(unit)
	if chosen.is_empty():
		return
	selected_units = chosen
	_refresh_selection()
	var now := Time.get_ticks_msec()
	if index == _last_group and now - _last_group_time < 350:
		_focus_selection()
	_last_group_time = now
	_last_group = index


func _digit_group(keycode: int) -> int:
	if keycode >= KEY_1 and keycode <= KEY_9:
		return int(keycode) - int(KEY_1) + 1
	return 0


func _issue_defense_line(start: Vector3, finish: Vector3) -> void:
	if selected_units.is_empty():
		return
	var flat_start := Vector3(start.x, 0.0, start.z)
	var flat_finish := Vector3(finish.x, 0.0, finish.z)
	var segment := flat_finish - flat_start
	if segment.length() < 0.3:
		return
	var direction := segment.normalized()
	var perpendicular := Vector3(-direction.z, 0.0, direction.x)
	var midpoint := flat_start.lerp(flat_finish, 0.5)
	var line_facing := _line_facing(midpoint, perpendicular)
	var count := selected_units.size()
	var average_radius := 0.0
	for unit in selected_units:
		if is_instance_valid(unit):
			average_radius += unit.radius
	average_radius /= maxf(float(count), 1.0)
	var slot_width := maxf(average_radius * 3.0, 0.16)
	var max_columns := maxi(1, int(floor(segment.length() / slot_width)))
	var row_spacing := maxf(average_radius * 3.0, 0.18)
	var tick := Engine.get_process_frames()
	for i in range(count):
		var unit: UnitBase = selected_units[i]
		if not is_instance_valid(unit):
			continue
		var row := int(i / max_columns)
		var column := i % max_columns
		var units_in_row := mini(max_columns, count - row * max_columns)
		var t := 0.5 if units_in_row == 1 else float(column) / float(units_in_row - 1)
		var target := flat_start.lerp(flat_finish, t) - line_facing * row_spacing * float(row)
		var command := Command.new()
		command.type = &"move"
		command.player_id = 0
		command.unit_ids.assign([unit.instance_id])
		command.waypoints.assign([target])
		command.target_position = target
		command.facing = line_facing
		command.tick = tick
		tick += 1
		EventBus.command_issued.emit(command)
	_show_command_pulse(midpoint, Color(0.35, 0.92, 1.0, 0.9), 0.2)
	GameSettings.play_move_confirm(0.88)


func _line_facing(midpoint: Vector3, perpendicular: Vector3) -> Vector3:
	var best: UnitBase = null
	var best_distance := INF
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if not is_instance_valid(unit) or unit.hp <= 0.0 or unit.player_id == 0:
			continue
		var distance := Vector2(unit.global_position.x - midpoint.x, unit.global_position.z - midpoint.z).length()
		if distance < best_distance:
			best = unit
			best_distance = distance
	if best == null:
		return perpendicular
	var to_enemy := Vector3(best.global_position.x - midpoint.x, 0.0, best.global_position.z - midpoint.z)
	return perpendicular if to_enemy.dot(perpendicular) >= 0.0 else -perpendicular


func _on_charge_dust(position: Vector3) -> void:
	var dust := MeshInstance3D.new()
	var mesh := CylinderMesh.new()
	mesh.top_radius = randf_range(0.22, 0.4)
	mesh.bottom_radius = mesh.top_radius
	mesh.height = 0.02
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.88, 0.87, 0.83, 0.4)
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	dust.mesh = mesh
	dust.material_override = material
	dust.position = position + Vector3(randf_range(-0.12, 0.12), 0.005, randf_range(-0.12, 0.12))
	add_child(dust)
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(dust, "scale", Vector3(2.2, 1.0, 2.2), 1.0)
	tween.tween_property(material, "albedo_color:a", 0.0, 1.0)
	tween.chain().tween_callback(dust.queue_free)


func _show_command_pulse(position: Vector3, color: Color, radius: float) -> void:
	var pulse := MeshInstance3D.new()
	var mesh := CylinderMesh.new()
	mesh.top_radius = maxf(radius, 0.08)
	mesh.bottom_radius = mesh.top_radius
	mesh.height = 0.014
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	pulse.mesh = mesh
	pulse.material_override = material
	pulse.position = Vector3(position.x, 0.045, position.z)
	add_child(pulse)
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(pulse, "scale", Vector3(2.1, 1.0, 2.1), 0.34) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(material, "albedo_color:a", 0.0, 0.38)
	tween.chain().tween_callback(pulse.queue_free)


func _on_unit_attacked(attacker: UnitBase, target: UnitBase, damage: float, is_counter: bool) -> void:
	if damage <= 0.0 or attacker == null or not is_instance_valid(attacker):
		return
	if target == null or not is_instance_valid(target):
		return
	# 冲锋由专门的重击音效与镜头震动表现，避免同一撞击叠两层普通命中声。
	if attacker.is_charging:
		return
	var now := Time.get_ticks_msec()
	if now - _last_hit_sound_msec < 45:
		return
	_last_hit_sound_msec = now
	GameSettings.play_melee_hit(is_counter)


func _on_charge_impact(position: Vector3, strength: float) -> void:
	GameSettings.play_charge_impact()
	_show_command_pulse(position, Color(1.0, 0.62, 0.2, 0.95), 0.12)
	_camera_shake_strength = maxf(_camera_shake_strength, clampf(strength, 0.2, 1.0) * 0.045)
	_camera_shake_time = 0.16
	_camera_shake_phase = 0.0


# A drag released over the HUD must not remain active on the next click.
func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and not event.pressed:
		if event.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = false
		elif event.button_index == MOUSE_BUTTON_LEFT and get_viewport().gui_get_hovered_control() != null:
			_cancel_drag()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_P or event.keycode == KEY_SPACE:
			GameSettings.toggle_pause()
			_update_speed_hud()
		elif event.keycode == KEY_BRACKETLEFT or event.keycode == KEY_MINUS:
			GameSettings.adjust_game_speed(-1)
			_update_speed_hud()
		elif event.keycode == KEY_BRACKETRIGHT or event.keycode == KEY_EQUAL:
			GameSettings.adjust_game_speed(1)
			_update_speed_hud()
		elif event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER:
			_return_to_world()
		elif event.keycode == KEY_R:
			get_tree().reload_current_scene()
		elif event.keycode == KEY_ESCAPE:
			if _drawing_path or _drawing_defense_line or _box_selecting:
				_cancel_drag()
			else:
				_clear_selection()
		elif not _battle_over:
			var group_index := _digit_group(event.keycode)
			if group_index > 0:
				if event.ctrl_pressed or event.meta_pressed or Input.is_key_pressed(KEY_T):
					_assign_control_group(group_index)
				else:
					_select_control_group(group_index)
			elif event.keycode == KEY_F1:
				_toggle_help()
			elif event.keycode == KEY_Q:
				_select_all()
			elif event.keycode == KEY_F:
				_focus_selection()
			elif event.keycode == KEY_G:
				_focus_point()
			elif event.keycode == KEY_T:
				_select_same_type()
			elif event.keycode == KEY_H:
				_issue_halt()
			elif event.keycode == KEY_C:
				_issue_charge()
		return

	# 视角缩放与平移：战斗结束后依然可用
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom_camera(pow(0.9, event.factor), event.position)
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom_camera(pow(0.9, -event.factor), event.position)
			return
	if event is InputEventMagnifyGesture:
		if event.factor > 0.0:
			_zoom_camera(1.0 / event.factor, event.position)
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_MIDDLE:
		_panning = event.pressed
		return
	if event is InputEventMouseMotion and _panning:
		_pan_camera(event.relative)
		return

	if _battle_over:
		return

	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_handle_left_button(event)
		elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			_cancel_drag()
			if not selected_units.is_empty():
				_issue_move([_mouse_to_ground(event.position)], &"attack_move" if event.shift_pressed else &"move")
	elif event is InputEventMouseMotion:
		_handle_motion(event)


func _cancel_drag() -> void:
	_drawing_path = false
	_drawing_defense_line = false
	_box_selecting = false
	_drag_path_world.clear()
	_path_preview.clear()
	_pressed_unit = null
	selection_box.queue_redraw()


func _handle_left_button(event: InputEventMouseButton) -> void:
	if event.pressed:
		_press_position = event.position
		_pressed_unit = _pick_unit(event.position)
		_press_shift = event.shift_pressed
		_selected_on_press = false

		if event.alt_pressed or (event.shift_pressed and _pressed_unit == null):
			_box_selecting = true
			_box_select_start = event.position
			_box_select_current = event.position
			_box_shift = event.shift_pressed
		elif event.double_click and _pressed_unit != null:
			_select_single(_pressed_unit)
			_select_same_type()
			_pressed_unit = null
		elif (event.ctrl_pressed or event.meta_pressed) and not selected_units.is_empty() and _pressed_unit == null:
			_drawing_defense_line = true
			_defense_line_start = _mouse_to_ground(event.position)
			_defense_line_current = _defense_line_start
		else:
			# 无选择时点击单位立即选中；已有选择时，点击留到松手再判定，
			# 这样按住左键直接从单位身上拖线也能下达移动命令。
			if _pressed_unit != null and selected_units.is_empty():
				if _press_shift:
					_toggle_select(_pressed_unit)
				else:
					_select_single(_pressed_unit)
				_selected_on_press = true

			if not selected_units.is_empty():
				_drawing_path = true
				_drag_path_world.clear()
				_path_preview.clear()
				var world := _mouse_to_ground(event.position)
				_drag_path_world.append(world)
				_path_preview.append(event.position)
			else:
				_box_selecting = true
				_box_select_start = event.position
				_box_select_current = event.position
				_box_shift = event.shift_pressed
		selection_box.queue_redraw()
	else:
		if _drawing_defense_line:
			_drawing_defense_line = false
			_issue_defense_line(_defense_line_start, _mouse_to_ground(event.position))
			_pressed_unit = null
		elif _drawing_path:
			_drawing_path = false
			if _press_position.distance_to(event.position) <= 5.0:
				if not _selected_on_press:
					if is_instance_valid(_pressed_unit) and _pressed_unit.hp > 0:
						if _press_shift:
							_toggle_select(_pressed_unit)
						else:
							_select_single(_pressed_unit)
					else:
						_clear_selection()
			else:
				_sample_path(event.position)
				_issue_move(_drag_path_world)
			_drag_path_world.clear()
			_path_preview.clear()
			_pressed_unit = null
			_selected_on_press = false
		elif _box_selecting:
			_box_selecting = false
			if _press_position.distance_to(event.position) > 5.0:
				_box_select(_box_select_start, event.position, _box_shift)
			elif not _box_shift:
				_clear_selection()
		selection_box.queue_redraw()


# Keep a live endpoint, committing intermediate waypoints at a fixed screen spacing.
func _sample_path(cursor: Vector2) -> void:
	var world := _mouse_to_ground(cursor)
	if _path_preview.size() > 1 and _path_preview[-2].distance_to(_path_preview[-1]) < 24.0:
		_drag_path_world[-1] = world
		_path_preview[-1] = cursor
	elif _path_preview.is_empty() or _path_preview[-1].distance_to(cursor) > 0.01:
		_drag_path_world.append(world)
		_path_preview.append(cursor)


func _handle_motion(event: InputEventMouseMotion) -> void:
	if _drawing_defense_line:
		_defense_line_current = _mouse_to_ground(event.position)
		selection_box.queue_redraw()
	elif _drawing_path:
		_sample_path(event.position)
		selection_box.queue_redraw()
	elif _box_selecting:
		_box_select_current = event.position
		selection_box.queue_redraw()


func _point_color() -> Color:
	if point.occupants[0] and point.occupants[1]:
		return Color("ffd477")
	if point.progress > 0.0:
		return Color("69d8ff")
	if point.progress < 0.0:
		return Color("ff806b")
	return Color("ffebbd")


func _update_point_label() -> void:
	if terrain == null:
		return
	var name_key := "point." + str(current_map.id)
	point_label.text = GameSettings.t(name_key) + "  ·  " + GameSettings.t("point.rule") % int(point.HOLD_TIME)
	point_label.text += "\n" + GameSettings.t("point." + point.status()) + "   %.1f / %d s" % [absf(point.progress), int(point.HOLD_TIME)]
	point_label.modulate = _point_color()


func _draw_point() -> void:
	if terrain == null:
		return
	var center := camera.unproject_position(terrain.objective)
	var radius := center.distance_to(camera.unproject_position(terrain.objective + Vector3.RIGHT * terrain.radius))
	var color := _point_color()
	selection_box.draw_arc(center, radius, 0, TAU, 96, Color(0.05, 0.05, 0.05, 0.7), 5.0, true)
	selection_box.draw_arc(center, radius, 0, TAU, 96, Color(color, 0.8), 2.0, true)
	if point.progress != 0.0:
		var end := -PI / 2 + TAU * absf(point.progress) / point.HOLD_TIME
		var owner := Color("69d8ff") if point.progress > 0 else Color("ff806b")
		selection_box.draw_arc(center, radius + 5, -PI / 2, end, 96, owner, 4.0, true)
	for i in 4:
		var axis := Vector2.RIGHT.rotated(i * PI / 2)
		selection_box.draw_line(center + axis * (radius + 2), center + axis * (radius + 10), color, 3.0)


func _draw_selection_box() -> void:
	_draw_point()
	if _box_selecting:
		var rect := Rect2(_box_select_start, _box_select_current - _box_select_start).abs()
		selection_box.draw_rect(rect, Color(0.35, 0.7, 1.0, 0.16), true)
		selection_box.draw_rect(rect, Color(0.4, 0.75, 1.0, 0.9), false, 2.0)
	if _drawing_path:
		_draw_dashed(_path_preview, Color(1.0, 0.9, 0.4, 0.95), 3.0)
	if _drawing_defense_line:
		var from := camera.unproject_position(_defense_line_start)
		var to := camera.unproject_position(_defense_line_current)
		selection_box.draw_line(from, to, Color(0.35, 0.9, 1.0, 0.95), 3.0)
		var screen_dir := to - from
		if screen_dir.length() > 0.001:
			var normal := Vector2(-screen_dir.y, screen_dir.x).normalized()
			selection_box.draw_line(from - normal * 10.0, from + normal * 10.0, Color(0.35, 0.9, 1.0, 0.95), 2.0)
			selection_box.draw_line(to - normal * 10.0, to + normal * 10.0, Color(0.35, 0.9, 1.0, 0.95), 2.0)
	_draw_formation_preview()
	_draw_regiment_banners()


func _draw_formation_preview() -> void:
	if selected_units.size() < 2 or not _drawing_path or _path_preview.size() < 2:
		return
	var center := Vector3.ZERO
	var forward := Vector3.ZERO
	for unit in selected_units:
		if is_instance_valid(unit):
			center += unit.global_position
			forward += unit.facing
	center /= float(selected_units.size())
	if _drawing_path and not _drag_path_world.is_empty():
		center = _drag_path_world.back()
		if _drag_path_world.size() >= 2:
			forward = _drag_path_world.back() - _drag_path_world[_drag_path_world.size() - 2]
	if forward.length() < 0.01:
		forward = Vector3.RIGHT
	var slots := _formation_slots(
		selected_units.size(),
		Vector3(center.x, 0.0, center.z),
		forward,
		_average_radius(selected_units)
	)
	for i in range(mini(slots.size(), selected_units.size())):
		var screen := camera.unproject_position(slots[i])
		var color := Color(0.3, 0.75, 1.0, 0.5)
		if selected_units[i].data.shape == "triangle":
			selection_box.draw_colored_polygon(PackedVector2Array([
				screen + Vector2(0.0, -4.0),
				screen + Vector2(-3.5, 3.0),
				screen + Vector2(3.5, 3.0),
			]), color)
		else:
			selection_box.draw_circle(screen, 3.0, color)


func _draw_regiment_banners() -> void:
	if camera == null:
		return
	var all_regiments: Array[Regiment] = []
	all_regiments.append_array(player_regiments)
	all_regiments.append_array(enemy_regiments)
	for regiment in all_regiments:
		var units := regiment.alive_units(units_by_id)
		if units.is_empty():
			continue
		var world_center := regiment.centroid(units_by_id) + Vector3(0.0, 0.55, 0.0)
		if camera.is_position_behind(world_center):
			continue
		var screen := camera.unproject_position(world_center)
		var color := Color(0.25, 0.68, 1.0) if regiment.player_id == 0 else Color(1.0, 0.3, 0.28)
		var pole_top := screen + Vector2(0.0, -18.0)
		selection_box.draw_line(screen, pole_top, Color(0.0, 0.0, 0.0, 0.7), 2.0)
		var flag := PackedVector2Array([
			pole_top,
			pole_top + Vector2(16.0, 4.0),
			pole_top + Vector2(0.0, 11.0),
		])
		selection_box.draw_colored_polygon(flag, color)
		if regiment.player_id == 0 and _regiment_selected(regiment):
			var outline := PackedVector2Array([flag[0], flag[1], flag[2], flag[0]])
			selection_box.draw_polyline(outline, Color(1.0, 0.85, 0.3), 2.0)
		var hp_bar_position := screen + Vector2(-10.0, 7.0)
		selection_box.draw_rect(Rect2(hp_bar_position, Vector2(20.0, 2.0)), Color(0.0, 0.0, 0.0, 0.65))
		selection_box.draw_rect(
			Rect2(hp_bar_position, Vector2(20.0 * regiment.hp_fraction(units_by_id), 2.0)),
			color
		)


func _draw_dashed(points: PackedVector2Array, color: Color, width: float) -> void:
	if points.is_empty():
		return
	if points.size() == 1:
		selection_box.draw_circle(points[0], width * 2.0, color)
		return
	var dash := 10.0
	var gap := 8.0
	for i in range(points.size() - 1):
		var from := points[i]
		var to := points[i + 1]
		var segment := to - from
		var length := segment.length()
		if length <= 0.001:
			continue
		var direction := segment / length
		var travelled := 0.0
		while travelled < length:
			var end := minf(travelled + dash, length)
			selection_box.draw_line(from + direction * travelled, from + direction * end, color, width)
			travelled += dash + gap


func _update_path_lines() -> void:
	if _path_mesh == null:
		return
	_path_mesh.clear_surfaces()
	if _battle_over:
		return
	var has_paths := false
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if is_instance_valid(unit) and unit.hp > 0.0 and unit.player_id == 0 and not unit.move_points.is_empty():
			has_paths = true
			break
	if not has_paths:
		return
	_path_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if not is_instance_valid(unit) or unit.hp <= 0.0 or unit.player_id != 0 or unit.move_points.is_empty():
			continue
		var points: Array[Vector3] = []
		points.append(Vector3(unit.global_position.x, 0.06, unit.global_position.z))
		for point in unit.move_points:
			points.append(Vector3(point.x, 0.06, point.z))
		var color := Color(0.45, 0.45, 0.45, 0.65)
		if unit.is_selected:
			color = Color.CORAL if unit.attack_moving else Color(1.0, 0.85, 0.3, 0.9)
		for i in range(points.size() - 1):
			_path_mesh.surface_set_color(color)
			_path_mesh.surface_add_vertex(points[i])
			_path_mesh.surface_set_color(color)
			_path_mesh.surface_add_vertex(points[i + 1])
	_path_mesh.surface_end()


func _update_hud() -> void:
	var player_count := 0
	var enemy_count := 0
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if not is_instance_valid(unit) or unit.hp <= 0.0:
			continue
		if unit.player_id == 0:
			player_count += 1
		else:
			enemy_count += 1
	var selected_spears := 0
	var selected_cavalry := 0
	for unit in selected_units:
		if not is_instance_valid(unit):
			continue
		if unit.data.id == &"spearman":
			selected_spears += 1
		elif unit.data.id == &"light_cavalry":
			selected_cavalry += 1
	_actions.focus.disabled = selected_units.is_empty()
	_actions.halt.disabled = selected_units.is_empty()
	_actions.charge.disabled = selected_cavalry == 0
	var composition := ""
	if selected_spears > 0 or selected_cavalry > 0:
		var parts: Array[String] = []
		if selected_spears > 0:
			parts.append("%s %d" % [GameSettings.t("unit.spearman"), selected_spears])
		if selected_cavalry > 0:
			parts.append("%s %d" % [GameSettings.t("unit.light_cavalry"), selected_cavalry])
		composition = "   ·   ".join(parts)
	hint.text = GameSettings.t("battle.quick") if composition.is_empty() else composition
	status_label.text = GameSettings.t("battle.status") % [player_count, enemy_count, selected_units.size()]


func _on_unit_died(unit: UnitBase) -> void:
	var now := Time.get_ticks_msec()
	if now - _last_death_sound_msec >= 55:
		_last_death_sound_msec = now
		GameSettings.play_unit_death()
	selected_units.erase(unit)
	units_by_id.erase(unit.instance_id)
	EventBus.selection_changed.emit(selected_units.size())
	_check_battle_end()
	_update_hud()
	_update_regiment_cards()


func _check_battle_end() -> void:
	if _battle_over:
		return
	var player_alive := 0
	var enemy_alive := 0
	for id in units_by_id:
		var unit: UnitBase = units_by_id[id]
		if not is_instance_valid(unit) or unit.hp <= 0.0:
			continue
		if unit.player_id == 0:
			player_alive += 1
		else:
			enemy_alive += 1
	if player_alive == 0 or enemy_alive == 0:
		_battle_over = true
		EventBus.battle_ended.emit(0 if enemy_alive == 0 else 1)


func _on_battle_ended(winner: int) -> void:
	_cancel_drag()
	_command_row.hide()
	instruction_label.hide()
	_battle_result = winner
	_update_point_label()
	selection_box.queue_redraw()
	var surrendered := 0
	for unit in units_by_id.values():
		unit.set_physics_process(false)
		if unit.hp <= 0:
			continue
		if unit.player_id != winner:
			surrendered += 1
		else:
			var kind := str(unit.data.id)
			_survivors[kind] = int(_survivors.get(kind, 0)) + 1
	var losses := _deployed.duplicate()
	var remaining := WorldState.headcount(_survivors)
	losses[winner] -= remaining
	losses[1 - winner] -= surrendered
	return_hint_label.text = GameSettings.t("battle.survivors") % [losses[0], losses[1], remaining]
	return_hint_label.text += "   " + GameSettings.t("battle.return_hint")
	if winner == 0:
		result_label.text = GameSettings.t("battle.victory")
		result_label.modulate = Color(1.0, 0.9, 0.35)
	else:
		result_label.text = GameSettings.t("battle.defeat")
		result_label.modulate = Color(1.0, 0.45, 0.4)
	if _captured:
		result_label.text += "  ·  " + GameSettings.t("point.taken") % surrendered
	result_label.visible = true
	return_hint_label.visible = true


func _return_to_world() -> void:
	if not _battle_over:
		return
	WorldState.resolve_battle("player" if _battle_result == 0 else "enemy", _survivors)
	get_tree().change_scene_to_file("res://scenes/macro_map.tscn")


func _guard_point(soldiers: Array[UnitBase]) -> bool:
	var available: Array[UnitBase] = []
	for unit in soldiers:
		if not unit.is_charging and not unit.in_contact_combat():
			available.append(unit)
	if available.is_empty():
		return false
	var intruders: Array[UnitBase] = []
	for unit: UnitBase in units_by_id.values():
		if unit.player_id == 0 and unit.hp > 0 and unit.global_position.distance_to(terrain.objective) <= terrain.radius:
			intruders.append(unit)
	var marching: Array[UnitBase] = []
	for unit in available:
		if not intruders.is_empty():
			var goal := _nearest_unit(unit.global_position, intruders).global_position
			if unit.move_points.is_empty() or unit.move_points.back().distance_to(goal) > UnitBase.CONTACT_TOLERANCE:
				_issue_move_for_units([unit], [goal], 1, &"attack_move")
		elif unit.move_points.is_empty():
			if unit.global_position.distance_to(terrain.objective) > terrain.radius * 0.8:
				marching.append(unit)
		elif unit.move_points.back().distance_to(terrain.objective) > terrain.radius:
			marching.append(unit)
	if not marching.is_empty():
		_issue_move_for_units(marching, [terrain.objective], 1, &"attack_move")
	return true


func _enemy_ai_step() -> void:
	var players: Array[UnitBase] = []
	for regiment in player_regiments:
		players.append_array(regiment.alive_units(units_by_id))
	if players.is_empty():
		return
	# Reserve one regiment for the point, a second when the player contests it.
	var guards := 2 if point.occupants[0] > 0 else 1
	for regiment in enemy_regiments:
		var soldiers := regiment.alive_units(units_by_id)
		if soldiers.is_empty():
			continue
		var center := regiment.centroid(units_by_id)
		if guards > 0 and terrain != null and _guard_point(soldiers):
			guards -= 1
			continue
		var target := _nearest_unit(center, players)
		var distance := center.distance_to(target.global_position)
		# Use square slots on the approach. At the front, close the last gap
		# individually so empty rear slots cannot keep the fight stalled.
		var frontage := sqrt(float(soldiers.size())) * _average_radius(soldiers) * 3.0
		if distance <= frontage * 2.0:
			for soldier in soldiers:
				if soldier.is_charging or soldier.in_contact_combat():
					continue
				var opponent := _nearest_unit(soldier.global_position, players)
				var goal := opponent.global_position
				if soldier.move_points.is_empty() or soldier.move_points.back().distance_to(goal) > UnitBase.CONTACT_TOLERANCE:
					_issue_move_for_units([soldier], [goal], 1, &"attack_move")
		else:
			var marching: Array[UnitBase] = []
			for soldier in soldiers:
				if soldier.is_charging or soldier.in_contact_combat():
					continue
				if soldier.move_points.is_empty() or soldier.move_points.back().distance_to(target.global_position) > frontage:
					marching.append(soldier)
			if not marching.is_empty():
				_issue_move_for_units(marching, [target.global_position], 1, &"attack_move")


func _nearest_unit(point: Vector3, candidates: Array[UnitBase]) -> UnitBase:
	var best := candidates[0]
	var best_distance := INF
	for unit in candidates:
		var distance := point.distance_squared_to(unit.global_position)
		if distance < best_distance:
			best = unit
			best_distance = distance
	return best
