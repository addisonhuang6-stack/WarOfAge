class_name UnitBase
extends Node3D
## 所有单位的基类：移动、朝向、索敌、攻击、冲锋、血量与表现。
##
## 具体兵种的差异完全由 UnitData（data/units/*.json）驱动，
## 脚本中不出现任何兵种数值，以满足“数据与逻辑分离”。
## 单位只有在收到 Command 时才会移动；未接到命令时原地待命，
## 只攻击进入攻击范围的敌人，不会主动追击。

## 存活单位注册表，用于索敌与单位间推挤。
static var registry: Array[UnitBase] = []
static var _separation_grid: Dictionary = {}
static var _separation_frame: int = -1
const SEPARATION_CELL_SIZE := 0.25
const CONTACT_TOLERANCE := 0.02

var data: UnitData
var player_id: int = -1
var instance_id: int = -1

var hp: float = 0.0
var max_hp: float = 0.0
var radius: float = 0.5

## 当前朝向（XZ 平面单位向量），三角标记始终指向该方向。
var facing: Vector3 = Vector3.RIGHT

## 移动路径点（XZ 平面世界坐标）。
var move_points: Array[Vector3] = []

## 到达路径终点后恢复的阵型朝向（防御线命令）。
var hold_facing: Vector3 = Vector3.ZERO
var attack_moving: bool = false

## 当前攻击目标；为 null 时按索敌规则自动寻找。
var current_target: UnitBase = null

## 自动奋战吸附的敌人；同一时刻只锁定一个。
var melee_target: UnitBase = null

## 是否正在冲锋。
var is_charging: bool = false

var is_selected: bool = false:
	set(value):
		is_selected = value
		if _selection_marker != null:
			_selection_marker.visible = value

var _speed: float = 0.0
var _attack_cooldown: float = 0.0
var _acquire_timer: float = 0.0

var _move_acceleration: float = 3.0
var _move_deceleration: float = 4.0
var _turn_speed: float = 6.0
var _min_turn_speed_scale: float = 0.3
var _arrival_radius: float = 0.02
var _arrival_speed: float = 0.14
var _move_velocity: Vector3 = Vector3.ZERO
var _desired_facing: Vector3 = Vector3.ZERO

var _attack_phase: StringName = &"ready"
var _attack_timer: float = 0.0
var _attack_windup: float = 0.075
var _attack_recovery: float = 0.105
var _attack_hit_tolerance: float = 0.035
var _pending_attack_target: UnitBase = null

var _charge_elapsed: float = 0.0
var _charge_speed: float = 0.0
var _charge_hits: Dictionary = {}
var _dust_timer: float = 0.0
var _in_melee: bool = false
var _shake_phase: float = 0.0
var _gait_phase: float = 0.0
var _dying: bool = false

var _hit_flash_timer: float = 0.0
const HIT_FLASH_DURATION := 0.075
var _flash_active: bool = false
var _flash_materials: Array[StandardMaterial3D] = []
var _flash_base_colors: Dictionary = {}
var _hit_recoil_timer: float = 0.0
const HIT_RECOIL_DURATION := 0.13
var _hit_recoil_direction: Vector3 = Vector3.ZERO

var _marker: Node3D
var _cracks: Node3D
var _crack_count: int = 0
var _selection_marker: MeshInstance3D
var _hp_bar_bg: MeshInstance3D
var _hp_bar_fill: MeshInstance3D


func _ready() -> void:
	registry.append(self)
	EventBus.command_issued.connect(receive_command)
	_apply_data()
	facing = Vector3.LEFT if player_id == 1 else Vector3.RIGHT
	_desired_facing = facing
	_build_visuals()
	_update_hp_bar()


func _exit_tree() -> void:
	registry.erase(self)


func _physics_process(delta: float) -> void:
	if hp <= 0.0 or _dying:
		return

	_in_melee = false
	_attack_cooldown = maxf(_attack_cooldown - delta, 0.0)
	_acquire_timer -= delta

	if is_charging:
		_process_charge(delta)
	else:
		if not move_points.is_empty():
			if not attack_moving or not _fight_on_route():
				melee_target = null
				current_target = null
				_follow_path(delta)
				if move_points.is_empty():
					attack_moving = false
		else:
			if melee_target != null and (not is_instance_valid(melee_target) or melee_target.hp <= 0.0):
				melee_target = null
				current_target = null
			if melee_target == null:
				_try_engage_enemy()
			if melee_target != null:
				_process_melee()
			else:
				# 待命状态：只攻击射程内的敌人，绝不自主移动。
				if _acquire_timer <= 0.0:
					_acquire_target()
					_acquire_timer = 0.25
				if current_target != null and not is_instance_valid(current_target):
					current_target = null
				if current_target != null:
					if _is_target_engageable(current_target):
						if _attack_phase == &"ready" and _attack_cooldown <= 0.0:
							_begin_attack(current_target)
					else:
						current_target = null
			_settle_move_facing()

	_advance_attack(delta)
	_apply_separation(delta)
	_update_facing(delta)
	_update_marker_rotation()
	_update_visual_feedback(delta)


