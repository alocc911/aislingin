extends SceneTree
const World = preload("res://scripts/FreeplayWorld.gd")
var failures: int = 0
# Frozen source IDs from the previous 100-seed run, so success rates are
# directly comparable even if the revised frontier detector finds more sites.
const PREVIOUS_FRONTIERS: Dictionary = {
	1: [0, 15],
	2: [0, 17],
	3: [0, 18],
	4: [0, 19],
	5: [0, 17],
	6: [0, 16],
	7: [0, 15],
	8: [0, 16],
	9: [0, 15],
	10: [0, 16],
	11: [0, 17],
	12: [0, 16],
	13: [0, 16],
	14: [0, 17],
	15: [0, 17],
	16: [0, 18],
	17: [0, 15],
	18: [0, 17],
	19: [0, 16],
	20: [0, 16],
	21: [0, 18],
	22: [0, 15],
	23: [0, 17],
	24: [0, 17],
	25: [0, 18],
	26: [0, 15],
	27: [0, 18],
	28: [0, 15],
	29: [0, 17],
	30: [0, 17],
	31: [0, 18],
	32: [0, 16],
	33: [0, 13],
	34: [1, 16],
	35: [0, 16],
	36: [0, 14],
	37: [0, 17],
	38: [0, 16],
	39: [0, 16],
	40: [0, 17],
	41: [0, 16],
	42: [0, 15],
	43: [0, 17],
	44: [0, 15],
	45: [0, 16],
	46: [0, 18],
	47: [0, 17],
	48: [0, 17],
	49: [0, 16],
	50: [0, 17],
	51: [0, 16],
	52: [0, 15],
	53: [0, 17],
	54: [0, 17],
	55: [0, 18],
	56: [0, 17],
	57: [0, 16],
	58: [0, 17],
	59: [0, 17],
	60: [0, 15],
	61: [0, 18],
	62: [0, 17],
	63: [0, 18],
	64: [0, 18],
	65: [0, 16],
	66: [0, 16],
	67: [0, 17],
	68: [0, 16],
	69: [0, 17],
	70: [0, 18],
	71: [0, 18],
	72: [0, 15],
	73: [0, 15],
	74: [0, 16],
	75: [0, 17],
	76: [0, 16],
	77: [0, 16],
	78: [0, 12],
	79: [0, 14],
	80: [0, 17],
	81: [0, 17],
	82: [0, 17],
	83: [0, 14],
	84: [0, 15],
	85: [0, 15],
	86: [0, 16],
	87: [0, 19],
	88: [0, 16],
	89: [0, 16],
	90: [0, 16],
	91: [1, 18],
	92: [0, 17],
	93: [0, 17],
	94: [0, 18],
	95: [0, 15],
	96: [0, 20],
	97: [0, 15],
	98: [0, 17],
	99: [0, 18],
	100: [0, 18],
}

func _initialize() -> void:
	call_deferred("_run")

func _check(condition: bool, label: String) -> void:
	if not condition:
		failures += 1
		push_error("FREEPLAY_TEST_FAIL: " + label)

func _rect(x: float, y: float, w: float, h: float) -> PackedVector2Array:
	return PackedVector2Array([Vector2(x,y),Vector2(x+w,y),Vector2(x+w,y+h),Vector2(x,y+h)])

