extends RefCounted
## Freeplay region geometry. All coordinates are world-space, and all stored
## values are plain Variants (no scene nodes/resources in save data).
const EPS: float = 0.12
const WALL_THICKNESS: float = 96.0
const PASSAGE_RADIUS: float = LevelConfig.BALL_RADIUS_MIN_GRAND_MAP + 2.0
const WIDTH_SEARCH_AFTER_SUCCESS: int = 24
const MIN_PROVINCES: int = 8
const MAX_ANCHORS: int = 16
const CoastGeometry = preload("res://scripts/CoastalOwnershipGeometry.gd")

static func area(poly: PackedVector2Array) -> float:
	var result: float = 0.0
	for i in range(poly.size()):
		result += poly[i].cross(poly[(i + 1) % poly.size()])
	return result * 0.5

static func bounds(poly: PackedVector2Array) -> Rect2:
	if poly.is_empty():
		return Rect2()
	var result := Rect2(poly[0], Vector2.ZERO)
	for p in poly:
		result = result.expand(p)
	return result

# Classify rings by containment, not winding. Older saves can contain holes
# with the same winding as the exterior. Preserve every coordinate.
static func oriented_coasts(loops: Array) -> Array:
	var result: Array = []
	for i in range(loops.size()):
		var poly: PackedVector2Array = loops[i]
		if poly.size() < 3:
			continue
		var depth: int = 0
		for j in range(loops.size()):
			if i == j:
				continue
			var other: PackedVector2Array = loops[j]
			if absf(area(other)) > absf(area(poly)) and Geometry2D.is_point_in_polygon(poly[0], other):
				depth += 1
		var ring: PackedVector2Array = positive(poly)
		if depth % 2 == 1:
			ring.reverse()
		result.append(ring)
	return result

static func net_area(loops: Array) -> float:
	var total: float = 0.0
	for ring in loops:
		total += area(ring)
	return total

# A boolean cut may produce several disconnected exteriors and enclosed
# holes. Keep these separate until a real source gate selects one component.
# No bridge, hull, rescale or fill of a hole is ever synthesized.
static func crop_components(loops: Array, cutters: Array) -> Array:
	var exteriors: Array = []
	var holes: Array = []
	for ring in oriented_coasts(loops):
		if area(ring) > 0.0:
			exteriors.append(ring)
		else:
			holes.append(positive(ring))
	for cutter in cutters:
		var next: Array = []
		for outer in exteriors:
			if not bounds(outer).intersects(bounds(cutter)):
				next.append(outer)
				continue
			for piece in Geometry2D.clip_polygons(outer, cutter):
				if absf(area(piece)) < 0.01:
					continue
				if area(piece) > 0.0:
					next.append(piece)
				else:
					holes.append(positive(piece))
		exteriors = next
		if exteriors.is_empty():
			return []
	# Combine overlapping holes before attaching them to the surviving land.
	# Reject an ambiguous union rather than produce overlapping water rings.
	var merged: bool = true
	while merged:
		merged = false
		for i in range(holes.size()):
			for j in range(i + 1, holes.size()):
				if not bounds(holes[i]).intersects(bounds(holes[j])):
					continue
				var union: Array[PackedVector2Array] = Geometry2D.merge_polygons(holes[i], holes[j])
				if union.size() == 1 and area(union[0]) > 0.0:
					holes[i] = union[0]
					holes.remove_at(j)
					merged = true
					break
			if merged:
				break
	# A hole crossing a new exterior is a notch, potentially splitting it.
	for hole in holes:
		var next: Array = []
		for outer in exteriors:
			if not bounds(outer).intersects(bounds(hole)):
				next.append(outer)
				continue
			var overlap: float = 0.0
			for piece in Geometry2D.intersect_polygons(outer, hole):
				overlap += absf(area(piece))
			if overlap < 0.01 or absf(overlap - absf(area(hole))) < maxf(0.1, overlap * 0.00001):
				next.append(outer)
				continue
			for piece in Geometry2D.clip_polygons(outer, hole):
				if area(piece) < -0.01:
					return []
				if area(piece) > 0.01:
					next.append(piece)
		exteriors = next
	var components: Array = []
	for outer in exteriors:
		var rings: Array = [outer]
		for hole in holes:
			if not bounds(outer).intersects(bounds(hole)):
				continue
			var overlap: float = 0.0
			for piece in Geometry2D.intersect_polygons(outer, hole):
				overlap += absf(area(piece))
			if overlap < 0.01:
				continue
			if absf(overlap - absf(area(hole))) >= maxf(0.1, overlap * 0.00001):
				return []
			var negative: PackedVector2Array = positive(hole)
			negative.reverse()
			rings.append(negative)
		components.append(rings)
	return components

static func crop_coasts(loops: Array, cutters: Array) -> Dictionary:
	var components: Array = crop_components(loops, cutters)
	if components.size() != 1:
		return {"ok": false}
	return {"ok": true, "coasts": components[0]}

static func rigid_polygon(poly: PackedVector2Array, angle: float, offset: Vector2 = Vector2.ZERO) -> PackedVector2Array:
	var result := PackedVector2Array()
	result.resize(poly.size())
	for i in range(poly.size()):
		result[i] = poly[i].rotated(angle) + offset
	return result