## 命令模式入口：所有行为都经由 Command 下发。
func receive_command(command: Command) -> void:
	if command == null or command.player_id != player_id:
		return
	if not (instance_id in command.unit_ids):
		return
	match command.type:
		&"move", &"attack_move":
			attack_moving = command.type == &"attack_move"
			_cancel_charge()
			_cancel_attack_state()
			melee_target = null
			current_target = null
			move_points.clear()
			hold_facing = Vector3.ZERO
			if command.facing.length() > 0.001:
				hold_facing = Vector3(command.facing.x, 0.0, command.facing.z).normalized()
			if command.waypoints.is_empty():
				move_points.append(command.target_position)
			else:
				move_points.assign(command.waypoints)
			var first_direction := move_points[0] - global_position
			first_direction.y = 0.0
			if first_direction.length() > 0.001:
				_desired_facing = first_direction.normalized()
		&"halt":
			_cancel_charge()
			move_points.clear()
			attack_moving = false
			_move_velocity = Vector3.ZERO
			hold_facing = Vector3.ZERO
			_desired_facing = facing
		&"charge":
			_cancel_attack_state()
			_start_charge()


func take_damage(amount: float, attacker: UnitBase) -> void:
	if hp <= 0.0 or _dying:
		return
	hp = maxf(hp - amount, 0.0)
	_trigger_hit_reaction(attacker, amount)
	_update_hp_bar()
	_update_cracks()
	if hp <= 0.0:
		_die()


func horizontal_distance_to(other: Node3D) -> float:
	var a := global_position
	var b := other.global_position
	return Vector2(a.x - b.x, a.z - b.z).length()


func _apply_data() -> void:
	max_hp = float(data.get_stat(&"hp", 1.0))
	hp = max_hp
	_speed = float(data.get_stat(&"speed", 0.0))
	radius = float(data.get_stat(&"radius", 0.5))
	_move_acceleration = maxf(float(data.get_stat(&"move_acceleration", 3.0)), 0.1)
	_move_deceleration = maxf(float(data.get_stat(&"move_deceleration", 4.0)), 0.1)
	_turn_speed = maxf(float(data.get_stat(&"turn_speed", 6.0)), 0.1)
	_min_turn_speed_scale = clampf(float(data.get_stat(&"min_turn_speed_scale", 0.3)), 0.05, 1.0)
	_arrival_radius = maxf(float(data.get_stat(&"arrival_radius", 0.02)), 0.001)
	_arrival_speed = maxf(float(data.get_stat(&"arrival_speed", 0.14)), 0.01)
	_attack_windup = maxf(float(data.get_stat(&"attack_windup", 0.075)), 0.01)
	_attack_recovery = maxf(float(data.get_stat(&"attack_recovery", 0.105)), 0.01)
	_attack_hit_tolerance = maxf(float(data.get_stat(&"attack_hit_tolerance", 0.035)), 0.0)


