extends RefCounted
## Freeplay region geometry. All coordinates are world-space, and all stored
## values are plain Variants (no scene nodes/resources in save data).
const EPS: float = 0.12
const MIN_GATE_LENGTH: float = 300.0
const PREFERRED_GATE_LENGTH: float = 540.0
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

# Crop a connected exterior and preserve any surviving holes. A hole that
# intersects the cut becomes a notch; an enclosed hole remains a separate
# directed ring. Reject disconnected land, rather than moving its pieces.
static func crop_coasts(loops: Array, cutters: Array) -> Dictionary:
	var outer := PackedVector2Array()
	var holes: Array = []
	for ring in oriented_coasts(loops):
		if area(ring) > 0.0:
			if not outer.is_empty():
				return {"ok": false}
			outer = ring
		else:
			holes.append(ring)
	if outer.is_empty():
		return {"ok": false}
	var cropped: Dictionary = subtract(outer, cutters)
	if not cropped["ok"] or cropped["parts"].size() != 1:
		return {"ok": false}
	outer = cropped["parts"][0]
	var retained_holes: Array = []
	for hole in holes:
		var remaining: float = 0.0
		for piece in Geometry2D.intersect_polygons(outer, hole):
			remaining += absf(area(piece))
		if remaining < 0.01:
			continue
		if absf(remaining - absf(area(hole))) < maxf(0.1, remaining * 0.00001):
			retained_holes.append(hole)
			continue
		var notch: Dictionary = subtract(outer, [positive(hole)])
		if not notch["ok"] or notch["parts"].size() != 1:
			return {"ok": false}
		outer = notch["parts"][0]
	var result: Array = [outer]
	result.append_array(retained_holes)
	return {"ok": true, "coasts": result}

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
		for coast_any in oriented_coasts(region.get("coasts", [])):
			var coast: PackedVector2Array = coast_any
			if area(coast) <= 0.0:
				continue # Interior holes are not frontier exterior walls.
			for i in range(coast.size()):
				var a: Vector2 = coast[i]
				var b: Vector2 = coast[(i + 1) % coast.size()]
				if a.distance_to(b) < EPS:
					continue
				for segment in closed_segments(a, b, gates):
					var start: Vector2 = segment["a"]
					var end: Vector2 = segment["b"]
					var direction: Vector2 = (end - start).normalized()
					var outward := Vector2(direction.y, -direction.x)
					var samples: int = maxi(1, ceili(start.distance_to(end) / 120.0))
					for sample in range(samples):
						var center: Vector2 = start.lerp(end, (float(sample) + 0.5) / float(samples))
						if not province_bounds.has_point(center):
							continue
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
	return {"id": region_id, "seed": int(layout.get("candidate_seed", 1)), "created_turn": turn, "province_ids": ids, "provinces": layout.get("provinces", []).duplicate(true), "coasts": oriented_coasts(coastlines), "terrain": terrain, "gates": [], "bosses_spawned": false}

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

# A shared coast can include several provinces; only one continuous
# source/entry pair becomes a gate. Other contacts retain the old wall.
static func select_gate(contacts: Array, candidate: Dictionary, source: Dictionary, offset: Vector2, old_gates: Array) -> Dictionary:
	var runs: Array = []
	for edge in contacts:
		var normal: Vector2 = edge["outward"]
		for closed in closed_segments(edge["a"], edge["b"], old_gates):
			var a: Vector2 = closed["a"]
			var b: Vector2 = closed["b"]
			var samples: int = maxi(1, ceili(a.distance_to(b) / 35.0))
			var run: Dictionary = {}
			for k in range(samples):
				var p: Vector2 = a.lerp(b, float(k) / float(samples))
				var q: Vector2 = a.lerp(b, float(k + 1) / float(samples))
				var mid: Vector2 = (p + q) * 0.5
				var entry: int = -1
				if point_in_fill(source, mid - normal * 12.0):
					entry = candidate_entry(candidate, mid + normal * 12.0, offset)
				if entry >= 0:
					for t in [0.03, 0.97]:
						var probe: Vector2 = p.lerp(q, float(t))
						if not point_in_fill(source, probe - normal * 12.0) or candidate_entry(candidate, probe + normal * 12.0, offset) != entry:
							entry = -1
							break
				if entry < 0:
					if not run.is_empty():
						runs.append(run)
						run = {}
					continue
				if not run.is_empty() and int(run["entry"]) != entry:
					runs.append(run)
					run = {}
				if run.is_empty():
					run = {"a": p, "b": q, "entry": entry}
				else:
					run["b"] = q
			if not run.is_empty():
				runs.append(run)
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
		if length >= MIN_GATE_LENGTH and length > float(best.get("length", 0.0)):
			best = {"entry": entry, "gates": gates, "length": length}
	return best

static func reject(diagnostics: Dictionary, reason: String) -> Dictionary:
	diagnostics[reason] = int(diagnostics.get(reason, 0)) + 1
	return {}