static func translated(poly: PackedVector2Array, offset: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	result.resize(poly.size())
	for i in range(poly.size()):
		result[i] = poly[i] + offset
	return result

static func positive(poly: PackedVector2Array) -> PackedVector2Array:
	var result := poly.duplicate()
	if area(result) < 0.0:
		result.reverse()
	return result

# Never repair or stretch a boolean result. Holes need a hole-aware mesh;
# reject these candidates rather than silently filling holes.
static func subtract(poly: PackedVector2Array, cutters: Array) -> Dictionary:
	var parts: Array[PackedVector2Array] = [positive(poly)]
	for cutter_any in cutters:
		var cutter: PackedVector2Array = cutter_any
		var next: Array[PackedVector2Array] = []
		var cutter_bounds: Rect2 = bounds(cutter)
		for part in parts:
			if not bounds(part).intersects(cutter_bounds):
				next.append(part)
				continue
			var intersection: Array[PackedVector2Array] = Geometry2D.intersect_polygons(part, cutter)
			var intersection_area: float = 0.0
			for piece in intersection:
				intersection_area += area(piece)
			if absf(intersection_area) < 0.01:
				next.append(part)
				continue
			for piece in Geometry2D.clip_polygons(part, cutter):
				if piece.size() < 3 or absf(area(piece)) < 0.01:
					continue
				if area(piece) < 0.0:
					return {"ok": false, "parts": []}
				next.append(piece)
		parts = next
		if parts.is_empty():
			break
	return {"ok": true, "parts": parts}

# Return the collinear interval of CD on AB, in AB's normalized coordinates.
static func overlap_interval(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> Vector2:
	var delta: Vector2 = b - a
	var length: float = delta.length()
	if length <= EPS:
		return Vector2(-1, -1)
	var direction: Vector2 = delta / length
	if absf(direction.cross(c - a)) > EPS or absf(direction.cross(d - a)) > EPS:
		return Vector2(-1, -1)
	var lo: float = maxf(0.0, minf((c - a).dot(direction), (d - a).dot(direction)))
	var hi: float = minf(length, maxf((c - a).dot(direction), (d - a).dot(direction)))
	return Vector2(lo / length, hi / length) if hi - lo > EPS else Vector2(-1, -1)

static func closed_segments(a: Vector2, b: Vector2, gates: Array) -> Array:
	var intervals: Array[Vector2] = []
	for gate_any in gates:
		var gate: Dictionary = gate_any
		var interval: Vector2 = overlap_interval(a, b, gate["a"], gate["b"])
		if interval.x >= 0.0:
			intervals.append(interval)
	intervals.sort_custom(func(x: Vector2, y: Vector2) -> bool: return x.x < y.x)
	var result: Array = []
	var cursor: float = 0.0
	for interval in intervals:
		if interval.x > cursor + 0.00001:
			result.append({"a": a.lerp(b, cursor), "b": a.lerp(b, interval.x)})
		cursor = maxf(cursor, interval.y)
	if cursor < 0.99999:
		result.append({"a": a.lerp(b, cursor), "b": b})
	return result

# Ordinary walls overlap their endpoints by 72 units to seal corners.
# Do not extend a wall into an explicitly opened gate, however small.
# Freeplay alone uses these gate-aware ends; campaign walls are untouched.
static func wall_spec(a: Vector2, b: Vector2, gates: Array) -> Dictionary:
	var delta: Vector2 = b - a
	var length: float = delta.length()
	if length <= EPS:
		return {}
	var direction: Vector2 = delta / length
	var outward := Vector2(direction.y, -direction.x)
	var start_pad: float = WALL_THICKNESS * 0.75
	var end_pad: float = start_pad
	for gate in gates:
		for endpoint in [gate["a"], gate["b"]]:
			if a.distance_to(endpoint) <= EPS * 2.0:
				start_pad = 0.0
			if b.distance_to(endpoint) <= EPS * 2.0:
				end_pad = 0.0
	var start: Vector2 = a - direction * start_pad
	var finish: Vector2 = b + direction * end_pad
	var center: Vector2 = (start + finish) * 0.5 + outward * WALL_THICKNESS * 0.5
	return {"center": center, "direction": direction, "size": Vector2(length + start_pad + end_pad, WALL_THICKNESS),
		"polygon": PackedVector2Array([start, finish, finish + outward * WALL_THICKNESS, start + outward * WALL_THICKNESS])}

static func spawn_wall(parent: Node2D, a: Vector2, b: Vector2, gates: Array, color: Color) -> void:
	var spec: Dictionary = wall_spec(a, b, gates)
	if spec.is_empty():
		return
	var body := StaticBody2D.new()
	body.collision_layer = LevelConfig.MASK_WALLS
	body.collision_mask = LevelConfig.MASK_BALL | LevelConfig.MASK_PINS
	body.set_meta("is_grand_map_outer_barrier", true)
	body.position = spec["center"]
	body.rotation = Vector2(spec["direction"]).angle()
	var collision := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = spec["size"]
	collision.shape = rect
	body.add_child(collision)
	var half: Vector2 = Vector2(spec["size"]) * 0.5
	var fill := Polygon2D.new()
	fill.polygon = PackedVector2Array([Vector2(-half.x,-half.y),Vector2(half.x,-half.y),Vector2(half.x,half.y),Vector2(-half.x,half.y)])
	fill.color = color
	body.add_child(fill)
	parent.add_child(body)

static func all_gates(regions: Array) -> Array:
	var result: Array = []
	for region in regions:
		result.append_array(region.get("gates", []))
	return result

static func find_province(regions: Array, id: int) -> Dictionary:
	for region in regions:
		if not region.get("province_ids", []).has(id):
			continue
		for province in region.get("provinces", []):
			if int(province.get("id", -1)) == id:
				return province
	return {}

static func point_in_fill(province: Dictionary, point: Vector2) -> bool:
	if province.is_empty():
		return false
	var raw: PackedVector2Array = province.get("polygon", PackedVector2Array())
	if not raw.is_empty() and not bounds(raw).grow(350.0).has_point(point):
		return false
	var pts: PackedVector2Array = province.get("coastal_fill_points", PackedVector2Array())
	var cells: Array = province.get("coastal_fill_polygons", [])
	if pts.is_empty() or cells.is_empty():
		pts = province.get("canonical_mesh_points", PackedVector2Array())
		cells = province.get("canonical_mesh_polygons", [])
	if pts.is_empty() or cells.is_empty():
		var poly: PackedVector2Array = province.get("polygon", PackedVector2Array())
		return poly.size() >= 3 and Geometry2D.is_point_in_polygon(point, poly)
	if not bounds(pts).grow(EPS).has_point(point):
		return false
	for cell in cells:
		var poly := PackedVector2Array()
		for index in cell:
			poly.append(pts[index])
		if poly.size() >= 3 and Geometry2D.is_point_in_polygon(point, poly):
			return true
	return false

# Closed contacts are walls but not outward-facing frontier. No future
# expansion may reuse an old gate or open a closed seam between maps.
static func blocked_frontiers(regions: Array) -> Array:
	var blocked: Array = all_gates(regions)
	for region in regions:
		blocked.append_array(region.get("contacts", []))
	return blocked

# Find exact positive-length intervals of a segment inside a polygon.
# EPS is a numerical tolerance, not a gameplay minimum opening width.
static func polygon_intervals(a: Vector2, b: Vector2, poly: PackedVector2Array) -> Array[Vector2]:
	var result: Array[Vector2] = []
	var delta: Vector2 = b - a
	var length: float = delta.length()
	if poly.size() < 3 or length <= EPS:
		return result
	if not bounds(poly).grow(EPS).intersects(bounds(PackedVector2Array([a,b])).grow(EPS), true):
		return result
	var cuts: Array[float] = [0.0, 1.0]
	for i in range(poly.size()):
		var p: Vector2 = poly[i]
		var q: Vector2 = poly[(i + 1) % poly.size()]
		var edge: Vector2 = q - p
		var denom: float = delta.cross(edge)
		if absf(denom) < 0.000001:
			if absf(delta.normalized().cross(p - a)) <= EPS:
				cuts.append(clampf((p - a).dot(delta) / delta.length_squared(), 0.0, 1.0))
				cuts.append(clampf((q - a).dot(delta) / delta.length_squared(), 0.0, 1.0))
			continue
		var t: float = (p - a).cross(edge) / denom
		var u: float = (p - a).cross(delta) / denom
		if t >= 0.0 and t <= 1.0 and u >= 0.0 and u <= 1.0:
			cuts.append(t)
	cuts.sort()
	for i in range(cuts.size() - 1):
		var lo: float = cuts[i]
		var hi: float = cuts[i+1]
		if (hi - lo) * length <= EPS:
			continue
		if Geometry2D.is_point_in_polygon(a.lerp(b, (lo + hi) * 0.5), poly):
			result.append(Vector2(lo, hi))
	return result

static func merge_intervals(intervals: Array[Vector2], length: float) -> Array[Vector2]:
	var merged: Array[Vector2] = []
	intervals.sort_custom(func(a: Vector2,b: Vector2) -> bool: return a.x < b.x)
	for interval in intervals:
		if (interval.y - interval.x) * length <= EPS:
			continue
		if not merged.is_empty() and interval.x <= merged[-1].y + 0.001 / maxf(length, EPS):
			merged[-1] = Vector2(merged[-1].x, maxf(merged[-1].y, interval.y))
		else:
			merged.append(interval)
	return merged

# Use authoritative ownership cells, including their tiny coastal fragments.
# Intersect a line just inside the coast; use a deeper probe only where the
# immediate shoreline has no ownership fill (e.g. a wall-clipped corner).
static func fill_intervals(province: Dictionary, a: Vector2, b: Vector2, inward: Vector2) -> Array[Vector2]:
	var length: float = a.distance_to(b)
	var result: Array[Vector2] = []
	if province.is_empty() or length <= EPS:
		return result
	var raw: PackedVector2Array = province.get("polygon", PackedVector2Array())
	if not raw.is_empty() and not bounds(raw).grow(350.0).intersects(bounds(PackedVector2Array([a,b])).grow(EPS), true):
		return result
	var pts: PackedVector2Array = province.get("coastal_fill_points", PackedVector2Array())
	var cells: Array = province.get("coastal_fill_polygons", [])
	if pts.is_empty() or cells.is_empty():
		pts = province.get("canonical_mesh_points", PackedVector2Array())
		cells = province.get("canonical_mesh_polygons", [])
	for inset in [0.5, 12.0]:
		var start: Vector2 = a + inward * float(inset)
		var finish: Vector2 = b + inward * float(inset)
		if pts.is_empty() or cells.is_empty():
			result.append_array(polygon_intervals(start, finish, raw))
		else:
			var line_bounds: Rect2 = bounds(PackedVector2Array([start,finish])).grow(EPS)
			for cell in cells:
				var poly := PackedVector2Array()
				for index in cell:
					poly.append(pts[index])
				if poly.size() >= 3 and bounds(poly).grow(EPS).intersects(line_bounds, true):
					result.append_array(polygon_intervals(start, finish, poly))
		if not result.is_empty():
			break
	return merge_intervals(result, length)

static func frontier_runs(regions: Array, id: int) -> Array:
	var province: Dictionary = find_province(regions, id)
	if province.is_empty():
		return []
	var blocked: Array = blocked_frontiers(regions)
	var runs: Array = []
	for region in regions:
		if not region.get("province_ids", []).has(id):
			continue
		for coast in oriented_coasts(region.get("coasts", [])):
			if area(coast) <= 0.0:
				continue
			var run: Array = []
			for i in range(coast.size()):
				var a: Vector2 = coast[i]
				var b: Vector2 = coast[(i + 1) % coast.size()]
				if a.distance_to(b) <= EPS:
					continue
				for segment in closed_segments(a, b, blocked):
					var start: Vector2 = segment["a"]
					var end: Vector2 = segment["b"]
					var direction: Vector2 = (end - start).normalized()
					var outward := Vector2(direction.y, -direction.x)
					for interval in fill_intervals(province, start, end, -outward):
						var p: Vector2 = start.lerp(end, interval.x)
						var q: Vector2 = start.lerp(end, interval.y)
						if not run.is_empty() and Vector2(run[-1]["b"]).distance_to(p) > EPS * 2.0:
							runs.append(run)
							run = []
						run.append({"a": p, "b": q, "outward": outward, "length": p.distance_to(q)})
			if not run.is_empty():
				runs.append(run)
	for i in range(runs.size() - 1, -1, -1):
		for j in range(i):
			if Vector2(runs[i][-1]["b"]).distance_to(Vector2(runs[j][0]["a"])) <= EPS * 2.0:
				var combined: Array = runs[i].duplicate()
				combined.append_array(runs[j])
				runs[j] = combined
				runs.remove_at(i)
				break
	return runs

static func anchors(regions: Array, id: int) -> Array:
	var result: Array = []
	for run in frontier_runs(regions, id):
		var length: float = 0.0
		for edge in run:
			length += float(edge["length"])
		# Prefer the middle of a complete provincial frontier, then its
		# quarter points; use the neighboring coastline normals as a chord.
		for fraction in [0.5, 0.25, 0.75, 0.1, 0.9]:
			var target: float = length * float(fraction)
			var traversed: float = 0.0
			for i in range(run.size()):
				var edge: Dictionary = run[i]
				var width: float = float(edge["length"])
				if traversed + width >= target or i == run.size() - 1:
					var center: Vector2 = Vector2(edge["a"]).lerp(Vector2(edge["b"]), clampf((target - traversed) / maxf(width, EPS), 0.0, 1.0))
					var chord: Vector2 = Vector2(run[mini(i + 3, run.size() - 1)]["b"]) - Vector2(run[maxi(i - 3, 0)]["a"])
					var outward: Vector2 = edge["outward"]
					if chord.length() > EPS:
						var direction: Vector2 = chord.normalized()
						outward = Vector2(direction.y, -direction.x)
					result.append({"center": center, "outward": outward, "length": length, "rank": length * (1.0 - absf(float(fraction) - 0.5) * 0.6), "frontier": run})
					break
				traversed += width
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["rank"]) > float(b["rank"]))
	return result.slice(0, MAX_ANCHORS)