func _build_visuals() -> void:
	# 地面阴影
	var shadow := Sprite3D.new()
	shadow.texture = load("res://assets/shadow.png")
	shadow.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	shadow.pixel_size = radius * 2.6 / 128.0
	shadow.position.y = 0.01
	add_child(shadow)

	_marker = Node3D.new()
	add_child(_marker)
	var team_color := Color(0.25, 0.68, 1.0) if player_id == 0 else Color(1.0, 0.3, 0.28)
	var outline := Color(0.04, 0.06, 0.08)
	var silhouette := data.silhouette if data != null else ""
	if silhouette == "cavalry" or (silhouette.is_empty() and data != null and data.shape == "triangle"):
		# 骑兵保留三角军标，但拉长轮廓，形成明显向前的骑乘/冲刺姿态。
		_add_flat_triangle(_marker, radius * 4.1, radius * 2.45, outline, 0.025)
		_add_flat_triangle(_marker, radius * 3.65, radius * 2.05, team_color, 0.035)
		_add_flat_triangle(_marker, radius * 1.15, radius * 0.55, Color(0.97, 0.97, 0.95), 0.045)
	else:
		# 步兵用圆阵表示队形，并用超出圆阵的长矛提供远距离可读的兵种轮廓。
		var spear_outline_width := maxf(radius * 0.2, 0.011)
		var spear_width := maxf(radius * 0.1, 0.006)
		_add_flat_box(
			_marker,
			Vector3(spear_outline_width, 0.018, radius * 3.6),
			outline,
			0.022,
			radius * 1.15
		)
		_add_flat_box(
			_marker,
			Vector3(spear_width, 0.024, radius * 3.5),
			Color(0.82, 0.85, 0.82),
			0.034,
			radius * 1.2
		)
		_add_flat_disc(_marker, radius * 1.15, outline, 0.02)
		_add_flat_disc(_marker, radius, team_color, 0.03)
		_add_flat_triangle(_marker, radius * 0.9, radius * 0.65, Color(0.96, 0.96, 0.96), 0.045)
	_update_marker_rotation()
	_cracks = Node3D.new()
	_cracks.position.y = 0.055
	add_child(_cracks)

	# 选中标记（贴地圆盘）
	_selection_marker = MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = radius * 1.25
	disc.bottom_radius = radius * 1.25
	disc.height = 0.02
	var disc_material := StandardMaterial3D.new()
	disc_material.albedo_color = Color(1.0, 0.85, 0.2, 0.45)
	disc_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	disc_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_selection_marker.mesh = disc
	_selection_marker.material_override = disc_material
	_selection_marker.position.y = 0.015
	_selection_marker.visible = is_selected
	add_child(_selection_marker)

	# 血条（贴地）
	_hp_bar_bg = _make_bar(Color(0.1, 0.1, 0.1, 0.85), 1.0, 0.02)
	_hp_bar_fill = _make_bar(Color(0.3, 0.9, 0.35), 1.0, 0.026)


func _add_flat_disc(parent: Node3D, disc_radius: float, color: Color, y: float) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var mesh := CylinderMesh.new()
	mesh.top_radius = disc_radius
	mesh.bottom_radius = disc_radius
	mesh.height = 0.02
	instance.mesh = mesh
	instance.material_override = _flat_material(color)
	instance.position.y = y
	parent.add_child(instance)
	return instance


func _add_flat_triangle(parent: Node3D, length: float, width: float, color: Color, y: float) -> MeshInstance3D:
	var mesh := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(0.0, 0.0, length * 0.5),
		Vector3(-width * 0.5, 0.0, -length * 0.5),
		Vector3(width * 0.5, 0.0, -length * 0.5),
	])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = _flat_material(color)
	instance.position.y = y
	parent.add_child(instance)
	return instance


func _add_flat_box(
	parent: Node3D,
	box_size: Vector3,
	color: Color,
	y: float,
	z: float
) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = box_size
	instance.mesh = mesh
	instance.material_override = _flat_material(color)
	instance.position = Vector3(0.0, y, z)
	parent.add_child(instance)
	return instance


func _flat_material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_flash_materials.append(material)
	_flash_base_colors[material] = color
	return material


func _update_marker_rotation() -> void:
	if _marker == null:
		return
	var flat_facing := Vector3(facing.x, 0.0, facing.z)
	if flat_facing.length() > 0.001:
		_marker.rotation.y = atan2(flat_facing.x, flat_facing.z)


func _make_bar(color: Color, frac: float, y: float) -> MeshInstance3D:
	var bar := MeshInstance3D.new()
	var box := BoxMesh.new()
	var length := radius * 2.0
	box.size = Vector3(length * frac, 0.02, radius * 0.45)
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bar.mesh = box
	bar.material_override = material
	bar.position = Vector3(-length * (1.0 - frac) / 2.0, y, radius * 1.35)
	add_child(bar)
	return bar


func _update_hp_bar() -> void:
	if _hp_bar_fill == null:
		return
	var frac := clampf(hp / max_hp, 0.0, 1.0)
	var length := radius * 2.0
	var box := _hp_bar_fill.mesh as BoxMesh
	if box != null:
		box.size.x = length * frac
	_hp_bar_fill.position.x = -(length * (1.0 - frac)) / 2.0
	var material := _hp_bar_fill.material_override as StandardMaterial3D
	if material != null:
		material.albedo_color = Color(0.3, 0.9, 0.35).lerp(Color(0.95, 0.25, 0.2), 1.0 - frac)