static func try_place(candidate: Dictionary, regions: Array, source_id: int, anchor: Dictionary, depth: float, first_id: int, diagnostics: Dictionary = {}, lateral: float = 0.0) -> Dictionary:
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
	var support: Vector2 = original[0]
	for p in original:
		if p.dot(outward) < support.dot(outward):
			support = p
	var offset: Vector2 = Vector2(anchor["center"]) - outward * depth - support + Vector2(-outward.y, outward.x) * lateral
	var shifted: PackedVector2Array = translated(original, offset)
	var shifted_rings: Array = []
	for ring in rings:
		shifted_rings.append(translated(ring, offset))
	var candidate_bounds: Rect2 = bounds(shifted)
	var cutters: Array = []
	for region in regions:
		# Enclosed holes in established regions are reserved geography, not
		# expansion sites. Never create new land inside those holes.
		for coast_any in oriented_coasts(region.get("coasts", [])):
			var old_coast: PackedVector2Array = coast_any
			if area(old_coast) > 0.0 and candidate_bounds.grow(EPS).intersects(bounds(old_coast)):
				cutters.append(old_coast)
	var difference: Dictionary = crop_coasts(shifted_rings, cutters)
	if not bool(difference["ok"]):
		return reject(diagnostics, "disconnected_or_invalid_crop")
	var cropped_rings: Array = difference["coasts"]
	var coast: PackedVector2Array = cropped_rings[0]
	var land_area: float = net_area(cropped_rings)
	if land_area < net_area(rings) * 0.35:
		return reject(diagnostics, "insufficient_land")
	var source: Dictionary = find_province(regions, source_id)
	var contacts: Array = []
	for cutter in cutters:
		contacts.append_array(shared_edges(coast, cutter))
	var passage: Dictionary = select_gate(contacts, candidate, source, offset, all_gates(regions))
	if passage.is_empty():
		return reject(diagnostics, "no_continuous_source_entry_gate")
	var gates: Array = passage["gates"]
	var entry_id: int = int(passage["entry"])
	# The existing exterior wall projects into new land at all closed
	# contacts. Remove that footprint from the NEW ownership fill only.
	var fill_cutters: Array = cutters.duplicate()
	for contact in contacts:
		for closed in closed_segments(contact["a"], contact["b"], gates):
			fill_cutters.append(CoastGeometry._wall_rectangle(closed["a"], closed["b"], 96.0))
	var kept: Array[Dictionary] = []
	var remap: Dictionary = {}
	var total_fill: float = 0.0
	for original_province in candidate.get("provinces", []):
		var province: Dictionary = original_province.duplicate(true)
		var local_id: int = int(province["id"])
		var raw_poly: PackedVector2Array = province["polygon"]
		var polygon_result: Dictionary = subtract(translated(raw_poly, offset), cutters)
		if not bool(polygon_result["ok"]) or polygon_result["parts"].size() > 1:
			return reject(diagnostics, "split_province_polygon")
		var canonical_points: PackedVector2Array = province.get("canonical_mesh_points", PackedVector2Array())
		var canonical_cells: Array = province.get("canonical_mesh_polygons", [])
		var coastal_points: PackedVector2Array = province.get("coastal_fill_points", canonical_points)
		var coastal_cells: Array = province.get("coastal_fill_polygons", canonical_cells)
		var coastal: Dictionary = clip_mesh(coastal_points, coastal_cells, offset, fill_cutters)
		if not bool(coastal["ok"]):
			return reject(diagnostics, "coastal_mesh_crop")
		if float(coastal["area"]) < 0.01:
			continue
		if polygon_result["parts"].is_empty():
			return reject(diagnostics, "missing_province_polygon")
		var canonical: Dictionary = clip_mesh(canonical_points, canonical_cells, offset, cutters)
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
				var hits_hole: bool = false
				for i in range(1, cropped_rings.size()):
					for piece in Geometry2D.intersect_polygons(footprint, cropped_rings[i]):
						if absf(area(piece)) > 0.5:
							hits_hole = true
				if not hits_hole:
					components.append(component)
		if not components.is_empty():
			item["origin"] = origin
			item["components"] = components
			terrain.append(item)
	var ids: Array[int] = []
	for province in kept:
		ids.append(int(province["id"]))
	return {"id": candidate["id"], "seed": candidate["seed"], "created_turn": candidate["created_turn"], "province_ids": ids, "provinces": kept, "coasts": cropped_rings, "terrain": terrain, "gates": gates, "contacts": contacts, "gate_length": passage["length"], "source_id": source_id, "entry_id": entry_global, "bosses_spawned": false}

# Production and integration tests use exactly the same deterministic search.
static func find_placement(generator: Object, regions: Array, source_id: int, map_seed: int, generation_level: int, turn: int, first_id: int, diagnostics: Dictionary) -> Dictionary:
	var sites: Array = anchors(regions, source_id)
	if sites.is_empty():
		return reject(diagnostics, "no_frontier_anchor")
	var region_id: int = regions.size()
	var difficulty_step: int = maxi(0, floori(float(turn - 1) / 10.0))
	for attempt in range(6):
		var seed_value: int = maxi(1, int(hash("%d|freeplay|%d|%d|%d|%d" % [map_seed, region_id, source_id, turn, attempt])) & 0x7fffffff)
		var target_count: int = mini(60, 36 + difficulty_step)
		var generated: Dictionary = generator.build_freeplay_candidate(seed_value, generation_level, target_count)
		if not bool(generated.get("accepted", false)):
			reject(diagnostics, "candidate_generation")
			continue
		var candidate: Dictionary = pack_region(generated["layout"], generator, region_id, turn)
		var fallback: Dictionary = {}
		for lateral in [0.0, -250.0, 250.0, -500.0, 500.0]:
			for anchor in sites:
				for depth in [250.0, 450.0, 700.0, 1000.0, 125.0, 1400.0]:
					var placed: Dictionary = try_place(candidate, regions, source_id, anchor, float(depth), first_id, diagnostics, float(lateral))
					if placed.is_empty():
						continue
					if float(placed.get("gate_length", 0.0)) >= PREFERRED_GATE_LENGTH:
						return placed
					# A narrower opening remains usable by a smaller ball.
					# Prefer the widest valid opening on this search pass.
					if float(placed["gate_length"]) > float(fallback.get("gate_length", 0.0)):
						fallback = placed
				if not fallback.is_empty():
					return fallback
	return {}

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