func _run() -> void:
	var original := _rect(0,0,10,10)
	var saved := original.duplicate()
	var clipped: Dictionary = World.subtract(original, [_rect(5,-1,10,12)])
	_check(clipped.get("ok",false), "crop accepted")
	var parts: Array = clipped.get("parts",[])
	_check(parts.size() == 1, "one surviving polygon")
	if parts.size() == 1:
		_check(is_equal_approx(absf(World.area(parts[0])),50.0), "crop removes exactly overlapping area")
		_check(World.bounds(parts[0]).is_equal_approx(Rect2(0,0,5,10)), "crop preserves scale and placement")
	_check(original == saved, "original geometry unchanged")
	var multi: Dictionary = World.subtract(original, [_rect(4,-1,2,12)])
	_check(multi.get("ok",false) and multi.get("parts",[]).size() == 2, "split geometry is not silently merged")
	var fully: Dictionary = World.subtract(original, [_rect(-1,-1,12,12)])
	_check(fully.get("ok",false) and fully.get("parts",[]).is_empty(), "fully covered geometry removed")
	var hole: Dictionary = World.subtract(original, [_rect(2,2,2,2)])
	_check(not hole.get("ok",true), "unsupported holes rejected")
	var wall: Array = World.closed_segments(Vector2.ZERO,Vector2(10,0),[{"a":Vector2(3,0),"b":Vector2(7,0)}])
	_check(wall.size() == 2, "wall split at gate")
	if wall.size() == 2:
		_check(wall[0]["b"].is_equal_approx(Vector2(3,0)) and wall[1]["a"].is_equal_approx(Vector2(7,0)), "only gate open")
	var regions: Array = [{"id":0,"province_ids":[0],"provinces":[{"id":0,"polygon":original}],"coasts":[original]}]
	var states: Array = [{"id":0,"neighbors":[]}]
	_check(World.validate_regions(regions,states),"valid region data")
	_check(World.validate_regions(bytes_to_var(var_to_bytes(regions)),states),"save geometry round trip")
	_check(not World.validate_regions(regions,[{"id":0,"neighbors":[99]}]),"dangling adjacency rejected")
	_test_hole_crop()
	_test_gate_selection()
	_test_narrow_connections()
	_test_connected_crop_and_rotation()
	var seed_start: int = 0
	var seed_count: int = 0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seed-start="):
			seed_start = int(arg.trim_prefix("--seed-start="))
		elif arg.begins_with("--seed-count="):
			seed_count = int(arg.trim_prefix("--seed-count="))
	if seed_count > 0:
		for seed_value in range(seed_start, seed_start + seed_count):
			_test_generated_seed(seed_value)
	else:
		await _test_miral()
	if failures == 0:
		print("FREEPLAY_TEST_PASS")
	quit(0 if failures == 0 else 1)

func _test_hole_crop() -> void:
	var outer := _rect(0, 0, 1000, 1000)
	var hole := _rect(200, 200, 200, 200)
	# Same winding intentionally: matches the problematic old-save case.
	var rings: Array = World.oriented_coasts([outer, hole])
	_check(rings.size() == 2 and World.area(rings[1]) < 0.0, "nested hole normalized without changing coordinates")
	var cropped: Dictionary = World.crop_coasts([outer, hole], [_rect(-100, -100, 200, 1200)])
	_check(cropped.get("ok", false), "multi-ring map accepted")
	if cropped.get("ok", false):
		_check(cropped["coasts"].size() == 2, "interior hole retained")
		_check(is_equal_approx(World.net_area(cropped["coasts"]), 860000.0), "exact cropped net area with hole")
	var notch: Dictionary = World.crop_coasts([outer, hole], [_rect(-100, -100, 350, 1200)])
	_check(notch.get("ok", false), "cut crossing a hole produces notch")
	if notch.get("ok", false):
		_check(notch["coasts"].size() == 1, "opened hole is not a detached ring")
		_check(is_equal_approx(World.net_area(notch["coasts"]), 720000.0), "exact cropped net area with notch")

func _test_gate_selection() -> void:
	var source: Dictionary = {"id": 19, "polygon": _rect(-1000, 0, 1000, 1000)}
	var candidate: Dictionary = {"provinces": [
		{"id": 0, "polygon": _rect(0, 0, 1000, 650)},
		{"id": 1, "polygon": _rect(0, 650, 1000, 350)}
	]}
	var contacts: Array = [{"a": Vector2(0, 0), "b": Vector2(0, 1000), "outward": Vector2.RIGHT}]
	var passage: Dictionary = World.select_gate(contacts, candidate, source, Vector2.ZERO, [])
	_check(not passage.is_empty(), "choose one valid opening despite contact with multiple provinces")
	if not passage.is_empty():
		_check(int(passage["entry"]) == 0, "single entrance province")
		for gate in passage["gates"]:
			_check(Vector2(gate["b"]).y <= 650.0, "other entry remains closed")
		var closed: Array = World.closed_segments(Vector2(0, 0), Vector2(0, 1000), passage["gates"])
		_check(not closed.is_empty() and Vector2(closed[-1]["b"]).y == 1000.0, "remaining contact still walled")
	var unavailable: Dictionary = World.select_gate(contacts, candidate, source, Vector2.ZERO, [{"a": Vector2(0, 0), "b": Vector2(0, 1000)}])
	_check(unavailable.is_empty(), "cannot reuse an existing opening")