func _follow_path(delta: float) -> void:
	while not move_points.is_empty():
		var next_point: Vector3 = move_points[0]
		var from := Vector3(global_position.x, 0.0, global_position.z)
		var to := Vector3(next_point.x, 0.0, next_point.z)
		var distance := from.distance_to(to)
		var is_final := move_points.size() == 1
		var stopped_enough := _move_velocity.length() <= maxf(_speed * 0.035, 0.06)
		var waypoint_radius := _arrival_radius + maxf(_move_velocity.length() * delta, 0.001)
		if not is_final:
			waypoint_radius = maxf(waypoint_radius, _move_velocity.length() * delta * 1.2)
		if distance <= waypoint_radius and (not is_final or stopped_enough):
			global_position = to
			move_points.pop_front()
			if is_final:
				_move_velocity = Vector3.ZERO
				_settle_move_facing()
			continue
		_move_position(delta, to, is_final)
		return
	_move_velocity = _move_velocity.move_toward(Vector3.ZERO, _move_deceleration * delta)
	_settle_move_facing()


func _move_position(delta: float, target: Vector3, is_final: bool) -> void:
	var from := Vector3(global_position.x, 0.0, global_position.z)
	var offset := target - from
	var distance := offset.length()
	if distance <= 0.0001:
		_move_velocity = Vector3.ZERO
		return

	var direction := offset / distance
	_desired_facing = direction
	var forward := Vector3(facing.x, 0.0, facing.z)
	if forward.length() < 0.001:
		forward = direction
	var alignment := clampf(forward.normalized().dot(direction), 0.0, 1.0)
	var desired_speed := _speed * lerpf(_min_turn_speed_scale, 1.0, alignment)
	if is_final:
		# 在理论制动距离之外再留出转向/速度插值的余量；越接近终点，
		# 允许速度以 smoothstep 收束，避免最后一帧仍有明显滑速。
		var braking_window := maxf(_speed * _speed / (2.0 * _move_deceleration) * 1.4, 0.1)
		var braking_ratio := clampf((distance - _arrival_radius) / braking_window, 0.0, 1.0)
		desired_speed = minf(desired_speed, _speed * smoothstep(0.0, 1.0, braking_ratio))
		var terminal_speed := minf(_arrival_speed, maxf(distance - _arrival_radius, 0.0) / 0.16)
		desired_speed = maxf(desired_speed, terminal_speed)

	# 位移沿路径加速，朝向独立慢速追随；因此转向需要时间，但不会为了转身绕圈。
	var desired_velocity := direction * desired_speed
	var rate := _move_acceleration
	if _move_velocity.length() > desired_velocity.length() or _move_velocity.dot(desired_velocity) < 0.0:
		rate = _move_deceleration
	_move_velocity = _move_velocity.move_toward(desired_velocity, rate * delta)

	var step := _move_velocity * delta
	if is_final and step.length() >= distance and _move_velocity.dot(direction) > 0.0:
		global_position = target
		_move_velocity = Vector3.ZERO
		move_points.pop_front()
		_settle_move_facing()
		return
	global_position = from + step


func _settle_move_facing() -> void:
	if not move_points.is_empty() or hold_facing.length() < 0.001:
		return
	_desired_facing = hold_facing
	if facing.angle_to(hold_facing) <= 0.025:
		facing = hold_facing
		hold_facing = Vector3.ZERO


func _update_facing(delta: float) -> void:
	if _desired_facing.length() < 0.001:
		return
	var flat_facing := Vector3(facing.x, 0.0, facing.z)
	var flat_desired := Vector3(_desired_facing.x, 0.0, _desired_facing.z).normalized()
	if flat_facing.length() < 0.001:
		facing = flat_desired
		return
	var current_angle := atan2(flat_facing.x, flat_facing.z)
	var target_angle := atan2(flat_desired.x, flat_desired.z)
	var angle_delta := wrapf(target_angle - current_angle, -PI, PI)
	var max_turn := _turn_speed * delta
	var next_angle := current_angle + clampf(angle_delta, -max_turn, max_turn)
	facing = Vector3(sin(next_angle), 0.0, cos(next_angle))


func _is_target_engageable(target: UnitBase) -> bool:
	if target == null or not is_instance_valid(target) or target.hp <= 0.0:
		return false
	if target.player_id == player_id:
		return false
	return _is_contact_with(target)