static func pack_region(layout: Dictionary, generator: Object, region_id: int, turn: int) -> Dictionary:
	var coastlines: Array = []
	for coast in layout.get("grand_map_coastline_loops", []):
		coastlines.append(generator._make_smoothed_province_display_polyline(coast, 0.0))
	var terrain: Array = []
	for placement in layout.get("templates", []):
		var template: ZoneTemplate = placement.get("template")
		if template == null:
			continue
		terrain.append({"name": template.template_name, "components": template.components.duplicate(true), "origin": placement["origin"], "rotation": placement["rotation"], "scale": placement["scale"]})
	var ids: Array[int] = []
	for province in layout.get("provinces", []):
		ids.append(int(province["id"]))
	return {"id": region_id, "seed": int(layout.get("candidate_seed", 1)), "created_turn": turn, "province_ids": ids, "provinces": layout.get("provinces", []).duplicate(true), "coasts": oriented_coasts(coastlines), "terrain": terrain, "gates": [], "bosses_spawned": false}

static func unpack_region(region: Dictionary) -> Dictionary:
	var templates: Array[Dictionary] = []
	for item in region.get("terrain", []):
		var components: Array[Dictionary] = []
		for component in item.get("components", []):
			components.append(component)
		templates.append({"template": ZoneTemplate.new(String(item["name"]), components), "origin": item["origin"], "rotation": item["rotation"], "scale": item["scale"]})
	return {"phase": LevelConfig.PHASE_GRAND_MAP, "templates": templates, "provinces": region.get("provinces", []), "freeplay_skip_outer_barrier": true}