# A real but tiny coastal interval must not be lost to sample spacing,
# the old nominal width threshold or the minimum ball size.
func _test_narrow_connections() -> void:
	var source: Dictionary = {"id": 19, "polygon": _rect(-100, 123, 100, 4)}
	var candidate: Dictionary = {"provinces": [{"id": 0, "polygon": _rect(0, 0, 100, 1000)}]}
	var contacts: Array = [{"a": Vector2(0,0), "b": Vector2(0,1000), "outward": Vector2.RIGHT}]
	var gate: Dictionary = World.select_gate(contacts, candidate, source, Vector2.ZERO, [])
	_check(not gate.is_empty(), "four-unit connection accepted below any ball width")
	if not gate.is_empty():
		_check(is_equal_approx(float(gate["length"]), 4.0), "tiny connection retains entire available width")
		_check(Vector2(gate["gates"][0]["a"]).is_equal_approx(Vector2(0,123)), "tiny connection begins exactly at source boundary")
		_check(Vector2(gate["gates"][0]["b"]).is_equal_approx(Vector2(0,127)), "tiny connection ends exactly at source boundary")
		for segment in World.closed_segments(Vector2(0,0), Vector2(0,1000), gate["gates"]):
			var wall: Dictionary = World.wall_spec(segment["a"], segment["b"], gate["gates"])
			_check(not Geometry2D.is_point_in_polygon(Vector2(1,125), wall["polygon"]), "wall endcap does not seal four-unit opening")

	var initial: Dictionary = {"id": 0, "province_ids": [19], "provinces": [source], "coasts": [_rect(-100,0,100,1000)], "gates": []}
	_check(not World.anchors([initial], 19).is_empty(), "province with four units of coastline has expansion anchor")
	var smaller: Dictionary = {"id": 19, "polygon": _rect(-100, 123, 100, 0.5)}
	var tiny: Dictionary = World.select_gate(contacts, candidate, smaller, Vector2.ZERO, [])
	_check(not tiny.is_empty() and absf(float(tiny.get("length", 0.0)) - 0.5) < 0.01, "sub-unit positive coastline accepted")
	var point_only: Dictionary = {"id": 19, "polygon": _rect(-100, -100, 100, 100)}
	_check(World.select_gate(contacts, candidate, point_only, Vector2.ZERO, []).is_empty(), "point-only contact is not a shared boundary")
	var partial: Dictionary = {"provinces": [{"id": 0, "polygon": _rect(0, 124, 100, 1)}]}
	var partial_gate: Dictionary = World.select_gate(contacts, partial, source, Vector2.ZERO, [])
	_check(not partial_gate.is_empty() and absf(float(partial_gate.get("length", 0.0)) - 1.0) < 0.01, "exact overlap of two short province intervals")

func _initial_region(generator: LevelGenerator, seed_value: int) -> Dictionary:
	var generated: Dictionary = generator.build_freeplay_candidate(seed_value, 1)
	if not generated.get("accepted", false):
		_check(false, "initial map generation seed %d" % seed_value)
		return {}
	return World.pack_region(generated["layout"], generator, 0, 1)

func _frontier_ids(regions: Array, region: Dictionary) -> Array[int]:
	var ids: Array[int] = []
	for id in region["province_ids"]:
		if not World.anchors(regions, int(id)).is_empty():
			ids.append(int(id))
	return ids