func _begin_attack(target: UnitBase) -> void:
	if _attack_phase != &"ready" or target == null:
		return
	if not is_instance_valid(target) or target.hp <= 0.0 or not _is_contact_with(target):
		return
	_attack_phase = &"windup"
	_attack_timer = 0.0
	_pending_attack_target = target
	current_target = target
	melee_target = target
	_attack_cooldown = float(data.get_stat(&"attack_interval", 1.0))
	var flat_to_target := Vector3(target.global_position.x - global_position.x, 0.0, target.global_position.z - global_position.z)
	if not _holds_facing_in_combat() and flat_to_target.length() > 0.001:
		_desired_facing = flat_to_target.normalized()


func _advance_attack(delta: float) -> void:
	if _attack_phase == &"ready":
		return
	_attack_timer += delta
	if _attack_phase == &"windup" and _attack_timer >= _attack_windup:
		_resolve_attack_hit()
		_attack_phase = &"recovery"
		_attack_timer = 0.0
	elif _attack_phase == &"recovery" and _attack_timer >= _attack_recovery:
		_attack_phase = &"ready"
		_attack_timer = 0.0
		_pending_attack_target = null


func _resolve_attack_hit() -> void:
	var target := _pending_attack_target
	if target == null or not is_instance_valid(target) or target.hp <= 0.0:
		return
	var hit_distance := radius + target.radius + CONTACT_TOLERANCE + _attack_hit_tolerance
	if horizontal_distance_to(target) > hit_distance:
		return
	var is_counter: bool = CombatSystem.counter_multiplier(data, target.data) > 1.0
	var damage: float = CombatSystem.compute_damage(
		data, target.data, global_position, target.global_position, target.facing, facing
	)
	target.take_damage(damage, self)
	EventBus.unit_attacked.emit(self, target, damage, is_counter)


func _cancel_attack_state() -> void:
	_attack_phase = &"ready"
	_attack_timer = 0.0
	_pending_attack_target = null


## Attack-move retains its formation slot and remaining waypoints throughout a strike.
func _fight_on_route() -> bool:
	if _attack_phase != &"ready":
		return true
	if not is_instance_valid(current_target) or not _is_target_engageable(current_target):
		_acquire_target()
	if current_target == null:
		return false
	_move_velocity = Vector3.ZERO
	_in_melee = true
	if _attack_cooldown <= 0.0:
		_begin_attack(current_target)
	return true


func in_contact_combat() -> bool:
	return _in_melee or _attack_phase != &"ready"


func _acquire_target() -> void:
	var contacts := _find_contact_enemies()
	var best: UnitBase = null
	var best_distance := INF
	for unit in contacts:
		var distance := horizontal_distance_to(unit)
		if distance < best_distance:
			best = unit
			best_distance = distance
	current_target = best


func _holds_facing_in_combat() -> bool:
	return data != null and bool(data.get_stat(&"hold_facing_in_combat", false))


func _can_engage(target: UnitBase) -> bool:
	if target == null or target.data == null:
		return false
	var tags: Array = data.get_stat(&"engage_tags", [])
	if tags.is_empty():
		return true
	for tag in tags:
		if target.data.has_tag(StringName(tag)):
			return true
	return false


func _try_engage_enemy() -> void:
	if data == null or hp <= 0.0:
		return
	var engage_radius := float(data.get_stat(&"engage_radius", 0.4))
	if engage_radius <= 0.0:
		return
	_ensure_separation_grid()
	var center := _grid_cell(global_position)
	var best: UnitBase = null
	var best_score := INF
	for dx in range(-2, 3):
		for dz in range(-2, 3):
			var bucket_value: Variant = _separation_grid.get(Vector2i(center.x + dx, center.y + dz))
			if not (bucket_value is Array):
				continue
			var bucket: Array = bucket_value
			for other_value in bucket:
				if not (other_value is UnitBase):
					continue
				var other: UnitBase = other_value
				if other == self or not is_instance_valid(other) or other.hp <= 0.0:
					continue
				if other.player_id == player_id or not _can_engage(other):
					continue
				var distance := horizontal_distance_to(other)
				if distance > engage_radius:
					continue
				var score := distance
				if other.melee_target != null and other.melee_target != self:
					score += engage_radius
				if score < best_score:
					best = other
					best_score = score
	if best == null:
		return
	melee_target = best
	current_target = best