static func clip_mesh(points: PackedVector2Array, cells: Array, offset: Vector2, cutters: Array, angle: float = 0.0, retained: PackedVector2Array = PackedVector2Array()) -> Dictionary:
	var result_points := PackedVector2Array()
	var result_cells: Array[PackedInt32Array] = []
	var total_area: float = 0.0
	for cell in cells:
		var poly := PackedVector2Array()
		for index in cell:
			poly.append(points[index].rotated(angle) + offset)
		if poly.size() < 3:
			continue
		var clipped: Dictionary = subtract(poly, cutters)
		if not bool(clipped["ok"]):
			# A cutter enclosed in a cell can yield a hole. Fall back to
			# convex triangle subtraction (no hole rings in fill meshes).
			var fragments: Array[PackedVector2Array] = CoastGeometry._triangulate_into_convex(poly)
			for cutter in cutters:
				if not bounds(poly).intersects(bounds(cutter)):
					continue
				var blockers: Array = []
				for triangle in CoastGeometry._triangulate_into_convex(cutter):
					blockers.append({"poly": triangle, "bounds": bounds(triangle)})
				fragments = CoastGeometry._clip_against_blockers(fragments, blockers, bounds(poly))
			clipped = {"ok": true, "parts": fragments}
		var pieces: Array = []
		for piece in clipped["parts"]:
			if retained.is_empty():
				pieces.append(piece)
			elif bounds(piece).intersects(bounds(retained)):
				pieces.append_array(Geometry2D.intersect_polygons(piece, retained))
		for piece in pieces:
			if absf(area(piece)) < 0.01:
				continue
			var start: int = result_points.size()
			var indices := PackedInt32Array()
			for i in range(piece.size()):
				indices.append(start + i)
			result_points.append_array(piece)
			result_cells.append(indices)
			total_area += absf(area(piece))
	return {"ok": true, "points": result_points, "cells": result_cells, "area": total_area}

static func shared_edges(poly: PackedVector2Array, old_coast: PackedVector2Array) -> Array:
	var result: Array = []
	for i in range(old_coast.size()):
		var a: Vector2 = old_coast[i]
		var b: Vector2 = old_coast[(i + 1) % old_coast.size()]
		var direction: Vector2 = (b - a).normalized()
		var outward := Vector2(direction.y, -direction.x)
		for j in range(poly.size()):
			var interval: Vector2 = overlap_interval(a, b, poly[j], poly[(j + 1) % poly.size()])
			if interval.x >= 0.0:
				result.append({"a": a.lerp(b, interval.x), "b": a.lerp(b, interval.y), "outward": outward})
	return result

static func candidate_entry(region: Dictionary, point: Vector2, offset: Vector2, angle: float = 0.0) -> int:
	for province in region.get("provinces", []):
		if point_in_fill(province, (point - offset).rotated(-angle)):
			return int(province["id"])
	return -1