func _assert_placement(generator: LevelGenerator, regions: Array, source_id: int, seed_value: int, turn: int) -> Dictionary:
	var first_id: int = 0
	for region in regions:
		for id in region["province_ids"]:
			first_id = maxi(first_id, int(id) + 1)
	var old_bytes: PackedByteArray = var_to_bytes(regions)
	var diagnostics: Dictionary = {}
	var result: Dictionary = World.find_placement(generator, regions, source_id, seed_value, 1, turn, first_id, diagnostics)
	var label: String = "seed %d source %d turn %d" % [seed_value, source_id, turn]
	_check(var_to_bytes(regions) == old_bytes, label + " leaves established geography byte-for-byte unchanged")
	_check(not result.is_empty(), label + " expands; rejections=" + JSON.stringify(diagnostics))
	if result.is_empty():
		return {}
	_check(int(result["created_turn"]) == turn and not result["bosses_spawned"], label + " regional boss schedule retained")
	_check(int(result["source_id"]) == source_id, label + " correct source")
	var entry: int = int(result["entry_id"])
	var outside_links: int = 0
	for p in result["provinces"]:
		_check(int(p["id"]) >= first_id, label + " globally unique id")
		for neighbor in p["neighbors"]:
			if int(neighbor) < first_id:
				outside_links += 1
				_check(int(neighbor) == source_id and int(p["id"]) == entry, label + " only intended strategic connection")
	_check(outside_links == 1, label + " exactly one external neighbor")
	for old_region in regions:
		for old_coast in World.oriented_coasts(old_region["coasts"]):
			if World.area(old_coast) <= 0.0:
				continue
			for new_coast in result["coasts"]:
				if World.area(new_coast) <= 0.0:
					continue
				var overlap: float = 0.0
				for intersection in Geometry2D.intersect_polygons(old_coast, new_coast):
					overlap += absf(World.area(intersection))
				_check(overlap < 10.0, label + " no overlapping region interiors")
	_check(float(result["gate_length"]) > 0.0, label + " positive-length gate; no minimum width")
	var clearance: Dictionary = result.get("passage_clearance", {})
	_check(clearance == World.passage_clearance(regions, result), label + " physical accessibility diagnostic reproducible")
	if clearance.is_empty():
		print("FREEPLAY_NARROW_OR_BLOCKED: %s gate=%.3f" % [label, float(result["gate_length"])])
	_check(result.has("placement_angle") and result.has("placement_offset"), label + " rigid transform recorded")
	var world: Array = regions.duplicate(true)
	var source: Dictionary = World.find_province(world, source_id)
	source["neighbors"].append(entry)
	world.append(result)
	var states: Array = []
	for region in world:
		states.append_array(region["provinces"])
	_check(World.validate_regions(bytes_to_var(var_to_bytes(world)), states), label + " expanded world save round trip")
	print("FREEPLAY_EXPANSION_PASS: %s provinces=%d gate=%.3f rotation=%.2f clearance=%s" % [label, result["province_ids"].size(), float(result["gate_length"]), rad_to_deg(float(result["placement_angle"])), "no" if clearance.is_empty() else "yes"])
	return result

# Exercise the actual collision rectangles generated by LevelGenerator, not
# merely strategic adjacency or the reported length of an irregular gate.
func _test_physics_passage(_generator: LevelGenerator, regions: Array, result: Dictionary, label: String) -> void:
	# The requested rule accepts even connections physically too narrow
	# for a ball. Record those rather than fail the strategic expansion.
	if result.get("passage_clearance", {}).is_empty():
		print("FREEPLAY_PHYSICS_UNAVAILABLE: %s gate=%.3f" % [label, float(result["gate_length"])])
		return
	var fixtures := Node2D.new()
	root.add_child(fixtures)
	var world: Array = regions.duplicate()
	world.append(result)
	var gates: Array = World.all_gates(world)
	for region in world:
		var skipped: Array = gates.duplicate()
		skipped.append_array(region.get("contacts", []))
		for coast in World.oriented_coasts(region["coasts"]):
			for i in range(coast.size()):
				for segment in World.closed_segments(coast[i], coast[(i + 1) % coast.size()], skipped):
					World.spawn_wall(fixtures, segment["a"], segment["b"], gates, Color.WHITE)
		for item in region.get("terrain", []):
			for component in item.get("components", []):
				if int(component.get("type", -1)) != ZoneTemplate.ComponentType.OBSTACLE:
					continue
				var center: Vector2 = Vector2(item["origin"]) + (Vector2(component.get("local_pos", Vector2.ZERO)) * float(item["scale"])).rotated(float(item["rotation"]))
				var obstacle := StaticBody2D.new()
				obstacle.collision_layer = LevelConfig.MASK_WALLS
				obstacle.position = center
				var circle := CircleShape2D.new()
				circle.radius = maxf(1.0, float(component.get("radius", 0.0)) * float(item["scale"]))
				var collider := CollisionShape2D.new()
				collider.shape = circle
				obstacle.add_child(collider)
				fixtures.add_child(obstacle)
	await physics_frame
	await physics_frame
	var passage: Dictionary = result["passage_clearance"]
	var shape := CircleShape2D.new()
	shape.radius = LevelConfig.BALL_RADIUS_MIN_GRAND_MAP
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	query.collision_mask = LevelConfig.MASK_WALLS
	query.transform = Transform2D(0.0, passage["a"])
	var space: PhysicsDirectSpaceState2D = root.get_world_2d().direct_space_state
	_check(space.intersect_shape(query, 1).is_empty(), label + " physical start clear")
	query.motion = Vector2(passage["b"]) - Vector2(passage["a"])
	var motion: PackedFloat32Array = space.cast_motion(query)
	_check(motion.size() == 2 and motion[0] >= 0.999, label + " actual Godot physics sweep clears passage")
	query.motion = Vector2.ZERO
	query.transform = Transform2D(0.0, passage["b"])
	_check(space.intersect_shape(query, 1).is_empty(), label + " physical destination clear")
	fixtures.queue_free()
	await process_frame