func _process_melee() -> void:
	if melee_target == null or not is_instance_valid(melee_target) or melee_target.hp <= 0.0:
		melee_target = null
		current_target = null
		return
	_in_melee = _is_contact_with(melee_target)
	if _attack_phase != &"ready":
		return
	var contacts := _find_contact_enemies()
	if contacts.is_empty():
		var leash := float(data.get_stat(&"leash_radius", 0.9))
		if horizontal_distance_to(melee_target) > leash:
			melee_target = null
			current_target = null
		return
	if not (melee_target in contacts):
		melee_target = contacts[0]
		current_target = contacts[0]
	if _attack_cooldown <= 0.0:
		# 每次起手只锁定一个主目标；接触其他敌人不会在同一节拍内分摊攻击。
		_begin_attack(melee_target)


func _is_contact_with(target: UnitBase) -> bool:
	if target == null or not is_instance_valid(target):
		return false
	return horizontal_distance_to(target) <= radius + target.radius + CONTACT_TOLERANCE


func _find_contact_enemies() -> Array[UnitBase]:
	var contacts: Array[UnitBase] = []
	_ensure_separation_grid()
	var center := _grid_cell(global_position)
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var bucket_value: Variant = _separation_grid.get(Vector2i(center.x + dx, center.y + dz))
			if not (bucket_value is Array):
				continue
			var bucket: Array = bucket_value
			for other_value in bucket:
				if not (other_value is UnitBase):
					continue
				var other: UnitBase = other_value
				if other == self or not is_instance_valid(other) or other.hp <= 0.0:
					continue
				if other.player_id == player_id:
					continue
				if _is_contact_with(other):
					contacts.append(other)
	return contacts


func _update_visual_feedback(delta: float) -> void:
	if _marker == null or _dying:
		return
	_shake_phase += delta * 55.0
	_gait_phase += delta * (8.0 + _move_velocity.length() * 5.0)
	var marker_offset := Vector3.ZERO
	if _in_melee:
		var amount := radius * 0.45
		marker_offset += Vector3(
			sin(_shake_phase * 1.9) * amount,
			0.0,
			cos(_shake_phase * 2.7) * amount
		)
	var speed_fraction := clampf(_move_velocity.length() / maxf(_speed, 0.001), 0.0, 1.0)
	marker_offset.y = absf(sin(_gait_phase)) * radius * 0.09 * speed_fraction

	if _attack_phase == &"windup":
		var windup := clampf(_attack_timer / _attack_windup, 0.0, 1.0)
		marker_offset.z = -radius * 0.32 * windup
	elif _attack_phase == &"recovery":
		var recovery := clampf(_attack_timer / _attack_recovery, 0.0, 1.0)
		marker_offset.z = radius * 0.72 * (1.0 - recovery)

	if _hit_recoil_timer > 0.0:
		_hit_recoil_timer = maxf(_hit_recoil_timer - delta, 0.0)
		var recoil := radius * 0.9 * (_hit_recoil_timer / HIT_RECOIL_DURATION)
		var right := Vector3(-facing.z, 0.0, facing.x)
		marker_offset.x += _hit_recoil_direction.dot(right) * recoil
		marker_offset.z += _hit_recoil_direction.dot(facing) * recoil
	_marker.position = marker_offset

	if _hit_flash_timer > 0.0:
		_flash_active = true
		_hit_flash_timer = maxf(_hit_flash_timer - delta, 0.0)
		var flash := clampf(_hit_flash_timer / HIT_FLASH_DURATION, 0.0, 1.0)
		for material in _flash_materials:
			var base_color: Color = _flash_base_colors.get(material, material.albedo_color)
			material.albedo_color = base_color.lerp(Color(1.0, 0.98, 0.82), flash * 0.9)
	elif _flash_active:
		_restore_flash_colors()


func _restore_flash_colors() -> void:
	for material in _flash_materials:
		material.albedo_color = _flash_base_colors.get(material, material.albedo_color)
	_flash_active = false


func _trigger_hit_reaction(attacker: UnitBase, amount: float) -> void:
	_hit_flash_timer = HIT_FLASH_DURATION
	_hit_recoil_timer = HIT_RECOIL_DURATION
	if attacker != null and is_instance_valid(attacker):
		_hit_recoil_direction = Vector3(
			global_position.x - attacker.global_position.x,
			0.0,
			global_position.z - attacker.global_position.z
		)
		if _hit_recoil_direction.length() > 0.001:
			_hit_recoil_direction = _hit_recoil_direction.normalized()
		else:
			_hit_recoil_direction = -facing
	else:
		_hit_recoil_direction = -facing
	# 重击略微加长可读性，但上限保持短促，避免战斗动作拖慢。
	_hit_recoil_timer = minf(HIT_RECOIL_DURATION + amount * 0.001, 0.18)


