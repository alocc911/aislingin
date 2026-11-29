extends SceneTree
# Uses the real Main backdrop code without starting an unrelated campaign.
const MainScript = preload("res://scripts/Main.gd")
const Config = preload("res://scripts/LevelConfig.gd")
const World = preload("res://scripts/FreeplayWorld.gd")
var failures: int = 0

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error("FREEPLAY_BACKGROUND_FAIL: " + message)

func _rect(center: Vector2, half: Vector2) -> PackedVector2Array:
	return PackedVector2Array([center + Vector2(-half.x,-half.y),center + Vector2(half.x,-half.y),center + half,center + Vector2(-half.x,half.y)])

func _region(id: int, center: Vector2, half: Vector2) -> Dictionary:
	return {"id": id, "coasts": [_rect(center, half)]}

func _new_fixture() -> Node2D:
	var main: Node2D = MainScript.new()
	var world := Node2D.new()
	world.name = "World"
	main.add_child(world)
	main.set("map_seed", 1886207526)
	return main

func _refresh(main: Node2D, regions: Array) -> Node2D:
	main.get("freeplay_regions").assign(regions)
	main.set("_freeplay_half_extents", World.world_half_extents(regions))
	main.call("_ensure_global_background_backdrop")
	return main.get_node_or_null("World/GlobalBackgroundBackdrop") as Node2D

func _art_signature(layer: Node2D) -> Array:
	var signature: Array = []
	for child in layer.get_children():
		if child is Sprite2D:
			signature.append([child.name, child.texture.resource_path, child.position, child.scale, child.rotation, child.flip_h, child.flip_v])
		elif child is Node2D and String(child.name).begins_with("FreeplayDecor_"):
			signature.append([child.name, child.position, _art_signature(child)])
	return signature

func _check_base(layer: Node2D, regions: Array) -> void:
	var base: Polygon2D = layer.get_node_or_null("BackgroundBase") as Polygon2D
	_check(base != null, "one repeated base polygon exists")
	if base == null:
		return
	_check(base.texture != null, "base texture loaded")
	if base.texture == null:
		return
	_check(base.texture_repeat == CanvasItem.TEXTURE_REPEAT_MIRROR, "mirrored texture repeat enabled")
	_check(layer.get_node_or_null("BackgroundLeftMatte") == null and layer.get_node_or_null("BackgroundRightMatte") == null, "no opaque side matte hides expansions")
	var bounds: Rect2 = World.bounds(base.polygon)
	var half: Vector2 = World.world_half_extents(regions)
	_check(bounds.position.x < -half.x and bounds.position.y < -half.y and bounds.end.x > half.x and bounds.end.y > half.y, "covers full world bounds with padding")
	for region in regions:
		for coast in region["coasts"]:
			for point in coast:
				_check(bounds.has_point(point), "every region corner covered")
	var scale_value: float = float(layer.get_meta("freeplay_base_scale"))
	for i in range(base.polygon.size()):
		_check((base.uv[i] - base.polygon[i] / scale_value).is_equal_approx(base.texture.get_size() * 0.5), "UV scale and origin preserved")

func _run() -> void:
	var main: Node2D = _new_fixture()
	main.set("freeplay_enabled", true)
	var half: Vector2 = Config.GRAND_MAP_HALF_EXTENTS
	var regions: Array = [_region(0, Vector2.ZERO, half * 0.8)]
	var layer: Node2D = _refresh(main, regions)
	_check(layer != null, "initial Freeplay backdrop exists")
	if layer == null:
		main.free()
		quit(1)
		return
	_check_base(layer, regions)
	var initial_art: Array = _art_signature(layer)
	var base: Polygon2D = layer.get_node("BackgroundBase") as Polygon2D
	var initial_texture: Texture2D = base.texture
	var initial_scale: float = float(layer.get_meta("freeplay_base_scale"))
	for offset in [Vector2(-2.1,0),Vector2(2.1,0),Vector2(0,-2.1),Vector2(0,2.1)]:
		regions.append(_region(regions.size(), offset * half, half * 0.7))
		var updated: Node2D = _refresh(main, regions)
		_check(updated == layer, "expansion updates existing layer in place")
		_check_base(updated, regions)
		_check(base.texture == initial_texture and float(layer.get_meta("freeplay_base_scale")) == initial_scale, "existing base texture never rescaled")
		_check(_art_signature(layer).slice(0, initial_art.size()) == initial_art, "existing original decoration unchanged")
	var expanded_art: Array = _art_signature(layer)
	_check(expanded_art.size() > initial_art.size(), "additional decorative sections added")
	var child_count: int = layer.get_child_count()
	_check(_refresh(main, regions) == layer and layer.get_child_count() == child_count and _art_signature(layer) == expanded_art, "same world refresh does no additional work")
	# Simulate the actual restore path: clear old visual cache then restore
	# the exact saved region array and recomputed extents.
	var saved: Array = bytes_to_var(var_to_bytes(regions))
	main.call("_clear_global_background_backdrop")
	var restored: Node2D = _refresh(main, saved)
	_check_base(restored, saved)
	_check(_art_signature(restored) == expanded_art, "same seed and saved geography reproduce artwork")
	main.call("_clear_global_background_backdrop")
	var smaller: Node2D = _refresh(main, [saved[0]])
	_check_base(smaller, [saved[0]])
	_check(_art_signature(smaller) == initial_art, "same seed smaller save does not retain obsolete decorations")
	main.set("freeplay_enabled", false)
	main.call("_ensure_global_background_backdrop")
	var campaign: Node2D = main.get_node("World/GlobalBackgroundBackdrop") as Node2D
	_check(campaign.get_node_or_null("BackgroundBase") is Sprite2D, "ordinary campaign retains original fixed sprite")
	_check(campaign.get_node_or_null("BackgroundLeftMatte") != null and campaign.get_node_or_null("BackgroundRightMatte") != null, "ordinary campaign retains original mattes")
	main.free()
	await process_frame
	if failures == 0:
		print("FREEPLAY_BACKGROUND_PASS")
	quit(0 if failures == 0 else 1)
