extends SceneTree
const World = preload("res://scripts/FreeplayWorld.gd")
var failures: int = 0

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
	if failures == 0:
		print("FREEPLAY_TEST_PASS")
	quit(0 if failures == 0 else 1)