func _apply_separation(delta: float) -> void:
	_ensure_separation_grid()
	var center := _grid_cell(global_position)
	var push := Vector3.ZERO
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var bucket_value: Variant = _separation_grid.get(Vector2i(center.x + dx, center.y + dz))
			if not (bucket_value is Array):
				continue
			var bucket: Array = bucket_value
			for other_value in bucket:
				if not (other_value is UnitBase):
					continue
				var other: UnitBase = other_value
				if other == self or not is_instance_valid(other) or other.hp <= 0.0:
					continue
				var away := Vector3(
					global_position.x - other.global_position.x,
					0.0,
					global_position.z - other.global_position.z
				)
				var distance := away.length()
				var min_distance := radius + other.radius + 0.005
				if distance >= min_distance:
					continue
				if distance < 0.0001:
					var angle := float((instance_id * 37 + other.instance_id * 11) % 360) * PI / 180.0
					away = Vector3(cos(angle), 0.0, sin(angle))
					distance = 0.0001
				push += away.normalized() * (min_distance - distance)
	if push != Vector3.ZERO:
		var strength: float = float(data.get_stat(&"separation_strength", 2.0))
		# 只做小步、连续的位置修正，避免分离系统把单位瞬移或来回抖动。
		var correction := clampf(strength * delta * 5.0, 0.0, 0.18)
		global_position += push * correction


static func _ensure_separation_grid() -> void:
	var frame := Engine.get_physics_frames()
	if frame == _separation_frame:
		return
	_separation_frame = frame
	_separation_grid.clear()
	for unit in registry:
		if not is_instance_valid(unit) or unit.hp <= 0.0:
			continue
		var cell := _grid_cell(unit.global_position)
		var bucket: Array = _separation_grid.get(cell, [])
		bucket.append(unit)
		_separation_grid[cell] = bucket


static func _grid_cell(position: Vector3) -> Vector2i:
	return Vector2i(floori(position.x / SEPARATION_CELL_SIZE), floori(position.z / SEPARATION_CELL_SIZE))


static func _closest_point_on_segment(point: Vector3, a: Vector3, b: Vector3) -> Vector3:
	var p := Vector2(point.x, point.z)
	var pa := Vector2(a.x, a.z)
	var pb := Vector2(b.x, b.z)
	var ab := pb - pa
	var length_squared := ab.length_squared()
	if length_squared <= 0.000001:
		return Vector3(pa.x, 0.0, pa.y)
	var t := clampf((p - pa).dot(ab) / length_squared, 0.0, 1.0)
	return Vector3(pa.x + ab.x * t, 0.0, pa.y + ab.y * t)


func _start_charge() -> void:
	var max_speed := float(data.get_stat(&"charge_max_speed", 0.0))
	if max_speed <= 0.0:
		return
	melee_target = null
	current_target = null
	move_points.clear()
	hold_facing = Vector3.ZERO
	_move_velocity = Vector3.ZERO
	_desired_facing = facing
	attack_moving = false
	is_charging = true
	_charge_elapsed = 0.0
	_charge_speed = _speed
	_charge_hits.clear()
	_dust_timer = 0.0


func _process_charge(delta: float) -> void:
	var duration := maxf(float(data.get_stat(&"charge_duration", 4.0)), 0.01)
	var max_duration := maxf(float(data.get_stat(&"charge_max_duration", 7.0)), duration)
	var max_speed := float(data.get_stat(&"charge_max_speed", _speed))
	_charge_elapsed += delta
	var ramp := clampf(_charge_elapsed / duration, 0.0, 1.0)
	_charge_speed = lerpf(_speed, max_speed, ramp)
	if _charge_speed <= 0.05:
		_cancel_charge()
		return

	var flat_facing := Vector3(facing.x, 0.0, facing.z)
	if flat_facing.length() < 0.001:
		flat_facing = Vector3.RIGHT
	flat_facing = flat_facing.normalized()
	var previous_position := global_position
	global_position += flat_facing * _charge_speed * delta
	_handle_charge_collisions(flat_facing, previous_position)

	_dust_timer -= delta
	if _dust_timer <= 0.0:
		_dust_timer = 0.07
		EventBus.charge_dust.emit(Vector3(global_position.x, 0.02, global_position.z))

	if _charge_elapsed >= max_duration:
		_cancel_charge()


