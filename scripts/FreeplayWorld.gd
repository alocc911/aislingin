extends RefCounted
## Freeplay region geometry. All coordinates are world-space, and all stored
## values are plain Variants (no scene nodes/resources in save data).
const EPS: float = 0.12
const MIN_GATE_LENGTH: float = 540.0
const MIN_PROVINCES: int = 8
const MAX_ANCHORS: int = 8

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

static func anchors(regions: Array, id: int) -> Array:
	var province: Dictionary = find_province(regions, id)
	if province.is_empty():
		return []
	var province_bounds: Rect2 = bounds(province.get("polygon", PackedVector2Array())).grow(100.0)
	var gates: Array = all_gates(regions)
	var result: Array = []
	for region in regions:
		if not region.get("province_ids", []).has(id):
			continue
		for coast_any in region.get("coasts", []):
			var coast: PackedVector2Array = coast_any
			if area(coast) <= 0.0:
				continue # Interior holes are not frontier exterior walls.
			for i in range(coast.size()):
				var a: Vector2 = coast[i]
				var b: Vector2 = coast[(i + 1) % coast.size()]
				if a.distance_to(b) < 40.0:
					continue
				for segment in closed_segments(a, b, gates):
					var start: Vector2 = segment["a"]
					var end: Vector2 = segment["b"]
					var center: Vector2 = (start + end) * 0.5
					if not province_bounds.has_point(center):
						continue
					var direction: Vector2 = (end - start).normalized()
					var outward := Vector2(direction.y, -direction.x)
					if point_in_fill(province, center - outward * 12.0):
						result.append({"center": center, "outward": outward, "length": start.distance_to(end)})
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["length"]) > float(b["length"]))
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
	return {"id": region_id, "seed": int(layout.get("candidate_seed", 1)), "created_turn": turn, "province_ids": ids, "provinces": layout.get("provinces", []).duplicate(true), "coasts": coastlines, "terrain": terrain, "gates": [], "bosses_spawned": false}

static func unpack_region(region: Dictionary) -> Dictionary:
	var templates: Array[Dictionary] = []
	for item in region.get("terrain", []):
		var components: Array[Dictionary] = []
		for component in item.get("components", []):
			components.append(component)
		templates.append({"template": ZoneTemplate.new(String(item["name"]), components), "origin": item["origin"], "rotation": item["rotation"], "scale": item["scale"]})
	return {"phase": LevelConfig.PHASE_GRAND_MAP, "templates": templates, "provinces": region.get("provinces", []), "freeplay_skip_outer_barrier": true}

static func clip_mesh(points: PackedVector2Array, cells: Array, offset: Vector2, cutters: Array) -> Dictionary:
	var result_points := PackedVector2Array()
	var result_cells: Array[PackedInt32Array] = []
	var total_area: float = 0.0
	for cell in cells:
		var poly := PackedVector2Array()
		for index in cell:
			poly.append(points[index] + offset)
		if poly.size() < 3:
			continue
		var clipped: Dictionary = subtract(poly, cutters)
		if not bool(clipped["ok"]):
			return {"ok": false}
		for piece in clipped["parts"]:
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

static func candidate_entry(region: Dictionary, point: Vector2, offset: Vector2) -> int:
	for province in region.get("provinces", []):
		if point_in_fill(province, point - offset):
			return int(province["id"])
	return -1