# A shared coast can include several provinces; only one continuous
# source/entry pair becomes a gate. Other contacts retain the old wall.
static func select_gate(contacts: Array, candidate: Dictionary, source: Dictionary, offset: Vector2, old_gates: Array, angle: float = 0.0) -> Dictionary:
	var runs: Array = []
	for edge in contacts:
		var normal: Vector2 = edge["outward"]
		for closed in closed_segments(edge["a"], edge["b"], old_gates):
			var a: Vector2 = closed["a"]
			var b: Vector2 = closed["b"]
			var length: float = a.distance_to(b)
			var source_intervals: Array[Vector2] = fill_intervals(source, a, b, -normal)
			if source_intervals.is_empty():
				continue
			var local_a: Vector2 = (a - offset).rotated(-angle)
			var local_b: Vector2 = (b - offset).rotated(-angle)
			var local_normal: Vector2 = normal.rotated(-angle)
			for province in candidate.get("provinces", []):
				var entry_intervals: Array[Vector2] = fill_intervals(province, local_a, local_b, local_normal)
				for src in source_intervals:
					for dst in entry_intervals:
						var lo: float = maxf(src.x, dst.x)
						var hi: float = minf(src.y, dst.y)
						if (hi - lo) * length > EPS:
							runs.append({"a": a.lerp(b, lo), "b": a.lerp(b, hi), "entry": int(province["id"])})
	var best: Dictionary = {}
	var visited: Dictionary = {}
	for i in range(runs.size()):
		if visited.has(i):
			continue
		var entry: int = int(runs[i]["entry"])
		var pending: Array[int] = [i]
		visited[i] = true
		var gates: Array = []
		var length: float = 0.0
		while not pending.is_empty():
			var idx: int = pending.pop_back()
			var segment: Dictionary = runs[idx]
			gates.append({"a": segment["a"], "b": segment["b"]})
			length += Vector2(segment["a"]).distance_to(segment["b"])
			for j in range(runs.size()):
				if visited.has(j) or int(runs[j]["entry"]) != entry:
					continue
				var near: bool = false
				for p in [segment["a"], segment["b"]]:
					for q in [runs[j]["a"], runs[j]["b"]]:
						if Vector2(p).distance_to(Vector2(q)) <= EPS * 4.0:
							near = true
				if near:
					visited[j] = true
					pending.append(j)
		if length > float(best.get("length", 0.0)):
			best = {"entry": entry, "gates": gates, "length": length}
	return best

static func reject(diagnostics: Dictionary, reason: String) -> Dictionary:
	diagnostics[reason] = int(diagnostics.get(reason, 0)) + 1
	return {}

# Exact collision footprints used by LevelGenerator. A swept circle must
# clear both wall end overhangs and terrain obstacles along a straight path.
static func passage_clearance(regions: Array, region: Dictionary) -> Dictionary:
	var combined: Array = regions.duplicate()
	combined.append(region)
	var all_openings: Array = all_gates(combined)
	var gates: Array = region.get("gates", [])
	if gates.is_empty():
		return {}
	var gate_bounds: Rect2 = Rect2(gates[0]["a"], Vector2.ZERO)
	for gate in gates:
		gate_bounds = gate_bounds.expand(gate["a"]).expand(gate["b"])
	gate_bounds = gate_bounds.grow(380.0)
	var walls: Array = []
	var rocks: Array = []
	for item in combined:
		var skipped: Array = all_openings.duplicate()
		skipped.append_array(item.get("contacts", []))
		for coast in oriented_coasts(item.get("coasts", [])):
			if not bounds(coast).grow(180.0).intersects(gate_bounds):
				continue
			for i in range(coast.size()):
				var a: Vector2 = coast[i]
				var b: Vector2 = coast[(i + 1) % coast.size()]
				if not bounds(PackedVector2Array([a,b])).grow(180.0).intersects(gate_bounds):
					continue
				for closed in closed_segments(a, b, skipped):
					var spec: Dictionary = wall_spec(closed["a"], closed["b"], all_openings)
					if not spec.is_empty():
						var wall: PackedVector2Array = spec["polygon"]
						walls.append({"poly": wall, "bounds": bounds(wall)})
		for terrain in item.get("terrain", []):
			var scale_value: float = float(terrain["scale"])
			for component in terrain.get("components", []):
				if int(component.get("type", -1)) != ZoneTemplate.ComponentType.OBSTACLE:
					continue
				var center: Vector2 = Vector2(terrain["origin"]) + (Vector2(component.get("local_pos", Vector2.ZERO)) * scale_value).rotated(float(terrain["rotation"]))
				var radius: float = maxf(1.0, float(component.get("radius", 0.0)) * scale_value)
				if gate_bounds.grow(radius).has_point(center):
					rocks.append({"center": center, "radius": radius})
	var source: Dictionary = find_province(regions, int(region.get("source_id", -1)))
	var entry: Dictionary = find_province([region], int(region.get("entry_id", -1)))
	for gate in gates:
		var a: Vector2 = gate["a"]
		var b: Vector2 = gate["b"]
		var delta: Vector2 = b - a
		if delta.length() < EPS:
			continue
		var normal := Vector2(delta.y, -delta.x).normalized()
		var samples: int = maxi(1, ceili(delta.length() / 30.0))
		for k in range(samples):
			var mid: Vector2 = a.lerp(b, (float(k) + 0.5) / float(samples))
			var start: Vector2 = mid - normal * 150.0
			var finish: Vector2 = mid + normal * 150.0
			# Pre-mesh checks omit province IDs; the final check requires
			# the swept ball to start and finish inside the intended fills.
			if not source.is_empty() and not entry.is_empty():
				if not point_in_fill(source, start) or not point_in_fill(entry, finish):
					continue
			var path_bounds: Rect2 = bounds(PackedVector2Array([start,finish])).grow(PASSAGE_RADIUS)
			var clear: bool = true
			for wall in walls:
				if not path_bounds.intersects(wall["bounds"], true):
					continue
				var poly: PackedVector2Array = wall["poly"]
				if Geometry2D.is_point_in_polygon(start, poly) or Geometry2D.is_point_in_polygon(finish, poly):
					clear = false
					break
				for i in range(poly.size()):
					var closest: PackedVector2Array = Geometry2D.get_closest_points_between_segments(start, finish, poly[i], poly[(i + 1) % poly.size()])
					if closest[0].distance_to(closest[1]) < PASSAGE_RADIUS:
						clear = false
						break
				if not clear:
					break
			if not clear:
				continue
			for rock in rocks:
				if Geometry2D.get_closest_point_to_segment(rock["center"], start, finish).distance_to(rock["center"]) < float(rock["radius"]) + PASSAGE_RADIUS:
					clear = false
					break
			if clear:
				return {"a": start, "b": finish, "radius": PASSAGE_RADIUS}
	return {}