func _handle_charge_collisions(flat_facing: Vector3, from: Vector3) -> void:
	var to := global_position
	for unit in registry:
		if unit == self or not is_instance_valid(unit) or unit.hp <= 0.0:
			continue
		var closest := _closest_point_on_segment(unit.global_position, from, to)
		var offset := Vector3(unit.global_position.x - closest.x, 0.0, unit.global_position.z - closest.z)
		var distance := offset.length()
		if distance > radius + unit.radius + 0.03:
			continue
		var from_to_unit := Vector3(unit.global_position.x - from.x, 0.0, unit.global_position.z - from.z)
		if from_to_unit.dot(flat_facing) < -0.05:
			continue
		if _charge_hits.has(unit.instance_id):
			continue
		if unit.is_charging:
			continue

		if unit.player_id == player_id:
			_charge_hits[unit.instance_id] = true
			var side := Vector3(-flat_facing.z, 0.0, flat_facing.x)
			var side_sign := 1.0 if offset.dot(side) >= 0.0 else -1.0
			if absf(offset.dot(side)) < 0.0001:
				side_sign = 1.0 if unit.instance_id % 2 == 0 else -1.0
			var dodge := float(data.get_stat(&"charge_friendly_dodge", 0.35))
			unit.move_points.clear()
			unit.move_points.append(Vector3(
				unit.global_position.x + side.x * side_sign * dodge,
				0.0,
				unit.global_position.z + side.z * side_sign * dodge
			))
			unit.current_target = null
			continue

		var target_toughness := float(unit.data.get_stat(&"toughness", 0.0))
		var momentum := float(data.get_stat(&"mass", 1.0)) * _charge_speed
		_charge_hits[unit.instance_id] = true
		var charge_damage := CombatSystem.compute_charge_damage(data, unit.data, momentum)
		unit.take_damage(charge_damage, self)
		EventBus.unit_attacked.emit(self, unit, charge_damage, false)
		var impact_strength := clampf(momentum / 10.0, 0.25, 1.0)
		EventBus.charge_impact.emit(unit.global_position, impact_strength)
		if momentum - target_toughness > 0.0 and is_instance_valid(unit) and unit.hp > 0.0:
			var push_scale := float(data.get_stat(&"charge_push_scale", 0.16))
			var push_distance := clampf((momentum - target_toughness) * push_scale, 0.03, 0.08)
			var push_direction := offset.normalized() if offset.length() > 0.001 else flat_facing
			unit.global_position += push_direction * push_distance
			EventBus.charge_dust.emit(Vector3(unit.global_position.x, 0.02, unit.global_position.z))
			melee_target = unit
			current_target = unit
			_cancel_charge()
			return


func _cancel_charge() -> void:
	is_charging = false
	_charge_speed = 0.0
	_charge_hits.clear()


func _update_cracks() -> void:
	if _cracks == null or max_hp <= 0.0:
		return
	var fraction := hp / max_hp
	var target_count := 0
	if fraction <= 0.25:
		target_count = 3
	elif fraction <= 0.5:
		target_count = 2
	elif fraction <= 0.75:
		target_count = 1
	while _crack_count < target_count:
		_add_crack(_crack_count)
		_crack_count += 1


func _add_crack(index: int) -> void:
	var crack := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(radius * 2.2, 0.004, 0.004)
	crack.mesh = box
	crack.material_override = _flat_material(Color(0.05, 0.04, 0.03))
	crack.rotation.y = deg_to_rad(25.0 + 37.0 * float(index))
	crack.position = Vector3(
		(float(index) - 1.0) * radius * 0.22,
		0.0,
		(float(index) - 1.0) * radius * 0.12
	)
	_cracks.add_child(crack)


func _die() -> void:
	if _dying:
		return
	_dying = true
	hp = 0.0
	set_physics_process(false)
	registry.erase(self)
	EventBus.unit_died.emit(self)
	if _selection_marker != null:
		_selection_marker.visible = false
	if _hp_bar_bg != null:
		_hp_bar_bg.visible = false
	if _hp_bar_fill != null:
		_hp_bar_fill.visible = false
	if _marker == null:
		queue_free()
		return
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(_marker, "scale", Vector3(1.08, 0.62, 0.24), 0.28) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(_marker, "rotation:z", deg_to_rad(72.0), 0.28) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(_marker, "position:y", -radius * 0.18, 0.28)
	for material in _flash_materials:
		tween.tween_property(material, "albedo_color:a", 0.0, 0.25)
	if _cracks != null:
		tween.tween_property(_cracks, "scale", Vector3(0.35, 1.0, 0.35), 0.24)
	tween.chain().tween_callback(queue_free)
