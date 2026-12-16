extends SceneTree

var failed := false

func _initialize() -> void:
	run.call_deferred()

func check(ok: bool, description: String) -> void:
	if not ok:
		failed = true
		push_error(description)

func run() -> void:
	var world = root.get_node("WorldState")
	world.start_new_game()
	world.begin_engagement("p1", "e1")
	var scene := load("res://scenes/battle.tscn") as PackedScene
	var battle = scene.instantiate()
	root.add_child(battle)
	check(battle.next_unit_id == 140, "Initial deployment")
	for unit in battle.units_by_id.values():
		if unit.player_id == 1 or str(unit.data.id) == "light_cavalry":
			unit.hp = 0
	battle._check_battle_end()
	check(battle._survivors == {"spearman": 50}, "Survivors")
	world.resolve_battle("player", battle._survivors)
	battle.free()
	var army: Dictionary = world.get_dot("p1")
	check(world.get_dot("e1").is_empty(), "Loser removed")
	army.encircled = true
	world.reinforce(army, 6, 100)
	army.encircled = false
	army.target = Vector2.ZERO
	world.reinforce(army, 6, 100)
	army.target = null
	army.supply = 90
	world.reinforce(army, 6, 100)
	check(world.headcount(army.roster) == 50, "Blocked reinforcements")
	army.supply = 100
	world.reinforce(army, 3, 100)
	check(army.roster.get("light_cavalry") == 1, "Rebuild missing type")
	world.begin_engagement("p1", "e2")
	battle = scene.instantiate()
	root.add_child(battle)
	check(battle.next_unit_id == 121, "Second deployment")
	battle.free()
	world.start_new_game()
	check(world.headcount(world.get_dot("p1").roster) == 70, "Reset")
	print("Campaign checks passed" if not failed else "Campaign checks failed")
	quit(1 if failed else 0)