static func try_place(candidate: Dictionary, regions: Array, source_id: int, anchor: Dictionary, depth: float, first_id: int, diagnostics: Dictionary = {}, lateral: float = 0.0, angle: float = 0.0, face: Dictionary = {}, prepared: Dictionary = {}) -> Dictionary:
	var rings: Array = oriented_coasts(candidate.get("coasts", []))
	var original := PackedVector2Array()
	for ring in rings:
		if area(ring) > 0.0:
			if not original.is_empty():
				return reject(diagnostics, "multiple_exteriors")
			original = ring
	if original.size() < 3:
		return reject(diagnostics, "missing_exterior")
	var outward: Vector2 = anchor["outward"]
	var rotated: PackedVector2Array = rigid_polygon(original, angle)
	var support: Vector2 = rotated[0]
	for p in rotated:
		if p.dot(outward) < support.dot(outward):
			support = p
	if not face.is_empty():
		support = Vector2(face["center"]).rotated(angle)
	var offset: Vector2 = Vector2(anchor["center"]) - outward * depth - support + Vector2(-outward.y, outward.x) * lateral
	var shifted: PackedVector2Array = translated(rotated, offset)
	var candidate_bounds: Rect2 = bounds(shifted)
	# Bounds-only preflight is conservative: do not infer lack of contact
	# from sparse samples, and never reject a candidate for a short frontage.
	if anchor.has("frontier"):
		var touches_bounds: bool = false
		for edge in anchor["frontier"]:
			var edge_bounds: Rect2 = bounds(PackedVector2Array([edge["a"], edge["b"]])).grow(EPS)
			if candidate_bounds.grow(EPS).intersects(edge_bounds, true):
				touches_bounds = true
				break
		if not touches_bounds:
			return reject(diagnostics, "frontier_bounds_disjoint")
	var shifted_rings: Array = []
	for ring in rings:
		shifted_rings.append(rigid_polygon(ring, angle, offset))
	var cutters: Array = []
	var old_exteriors: Array = prepared.get("exteriors", [])
	if old_exteriors.is_empty():
		for region in regions:
			for old_coast in oriented_coasts(region.get("coasts", [])):
				if area(old_coast) > 0.0:
					old_exteriors.append({"poly": old_coast, "bounds": bounds(old_coast)})
	for old in old_exteriors:
		if candidate_bounds.grow(EPS).intersects(old["bounds"]):
			cutters.append(old["poly"])
	var crop_options: Array = crop_components(shifted_rings, cutters)
	if crop_options.is_empty():
		return reject(diagnostics, "invalid_or_empty_crop")
	var source: Dictionary = find_province(regions, source_id)
	var blocked: Array = prepared.get("blocked", blocked_frontiers(regions))
	var cropped_rings: Array = []
	var coast := PackedVector2Array()
	var land_area: float = 0.0
	var contacts: Array = []
	var passage: Dictionary = {}
	for component in crop_options:
		var component_area: float = net_area(component)
		if component_area < net_area(rings) * 0.35:
			continue
		var component_contacts: Array = []
		for cutter in cutters:
			component_contacts.append_array(shared_edges(component[0], cutter))
		var selected: Dictionary = select_gate(component_contacts, candidate, source, offset, blocked, angle)
		if selected.is_empty() or float(selected["length"]) <= float(passage.get("length", 0.0)):
			continue
		passage = selected
		cropped_rings = component
		coast = component[0]
		contacts = component_contacts
		land_area = component_area
	if passage.is_empty():
		return reject(diagnostics, "no_source_entry_contact")
	# Once a placement has succeeded, skip expensive mesh work only when
	# a different placement cannot improve the already accepted opening.
	if float(passage["length"]) <= float(prepared.get("best_width", 0.0)):
		return reject(diagnostics, "not_wider_than_accepted")
	var gates: Array = passage["gates"]
	var entry_id: int = int(passage["entry"])
	var retained := PackedVector2Array()
	# Restrict every new mesh to the selected component if other land was
	# discarded. Original interior meshes stay unchanged otherwise.
	if crop_options.size() > 1:
		retained = coast
	var fill_cutters: Array = cutters.duplicate()
	var world_gates: Array = all_gates(regions)
	world_gates.append_array(gates)
	for contact in contacts:
		for closed in closed_segments(contact["a"], contact["b"], world_gates):
			var spec: Dictionary = wall_spec(closed["a"], closed["b"], world_gates)
			if not spec.is_empty():
				fill_cutters.append(spec["polygon"])
	var kept: Array[Dictionary] = []
	var remap: Dictionary = {}
	var total_fill: float = 0.0
	for original_province in candidate.get("provinces", []):
		var province: Dictionary = original_province.duplicate(true)
		var local_id: int = int(province["id"])
		var raw_poly: PackedVector2Array = province["polygon"]
		var world_poly: PackedVector2Array = rigid_polygon(raw_poly, angle, offset)
		var polygon_result: Dictionary = subtract(world_poly, cutters)
		if not bool(polygon_result["ok"]):
			return reject(diagnostics, "split_province_polygon")
		if not retained.is_empty():
			var raw_parts: Array = []
			for part in polygon_result["parts"]:
				if bounds(part).intersects(bounds(retained)):
					for piece in Geometry2D.intersect_polygons(part, retained):
						if absf(area(piece)) > 0.01:
							raw_parts.append(piece)
			polygon_result["parts"] = raw_parts
		if polygon_result["parts"].size() > 1:
			return reject(diagnostics, "split_province_polygon")
		var canonical_points: PackedVector2Array = province.get("canonical_mesh_points", PackedVector2Array())
		var canonical_cells: Array = province.get("canonical_mesh_polygons", [])
		var coastal_points: PackedVector2Array = province.get("coastal_fill_points", canonical_points)
		var coastal_cells: Array = province.get("coastal_fill_polygons", canonical_cells)
		var coastal: Dictionary = clip_mesh(coastal_points, coastal_cells, offset, fill_cutters, angle, retained)
		if not bool(coastal["ok"]):
			return reject(diagnostics, "coastal_mesh_crop")
		if float(coastal["area"]) < 0.01:
			continue
		if polygon_result["parts"].is_empty():
			return reject(diagnostics, "missing_province_polygon")
		var canonical: Dictionary = clip_mesh(canonical_points, canonical_cells, offset, cutters, angle, retained)
		if not bool(canonical["ok"]) or canonical["cells"].is_empty():
			return reject(diagnostics, "missing_canonical_mesh")
		province["polygon"] = polygon_result["parts"][0]
		province["canonical_mesh_points"] = canonical["points"]
		province["canonical_mesh_polygons"] = canonical["cells"]
		province["coastal_fill_points"] = coastal["points"]
		province["coastal_fill_polygons"] = coastal["cells"]
		total_fill += float(coastal["area"])
		remap[local_id] = first_id + kept.size()
		province["id"] = remap[local_id]
		kept.append(province)
	if kept.size() < MIN_PROVINCES or not remap.has(entry_id):
		return reject(diagnostics, "insufficient_provinces_or_missing_entry")
	# The ordinary coastal meshes exclude wall rectangles and disputed
	# shoreline cells; their area is not identical to the coastline polygon.
	# Permit that existing deficit, but reject material overfill or large gaps.
	if total_fill > land_area * 1.015 or total_fill < land_area * 0.90:
		return reject(diagnostics, "fill_coverage")
	var by_id: Dictionary = {}
	for province in kept:
		by_id[int(province["id"])] = province
	for province in kept:
		var neighbors: Array[int] = []
		for local_neighbor in province.get("neighbors", []):
			if remap.has(int(local_neighbor)):
				var neighbor_id: int = int(remap[int(local_neighbor)])
				if not shared_edges(province["polygon"], by_id[neighbor_id]["polygon"]).is_empty():
					neighbors.append(neighbor_id)
		province["neighbors"] = neighbors
	var entry_global: int = int(remap[entry_id])
	var connected: Dictionary = {entry_global: true}
	var pending: Array[int] = [entry_global]
	while not pending.is_empty():
		var id: int = pending.pop_back()
		for neighbor in by_id[id]["neighbors"]:
			if not connected.has(neighbor):
				connected[neighbor] = true
				pending.append(neighbor)
	if connected.size() != kept.size():
		return reject(diagnostics, "disconnected_province_graph")
	var has_enemy: bool = false
	for province in kept:
		if String(province["type"]) == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			province["type"] = LevelConfig.PROVINCE_TYPE_NEUTRAL
			province["troops"] = LevelConfig.INITIAL_PROVINCE_NEUTRAL_TROOPS
			province["buildings"] = 0
			province["faction_id"] = 0
		elif String(province["type"]) == LevelConfig.PROVINCE_TYPE_ENEMY:
			has_enemy = true
			province["faction_id"] = 10000 + int(candidate["id"]) * 64 + int(province["faction_id"])
	if not has_enemy:
		return reject(diagnostics, "no_enemy_province")
	by_id[entry_global]["neighbors"].append(source_id)
	var terrain: Array = []
	# Keep complete terrain components only when their conservative footprint
	# fits retained land. Do not move or resize a partially cropped obstacle.
	for item_any in candidate.get("terrain", []):
		var item: Dictionary = item_any.duplicate(true)
		var origin: Vector2 = Vector2(item["origin"]).rotated(angle) + offset
		var rotation: float = float(item["rotation"]) + angle
		var scale_value: float = float(item["scale"])
		var components: Array[Dictionary] = []
		for component in item["components"]:
			var center: Vector2 = origin + Vector2(component.get("local_pos", Vector2.ZERO)).rotated(rotation) * scale_value
			var aspect: float = maxf(0.2, float(component.get("aspect", 1.0)))
			var radius: float = maxf(1.0, float(component.get("radius", 0.0)) * scale_value) * maxf(aspect, 1.0 / aspect) * 1.8
			var footprint := PackedVector2Array([center + Vector2(-radius, -radius), center + Vector2(radius, -radius), center + Vector2(radius, radius), center + Vector2(-radius, radius)])
			var intersection: Array[PackedVector2Array] = Geometry2D.intersect_polygons(footprint, coast)
			if intersection.size() == 1 and absf(area(intersection[0])) >= absf(area(footprint)) - 0.5:
				var hits_hole: bool = false
				for i in range(1, cropped_rings.size()):
					for piece in Geometry2D.intersect_polygons(footprint, cropped_rings[i]):
						if absf(area(piece)) > 0.5:
							hits_hole = true
				if not hits_hole:
					components.append(component)
		if not components.is_empty():
			item["origin"] = origin
			item["rotation"] = rotation
			item["components"] = components
			terrain.append(item)
	var ids: Array[int] = []
	for province in kept:
		ids.append(int(province["id"]))
	var result: Dictionary = {"id": candidate["id"], "seed": candidate["seed"], "created_turn": candidate["created_turn"], "province_ids": ids, "provinces": kept, "coasts": cropped_rings, "terrain": terrain, "gates": gates, "contacts": contacts, "gate_length": passage["length"], "source_id": source_id, "entry_id": entry_global, "bosses_spawned": false, "placement_angle": angle, "placement_offset": offset}
	# Clearance is informational only. Even an opening narrower than the
	# minimum ball diameter is a valid strategic connection.
	result["passage_clearance"] = passage_clearance(regions, result)
	return result

