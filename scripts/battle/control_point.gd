extends RefCounted

const HOLD_TIME := 20.0
var progress := 0.0  # Positive for the player, negative for the enemy.
var occupants := [0, 0]


func update(units: Dictionary, center: Vector3, radius: float, delta: float) -> int:
	occupants.fill(0)
	for unit: UnitBase in units.values():
		if unit.hp > 0.0 and unit.global_position.distance_squared_to(center) <= radius * radius:
			occupants[unit.player_id] += 1
	if occupants[0] == 0 and occupants[1] == 0:
		progress = move_toward(progress, 0.0, delta)
	elif occupants[0] == 0 or occupants[1] == 0:
		var side := 0 if occupants[0] > 0 else 1
		var direction := 1.0 if side == 0 else -1.0
		# Taking sole possession breaks the previous owner's hold.
		progress = maxf(0.0, progress * direction) * direction + direction * delta
		if absf(progress) >= HOLD_TIME - 0.00001:
			progress = direction * HOLD_TIME
			return side
	return -1


func status() -> String:
	if occupants[0] and occupants[1]:
		return "contested"
	if occupants[0]:
		return "friendly"
	if occupants[1]:
		return "hostile"
	return "empty"