func _test_connected_crop_and_rotation() -> void:
	var original := _rect(0, 0, 1000, 1000)
	var components: Array = World.crop_components([original], [_rect(400, -10, 200, 1020)])
	_check(components.size() == 2, "split land returns both components for gate selection")
	var total: float = 0.0
	for component in components:
		total += World.net_area(component)
		_check(is_equal_approx(World.net_area(component), 400000.0), "disconnected component retains exact geometry")
	_check(is_equal_approx(total, 800000.0), "only overlap removed by boolean split")
	var enclosed: Array = World.crop_components([original], [_rect(250, 250, 200, 200)])
	_check(enclosed.size() == 1 and enclosed[0].size() == 2, "enclosed overlap remains a hole")
	if enclosed.size() == 1:
		_check(is_equal_approx(World.net_area(enclosed[0]), 960000.0), "enclosed overlap cropped without filling hole")
	var rotated: PackedVector2Array = World.rigid_polygon(original, PI / 3.0, Vector2(200, 300))
	_check(is_equal_approx(World.area(original), World.area(rotated)), "rigid rotation preserves area")
	for i in range(original.size()):
		_check(is_equal_approx(original[i].distance_to(original[(i + 1) % original.size()]), rotated[i].distance_to(rotated[(i + 1) % rotated.size()])), "rigid rotation preserves each edge length")

func _test_miral() -> void:
	var generator := LevelGenerator.new()
	var initial: Dictionary = _initial_region(generator, 1886207526)
	if initial.is_empty():
		return
	var regions: Array = [initial]
	var source: Dictionary = World.find_province(regions, 19)
	_check(source.get("province_name", "") == "Miral", "recreated original Miral province from supplied save seed")
	if source.is_empty():
		return
	var turn21: Dictionary = _assert_placement(generator, regions, 19, 1886207526, 21)
	if not turn21.is_empty():
		await _test_physics_passage(generator, regions, turn21, "Miral turn 21")
	var turn22: Dictionary = _assert_placement(generator, regions, 19, 1886207526, 22)
	if turn22.is_empty():
		return
	await _test_physics_passage(generator, regions, turn22, "Miral turn 22")
	var expanded: Array = regions.duplicate(true)
	var expanded_source: Dictionary = World.find_province(expanded, 19)
	expanded_source["neighbors"].append(int(turn22["entry_id"]))
	expanded.append(turn22)
	# Five newly generated maps in total, each expanding the preceding
	# region. The source is deterministic; never try other sources to hide
	# a failed placement.
	for step in range(1, 5):
		var last: Dictionary = expanded[-1]
		var frontier: Array[int] = _frontier_ids(expanded, last)
		_check(not frontier.is_empty(), "chain step %d has exterior frontier" % step)
		if frontier.is_empty():
			break
		var source_id: int = frontier[floori(float(frontier.size()) / 2.0)]
		var next: Dictionary = _assert_placement(generator, expanded, source_id, 1886207526, 22 + step * 10)
		if next.is_empty():
			break
		await _test_physics_passage(generator, expanded, next, "chain step %d" % step)
		var source_geometry: Dictionary = World.find_province(expanded, source_id)
		source_geometry["neighbors"].append(int(next["entry_id"]))
		expanded.append(next)
	_check(expanded.size() == 6, "five consecutive expansions from Miral starting map")
	print("FREEPLAY_CHAIN_REGIONS: %d" % expanded.size())

func _test_generated_seed(seed_value: int) -> void:
	var generator := LevelGenerator.new()
	var initial: Dictionary = _initial_region(generator, seed_value)
	if initial.is_empty():
		return
	var regions: Array = [initial]
	var frontier: Array = PREVIOUS_FRONTIERS.get(seed_value, _frontier_ids(regions, initial))
	_check(not frontier.is_empty(), "generated map has usable exterior frontiers seed %d" % seed_value)
	for source_id in frontier:
		_assert_placement(generator, regions, int(source_id), seed_value, 22)