# Candidate faces are selected by coastline chord length. Rotate each
# toward the source's outward normal; rotation is rigid, never a resize.
static func candidate_faces(candidate: Dictionary) -> Array:
	var faces: Array = []
	for coast in candidate.get("coasts", []):
		if area(coast) <= 0.0:
			continue
		for i in range(coast.size()):
			var j: int = (i + 3) % coast.size()
			var chord: Vector2 = coast[j] - coast[i]
			if chord.length() < 200.0:
				continue
			var direction: Vector2 = chord.normalized()
			var center: Vector2 = (coast[i] + coast[j]) * 0.5
			faces.append({"center": center, "outward": Vector2(direction.y, -direction.x), "length": chord.length()})
	faces.sort_custom(func(a: Dictionary,b: Dictionary) -> bool: return float(a["length"]) > float(b["length"]))
	# Prefer spatially diverse faces rather than many near-identical chords.
	var selected: Array = []
	for face in faces:
		var duplicate: bool = false
		for prior in selected:
			if Vector2(prior["center"]).distance_to(face["center"]) < 650.0:
				duplicate = true
				break
		if not duplicate:
			selected.append(face)
		if selected.size() >= 10:
			break
	return selected

# Production and integration tests use the identical deterministic search.
# Prefer the widest successful placement within a bounded improvement pass.
# Never discard a valid map because its opening is narrow.
static func find_placement(generator: Object, regions: Array, source_id: int, map_seed: int, generation_level: int, turn: int, first_id: int, diagnostics: Dictionary) -> Dictionary:
	var sites: Array = anchors(regions, source_id)
	if sites.is_empty():
		return reject(diagnostics, "no_frontier_anchor")
	var exteriors: Array = []
	for region in regions:
		for coast in oriented_coasts(region.get("coasts", [])):
			if area(coast) > 0.0:
				exteriors.append({"poly": coast, "bounds": bounds(coast)})
	var prepared: Dictionary = {"exteriors": exteriors, "blocked": blocked_frontiers(regions), "best_width": 0.0}
	var region_id: int = regions.size()
	var difficulty_step: int = maxi(0, floori(float(turn - 1) / 10.0))
	var best: Dictionary = {}
	var remaining: int = WIDTH_SEARCH_AFTER_SUCCESS
	for attempt in range(6):
		var seed_value: int = maxi(1, int(hash("%d|freeplay|%d|%d|%d|%d" % [map_seed, region_id, source_id, turn, attempt])) & 0x7fffffff)
		var target_count: int = mini(60, 36 + difficulty_step)
		var generated: Dictionary = generator.build_freeplay_candidate(seed_value, generation_level, target_count)
		if not bool(generated.get("accepted", false)):
			reject(diagnostics, "candidate_generation")
			continue
		var candidate: Dictionary = pack_region(generated["layout"], generator, region_id, turn)
		var faces: Array = candidate_faces(candidate)
		var trials: Array = []
		for anchor in sites.slice(0, 3):
			for depth in [450.0, 250.0, 700.0]:
				trials.append({"anchor": anchor, "depth": depth, "angle": 0.0, "face": {}})
		# Interleave anchors so the improvement pass considers other sections
		# of the same province rather than exhausting only the first anchor.
		for face in faces:
			for depth in [125.0, 300.0, 600.0, 1000.0]:
				for anchor in sites:
					var angle: float = Vector2(face["outward"]).angle_to(-Vector2(anchor["outward"]))
					trials.append({"anchor": anchor, "depth": depth, "angle": angle, "face": face})
		for angle in [PI * 0.5, PI, -PI * 0.5, 0.0]:
			for depth in [450.0, 1000.0]:
				for anchor in sites:
					trials.append({"anchor": anchor, "depth": depth, "angle": angle, "face": {}})
		for trial in trials:
			var placed: Dictionary = try_place(candidate, regions, source_id, trial["anchor"], float(trial["depth"]), first_id, diagnostics, 0.0, float(trial["angle"]), trial["face"], prepared)
			if not placed.is_empty():
				best = placed
				prepared["best_width"] = float(best["gate_length"])
			if not best.is_empty():
				remaining -= 1
				if remaining <= 0:
					return best
		if not best.is_empty():
			return best
	return best