# A candidate must touch only the originating province, through one new
# province. Multiple/disjoint contact runs are rejected rather than opening
# accidental passages. Old geometry is never modified by this function.
static func try_place(candidate: Dictionary, regions: Array, source_id: int, anchor: Dictionary, depth: float, first_id: int) -> Dictionary:
	if candidate.get("coasts", []).size() != 1:
		return {}
	var original: PackedVector2Array = candidate["coasts"][0]
	if original.size() < 3 or area(original) <= 0.0:
		return {}
	var outward: Vector2 = anchor["outward"]
	var support: Vector2 = original[0]
	for p in original:
		if p.dot(outward) < support.dot(outward):
			support = p
	var offset: Vector2 = Vector2(anchor["center"]) - outward * depth - support
	var shifted: PackedVector2Array = translated(original, offset)
	var candidate_bounds: Rect2 = bounds(shifted)
	var cutters: Array = []
	for region in regions:
		for coast_any in region.get("coasts", []):
			var coast: PackedVector2Array = coast_any
			if area(coast) > 0.0 and candidate_bounds.grow(EPS).intersects(bounds(coast)):
				cutters.append(coast)
	var difference: Dictionary = subtract(shifted, cutters)
	if not bool(difference["ok"]) or difference["parts"].size() != 1:
		return {}
	var coast: PackedVector2Array = difference["parts"][0]
	if absf(area(coast)) < absf(area(original)) * 0.35:
		return {}
	var source: Dictionary = find_province(regions, source_id)
	var gates: Array = []
	var gate_length: float = 0.0
	var entry_id: int = -1
	for cutter in cutters:
		for edge in shared_edges(coast, cutter):
			var a: Vector2 = edge["a"]
			var b: Vector2 = edge["b"]
			var normal: Vector2 = edge["outward"]
			var length: float = a.distance_to(b)
			var samples: int = maxi(2, ceili(length / 75.0))
			for s in range(samples):
				var point: Vector2 = a.lerp(b, (float(s) + 0.5) / float(samples))
				if not point_in_fill(source, point - normal * 12.0):
					return {}
				var entry: int = candidate_entry(candidate, point + normal * 12.0, offset)
				if entry < 0 or (entry_id >= 0 and entry != entry_id):
					return {}
				entry_id = entry
			gates.append({"a": a, "b": b})
			gate_length += length
	if gate_length < MIN_GATE_LENGTH or entry_id < 0:
		return {}
	# One connected seam, not separate openings on opposite sides of a province.
	var reached: Dictionary = {0: true}
	var frontier: Array[int] = [0]
	while not frontier.is_empty():
		var idx: int = frontier.pop_back()
		for j in range(gates.size()):
			if reached.has(j):
				continue
			var near: bool = false
			for pa in [gates[idx]["a"], gates[idx]["b"]]:
				for pb in [gates[j]["a"], gates[j]["b"]]:
					if Vector2(pa).distance_to(Vector2(pb)) < EPS * 4.0:
						near = true
			if near:
				reached[j] = true
				frontier.append(j)
	if reached.size() != gates.size():
		return {}
	# An existing opening must never be reused.
	for old_gate in all_gates(regions):
		for gate in gates:
			if overlap_interval(gate["a"], gate["b"], old_gate["a"], old_gate["b"]).x >= 0.0:
				return {}
	var kept: Array[Dictionary] = []
	var remap: Dictionary = {}
	var total_fill: float = 0.0
	for original_province in candidate.get("provinces", []):
		var province: Dictionary = original_province.duplicate(true)
		var local_id: int = int(province["id"])
		var raw_poly: PackedVector2Array = province["polygon"]
		var polygon_result: Dictionary = subtract(translated(raw_poly, offset), cutters)
		if not bool(polygon_result["ok"]) or polygon_result["parts"].size() > 1:
			return {}
		var canonical_points: PackedVector2Array = province.get("canonical_mesh_points", PackedVector2Array())
		var canonical_cells: Array = province.get("canonical_mesh_polygons", [])
		var coastal_points: PackedVector2Array = province.get("coastal_fill_points", canonical_points)
		var coastal_cells: Array = province.get("coastal_fill_polygons", canonical_cells)
		var coastal: Dictionary = clip_mesh(coastal_points, coastal_cells, offset, cutters)
		if not bool(coastal["ok"]):
			return {}
		if float(coastal["area"]) < 0.01:
			continue
		if polygon_result["parts"].is_empty():
			return {}
		var canonical: Dictionary = clip_mesh(canonical_points, canonical_cells, offset, cutters)
		if not bool(canonical["ok"]) or canonical["cells"].is_empty():
			return {}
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
		return {}
	# Ownership fill should cover exactly the accepted land domain; allow only
	# a small numeric tolerance for polygon clipping and mesh triangulation.
	if absf(total_fill - absf(area(coast))) > maxf(20.0, absf(area(coast)) * 0.0075):
		return {}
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
		return {}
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
		return {}
	by_id[entry_global]["neighbors"].append(source_id)
	var terrain: Array = []
	# Keep complete terrain components only when their conservative footprint
	# fits retained land. Do not move or resize a partially cropped obstacle.
	for item_any in candidate.get("terrain", []):
		var item: Dictionary = item_any.duplicate(true)
		var origin: Vector2 = Vector2(item["origin"]) + offset
		var rotation: float = float(item["rotation"])
		var scale_value: float = float(item["scale"])
		var components: Array[Dictionary] = []
		for component in item["components"]:
			var center: Vector2 = origin + Vector2(component.get("local_pos", Vector2.ZERO)).rotated(rotation) * scale_value
			var aspect: float = maxf(0.2, float(component.get("aspect", 1.0)))
			var radius: float = maxf(1.0, float(component.get("radius", 0.0)) * scale_value) * maxf(aspect, 1.0 / aspect) * 1.8
			var footprint := PackedVector2Array([center + Vector2(-radius, -radius), center + Vector2(radius, -radius), center + Vector2(radius, radius), center + Vector2(-radius, radius)])
			var intersection: Array[PackedVector2Array] = Geometry2D.intersect_polygons(footprint, coast)
			if intersection.size() == 1 and absf(area(intersection[0])) >= absf(area(footprint)) - 0.5:
				components.append(component)
		if not components.is_empty():
			item["origin"] = origin
			item["components"] = components
			terrain.append(item)
	var ids: Array[int] = []
	for province in kept:
		ids.append(int(province["id"]))
	return {"id": candidate["id"], "seed": candidate["seed"], "created_turn": candidate["created_turn"], "province_ids": ids, "provinces": kept, "coasts": [coast], "terrain": terrain, "gates": gates, "source_id": source_id, "entry_id": entry_global, "bosses_spawned": false}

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