static func world_half_extents(regions: Array) -> Vector2:
	var half: Vector2 = LevelConfig.GRAND_MAP_HALF_EXTENTS
	for region in regions:
		for coast in region.get("coasts", []):
			var rect: Rect2 = bounds(coast)
			half.x = maxf(half.x, maxf(absf(rect.position.x), absf(rect.end.x)) + 200.0)
			half.y = maxf(half.y, maxf(absf(rect.position.y), absf(rect.end.y)) + 200.0)
	return half

# Save validation checks referential integrity before replacing a live world.
static func validate_regions(regions: Array, states: Array) -> bool:
	if regions.is_empty():
		return false
	var known: Dictionary = {}
	for i in range(regions.size()):
		if not (regions[i] is Dictionary):
			return false
		var region: Dictionary = regions[i]
		if int(region.get("id", -1)) != i or not (region.get("provinces") is Array) or not (region.get("coasts") is Array) or not (region.get("province_ids") is Array):
			return false
		if region["provinces"].is_empty() or region["coasts"].is_empty() or region["provinces"].size() != region["province_ids"].size():
			return false
		for coast in region["coasts"]:
			if not (coast is PackedVector2Array) or coast.size() < 3:
				return false
		for p in region["provinces"]:
			if not (p is Dictionary) or not (p.get("polygon") is PackedVector2Array) or p["polygon"].size() < 3:
				return false
			var id: int = int(p.get("id", -1))
			if id < 0 or known.has(id) or not region["province_ids"].has(id):
				return false
			known[id] = true
	if known.size() != states.size():
		return false
	var seen: Dictionary = {}
	for state in states:
		if not (state is Dictionary):
			return false
		var id: int = int(state.get("id", -1))
		if not known.has(id) or seen.has(id):
			return false
		seen[id] = true
		for neighbor in state.get("neighbors", []):
			if not known.has(int(neighbor)):
				return false
	return true
