extends RefCounted

const LevelConfig = preload("res://scripts/LevelConfig.gd")
const RunConfig = preload("res://scripts/RunConfig.gd")
const ProvinceHistoryScript = preload("res://scripts/ProvinceHistory.gd")
const LevelGenerator = preload("res://scripts/LevelGenerator.gd")
const HitSensorDebugDrawScript = preload("res://scripts/HitSensorDebugDraw.gd")

const BOSS_VISUAL_ROOT_NAME: String = "BossVisualRoot"
const BOSS_VISUAL_CONTAINER_PREFIX: String = "BossVisualContainer_"
const BOSS_PART_GROUP: String = "boss_part"
const BOSS_PART_HIT_SEPARATOR: String = "|"
const BOSS_PART_HIT_ICON_PATH: String = "res://sprites/x_icon.png"
const FRIENDLY_BOSS_PENDING_OVERLAY_ROOT_NAME: String = "FriendlyBossPendingOverlayRoot"
const BOSS_FOOTPRINT_HALF_SIZE: Vector2 = Vector2(88.0, 118.0)
const BOSS_FOOTPRINT_CLEARANCE: float = 14.0

const OPENING_TUTORIAL_ACTIVE_META: String = "opening_gameplay_tutorial_active"
const OPENING_TUTORIAL_SKIPPED_META: String = "opening_gameplay_tutorial_skipped"
const OPENING_TUTORIAL_COMPLETED_META: String = "opening_gameplay_tutorial_completed"
const OPENING_TUTORIAL_TARGET_PROVINCE_META: String = "opening_gameplay_tutorial_target_province_id"
const OPENING_TUTORIAL_ORIGIN_PROVINCE_META: String = "opening_gameplay_tutorial_origin_province_id"
const OPENING_TUTORIAL_HOME_PROVINCE_ID: int = 0
const OPENING_TUTORIAL_TARGET_PROVINCE_ID: int = 1
const OPENING_TUTORIAL_NEUTRAL_PROVINCE_ID: int = 2
const OPENING_TUTORIAL_ENEMY_SOURCE_PROVINCE_ID: int = 3
const OPENING_TUTORIAL_REBEL_PROVINCE_ID: int = 4
const OPENING_TUTORIAL_ENEMY_FLANK_PROVINCE_ID: int = 5
const OPENING_TUTORIAL_STAGE_META: String = "opening_gameplay_tutorial_stage"
const OPENING_TUTORIAL_STAGE_AIM: String = "aim"
const OPENING_TUTORIAL_STAGE_BATTLE: String = "battle"
const OPENING_TUTORIAL_STAGE_AI: String = "ai"
const OPENING_TUTORIAL_STAGE_ORDER: String = "order"
const OPENING_TUTORIAL_STAGE_FREE: String = "free"
const OPENING_TUTORIAL_FIXED_ENCOUNTER_SEED: int = 440401
const OPENING_TUTORIAL_HOME_PROVINCE_NAME: String = "Home Province"
const OPENING_TUTORIAL_TARGET_PROVINCE_NAME: String = "First Target"
const PENDING_FRIENDLY_BOSS_SPAWN_META: String = "pending_friendly_boss_spawn_entry"
const TURN_ONE_FRIENDLY_ORIGIN_PROVINCE_META: String = "turn_one_friendly_origin_province_id"

var _main: Node = null
var _opening_tutorial_pending_instruction: Dictionary = {}
var _live_caltrop_nodes_by_key: Dictionary = {}
var _active_caltrop_button_areas: Array[Area2D] = []
var _cached_grand_map_seed: int = 0
var _cached_grand_map_generation_level: int = 0
var _cached_grand_map_enemy_faction_count: int = 0
var _cached_grand_map_zone_children: Array = []
var _cached_grand_map_obstacle_children: Array = []
var _cached_grand_map_province_children: Array = []
var _last_queued_boss_hit_token: String = ""
var _last_queued_boss_hit_frame: int = -1
var _boss_part_flash_tweens_by_canvas_item_id: Dictionary = {}
var _building_texture_image_cache: Dictionary = {}
var _building_roster_root: Node = null
var _active_building_roster: Array[Node] = []

const BUILDING_VISUAL_ALPHA_THRESHOLD: float = 0.10
const BUILDING_VISUAL_PIXEL_SAMPLE_STRIDE: int = 1


func _boss_debug_log(message: String) -> void:
	print("[BossDebug][MainLevelFlow] %s" % message)


func setup(main_node: Node) -> void:
	_main = main_node


func _set_runtime_meta_value(key: String, value: Variant) -> void:
	if _main == null:
		return
	_main.set_meta(key, value)


func _get_runtime_meta_value(key: String, default_value: Variant = null) -> Variant:
	if _main == null or not _main.has_meta(key):
		return default_value
	return _main.get_meta(key)


func get_opening_gameplay_tutorial_skip_label() -> String:
	return "Skip Tutorial"


func is_opening_gameplay_tutorial_active() -> bool:
	return bool(_get_runtime_meta_value(OPENING_TUTORIAL_ACTIVE_META, false))


func has_opening_gameplay_tutorial_completed() -> bool:
	return bool(_get_runtime_meta_value(OPENING_TUTORIAL_COMPLETED_META, false))


func has_opening_gameplay_tutorial_been_skipped() -> bool:
	return bool(_get_runtime_meta_value(OPENING_TUTORIAL_SKIPPED_META, false))


func should_start_opening_gameplay_tutorial() -> bool:
	if _main == null:
		return false
	if RunConfig.launch_tutorial_next_run:
		return true
	if not RunConfig.tutorial_enabled:
		return false
	if is_opening_gameplay_tutorial_active():
		return true
	if has_opening_gameplay_tutorial_completed() or has_opening_gameplay_tutorial_been_skipped():
		return false
	var guide: Object = _main.get("tutorial_guide") as Object
	if guide != null and guide.has_method("should_auto_start_gameplay_tutorial"):
		return bool(guide.call("should_auto_start_gameplay_tutorial"))
	return LevelConfig.should_auto_start_first_run_tutorial()

func start_opening_gameplay_tutorial() -> void:
	if _main == null:
		return
	RunConfig.launch_tutorial_next_run = false
	var guide: Object = _main.get("tutorial_guide") as Object
	if guide != null and guide.has_method("mark_gameplay_tutorial_started"):
		guide.call("mark_gameplay_tutorial_started")
	_set_runtime_meta_value(OPENING_TUTORIAL_ACTIVE_META, true)
	_set_runtime_meta_value(OPENING_TUTORIAL_SKIPPED_META, false)
	_set_runtime_meta_value(OPENING_TUTORIAL_COMPLETED_META, false)
	_set_runtime_meta_value(OPENING_TUTORIAL_STAGE_META, OPENING_TUTORIAL_STAGE_AIM)
	_set_runtime_meta_value(OPENING_TUTORIAL_ORIGIN_PROVINCE_META, OPENING_TUTORIAL_HOME_PROVINCE_ID)
	_set_runtime_meta_value(OPENING_TUTORIAL_TARGET_PROVINCE_META, OPENING_TUTORIAL_TARGET_PROVINCE_ID)
	_main._locked_province_id_after_win = OPENING_TUTORIAL_HOME_PROVINCE_ID
	_main._active_engagement_province_id = -1
	_main._province_persistence.clear()
	if _main.province_system != null:
		_main.province_system.invalidate_persistence_index_cache()
	_main.gold_balance = maxi(3, int(_main.gold_balance))
	_invalidate_grand_map_snapshot()
	generate_grand_map()
	if _main.has_method("_refresh_gold_and_upgrades_ui"):
		_main.call("_refresh_gold_and_upgrades_ui")
	_queue_opening_tutorial_instruction("Welcome to SunnySlopes",
		"You control a small settlement of yetis trying to establish themselves in the desert. Most of the surrounding territory belongs to rival skier factions. Your objective is to expand, develop your economy, and eliminate the opposing factions.\n\nThe game has two main parts. On the grand map, you manage provinces, construct buildings, move troops, and choose where to attack. Shooting into another province starts an engagement, where you use your ball to fight its defenders.\n\nThis tutorial has six provinces. You control one, the enemy controls three, and the remaining two are Neutral and Rebel territory. Each province has its own troops, population, resources, and buildings.\n\nStart by shooting from Home Province into the yellow-highlighted First Target. Drag to aim and release to launch.\n\nYou can skip the tutorial at any time to begin Level 1.")

func skip_opening_gameplay_tutorial() -> void:
	if _main == null:
		return
	var guide: Object = _main.get("tutorial_guide") as Object
	if guide != null and guide.has_method("mark_gameplay_tutorial_skipped"):
		guide.call("mark_gameplay_tutorial_skipped")
	_set_runtime_meta_value(OPENING_TUTORIAL_ACTIVE_META, false)
	_set_runtime_meta_value(OPENING_TUTORIAL_SKIPPED_META, true)
	_set_runtime_meta_value(OPENING_TUTORIAL_COMPLETED_META, false)
	_opening_tutorial_pending_instruction.clear()


func mark_opening_gameplay_tutorial_complete() -> void:
	if _main == null:
		return
	var guide: Object = _main.get("tutorial_guide") as Object
	if guide != null and guide.has_method("mark_gameplay_tutorial_completed"):
		guide.call("mark_gameplay_tutorial_completed")
	_set_runtime_meta_value(OPENING_TUTORIAL_ACTIVE_META, false)
	_set_runtime_meta_value(OPENING_TUTORIAL_SKIPPED_META, false)
	_set_runtime_meta_value(OPENING_TUTORIAL_COMPLETED_META, true)
	_opening_tutorial_pending_instruction.clear()


func _get_opening_gameplay_tutorial_target_province_id() -> int:
	return int(_get_runtime_meta_value(OPENING_TUTORIAL_TARGET_PROVINCE_META, OPENING_TUTORIAL_TARGET_PROVINCE_ID))


func _get_opening_gameplay_tutorial_origin_province_id() -> int:
	return int(_get_runtime_meta_value(OPENING_TUTORIAL_ORIGIN_PROVINCE_META, OPENING_TUTORIAL_HOME_PROVINCE_ID))


func get_opening_gameplay_tutorial_stage() -> String:
	return String(_get_runtime_meta_value(OPENING_TUTORIAL_STAGE_META, OPENING_TUTORIAL_STAGE_AIM))


func _queue_opening_tutorial_instruction(title_text: String, body_text: String) -> void:
	_opening_tutorial_pending_instruction = {"title": title_text, "body": body_text}


func maybe_show_opening_tutorial_instruction() -> void:
	if not is_opening_gameplay_tutorial_active() or _opening_tutorial_pending_instruction.is_empty() or _main == null:
		return
	var stage: String = get_opening_gameplay_tutorial_stage()
	if stage == OPENING_TUTORIAL_STAGE_BATTLE:
		if _main.state != _main.GameState.ENGAGEMENT:
			return
	elif _main.state != _main.GameState.GRAND_MAP:
		return
	if _main.has_method("is_auto_engagement_preview_active") and bool(_main.call("is_auto_engagement_preview_active")):
		return
	var preview_queue: Variant = _main.get("_auto_engagement_preview_queue")
	if preview_queue is Array and not (preview_queue as Array).is_empty():
		return
	if _main.ui == null or not _main.ui.has_method("show_opening_gameplay_tutorial_instruction"):
		return
	var instruction: Dictionary = _opening_tutorial_pending_instruction.duplicate()
	_opening_tutorial_pending_instruction.clear()
	_main.ui.call("show_opening_gameplay_tutorial_instruction", String(instruction.get("title", "")), String(instruction.get("body", "")))


func should_use_opening_tutorial_first_engagement_layout(province_id: int, phase: String, defender_troops: int) -> bool:
	# Accept aim as well as battle to protect other entry points (retries,
	# save restoration, and future refactors) against a stale transition.
	# Never modify ordinary level 1 or free-play engagement generation.
	if not is_opening_gameplay_tutorial_active():
		return false
	if province_id != OPENING_TUTORIAL_TARGET_PROVINCE_ID or phase != LevelConfig.PHASE_OFFENSIVE or defender_troops != 6:
		return false
	var stage: String = get_opening_gameplay_tutorial_stage()
	return stage == OPENING_TUTORIAL_STAGE_AIM or stage == OPENING_TUTORIAL_STAGE_BATTLE


func on_opening_tutorial_target_entered() -> void:
	if not is_opening_gameplay_tutorial_active() or get_opening_gameplay_tutorial_stage() != OPENING_TUTORIAL_STAGE_AIM:
		return
	_set_runtime_meta_value(OPENING_TUTORIAL_STAGE_META, OPENING_TUTORIAL_STAGE_BATTLE)
	_queue_opening_tutorial_instruction("Your First Battle",
		"You've entered an enemy province. In an engagement, your ball is used to knock down defending troops. Different enemies have different characteristics, and terrain features such as water and obstacles can affect your shots.\n\nThis first engagement has six basic enemies grouped together without obstacles. You must knock down all six to capture the province. Otherwise, the engagement resets to its original arrangement.\n\nYou can spend gold on ball upgrades. Bigger Ball makes enemies easier to hit, while Heavier Ball helps push through groups. Forcefield, Magnet, and Wind Control offer other advantages. Different combinations can be useful in different situations.\n\nUpgrades are an important part of the game, particularly early on, but gold is also needed to develop your provinces.\n\nConsider purchasing an upgrade, then aim through the group and try to knock down all six defenders.")


func on_opening_tutorial_first_battle_conquered() -> void:
	if not is_opening_gameplay_tutorial_active() or get_opening_gameplay_tutorial_stage() != OPENING_TUTORIAL_STAGE_BATTLE:
		return
	_set_runtime_meta_value(OPENING_TUTORIAL_STAGE_META, OPENING_TUTORIAL_STAGE_AI)
	_opening_tutorial_pending_instruction.clear()


func is_opening_tutorial_ai_demonstration_pending() -> bool:
	return is_opening_gameplay_tutorial_active() and get_opening_gameplay_tutorial_stage() == OPENING_TUTORIAL_STAGE_AI


func run_opening_tutorial_ai_demonstration() -> void:
	if not is_opening_tutorial_ai_demonstration_pending() or _main == null or _main.enemy_turn_system == null or _main.province_system == null:
		return
	var source_idx: int = int(_main.province_system.find_persistence_index_by_id(OPENING_TUTORIAL_ENEMY_SOURCE_PROVINCE_ID))
	var destination_idx: int = int(_main.province_system.find_persistence_index_by_id(OPENING_TUTORIAL_NEUTRAL_PROVINCE_ID))
	if source_idx < 0 or destination_idx < 0:
		push_error("Tutorial AI demonstration has missing provinces.")
		return
	var source: Dictionary = _main._province_persistence[source_idx]
	var moving: int = mini(12, maxi(0, int(source.get("remaining_troops", 0)) - 3))
	if moving <= 2:
		push_error("Tutorial enemy has too few troops for the neutral capture.")
		return
	source["remaining_troops"] = int(source.get("remaining_troops", 0)) - moving
	var captured: bool = bool(_main.enemy_turn_system.resolve_march_arrival(
		OPENING_TUTORIAL_NEUTRAL_PROVINCE_ID, moving, LevelConfig.PROVINCE_TYPE_ENEMY,
		LevelConfig.ENEMY_FACTION_DEFAULT, OPENING_TUTORIAL_ENEMY_SOURCE_PROVINCE_ID
	))
	if not captured or String((_main._province_persistence[destination_idx] as Dictionary).get("type", "")) != LevelConfig.PROVINCE_TYPE_ENEMY:
		source["remaining_troops"] = int(source.get("remaining_troops", 0)) + moving
		push_error("Tutorial AI neutral conquest did not complete.")
		return
	_set_runtime_meta_value(OPENING_TUTORIAL_STAGE_META, OPENING_TUTORIAL_STAGE_ORDER)
	_queue_opening_tutorial_instruction("The Enemy Takes Its Turn",
		"You now control two provinces. During its turn, the enemy captured the Neutral province, bringing its total back to three.\n\nAfter each turn, other factions move troops, attack provinces, construct buildings, and develop their economies. Their battles are resolved automatically rather than through player-controlled shots.\n\nYou can also capture provinces by moving troops directly into them. The outcome depends on the forces involved, and moving troops away from a province leaves fewer behind to defend it. This gives you another way to expand without relying on engagements.\n\nTry this now. Right-click First Target and click Troops. The menu will close and reachable provinces will be highlighted. Click Rebel Outpost on the map, then choose at least four troops and confirm the order.\n\nRebel Outpost has a small defending force, so this should be a relatively easy conquest.")


func on_opening_tutorial_rebel_captured() -> void:
	if not is_opening_gameplay_tutorial_active() or get_opening_gameplay_tutorial_stage() != OPENING_TUTORIAL_STAGE_ORDER:
		return
	_set_runtime_meta_value(OPENING_TUTORIAL_STAGE_META, OPENING_TUTORIAL_STAGE_FREE)
	_queue_opening_tutorial_instruction("The Remaining Provinces",
		"You now control three provinces, having captured one through an engagement and another by moving troops.\n\nThere is an important difference between these methods. Capturing a province directly with your ball can preserve its existing buildings, while conquest by an invading army generally destroys infrastructure. Direct attacks may therefore be preferable when a province has valuable improvements.\n\nYou and the enemy each control three provinces, but your starting position gives you an advantage in troops, population, and infrastructure.\n\nFrom here, there are no scripted actions. You can attack provinces, move troops, construct buildings, purchase upgrades, and manage your economy. Food, housing, population growth, and happiness all affect the strength and stability of your territory.\n\nEliminate the remaining enemy faction and capture the rest of the map to complete the tutorial and begin Level 1.")


func _build_opening_gameplay_tutorial_status_text() -> String:
	match get_opening_gameplay_tutorial_stage():
		OPENING_TUTORIAL_STAGE_AIM:
			return "Tutorial: Shoot from Home Province into highlighted First Target. Missing the target resets the shot."
		OPENING_TUTORIAL_STAGE_BATTLE:
			return "Tutorial: Knock down ALL enemy pins (100%). Failed attempts reset this exact battle."
		OPENING_TUTORIAL_STAGE_AI:
			return "Tutorial: Watch the enemy take the neutral province in its normal automated battle."
		OPENING_TUTORIAL_STAGE_ORDER:
			return "Tutorial: Right-click First Target, click Troops, then select highlighted Rebel and send 4+ troops."
		OPENING_TUTORIAL_STAGE_FREE:
			return "Tutorial: 3 provinces each. Finish the map using normal shots, troop orders and upgrades."
	return "Tutorial."

func _build_opening_gameplay_tutorial_initial_entries() -> Array[Dictionary]:
	# The source and geometry are fixed: only deliberate player actions can change
	# the six-province state. A single enemy faction opposes the Rebel faction.
	var definitions: Array[Dictionary] = [
		{"id": 0, "name": OPENING_TUTORIAL_HOME_PROVINCE_NAME, "type": LevelConfig.PROVINCE_TYPE_FRIENDLY, "troops": 54, "faction": 0, "neighbors": [2]},
		{"id": 1, "name": OPENING_TUTORIAL_TARGET_PROVINCE_NAME, "type": LevelConfig.PROVINCE_TYPE_ENEMY, "troops": 6, "faction": LevelConfig.ENEMY_FACTION_DEFAULT, "neighbors": [2, 4]},
		{"id": 2, "name": "Neutral Crossing", "type": LevelConfig.PROVINCE_TYPE_NEUTRAL, "troops": 2, "faction": 0, "neighbors": [0, 1, 3]},
		{"id": 3, "name": "Ski Lodge", "type": LevelConfig.PROVINCE_TYPE_ENEMY, "troops": 23, "faction": LevelConfig.ENEMY_FACTION_DEFAULT, "neighbors": [2, 4]},
		{"id": 4, "name": "Rebel Outpost", "type": LevelConfig.PROVINCE_TYPE_ENEMY, "troops": 2, "faction": 9000, "neighbors": [1, 3, 5]},
		{"id": 5, "name": "High Ridge", "type": LevelConfig.PROVINCE_TYPE_ENEMY, "troops": 13, "faction": LevelConfig.ENEMY_FACTION_DEFAULT, "neighbors": [4]}
	]
	var entries: Array[Dictionary] = []
	for definition in definitions:
		var province_type: String = String(definition.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
		var province_id: int = int(definition.get("id", -1))
		var economy: Dictionary = {}
		if _main != null and _main.province_system != null:
			economy = _main.province_system.create_default_province_economy_state(province_type)
		var entry: Dictionary = {
			"id": province_id, "type": province_type,
			"province_name": String(definition.get("name", "Province")),
			"remaining_buildings": 0, "remaining_troops": int(definition.get("troops", 0)),
			"neighbors": Array(definition.get("neighbors", [])).duplicate(),
			"invading_troops": 0, "encounter_seed": OPENING_TUTORIAL_FIXED_ENCOUNTER_SEED + province_id * 101,
			"encounter_level": 1, "faction_id": int(definition.get("faction", 0)),
			"construction_progress": 0, "is_target": false, "capture_source": "none",
			"is_boss_home": false, "caltrops": [], "gold_production": 0, "free_buildings": 0,
			"building_capacity": LevelConfig.PROVINCE_BUILDING_CAP_MIN,
			"engagement_map_type": LevelConfig.ENGAGEMENT_MAP_TYPE_NORMAL
		}
		entry.merge(economy)
		if province_id == OPENING_TUTORIAL_HOME_PROVINCE_ID:
			var pop: Dictionary = (entry.get("population", {}) as Dictionary).duplicate(true)
			if not pop.is_empty():
				for group in pop.keys():
					pop[group] = float(pop[group]) * 1.6
				entry["population"] = pop
		entries.append(entry)
	return entries

func _get_or_build_opening_gameplay_tutorial_entries() -> Array[Dictionary]:
	var previous_by_id: Dictionary = {}
	if _main != null:
		for entry_any in _main._province_persistence:
			if entry_any is Dictionary:
				var entry: Dictionary = (entry_any as Dictionary).duplicate(true)
				previous_by_id[int(entry.get("id", -1))] = entry
	var resolved_entries: Array[Dictionary] = []
	for base_any in _build_opening_gameplay_tutorial_initial_entries():
		var base: Dictionary = base_any
		var province_id: int = int(base.get("id", -1))
		if previous_by_id.has(province_id):
			var prev: Dictionary = (previous_by_id[province_id] as Dictionary).duplicate(true)
			prev["neighbors"] = Array(base.get("neighbors", [])).duplicate()
			prev["province_name"] = String(base.get("province_name", ""))
			prev["is_boss_home"] = false
			prev["caltrops"] = []
			prev["engagement_map_type"] = LevelConfig.ENGAGEMENT_MAP_TYPE_NORMAL
			resolved_entries.append(prev)
		else:
			resolved_entries.append(base.duplicate(true))
	return resolved_entries

func _opening_tutorial_edge_detail(a: Vector2, b: Vector2, row: int, col: int, horizontal: bool) -> PackedVector2Array:
	# Both neighboring provinces derive their shared jagged border from the
	# same edge ID. This guarantees a continuous, gap-free collision mesh.
	var edge_key: int = row * 17 + col * 31 + (1 if horizontal else 9)
	var direction: Vector2 = (b - a).normalized()
	var normal: Vector2 = Vector2(-direction.y, direction.x)
	var bend1: float = (75.0 + float(edge_key % 4) * 16.0) * (-1.0 if edge_key % 2 == 0 else 1.0)
	var bend2: float = (95.0 + float((edge_key + 1) % 4) * 18.0) * (1.0 if edge_key % 3 == 0 else -1.0)
	return PackedVector2Array([
		a.lerp(b, 0.34) + normal * bend1,
		a.lerp(b, 0.68) + normal * bend2
	])


func _build_opening_gameplay_tutorial_province_layout(entries: Array[Dictionary]) -> Array[Dictionary]:
	# Six fixed provinces along a broad northern shelf and a southward
	# peninsula. The empty southwest cells form a deep bay; shared edges
	# still derive from one pair of junction points, avoiding collision gaps.
	#
	# North:      0 Home / 2 Neutral / 1 First Target
	# Middle:              3 Ski Lodge / 4 Rebel
	# Peninsula tip:                    5 High Ridge
	# Home and First Target have neither a shared border nor a neighbor link.
	var junction_rows: Array = [
		PackedVector2Array([Vector2(-2850, -4580), Vector2(-1230, -4900), Vector2(430, -4440), Vector2(2180, -4180)]),
		PackedVector2Array([Vector2(-3000, -2100), Vector2(-910, -2360), Vector2(830, -2220), Vector2(2740, -1850)]),
		PackedVector2Array([Vector2(-2450, 350), Vector2(-780, 250), Vector2(1100, 260), Vector2(3330, 700)]),
		PackedVector2Array([Vector2(-2200, 4200), Vector2(-820, 4450), Vector2(870, 4820), Vector2(2760, 5900)])
	]
	var grid_columns: Array[int] = [0, 2, 1, 1, 2, 2]
	var grid_rows: Array[int] = [0, 0, 0, 1, 1, 2]
	var layout: Array[Dictionary] = []
	for entry in entries:
		var province_id: int = int(entry.get("id", -1))
		if province_id < 0 or province_id >= 6:
			continue
		var col: int = grid_columns[province_id]
		var row: int = grid_rows[province_id]
		var upper: PackedVector2Array = junction_rows[row]
		var lower: PackedVector2Array = junction_rows[row + 1]
		var tl: Vector2 = upper[col]
		var tr: Vector2 = upper[col + 1]
		var br: Vector2 = lower[col + 1]
		var bl: Vector2 = lower[col]
		var top_edge: PackedVector2Array = _opening_tutorial_edge_detail(tl, tr, row, col, true)
		var right_edge: PackedVector2Array = _opening_tutorial_edge_detail(tr, br, row, col + 1, false)
		var bottom_edge: PackedVector2Array = _opening_tutorial_edge_detail(bl, br, row + 1, col, true)
		var left_edge: PackedVector2Array = _opening_tutorial_edge_detail(tl, bl, row, col, false)
		var poly: PackedVector2Array = PackedVector2Array([
			tl, top_edge[0], top_edge[1], tr,
			right_edge[0], right_edge[1], br,
			bottom_edge[1], bottom_edge[0], bl,
			left_edge[1], left_edge[0]
		])
		layout.append({
			"id": province_id, "polygon": poly,
			"type": String(entry.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
			"troops": int(entry.get("remaining_troops", 0)),
			"buildings": int(entry.get("remaining_buildings", 0)),
			"invading_troops": int(entry.get("invading_troops", 0)),
			"neighbors": Array(entry.get("neighbors", [])).duplicate(),
			"faction_id": int(entry.get("faction_id", 0)),
			"is_target": false, "is_boss_home": false,
			"province_name": String(entry.get("province_name", "")),
			"gold_production": int(entry.get("gold_production", 0)),
			"free_buildings": int(entry.get("free_buildings", 0)),
			"building_capacity": int(entry.get("building_capacity", LevelConfig.PROVINCE_BUILDING_CAP_MIN)),
			"engagement_map_type": LevelConfig.ENGAGEMENT_MAP_TYPE_NORMAL,
			"tint_index": province_id
		})
	return layout

func _render_opening_gameplay_tutorial_sand_backdrop() -> void:
	if _main == null or not is_instance_valid(_main.zones_root):
		return
	if _main.has_method("_ensure_global_background_backdrop"):
		_main.call("_ensure_global_background_backdrop")
	elif _main.has_method("_ensure_global_sand_tile_backdrop"):
		_main.call("_ensure_global_sand_tile_backdrop")


func _load_resort_sand_tile_textures() -> Array[Texture2D]:
	var textures: Array[Texture2D] = []
	for texture_path in LevelConfig.RESORT_SAND_TILE_TEXTURE_PATHS:
		var texture: Texture2D = load(String(texture_path)) as Texture2D
		if texture != null:
			textures.append(texture)
	if textures.is_empty():
		var fallback_texture: Texture2D = load(LevelConfig.RESORT_SAND_TILE_FALLBACK_TEXTURE_PATH) as Texture2D
		if fallback_texture != null:
			textures.append(fallback_texture)
	return textures


func _render_opening_gameplay_tutorial_provinces(province_data: Array[Dictionary]) -> void:
	if _main == null or not is_instance_valid(_main.provinces_root):
		return
	for province_entry in province_data:
		var poly: PackedVector2Array = province_entry.get("polygon", PackedVector2Array())
		var province_id: int = int(province_entry.get("id", -1))
		var ptype: String = String(province_entry.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
		var troops: int = int(province_entry.get("troops", 0))
		var buildings: int = int(province_entry.get("buildings", 0))
		var invading_troops: int = int(province_entry.get("invading_troops", 0))
		var faction_id: int = int(province_entry.get("faction_id", 0))
		var province_name: String = String(province_entry.get("province_name", "Province %d" % province_id))
		var tint_idx: int = int(province_entry.get("tint_index", province_id))
		var province_node := Node2D.new()
		province_node.name = "Province_%d" % province_id
		province_node.z_index = LevelConfig.VISUAL_LAYER_PROVINCE_FILL
		province_node.set_meta("province_data", {
			"id": province_id,
			"province_name": province_name,
			"type": ptype,
			"tint_index": tint_idx,
			"troops": troops,
			"buildings": buildings,
			"invading_troops": invading_troops,
			"neighbors": Array(province_entry.get("neighbors", [])).duplicate(),
			"faction_id": faction_id,
			"is_target": false,
			"is_boss_home": false,
			"gold_production": 0,
			"free_buildings": 0,
			"building_capacity": LevelConfig.PROVINCE_BUILDING_CAP_MIN,
			"engagement_map_type": LevelConfig.ENGAGEMENT_MAP_TYPE_NORMAL
		})
		province_node.set_meta("province_polygon", poly)
		province_node.set_meta("province_logical_polygon", poly)
		province_node.set_meta("province_display_polygon", poly)
		_main.provinces_root.add_child(province_node)

		var fill := Polygon2D.new()
		fill.name = "ProvinceFill"
		fill.polygon = poly
		fill.z_index = 0
		if ptype == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			fill.color = LevelConfig.get_friendly_province_fill_color()
		elif ptype == LevelConfig.PROVINCE_TYPE_ENEMY:
			fill.color = LevelConfig.get_enemy_faction_color(faction_id)
		else:
			fill.color = LevelConfig.PROVINCE_FILL_COLORS[tint_idx % LevelConfig.PROVINCE_FILL_COLORS.size()]
		province_node.add_child(fill)

		var border := Line2D.new()
		border.name = "ProvinceBorder"
		border.width = LevelConfig.PROVINCE_BORDER_WIDTH
		border.default_color = LevelConfig.PROVINCE_BORDER_COLOR
		border.antialiased = true
		border.closed = true
		border.points = poly
		border.z_index = LevelConfig.VISUAL_LAYER_BORDERS - LevelConfig.VISUAL_LAYER_PROVINCE_FILL
		province_node.set_meta("province_display_border_points", poly)
		province_node.add_child(border)
		if province_id == OPENING_TUTORIAL_TARGET_PROVINCE_ID and get_opening_gameplay_tutorial_stage() == OPENING_TUTORIAL_STAGE_AIM:
			var target_highlight := Line2D.new()
			target_highlight.name = "TutorialTargetHighlight"
			target_highlight.width = 11.0
			target_highlight.default_color = Color(1.0, 0.92, 0.21, 0.95)
			target_highlight.closed = true
			target_highlight.points = poly
			target_highlight.z_index = LevelConfig.VISUAL_LAYER_BORDERS - LevelConfig.VISUAL_LAYER_PROVINCE_FILL + 1
			province_node.add_child(target_highlight)

		var inner := Line2D.new()
		inner.name = "ProvinceInnerGlow"
		inner.width = 2.8
		inner.default_color = Color(1.0, 0.96, 0.72, 0.22)
		inner.antialiased = true
		inner.closed = true
		inner.points = poly
		inner.z_index = LevelConfig.VISUAL_LAYER_BORDER_OVERLAYS - LevelConfig.VISUAL_LAYER_PROVINCE_FILL
		province_node.set_meta("province_display_inner_points", poly)
		province_node.add_child(inner)

		if _main.generator != null and _main.generator.has_method("_add_province_counts_display"):
			_main.generator.call("_add_province_counts_display", province_node, poly, province_id, troops, buildings, invading_troops, ptype, faction_id, false, 0, 0, LevelConfig.PROVINCE_BUILDING_CAP_MIN, LevelConfig.ENGAGEMENT_MAP_TYPE_NORMAL, false, province_name)

	if _main.generator != null and _main.generator.has_method("_spawn_grand_map_outer_barrier"):
		_main.generator.call("_spawn_grand_map_outer_barrier", _main.obstacles_root, province_data)


func _generate_opening_gameplay_tutorial_grand_map() -> void:
	if _main == null:
		return
	_invalidate_grand_map_snapshot()
	var runtime_entries: Array[Dictionary] = _get_or_build_opening_gameplay_tutorial_entries()
	_main._province_persistence = runtime_entries
	if _main.province_system != null:
		_main.province_system.invalidate_persistence_index_cache()
	_render_opening_gameplay_tutorial_sand_backdrop()
	var province_layout: Array[Dictionary] = _build_opening_gameplay_tutorial_province_layout(runtime_entries)
	_render_opening_gameplay_tutorial_provinces(province_layout)


func _is_opening_gameplay_tutorial_clear_condition_met() -> bool:
	if _main == null or get_opening_gameplay_tutorial_stage() != OPENING_TUTORIAL_STAGE_FREE:
		return false
	# Use the ordinary victory rule; this map has no Rebel left after the
	# guided troop order, so all organized enemies must be eliminated.
	return _main.has_method("_has_met_campaign_conquest_victory_condition") and bool(_main.call("_has_met_campaign_conquest_victory_condition"))

func _maybe_mark_opening_gameplay_tutorial_complete() -> bool:
	if not is_opening_gameplay_tutorial_active():
		return false
	if not _is_opening_gameplay_tutorial_clear_condition_met():
		return false
	mark_opening_gameplay_tutorial_complete()
	return true

func _unlock_tutorial_notes_for_event(event_key: String, show_toasts: bool = true) -> void:
	if _main == null:
		return
	if event_key.strip_edges() == "":
		return
	if not _main.has_method("_unlock_tutorial_notes_for_event"):
		return
	_main.call("_unlock_tutorial_notes_for_event", event_key, show_toasts)


func _maybe_unlock_boss_seen_note(show_toasts: bool = true) -> void:
	if _main == null or _main.boss_system == null:
		return
	if not bool(_main.boss_system.has_method("is_boss_active") and _main.boss_system.is_boss_active()):
		return
	_unlock_tutorial_notes_for_event("first_boss_seen", show_toasts)


func _restore_saved_grand_map_camera_if_available() -> void:
	if _main == null:
		return
	if _main._current_phase == LevelConfig.PHASE_GRAND_MAP or _main.state == _main.GameState.GRAND_MAP or _main.state == _main.GameState.BALL_IN_FLIGHT:
		if _main.has_method("_restore_saved_grand_map_camera_state"):
			_main._restore_saved_grand_map_camera_state()


func _make_level_config_instance() -> Object:
	if LevelConfig != null and LevelConfig is Script:
		return LevelConfig.new()
	return null


func _get_initial_boss_province_troops() -> int:
	var cfg := _make_level_config_instance()
	if cfg != null and cfg.has_method("get_initial_boss_province_troops"):
		return int(cfg.call("get_initial_boss_province_troops"))
	return int(LevelConfig.get_initial_province_troops(LevelConfig.PROVINCE_TYPE_ENEMY))


func _get_initial_boss_province_buildings() -> int:
	var cfg := _make_level_config_instance()
	if cfg != null and cfg.has_method("get_initial_boss_province_buildings"):
		return int(cfg.call("get_initial_boss_province_buildings"))
	return int(LevelConfig.get_initial_province_buildings(LevelConfig.PROVINCE_TYPE_ENEMY))


const BOSS_HOME_TROOPS_PER_HIT_POINT: int = 5


func _get_campaign_enemy_troop_level_bonus_total() -> int:
	if _main != null and _main.has_method("get_campaign_enemy_troop_level_bonus_total"):
		return maxi(0, int(_main.call("get_campaign_enemy_troop_level_bonus_total")))
	return 0


func _get_conquered_boss_province_troops() -> int:
	var base_value: int = int(LevelConfig.get_conquered_province_troops(LevelConfig.PROVINCE_TYPE_ENEMY))
	var cfg := _make_level_config_instance()
	if cfg != null and cfg.has_method("get_conquered_boss_province_troops"):
		base_value = int(cfg.call("get_conquered_boss_province_troops"))
	return maxi(0, base_value + _get_campaign_enemy_troop_level_bonus_total())


func _get_conquered_boss_province_buildings() -> int:
	var cfg := _make_level_config_instance()
	if cfg != null and cfg.has_method("get_conquered_boss_province_buildings"):
		return int(cfg.call("get_conquered_boss_province_buildings"))
	return int(LevelConfig.get_conquered_province_buildings(LevelConfig.PROVINCE_TYPE_ENEMY))


func _find_persistent_province_state(province_id: int) -> Dictionary:
	if province_id < 0 or _main == null:
		return {}
	var raw_persistence: Variant = _main.get("_province_persistence")
	if raw_persistence is Array:
		for entry_any in raw_persistence:
			if not (entry_any is Dictionary):
				continue
			var entry: Dictionary = entry_any
			if int(entry.get("id", -1)) == province_id:
				return entry
	return {}


func _format_province_label(province_id: int) -> String:
	if province_id < 0:
		return "Unknown Province"
	var province_state: Dictionary = _find_persistent_province_state(province_id)
	var province_name: String = String(province_state.get("province_name", "")).strip_edges()
	if not province_name.is_empty():
		return province_name
	if _main != null and _main.province_system != null and _main.province_system.has_method("get_province_display_name"):
		var resolved: String = String(_main.province_system.call("get_province_display_name", province_id, province_state)).strip_edges()
		if not resolved.is_empty() and not resolved.begins_with("Province "):
			return resolved
	var map_seed: int = 1
	if _main != null:
		map_seed = maxi(1, int(_main.get("map_seed")))
	var generated: String = String(LevelConfig.generate_province_name(map_seed, province_id)).strip_edges()
	if not generated.is_empty():
		return generated
	return "Province %d" % province_id



func _get_boss_home_assault_troops() -> int:
	if _main != null and _main.has_method("_get_boss_home_assault_troops"):
		return maxi(1, int(_main.call("_get_boss_home_assault_troops")))
	var cfg := _make_level_config_instance()
	if cfg != null and cfg.has_method("get_boss_home_assault_troops"):
		return maxi(1, int(cfg.call("get_boss_home_assault_troops")))
	return 100


func _get_active_boss_states() -> Array[Dictionary]:
	var states: Array[Dictionary] = []
	if _main == null or _main.boss_system == null:
		return states
	if _main.boss_system.has_method("get_active_boss_states"):
		var raw_states: Variant = _main.boss_system.get_active_boss_states()
		if raw_states is Array:
			for entry in raw_states:
				if entry is Dictionary:
					states.append((entry as Dictionary).duplicate(true))
		if not states.is_empty():
			return states
	if _main.boss_system.has_method("is_boss_active") and bool(_main.boss_system.is_boss_active()):
		if _main.boss_system.has_method("get_boss_state"):
			var fallback_state: Dictionary = _main.boss_system.get_boss_state()
			if not fallback_state.is_empty():
				states.append(fallback_state.duplicate(true))
	return states


func _get_primary_boss_id() -> int:
	if _main == null or _main.boss_system == null:
		return -1
	if _main.boss_system.has_method("get_primary_boss_id"):
		return int(_main.boss_system.get_primary_boss_id())
	if _main.boss_system.has_method("get_boss_state"):
		return int(_main.boss_system.get_boss_state().get("boss_id", -1))
	return -1


func _get_active_boss_home_province_ids() -> Array[int]:
	var home_ids: Array[int] = []
	for boss_state in _get_active_boss_states():
		var home_id: int = int(boss_state.get("home_province_id", -1))
		if home_id >= 0 and not home_ids.has(home_id):
			home_ids.append(home_id)
	return home_ids


func _is_any_active_boss_home_province_id(province_id: int) -> bool:
	if province_id < 0 or _main == null or _main.boss_system == null:
		return false
	if _main.boss_system.has_method("is_any_boss_home_province_id"):
		return bool(_main.boss_system.is_any_boss_home_province_id(province_id))
	if _main.boss_system.has_method("is_boss_home_province_id"):
		return bool(_main.boss_system.is_boss_home_province_id(province_id))
	return false


func _make_pending_boss_part_hit_token(boss_id: int, part_name: String) -> String:
	var clean_part_name: String = String(part_name).strip_edges()
	if clean_part_name == "":
		return ""
	if boss_id < 0:
		return clean_part_name
	return "%d%s%s" % [boss_id, BOSS_PART_HIT_SEPARATOR, clean_part_name]


func _parse_pending_boss_part_hit_token(token: String) -> Dictionary:
	var clean_token: String = String(token).strip_edges()
	var result: Dictionary = {"boss_id": -1, "part_name": ""}
	if clean_token == "":
		return result
	var split_index: int = clean_token.find(BOSS_PART_HIT_SEPARATOR)
	if split_index == -1:
		result["part_name"] = clean_token
		return result
	result["boss_id"] = int(clean_token.substr(0, split_index))
	result["part_name"] = clean_token.substr(split_index + BOSS_PART_HIT_SEPARATOR.length())
	return result


func _parse_pending_boss_part_hit_tokens(raw_tokens: String) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var clean_tokens: String = String(raw_tokens).strip_edges()
	if clean_tokens == "":
		return entries
	for token in clean_tokens.split(",", false):
		var parsed: Dictionary = _parse_pending_boss_part_hit_token(String(token).strip_edges())
		var parsed_part_name: String = String(parsed.get("part_name", "")).strip_edges()
		if parsed_part_name == "":
			continue
		entries.append(parsed)
	return entries

func free_children_immediately(node: Node) -> void:
	if node == null:
		return
	var children: Array = node.get_children().duplicate()
	for child in children:
		if child and is_instance_valid(child):
			node.remove_child(child)
			if child is GPUParticles2D:
				(child as GPUParticles2D).emitting = false
			child.queue_free()


func ensure_spawn_roots() -> void:
	if _main == null:
		return

	var world_node: Node = _main.get_node_or_null("World")
	if not is_instance_valid(_main.ball_holder):
		if is_instance_valid(world_node):
			_main.ball_holder = world_node.get_node_or_null("BallHolder")
		if not is_instance_valid(_main.ball_holder):
			_main.ball_holder = Node2D.new()
			_main.ball_holder.name = "BallHolder"
			if is_instance_valid(world_node):
				world_node.add_child(_main.ball_holder)
			else:
				_main.add_child(_main.ball_holder)

	if not is_instance_valid(_main.provinces_root):
		if is_instance_valid(world_node):
			_main.provinces_root = world_node.get_node_or_null("Provinces")


func _free_cached_snapshot_nodes(nodes: Array) -> void:
	for node_any in nodes:
		if node_any is Node:
			var cached_node: Node = node_any
			if is_instance_valid(cached_node):
				cached_node.free()
	nodes.clear()


func _invalidate_grand_map_snapshot() -> void:
	_free_cached_snapshot_nodes(_cached_grand_map_zone_children)
	_free_cached_snapshot_nodes(_cached_grand_map_obstacle_children)
	_free_cached_snapshot_nodes(_cached_grand_map_province_children)
	_cached_grand_map_seed = 0
	_cached_grand_map_generation_level = 0
	_cached_grand_map_enemy_faction_count = 0


func _is_grand_map_snapshot_valid_for_current_run() -> bool:
	if _main == null:
		return false
	if _cached_grand_map_province_children.is_empty():
		return false
	if _cached_grand_map_seed != int(_main.map_seed):
		return false
	if _cached_grand_map_generation_level != int(_main._grand_map_generation_level):
		return false
	# Faction count is a generation-time knob; stale snapshots must not ignore a debug override.
	if _cached_grand_map_enemy_faction_count != LevelConfig.get_runtime_enemy_faction_count():
		return false
	return true


func _snapshot_root_children(root: Node, exclude_names: Array = []) -> Array:
	var snapshots: Array = []
	if root == null or not is_instance_valid(root):
		return snapshots
	for child_any in root.get_children():
		var child: Node = child_any
		if not is_instance_valid(child):
			continue
		if exclude_names.has(String(child.name)):
			continue
		var duplicate_child: Node = child.duplicate()
		if duplicate_child != null:
			snapshots.append(duplicate_child)
	return snapshots


func _cache_current_grand_map_snapshot() -> void:
	if _main == null:
		return
	ensure_spawn_roots()
	if not is_instance_valid(_main.zones_root) or not is_instance_valid(_main.obstacles_root) or not is_instance_valid(_main.provinces_root):
		return
	_invalidate_grand_map_snapshot()
	_cached_grand_map_seed = int(_main.map_seed)
	_cached_grand_map_generation_level = int(_main._grand_map_generation_level)
	_cached_grand_map_enemy_faction_count = LevelConfig.get_runtime_enemy_faction_count()
	_cached_grand_map_zone_children = _snapshot_root_children(_main.zones_root)
	_cached_grand_map_obstacle_children = _snapshot_root_children(_main.obstacles_root)
	_cached_grand_map_province_children = _snapshot_root_children(_main.provinces_root, [BOSS_VISUAL_ROOT_NAME])


func _restore_children_from_snapshot(root: Node, snapshots: Array) -> void:
	if root == null or not is_instance_valid(root):
		return
	for snapshot_any in snapshots:
		if not (snapshot_any is Node):
			continue
		var snapshot_node: Node = snapshot_any
		if not is_instance_valid(snapshot_node):
			continue
		var restored_node: Node = snapshot_node.duplicate()
		if restored_node != null:
			root.add_child(restored_node)


func _on_restored_zone_body_entered(body_node: Node, area: Area2D) -> void:
	if body_node != null and is_instance_valid(body_node) and body_node.has_method("register_zone"):
		body_node.register_zone(area)


func _on_restored_zone_body_exited(body_node: Node, area: Area2D) -> void:
	if body_node != null and is_instance_valid(body_node) and body_node.has_method("unregister_zone"):
		body_node.unregister_zone(area)


func _rebind_restored_zone_callbacks_recursive(node: Node) -> void:
	if node == null or not is_instance_valid(node):
		return
	if node is Area2D:
		var area: Area2D = node as Area2D
		if area.has_meta("zone_type"):
			area.monitoring = true
			area.monitorable = true
			var entered_cb := Callable(self, "_on_restored_zone_body_entered").bind(area)
			if not area.body_entered.is_connected(entered_cb):
				area.body_entered.connect(entered_cb)
			var exited_cb := Callable(self, "_on_restored_zone_body_exited").bind(area)
			if not area.body_exited.is_connected(exited_cb):
				area.body_exited.connect(exited_cb)
	for child_any in node.get_children():
		if child_any is Node:
			_rebind_restored_zone_callbacks_recursive(child_any)


func _restore_cached_grand_map_snapshot() -> bool:
	if not _is_grand_map_snapshot_valid_for_current_run():
		return false
	ensure_spawn_roots()
	if not is_instance_valid(_main.zones_root) or not is_instance_valid(_main.obstacles_root) or not is_instance_valid(_main.provinces_root):
		return false
	_restore_children_from_snapshot(_main.zones_root, _cached_grand_map_zone_children)
	_restore_children_from_snapshot(_main.obstacles_root, _cached_grand_map_obstacle_children)
	_restore_children_from_snapshot(_main.provinces_root, _cached_grand_map_province_children)
	_rebind_restored_zone_callbacks_recursive(_main.zones_root)
	return true


func _refresh_turn_economy_if_needed(force: bool = false) -> void:
	if _main == null:
		return
	if _main.has_method("_reset_turn_gold_and_upgrades_for_current_turn"):
		_main.call("_reset_turn_gold_and_upgrades_for_current_turn", force)


func clear_level() -> void:
	if _main == null:
		return

	_main.preview_ball = null
	_main.ball = null
	_main._wall_grace_end_time = 0.0
	_main._is_auto_charging = false
	_main._final_launch_radius = 0.0
	_main._final_launch_velocity = Vector2.ZERO
	_main._preview_radius = 0.0
	_main._preview_velocity = Vector2.ZERO
	_main._initial_pin_count = 0
	_main._destroyed_buildings_this_level = 0
	_main._destroyed_building_entries_this_level.clear()
	_main._grand_map_fit_zoom = 0.0
	_main._camera_follow_active = false
	_main._total_active_touches = 0
	_main._right_mouse_pan_active = false
	_main._pending_boss_part_hit = ""
	_live_caltrop_nodes_by_key.clear()
	_active_caltrop_button_areas.clear()
	if _main.has_method("_set_magnet_placement_armed"):
		_main.call("_set_magnet_placement_armed", false)

	free_children_immediately(_main.zones_root)
	free_children_immediately(_main.obstacles_root)
	free_children_immediately(_main.pins_root)
	free_children_immediately(_main.provinces_root)
	free_children_immediately(_main.ball_holder)
	if _main.has_method("_ensure_global_background_backdrop"):
		_main.call("_ensure_global_background_backdrop")
	elif _main.has_method("_ensure_global_sand_tile_backdrop"):
		_main.call("_ensure_global_sand_tile_backdrop")

	for node in _main.get_tree().get_nodes_in_group("particles"):
		if node is GPUParticles2D and is_instance_valid(node):
			(node as GPUParticles2D).emitting = false
			node.queue_free()

	if _main.projection_line:
		_main.projection_line.visible = false
	if _main.aim_line:
		_main.aim_line.visible = false

	_main.rest_timer = 0.0
	_main.settle_timer = 0.0
	_main.flight_timer = 0.0
	_main._pins_ui_accum = 0.0

	_main.dragging = false
	_main._drag_pending = false
	_main.drag_pointer_id = -1
	_main.drag_source = _main.DragSource.NONE

	_main.pan_dragging = false
	_main.pan_drag_pointer_ids.clear()
	_main.pan_drag_pointer_positions.clear()

	if _main.ui and _main.ui.has_method("show_extra_ball_button"):
		_main.ui.call("show_extra_ball_button", false)

	ensure_spawn_roots()


func is_same_run_grand_map_topology_valid() -> bool:
	if _main == null:
		return false
	if _main.has_method("initialize_freeplay_region") and bool(_main.get("freeplay_enabled")):
		return _count_live_grand_map_province_nodes() > 0 and _count_live_grand_map_province_nodes() == _main._province_persistence.size()
	if not is_instance_valid(_main.provinces_root):
		return false
	if _count_live_grand_map_province_nodes() <= 0:
		return false
	if _cached_grand_map_seed != 0 and _cached_grand_map_seed != int(_main.map_seed):
		return false
	if _cached_grand_map_generation_level != 0 and _cached_grand_map_generation_level != int(_main._grand_map_generation_level):
		return false
	return true


func _count_live_grand_map_province_nodes() -> int:
	if _main == null or not is_instance_valid(_main.provinces_root):
		return 0
	var count: int = 0
	for child_any in _main.provinces_root.get_children():
		var child: Node = child_any
		if child == null or not is_instance_valid(child):
			continue
		var child_name: String = String(child.name)
		if child_name == "SharedProvinceBorderOverlay" or child_name == BOSS_VISUAL_ROOT_NAME or child_name == FRIENDLY_BOSS_PENDING_OVERLAY_ROOT_NAME:
			continue
		if child.has_meta("province_data"):
			count += 1
	return count


func sync_grand_map_after_automated_turn() -> void:
	if _main == null:
		return

	_main._current_phase = LevelConfig.PHASE_GRAND_MAP
	if _main.ui_bridge != null:
		_main.ui_bridge.ui_refresh_header()
	ensure_spawn_roots()
	_migrate_legacy_friendly_boss_enemy_ownership()
	if _main.province_system != null:
		_main.province_system.apply_persistence_to_province_visuals()

	var opening_tutorial_active: bool = is_opening_gameplay_tutorial_active()
	if not opening_tutorial_active:
		if _main.has_method("_handle_campaign_map_completion") and bool(_main.call("_handle_campaign_map_completion")):
			return

	if not opening_tutorial_active:
		# Lightweight sync must still award this turn's gold and reset shot
		# upgrades, exactly as generate_grand_map() does for ordinary turns.
		# The full rebuild returns before awarding income on a terminal turn;
		# Skip defers terminal handling for its visuals, so honor that rule here.
		if not _main._skip_to_end_running or String(_main._get_skip_to_end_terminal_state()) == "":
			_refresh_turn_economy_if_needed()
		_sanitize_locked_launch_province_for_active_boss()
		refresh_live_boss_map_presentation()

	force_grand_map_wall_reset()
	if _main.camera_controller != null:
		_main.camera_controller.sync_runtime_bounds_to_camera()
	call_deferred("force_grand_map_wall_reset")
	_main.get_tree().create_timer(0.05).timeout.connect(Callable(self, "force_grand_map_wall_reset"))

	_main.state = _main.GameState.GRAND_MAP
	if _main.ui_bridge != null:
		_main.ui_bridge.sync_ui_button_states()

	# Skip keeps the full playable map visible for every turn; never
	# recenter on the new turn origin or a battle location.
	if _main._skip_to_end_running:
		if _main.camera_controller != null:
			_main.camera_controller.apply_camera_fit()
	else:
		if _main.camera_controller != null:
			_main.camera_controller.call_deferred("apply_camera_fit")
		if _main._current_phase == LevelConfig.PHASE_GRAND_MAP and _main._locked_province_id_after_win >= 0:
			call_deferred("center_camera_on_turn_origin_province")
			_main.get_tree().create_timer(0.12).timeout.connect(Callable(self, "center_camera_on_turn_origin_province"))


func _report_generation_time(label_text: String, started_usec: int) -> void:
	if _main == null:
		return
	var profiler: CanvasLayer = _main.get("performance_diagnostics") as CanvasLayer
	if profiler != null and profiler.has_method("record_generation"):
		profiler.call("record_generation", label_text, Time.get_ticks_usec() - started_usec)


func generate_grand_map() -> void:
	if _main == null:
		return
	var generation_started_usec: int = Time.get_ticks_usec()

	clear_level()
	_main._current_phase = LevelConfig.PHASE_GRAND_MAP

	var completion_status_pending: bool = String(_main._pending_campaign_completion_status_text).strip_edges() != ""

	if _main.ui_bridge != null:
		_main.ui_bridge.ui_refresh_header()
		if not completion_status_pending:
			_main.ui_bridge.ui_clear_state_message()

	if _main.ui != null and _main.ui.has_method("set_seed_display"):
		_main.ui.call("set_seed_display", _main.map_seed)

	if _main.generator == null:
		_main.generator = LevelGenerator.new()

	var restored_from_snapshot: bool = false
	var freeplay: bool = _main.has_method("initialize_freeplay_region") and bool(_main.get("freeplay_enabled"))
	if not _is_grand_map_snapshot_valid_for_current_run() and (_cached_grand_map_seed != 0 or _cached_grand_map_generation_level != 0):
		_invalidate_grand_map_snapshot()

	var opening_tutorial_active: bool = is_opening_gameplay_tutorial_active()
	if freeplay:
		if not _main.initialize_freeplay_region():
			if _main.ui_bridge != null:
				_main.ui_bridge.ui_set_status("Freeplay geography generation failed. Restart to retry.")
			return
		_instantiate_freeplay_world()
		# Authoritative strategic state is maintained independently of nodes.
		restored_from_snapshot = not _main._province_persistence.is_empty()
	elif opening_tutorial_active:
		_invalidate_grand_map_snapshot()
		restored_from_snapshot = false
	else:
		restored_from_snapshot = _restore_cached_grand_map_snapshot()
	if not restored_from_snapshot and not freeplay:
		if opening_tutorial_active:
			_generate_opening_gameplay_tutorial_grand_map()
		else:
			var generated: Dictionary = _main.generator.generate_into(
				_main.map_seed,
				_main._grand_map_generation_level,
				_main.zones_root,
				_main.obstacles_root,
				_main.pins_root,
				_main.provinces_root,
				LevelConfig.PHASE_GRAND_MAP
			)
			if not bool(generated.get("accepted", false)):
				# Never proceed with an incomplete map after every coastline
				# validation attempt fails. The old behavior silently used it.
				push_error("Grand-map generation rejected: %s" % str(generated.get("reason", "unknown")))
				if _main.ui_bridge != null:
					_main.ui_bridge.ui_set_status("Map generation validation failed. Restart the level to retry.")
				return

	ensure_spawn_roots()
	_migrate_legacy_friendly_boss_enemy_ownership()
	if _main.province_system != null:
		if restored_from_snapshot:
			_main.province_system.apply_persistence_to_province_visuals()
		else:
			_main.province_system.sync_province_persistence()
	if not restored_from_snapshot and not freeplay:
		_cache_current_grand_map_snapshot()

	if not opening_tutorial_active:
		if _main.has_method("_handle_campaign_map_completion") and bool(_main.call("_handle_campaign_map_completion")):
			return

	var turn_start_boss_status_text: String = ""
	if not opening_tutorial_active:
		turn_start_boss_status_text = _maybe_spawn_boss_for_current_turn()
		_refresh_turn_economy_if_needed(completion_status_pending)
		refresh_live_boss_map_presentation()
		_maybe_unlock_boss_seen_note(true)

	var lock_visuals_need_refresh: bool = false
	var previous_locked_province_id: int = _main._locked_province_id_after_win
	if opening_tutorial_active and get_opening_gameplay_tutorial_stage() == OPENING_TUTORIAL_STAGE_AIM:
		_main._locked_province_id_after_win = OPENING_TUTORIAL_HOME_PROVINCE_ID
	elif opening_tutorial_active and get_opening_gameplay_tutorial_stage() == OPENING_TUTORIAL_STAGE_ORDER:
		_main._locked_province_id_after_win = OPENING_TUTORIAL_TARGET_PROVINCE_ID
	elif _main.turn_number == 1 and _main._locked_province_id_after_win == -1:
		for province_state in _main._province_persistence:
			if province_state.type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
				_main._locked_province_id_after_win = province_state.id
				_main.set_meta(TURN_ONE_FRIENDLY_ORIGIN_PROVINCE_META, int(province_state.id))
				break

	if not opening_tutorial_active and int(_main.turn_number) == 1 and not _main.has_meta(TURN_ONE_FRIENDLY_ORIGIN_PROVINCE_META):
		var turn_one_origin_id: int = _get_turn_one_friendly_origin_province_id()
		if turn_one_origin_id >= 0:
			_main.set_meta(TURN_ONE_FRIENDLY_ORIGIN_PROVINCE_META, turn_one_origin_id)

	if not opening_tutorial_active:
		_sanitize_locked_launch_province_for_active_boss()
	lock_visuals_need_refresh = _main._locked_province_id_after_win != previous_locked_province_id
	if lock_visuals_need_refresh and _main.province_system != null:
		_main.province_system.apply_persistence_to_province_visuals()

	force_grand_map_wall_reset()
	if _main.camera_controller != null:
		_main.camera_controller.sync_runtime_bounds_to_camera()
	call_deferred("force_grand_map_wall_reset")
	_main.get_tree().create_timer(0.05).timeout.connect(Callable(self, "force_grand_map_wall_reset"))

	_main.state = _main.GameState.GRAND_MAP
	var opening_tutorial_cleared_now: bool = false
	if opening_tutorial_active:
		opening_tutorial_cleared_now = _maybe_mark_opening_gameplay_tutorial_complete()
		if get_opening_gameplay_tutorial_stage() == OPENING_TUTORIAL_STAGE_FREE and not opening_tutorial_cleared_now and int(_main._count_player_controlled_provinces()) <= 0:
			_main.call("_enter_game_over_state")
			return
	var friendly_boss_core_troops_status_text: String = _build_friendly_boss_core_troops_status_text()
	if friendly_boss_core_troops_status_text != "":
		_boss_debug_log("Pre-shot friendly boss troops summary:\n%s" % friendly_boss_core_troops_status_text)
	if _main.ui_bridge != null and not completion_status_pending:
		var grand_map_status_text: String = ""
		if opening_tutorial_active or opening_tutorial_cleared_now or has_opening_gameplay_tutorial_completed():
			grand_map_status_text = _build_opening_gameplay_tutorial_status_text()
		elif _main._locked_province_id_after_win != -1:
			if _main.turn_number == 1:
				grand_map_status_text = "Turn 1 — start from the highlighted friendly province."
			else:
				grand_map_status_text = "Turn %d — your next shot starts in the highlighted province." % _main.turn_number
		if turn_start_boss_status_text.strip_edges() != "":
			if grand_map_status_text != "":
				grand_map_status_text = "%s\n%s" % [turn_start_boss_status_text.strip_edges(), grand_map_status_text]
			else:
				grand_map_status_text = turn_start_boss_status_text.strip_edges()
		if friendly_boss_core_troops_status_text != "":
			grand_map_status_text = _prepend_status_line(grand_map_status_text, friendly_boss_core_troops_status_text)
		if grand_map_status_text != "":
			_main.ui_bridge.ui_set_status(grand_map_status_text)

	if _main.ui_bridge != null:
		_main.ui_bridge.sync_ui_button_states()

	if _main.camera_controller != null:
		if _main._skip_to_end_running:
			_main.camera_controller.apply_camera_fit()
		else:
			_main.camera_controller.call_deferred("apply_camera_fit")

	if _main._skip_to_end_running:
		pass # No deferred camera recentering during automated skip.
	elif _should_apply_new_grand_map_opening_camera_view():
		call_deferred("_apply_new_grand_map_opening_camera_view")
		_main.get_tree().create_timer(0.12).timeout.connect(Callable(self, "_apply_new_grand_map_opening_camera_view"))
	elif _main._current_phase == LevelConfig.PHASE_GRAND_MAP and _main._locked_province_id_after_win >= 0:
		call_deferred("center_camera_on_turn_origin_province")
		_main.get_tree().create_timer(0.12).timeout.connect(Callable(self, "center_camera_on_turn_origin_province"))
	_report_generation_time("grand_map", generation_started_usec)


func _should_apply_new_grand_map_opening_camera_view() -> bool:
	if _main == null:
		return false
	if _main._current_phase != LevelConfig.PHASE_GRAND_MAP:
		return false
	if is_opening_gameplay_tutorial_active():
		return get_opening_gameplay_tutorial_stage() == OPENING_TUTORIAL_STAGE_AIM and _main._locked_province_id_after_win != -1
	if _main.turn_number != 1:
		return false
	return _main._locked_province_id_after_win != -1


func _apply_new_grand_map_opening_camera_view() -> void:
	if not _should_apply_new_grand_map_opening_camera_view():
		return
	if _main.camera_controller == null:
		return

	var origin_province_id: int = _main._locked_province_id_after_win
	var origin_center: Vector2 = _get_live_province_center_by_id(origin_province_id)

	if is_opening_gameplay_tutorial_active():
		# Show all six provinces up front; ordinary campaign camera is unchanged.
		if _main.has_method("_clear_saved_grand_map_camera_state"):
			_main._clear_saved_grand_map_camera_state()
		_main._camera_follow_active = false
		_main.camera_pan_offset = Vector2.ZERO
		_main.current_camera_zoom = 1.0
		_main.camera_controller.apply_camera_fit()
		var viewport_size: Vector2 = _main.get_viewport().get_visible_rect().size
		var bottom_height: float = 0.0
		if _main.ui != null and _main.ui.has_method("get_bottom_bar_height"):
			bottom_height = float(_main.ui.call("get_bottom_bar_height"))
		var available_height: float = maxf(160.0, viewport_size.y - bottom_height)
		var tutorial_bounds: Rect2 = Rect2(Vector2(-2270.0, -2320.0), Vector2(4550.0, 4950.0))
		var tutorial_zoom: float = minf(
			maxf(1.0, viewport_size.x) * 0.86 / tutorial_bounds.size.x,
			available_height * 0.86 / tutorial_bounds.size.y
		)
		_main.current_camera_zoom = clampf(tutorial_zoom, maxf(0.0001, float(_main._grand_map_fit_zoom)), float(LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM))
		_main.camera_pan_offset = tutorial_bounds.get_center()
		_main.camera_controller.apply_camera_fit()
		if _main.has_method("_store_current_grand_map_camera_state"):
			_main._store_current_grand_map_camera_state()
		return

	if _main.has_method("_clear_saved_grand_map_camera_state"):
		_main._clear_saved_grand_map_camera_state()

	_main._camera_follow_active = false
	_main.camera_pan_offset = Vector2.ZERO
	_main.current_camera_zoom = 1.0
	_main.camera_controller.apply_camera_fit()

	var fit_zoom: float = maxf(0.0001, float(_main._grand_map_fit_zoom))
	var desired_zoom: float = lerpf(fit_zoom, float(LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM), 0.5)
	_main.current_camera_zoom = clampf(desired_zoom, fit_zoom, float(LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM))
	_main.camera_pan_offset = origin_center
	_main.camera_controller.apply_camera_fit()

	if _main.has_method("_store_current_grand_map_camera_state"):
		_main._store_current_grand_map_camera_state()


func center_camera_on_turn_origin_province() -> void:
	if _main == null:
		return
	if _main._skip_to_end_running:
		return
	if _main._current_phase != LevelConfig.PHASE_GRAND_MAP:
		return
	if _main.camera_controller == null:
		return

	var origin_province_id: int = int(_main._locked_province_id_after_win)
	if origin_province_id < 0:
		return
	var origin_center: Vector2 = _get_live_province_center_by_id(origin_province_id)

	if _main.has_method("_clear_saved_grand_map_camera_state"):
		_main._clear_saved_grand_map_camera_state()

	_main._camera_follow_active = false
	var fit_zoom: float = maxf(0.0001, float(_main._grand_map_fit_zoom))
	_main.current_camera_zoom = clampf(float(_main.current_camera_zoom), fit_zoom, float(LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM))
	_main.camera_pan_offset = origin_center
	_main.camera_controller.apply_camera_fit()

	if _main.has_method("_store_current_grand_map_camera_state"):
		_main._store_current_grand_map_camera_state()


const FreeplayWorld = preload("res://scripts/FreeplayWorld.gd")


func _instantiate_freeplay_world() -> void:
	# Initial generation and save restore both pass through this path.
	_main._ensure_global_background_backdrop()
	for region in _main.freeplay_regions:
		_main.generator._instance_layout(FreeplayWorld.unpack_region(region), _main.zones_root, _main.obstacles_root, _main.pins_root, _main.provinces_root)
	var barrier_root := Node2D.new()
	barrier_root.name = "GrandMapOuterBarrier"
	barrier_root.z_as_relative = false
	barrier_root.z_index = LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES
	_main.obstacles_root.add_child(barrier_root)
	var color: Color = ProjectSettings.get_setting("rendering/environment/defaults/default_clear_color", Color(0.96, 0.82, 0.55, 1.0))
	var gates: Array = FreeplayWorld.all_gates(_main.freeplay_regions)
	for region in _main.freeplay_regions:
		# Shared but closed contacts are already walled by the older map.
		# Do not create a second wall projecting into that older map's fill.
		var skipped: Array = gates.duplicate()
		skipped.append_array(region.get("contacts", []))
		for coast_any in FreeplayWorld.oriented_coasts(region.get("coasts", [])):
			var coast: PackedVector2Array = coast_any
			for i in range(coast.size()):
				for segment in FreeplayWorld.closed_segments(coast[i], coast[(i + 1) % coast.size()], skipped):
					FreeplayWorld.spawn_wall(barrier_root, segment["a"], segment["b"], gates, color)


func force_grand_map_wall_reset() -> void:
	if _main == null:
		return
	if _main._camera_follow_active:
		return

	var thick: float = LevelConfig.GRAND_MAP_WALL_THICKNESS
	var safety: float = 80.0
	var world_half: Vector2 = _main.freeplay_world_half_extents() if _main.has_method("freeplay_world_half_extents") and bool(_main.get("freeplay_enabled")) else LevelConfig.GRAND_MAP_HALF_EXTENTS
	var horiz: float = world_half.x * 2.0 + thick * 2.0 + safety * 2.0
	var vert: float = world_half.y * 2.0 + thick * 2.0 + safety * 2.0
	var half_x: float = world_half.x
	var half_y: float = world_half.y

	if _main.wall_top_shape and _main.wall_top_shape.shape is RectangleShape2D:
		(_main.wall_top_shape.shape as RectangleShape2D).size = Vector2(horiz, thick)
		_main.wall_top.position.y = -half_y - (thick * 0.5)
	if _main.wall_top:
		_main.wall_top.collision_layer = 4
		_main.wall_top.collision_mask = 3

	if _main.wall_bottom_shape and _main.wall_bottom_shape.shape is RectangleShape2D:
		(_main.wall_bottom_shape.shape as RectangleShape2D).size = Vector2(horiz, thick)
		_main.wall_bottom.position.y = half_y + (thick * 0.5)
	if _main.wall_bottom:
		_main.wall_bottom.collision_layer = 4
		_main.wall_bottom.collision_mask = 3

	if _main.wall_left_shape and _main.wall_left_shape.shape is RectangleShape2D:
		(_main.wall_left_shape.shape as RectangleShape2D).size = Vector2(thick, vert)
		_main.wall_left.position.x = -half_x - (thick * 0.5)
	if _main.wall_left:
		_main.wall_left.collision_layer = 4
		_main.wall_left.collision_mask = 3

	if _main.wall_right_shape and _main.wall_right_shape.shape is RectangleShape2D:
		(_main.wall_right_shape.shape as RectangleShape2D).size = Vector2(thick, vert)
		_main.wall_right.position.x = half_x + (thick * 0.5)
	if _main.wall_right:
		_main.wall_right.collision_layer = 4
		_main.wall_right.collision_mask = 3


func generate_level_from_seed(seed_value: int) -> void:
	if _main == null:
		return

	clear_level()

	if seed_value == 0:
		_main._new_run_seed()
		seed_value = _main.map_seed

	_main.map_seed = seed_value
	if _main.ui_bridge != null:
		_main.ui_bridge.ui_refresh_header()
		_main.ui_bridge.ui_clear_state_message()

	if _main.generator == null:
		_main.generator = LevelGenerator.new()

	if _main.camera_controller != null:
		_main.camera_controller.apply_camera_fit()

	spawn_engagement(_main._active_engagement_province_id, false)

	if _main.ui and _main.ui.has_method("set_seed_display"):
		_main.ui.call("set_seed_display", _main.map_seed)

	_reset_engagement_camera_to_standard_zoomed_out_view()


func retry_current_engagement(province_id: int) -> void:
	if _main == null:
		return

	if province_id == -1:
		province_id = _main._active_engagement_province_id
	if province_id == -1 and _main.province_system != null:
		province_id = int(_main.province_system.find_first_province_id_for_phase(_main._current_phase))
	if province_id == -1:
		generate_grand_map()
		return

	_main._active_engagement_province_id = province_id
	spawn_engagement(province_id, true)


func _reset_engagement_camera_to_standard_zoomed_out_view() -> void:
	if _main == null:
		return
	_main._camera_follow_active = false
	_main.camera_pan_offset = Vector2.ZERO
	_main.current_camera_zoom = 1.0
	if _main.camera_controller != null:
		if _main.camera_controller.has_method("apply_camera_fit"):
			_main.camera_controller.apply_camera_fit()
			_main.camera_controller.call_deferred("apply_camera_fit")
			_main.get_tree().create_timer(0.12).timeout.connect(Callable(_main.camera_controller, "apply_camera_fit"))
	elif _main.camera_2d != null:
		_main.camera_2d.position = Vector2.ZERO
		_main.camera_2d.zoom = Vector2.ONE


func spawn_engagement(province_id: int = -1, clear_existing: bool = true) -> void:
	if _main == null:
		return
	var generation_started_usec: int = Time.get_ticks_usec()

	if clear_existing:
		clear_level()

	if province_id == -1:
		province_id = _main._active_engagement_province_id
	if province_id == -1 and _main.province_system != null:
		province_id = int(_main.province_system.find_first_province_id_for_phase(_main._current_phase))
	if province_id == -1:
		return

	_main._active_engagement_province_id = province_id

	var boss_home_assault_active: bool = bool(_main.get("_boss_home_assault_active"))
	var boss_home_assault_province_id: int = int(_main.get("_boss_home_assault_province_id"))
	var is_boss_home_assault: bool = boss_home_assault_active and province_id == boss_home_assault_province_id

	var troops: int = LevelConfig.get_initial_province_troops(LevelConfig.PROVINCE_TYPE_NEUTRAL)
	var buildings: int = LevelConfig.get_initial_province_buildings(LevelConfig.PROVINCE_TYPE_NEUTRAL)
	var persistent_buildings: int = buildings
	var province_type: String = LevelConfig.PROVINCE_TYPE_NEUTRAL
	var invading_troops: int = 0
	var engagement_map_type: String = LevelConfig.ENGAGEMENT_MAP_TYPE_NORMAL
	var relation_to_player: String = "neutral"
	var building_visual_types: Array[String] = []

	if _main.province_system != null:
		var province_context: Dictionary = _main.province_system.get_province_context(province_id)
		province_type = String(province_context.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
		invading_troops = int(province_context.get("invading_troops", 0))
		buildings = int(province_context.get("remaining_buildings", buildings))
		persistent_buildings = buildings
		if _main.province_system.has_method("get_building_visual_entries"):
			var raw_building_visual_entries: Variant = _main.province_system.call("get_building_visual_entries", province_context)
			if raw_building_visual_entries is Array:
				for visual_entry_any in raw_building_visual_entries:
					if visual_entry_any is Dictionary:
						var visual_entry: Dictionary = visual_entry_any
						building_visual_types.append("%s|%d" % [String(visual_entry.get("building_type", "")), int(visual_entry.get("tier", 1))])
		elif _main.province_system.has_method("get_building_visual_types"):
			var raw_building_visual_types: Variant = _main.province_system.call("get_building_visual_types", province_context)
			if raw_building_visual_types is Array:
				for visual_type_any in raw_building_visual_types:
					building_visual_types.append(String(visual_type_any))
		engagement_map_type = LevelConfig.normalize_engagement_map_type(String(province_context.get("engagement_map_type", LevelConfig.ENGAGEMENT_MAP_TYPE_NORMAL)))
		if _main.province_system != null and _main.province_system.has_method("get_relation_to_player_for_province_state"):
			relation_to_player = String(_main.province_system.get_relation_to_player_for_province_state(province_context))

		if is_boss_home_assault:
			# An invading allied boss can occupy the same map position. Only
			# the defending enemy boss's HP-linked army enters the battlefield.
			var assault_troops: int = int(_main.get("_boss_home_assault_troop_count"))
			if _main.boss_system != null and _main.boss_system.has_method("get_boss_home_troop_count_for_home_province_id"):
				assault_troops = int(_main.boss_system.get_boss_home_troop_count_for_home_province_id(province_id))
			troops = maxi(1, assault_troops)
			province_type = LevelConfig.PROVINCE_TYPE_ENEMY
			buildings = 0
			persistent_buildings = 0
			_main._current_phase = LevelConfig.PHASE_OFFENSIVE
		elif (relation_to_player == "self" or relation_to_player == "ally") and invading_troops > 0:
			# Allied boss territory uses the same defensive engagement against
			# a separate hostile invading army as player-owned provinces.
			troops = invading_troops
			_main._current_phase = LevelConfig.PHASE_DEFENSIVE
		elif relation_to_player == "hostile":
			troops = int(province_context.get("remaining_troops", LevelConfig.get_initial_province_troops(LevelConfig.PROVINCE_TYPE_ENEMY)))
			_main._current_phase = LevelConfig.PHASE_OFFENSIVE
		else:
			troops = int(province_context.get("remaining_troops", LevelConfig.get_initial_province_troops(LevelConfig.PROVINCE_TYPE_NEUTRAL)))
			_main._current_phase = LevelConfig.PHASE_NEUTRAL
	else:
		if is_boss_home_assault:
			var assault_troops_no_context: int = int(_main.get("_boss_home_assault_troop_count"))
			troops = maxi(1, assault_troops_no_context if assault_troops_no_context > 0 else _get_boss_home_assault_troops())
			buildings = 0
			persistent_buildings = 0
			_main._current_phase = LevelConfig.PHASE_OFFENSIVE
		elif _main._current_phase == LevelConfig.PHASE_OFFENSIVE:
			troops = LevelConfig.get_initial_province_troops(LevelConfig.PROVINCE_TYPE_ENEMY)
			buildings = LevelConfig.get_initial_province_buildings(LevelConfig.PROVINCE_TYPE_ENEMY)
			persistent_buildings = buildings
		elif _main._current_phase == LevelConfig.PHASE_DEFENSIVE:
			troops = LevelConfig.get_initial_province_troops(LevelConfig.PROVINCE_TYPE_ENEMY)
			buildings = LevelConfig.get_initial_province_buildings(LevelConfig.PROVINCE_TYPE_FRIENDLY)
			persistent_buildings = buildings
		else:
			troops = LevelConfig.get_initial_province_troops(LevelConfig.PROVINCE_TYPE_NEUTRAL)
			buildings = LevelConfig.get_initial_province_buildings(LevelConfig.PROVINCE_TYPE_NEUTRAL)
			persistent_buildings = buildings

	if _main.ui_bridge != null:
		_main.ui_bridge.ui_refresh_header()
		_main.ui_bridge.ui_clear_state_message()

	_unlock_tutorial_notes_for_event("first_engagement_started", true)
	if _main._current_phase == LevelConfig.PHASE_DEFENSIVE:
		_unlock_tutorial_notes_for_event("first_defensive_engagement_started", true)

	if _main.generator == null:
		_main.generator = LevelGenerator.new()

	var encounter_layout: Dictionary = {}
	if _main.province_system != null:
		encounter_layout = _main.province_system.ensure_province_encounter_layout(province_id)
		engagement_map_type = LevelConfig.normalize_engagement_map_type(String(encounter_layout.get("map_type", engagement_map_type)))

	var physical_buildings: int = buildings if _main._current_phase == LevelConfig.PHASE_DEFENSIVE or is_boss_home_assault or (_main._current_phase == LevelConfig.PHASE_OFFENSIVE and troops <= 0) else 0
	if physical_buildings > 0 and building_visual_types.is_empty():
		for _i in range(physical_buildings):
			building_visual_types.append("trap_factory")

	_main._engagement_actual_troops = maxi(0, troops)
	var guided_first_battle_layout: bool = should_use_opening_tutorial_first_engagement_layout(
		province_id, _main._current_phase, troops
	)
	var generated_engagement: Dictionary = _main.generator.generate_into(
		int(encounter_layout.get("seed", _main.map_seed)),
		int(encounter_layout.get("level", _main.level_index)),
		_main.zones_root,
		_main.obstacles_root,
		_main.pins_root,
		null,
		_main._current_phase,
		physical_buildings,
		troops,
		engagement_map_type,
		building_visual_types,
		guided_first_battle_layout
	)
	if guided_first_battle_layout and not bool(generated_engagement.get("opening_tutorial_first_battle", false)):
		push_error("Tutorial first engagement did not use its compact obstacle-free layout.")

	if is_boss_home_assault:
		_spawn_boss_home_assault_focus_visual(province_id)

	# Trap Factories spawn persistent caltrops for both player defense and hostile provinces.
	# Hostile caltrops are non-explosive; friendly caltrops retain the old explosion.
	var defensive_caltrops_needed: bool = relation_to_player == "self" and invading_troops > 0
	var hostile_caltrops_needed: bool = relation_to_player == "hostile" and not is_boss_home_assault
	# Every battle starts with a fresh caltrop field. No caltrops survive
	# previous engagements, even when loading an older save.
	if _main.province_system != null and _main.province_system.has_method("clear_province_caltrops"):
		_main.province_system.clear_province_caltrops(province_id)
	if (defensive_caltrops_needed or hostile_caltrops_needed) and _main.province_system != null and _main.province_system.has_method("ensure_defense_nest_caltrops"):
		# Only intact Trap Factories contribute defense strength and respawn
		# caltrops; boss-generated caltrops remain disabled by level tuning.
		_main.province_system.call("ensure_defense_nest_caltrops", province_id)
	_spawn_persistent_engagement_caltrops(province_id)

	# A clean-map inspection applies only to the current engagement.
	_main.pins_root.visible = true
	if _main.ui != null and _main.ui.has_method("reset_engagement_clean_map"):
		_main.ui.call("reset_engagement_clean_map")
	_main._initial_pin_count = _main.pins_root.get_child_count()
	_main._engagement_initial_buildings = 0
	for child in _main.obstacles_root.get_children():
		if child.has_meta("is_building"):
			_main._engagement_initial_buildings += 1
	if _main._current_phase != LevelConfig.PHASE_DEFENSIVE and not is_boss_home_assault:
		_main._engagement_initial_buildings = maxi(0, persistent_buildings)

	if _main.ui_bridge != null:
		_main.ui_bridge.ui_set_pins_counts(_main._initial_pin_count, 0)
		_main.ui_bridge.ui_refresh_upgrades()

	connect_buildings()
	refresh_engagement_live_counter()

	_main.state = _main.GameState.ENGAGEMENT
	if _main.ui_bridge != null:
		_main.ui_bridge.sync_ui_button_states()

	_reset_engagement_camera_to_standard_zoomed_out_view()
	_report_generation_time("engagement_spawn", generation_started_usec)


func _make_caltrop_runtime_key(province_id: int, caltrop_id: int) -> String:
	return "%d:%d" % [province_id, caltrop_id]


func _spawn_persistent_engagement_caltrops(province_id: int) -> void:
	# Persistent defensive caltrops render regardless of boss-generation setting.
	_live_caltrop_nodes_by_key.clear()
	_active_caltrop_button_areas.clear()

	if _main == null or province_id < 0:
		return
	if _main.province_system == null or _main.generator == null:
		return
	if not _main.province_system.has_method("get_province_caltrops"):
		return
	if not _main.generator.has_method("spawn_persistent_caltrops_for_engagement"):
		return

	var caltrops: Array = _main.province_system.call("get_province_caltrops", province_id)
	if caltrops.is_empty():
		return

	var placed_results_any: Variant = _main.generator.call(
		"spawn_persistent_caltrops_for_engagement",
		province_id,
		caltrops,
		_main.zones_root,
		_main.obstacles_root,
		_main.pins_root
	)
	if not (placed_results_any is Array):
		return

	for entry_any in placed_results_any:
		if not (entry_any is Dictionary):
			continue
		var entry: Dictionary = entry_any
		var entry_province_id: int = int(entry.get("province_id", province_id))
		var caltrop_id: int = int(entry.get("caltrop_id", -1))
		if caltrop_id < 0:
			continue

		var node: Node = entry.get("node", null)
		if not is_instance_valid(node):
			continue

		var key: String = _make_caltrop_runtime_key(entry_province_id, caltrop_id)
		_live_caltrop_nodes_by_key[key] = node

		var button_area: Area2D = entry.get("button_area", null) as Area2D
		if button_area == null or not is_instance_valid(button_area):
			button_area = node.get_node_or_null("ButtonArea") as Area2D
		if button_area == null or not is_instance_valid(button_area):
			continue

		_active_caltrop_button_areas.append(button_area)
		button_area.body_entered.connect(Callable(self, "_on_caltrop_button_body_entered").bind(entry_province_id, caltrop_id))


func _on_caltrop_button_body_entered(body: Node, province_id: int, caltrop_id: int) -> void:
	if _main == null or province_id < 0 or caltrop_id < 0:
		return
	if body == null or not is_instance_valid(body):
		return
	if _main.ball == null or not is_instance_valid(_main.ball):
		return
	if body != _main.ball:
		return

	_destroy_live_caltrop(province_id, caltrop_id, true)


func _destroy_live_caltrop(province_id: int, caltrop_id: int, persist_destroyed: bool, trigger_friendly_explosion: bool = true) -> void:
	var key: String = _make_caltrop_runtime_key(province_id, caltrop_id)
	if not _live_caltrop_nodes_by_key.has(key):
		if persist_destroyed and _main != null and _main.province_system != null and _main.province_system.has_method("mark_caltrop_destroyed"):
			_main.province_system.call("mark_caltrop_destroyed", province_id, caltrop_id)
		return

	var node: Node = _live_caltrop_nodes_by_key.get(key, null)
	_live_caltrop_nodes_by_key.erase(key)

	if persist_destroyed and _main != null and _main.province_system != null and _main.province_system.has_method("mark_caltrop_destroyed"):
		_main.province_system.call("mark_caltrop_destroyed", province_id, caltrop_id)

	if node == null or not is_instance_valid(node):
		return

	var button_area: Area2D = node.get_node_or_null("ButtonArea") as Area2D
	if button_area != null and is_instance_valid(button_area):
		_active_caltrop_button_areas.erase(button_area)
		button_area.monitoring = false
		button_area.monitorable = false

	node.set_meta("destroyed", true)
	var is_friendly_caltrop: bool = bool(node.get_meta("is_friendly_caltrop", false))
	node.collision_layer = 0
	node.collision_mask = 0
	node.queue_free()
	if is_friendly_caltrop and trigger_friendly_explosion:
		_trigger_friendly_caltrop_explosion(node.global_position, province_id, caltrop_id, persist_destroyed)

	if _main != null and _main.has_method("_apply_screen_shake"):
		_main.call("_apply_screen_shake", 2.0, 0.12)


func _trigger_friendly_caltrop_explosion(origin: Vector2, province_id: int, caltrop_id: int, persist_destroyed: bool) -> void:
	var explosion_radius: float = 280.0
	var explosion_impulse: float = 1350.0
	for root in [_main.ball, _main.pins_root, _main.obstacles_root]:
		if root == null:
			continue
		_apply_friendly_caltrop_impulse_to_tree(root, origin, explosion_radius, explosion_impulse)
	if _main != null and _main.has_method("_apply_screen_shake"):
		_main.call("_apply_screen_shake", 8.0, 0.22)
	_destroy_all_other_caltrops_on_engagement_map(province_id, caltrop_id, persist_destroyed)


func _apply_friendly_caltrop_impulse_to_tree(root: Node, origin: Vector2, explosion_radius: float, max_impulse: float) -> void:
	if root is RigidBody2D:
		var body: RigidBody2D = root as RigidBody2D
		var delta: Vector2 = body.global_position - origin
		var dist: float = delta.length()
		if dist <= explosion_radius and dist > 0.001:
			var strength: float = 1.0 - clampf(dist / explosion_radius, 0.0, 1.0)
			body.apply_central_impulse(delta.normalized() * max_impulse * strength)
	for child in root.get_children():
		_apply_friendly_caltrop_impulse_to_tree(child, origin, explosion_radius, max_impulse)


func _destroy_all_other_caltrops_on_engagement_map(province_id: int, caltrop_id: int, persist_destroyed: bool) -> void:
	var keys: Array = _live_caltrop_nodes_by_key.keys()
	for key_any in keys:
		var parts: PackedStringArray = String(key_any).split(":")
		if parts.size() != 2:
			continue
		var other_province_id: int = int(parts[0])
		var other_caltrop_id: int = int(parts[1])
		if other_province_id == province_id and other_caltrop_id == caltrop_id:
			continue
		_destroy_live_caltrop(other_province_id, other_caltrop_id, persist_destroyed, true)


func count_standing_pins() -> int:
	if _main == null or not is_instance_valid(_main.pins_root):
		return 0

	var count: int = 0
	for pin_node in _main.pins_root.get_children():
		if pin_node is Pin and not pin_node.knocked_over and not pin_node.is_sunk_in_water():
			count += 1
	return count


func count_standing_buildings() -> int:
	if _main == null:
		return 0
	if not is_instance_valid(_main.obstacles_root):
		return 0

	var count: int = 0
	for child in _main.obstacles_root.get_children():
		if not is_instance_valid(child):
			continue
		if not child.has_meta("is_building"):
			continue
		if child.is_queued_for_deletion():
			continue
		if bool(child.get_meta("destroyed", false)):
			continue
		count += 1
	return count


func refresh_engagement_live_counter() -> void:
	if _main == null:
		return
	if _main.state == _main.GameState.LEVEL_END or _main.state == _main.GameState.GAME_OVER:
		return

	var live_standing_pins: int = count_standing_pins()
	var live_downed_pins: int = maxi(0, _main._initial_pin_count - live_standing_pins)
	var live_destroyed_buildings: int = _main._destroyed_buildings_this_level

	if _main.ui_bridge != null:
		_main.ui_bridge.ui_set_pins_counts(_main._initial_pin_count, live_downed_pins)
		_main.ui_bridge.ui_show_engagement_live_counter(
			_main._initial_pin_count,
			live_downed_pins,
			_main._engagement_initial_buildings,
			live_destroyed_buildings
		)


# Maintain the direct building children as they enter/leave the obstacle root.
# Unlike get_children() on each physics tick, this has no per-frame scene scan.
func _ensure_building_hit_roster() -> void:
	if _main == null or not is_instance_valid(_main.obstacles_root):
		return
	var root: Node = _main.obstacles_root
	if root == _building_roster_root:
		return
	if is_instance_valid(_building_roster_root):
		if _building_roster_root.child_entered_tree.is_connected(_on_building_roster_child_entered):
			_building_roster_root.child_entered_tree.disconnect(_on_building_roster_child_entered)
		if _building_roster_root.child_exiting_tree.is_connected(_on_building_roster_child_exiting):
			_building_roster_root.child_exiting_tree.disconnect(_on_building_roster_child_exiting)
	_building_roster_root = root
	_active_building_roster.clear()
	for child in root.get_children():
		_on_building_roster_child_entered(child)
	root.child_entered_tree.connect(_on_building_roster_child_entered)
	root.child_exiting_tree.connect(_on_building_roster_child_exiting)


func _on_building_roster_child_entered(child: Node) -> void:
	if child.has_meta("is_building") and not _active_building_roster.has(child):
		_active_building_roster.append(child)


func _on_building_roster_child_exiting(child: Node) -> void:
	_active_building_roster.erase(child)


func connect_buildings() -> void:
	if _main == null:
		return

	_main._destroyed_buildings_this_level = 0
	_main._destroyed_building_entries_this_level.clear()
	_ensure_building_hit_roster()
	if _main._current_phase != LevelConfig.PHASE_DEFENSIVE:
		refresh_engagement_live_counter()
		return
	if not is_instance_valid(_main.obstacles_root):
		return

	_main._engagement_initial_buildings = 0
	for child in _main.obstacles_root.get_children():
		if child.has_meta("is_building") and not child.is_queued_for_deletion():
			_main._engagement_initial_buildings += 1

	refresh_engagement_live_counter()


func poll_visual_building_hits() -> void:
	if _main == null:
		return
	if _main.state != _main.GameState.BALL_IN_FLIGHT:
		return
	if _main.ball == null or not is_instance_valid(_main.ball):
		return
	if not is_instance_valid(_main.obstacles_root):
		return

	_ensure_building_hit_roster()
	if _active_building_roster.is_empty():
		return
	var ball_center: Vector2 = _main.ball.global_position
	var ball_radius: float = float(_main.ball.call("get_radius")) if _main.ball.has_method("get_radius") else 28.0
	for building in _active_building_roster:
		if not is_instance_valid(building):
			continue
		if building.is_queued_for_deletion() or bool(building.get_meta("destroyed", false)):
			continue
		var bounds: Rect2 = _get_building_visual_world_bounds(building)
		if bounds.size.x > 0.0 and bounds.size.y > 0.0:
			if not bounds.grow(ball_radius).has_point(ball_center):
				continue
		# Final check remains the original pixel-accurate/Polygon2D hit test.
		if _building_visual_overlaps_ball(building):
			on_building_hit(building)


func on_ball_body_entered(body: Node) -> void:
	if _main == null or not is_instance_valid(body):
		return

	var boss_part_name: String = _extract_boss_part_name_from_body(body)
	if boss_part_name != "":
		if bool(body.get_meta("is_friendly_boss_pending_duplicate", false)):
			return
		var boss_id: int = int(body.get_meta("boss_id", -1))
		_queue_boss_part_hit_from_contact(boss_part_name, boss_id, body)
		return

	if bool(body.get_meta("is_caltrop", false)):
		var province_id: int = int(body.get_meta("caltrop_province_id", -1))
		var caltrop_id: int = int(body.get_meta("caltrop_id", -1))
		if province_id >= 0 and caltrop_id >= 0:
			_destroy_live_caltrop(province_id, caltrop_id, true)
		return

	if body.has_meta("is_building") and _building_visual_overlaps_ball(body):
		on_building_hit(body)


# Static engagement buildings use cached coarse bounds. Skip expensive
# per-pixel hit checks when the ball cannot reach any building visual.
func _get_building_visual_world_bounds(building: Node) -> Rect2:
	if building.has_meta("_cached_building_visual_world_bounds"):
		return building.get_meta("_cached_building_visual_world_bounds")
	var bounds := Rect2()
	var has_bounds: bool = false
	for child_any in building.get_children():
		var points: PackedVector2Array = PackedVector2Array()
		if child_any is Sprite2D:
			var sprite: Sprite2D = child_any as Sprite2D
			if sprite.texture == null:
				continue
			var half_size: Vector2 = sprite.texture.get_size() * 0.5
			points = PackedVector2Array([
				Vector2(-half_size.x, -half_size.y),
				Vector2(half_size.x, -half_size.y),
				Vector2(half_size.x, half_size.y),
				Vector2(-half_size.x, half_size.y)
			])
		elif child_any is Polygon2D:
			points = (child_any as Polygon2D).polygon
		else:
			continue
		var visual: Node2D = child_any as Node2D
		for point in points:
			var world_point: Vector2 = visual.to_global(point)
			if not has_bounds:
				bounds = Rect2(world_point, Vector2.ZERO)
				has_bounds = true
			else:
				bounds = bounds.expand(world_point)
	if has_bounds:
		building.set_meta("_cached_building_visual_world_bounds", bounds)
	return bounds


func _building_visual_overlaps_ball(building: Node) -> bool:
	if _main == null or _main.ball == null or not is_instance_valid(_main.ball):
		return false
	if building == null or not is_instance_valid(building):
		return false

	var ball_node: Node2D = _main.ball as Node2D
	if ball_node == null:
		return false
	var ball_radius: float = 0.0
	if _main.ball.has_method("get_radius"):
		ball_radius = float(_main.ball.call("get_radius"))
	else:
		ball_radius = 28.0
	if ball_radius <= 0.001:
		return false

	var ball_center: Vector2 = ball_node.global_position
	var visual_bounds: Rect2 = _get_building_visual_world_bounds(building)
	if visual_bounds.size.x > 0.0 and visual_bounds.size.y > 0.0:
		if not visual_bounds.grow(ball_radius).has_point(ball_center):
			return false
	var has_sprite_visual: bool = false
	for child_any in building.get_children():
		var child: Node = child_any
		if child is Sprite2D:
			has_sprite_visual = true
			if _sprite_visual_overlaps_ball(child as Sprite2D, ball_center, ball_radius):
				return true

	# Sprite-backed buildings include decorative shadow polygons. Once a sprite exists,
	# the opaque sprite pixels are the building body for hit registration; the forcefield
	# ring and visual-only shadows are intentionally ignored.
	if has_sprite_visual:
		return false

	for child_any in building.get_children():
		var child: Node = child_any
		if child is Polygon2D:
			if _polygon_visual_overlaps_ball(child as Polygon2D, ball_center, ball_radius):
				return true
	return false


func _sprite_visual_overlaps_ball(sprite: Sprite2D, ball_center: Vector2, ball_radius: float) -> bool:
	if sprite == null or not is_instance_valid(sprite) or not sprite.visible:
		return false
	var texture: Texture2D = sprite.texture
	if texture == null:
		return false
	var raw_tex_size: Vector2 = texture.get_size()
	var tex_width: int = int(raw_tex_size.x)
	var tex_height: int = int(raw_tex_size.y)
	if tex_width <= 0 or tex_height <= 0:
		return false

	var local_center: Vector2 = sprite.to_local(ball_center)
	var local_edge_x: Vector2 = sprite.to_local(ball_center + Vector2(ball_radius, 0.0))
	var local_edge_y: Vector2 = sprite.to_local(ball_center + Vector2(0.0, ball_radius))
	var local_radius: float = maxf((local_edge_x - local_center).length(), (local_edge_y - local_center).length())
	if local_radius <= 0.001:
		return false

	var half_size: Vector2 = Vector2(float(tex_width), float(tex_height)) * 0.5
	if local_center.x + local_radius < -half_size.x or local_center.x - local_radius > half_size.x:
		return false
	if local_center.y + local_radius < -half_size.y or local_center.y - local_radius > half_size.y:
		return false
	var image: Image = _get_cached_texture_image(texture)
	if image == null or image.is_empty():
		return false
	var min_x: int = clampi(int(floor(local_center.x - local_radius + half_size.x)), 0, tex_width - 1)
	var max_x: int = clampi(int(ceil(local_center.x + local_radius + half_size.x)), 0, tex_width - 1)
	var min_y: int = clampi(int(floor(local_center.y - local_radius + half_size.y)), 0, tex_height - 1)
	var max_y: int = clampi(int(ceil(local_center.y + local_radius + half_size.y)), 0, tex_height - 1)
	if min_x > max_x or min_y > max_y:
		return false

	var radius_sq: float = ball_radius * ball_radius
	var stride: int = maxi(1, BUILDING_VISUAL_PIXEL_SAMPLE_STRIDE)
	for y in range(min_y, max_y + 1, stride):
		for x in range(min_x, max_x + 1, stride):
			var sample_x: int = tex_width - 1 - x if sprite.flip_h else x
			var alpha: float = image.get_pixel(sample_x, y).a
			if alpha <= BUILDING_VISUAL_ALPHA_THRESHOLD:
				continue
			var local_pixel: Vector2 = Vector2(float(x) + 0.5, float(y) + 0.5) - half_size
			var world_pixel: Vector2 = sprite.to_global(local_pixel)
			if world_pixel.distance_squared_to(ball_center) <= radius_sq:
				return true
	return false


func _polygon_visual_overlaps_ball(poly: Polygon2D, ball_center: Vector2, ball_radius: float) -> bool:
	if poly == null or not is_instance_valid(poly) or not poly.visible:
		return false
	var polygon: PackedVector2Array = poly.polygon
	if polygon.size() < 3:
		return false

	var local_center: Vector2 = poly.to_local(ball_center)
	if Geometry2D.is_point_in_polygon(local_center, polygon):
		return true

	var radius_sq: float = ball_radius * ball_radius
	for point in polygon:
		var world_point: Vector2 = poly.to_global(point)
		if world_point.distance_squared_to(ball_center) <= radius_sq:
			return true

	for i in range(polygon.size()):
		var a: Vector2 = poly.to_global(polygon[i])
		var b: Vector2 = poly.to_global(polygon[(i + 1) % polygon.size()])
		if _distance_point_to_segment_squared(ball_center, a, b) <= radius_sq:
			return true
	return false


func _distance_point_to_segment_squared(point: Vector2, a: Vector2, b: Vector2) -> float:
	var ab: Vector2 = b - a
	var len_sq: float = ab.length_squared()
	if len_sq <= 0.000001:
		return point.distance_squared_to(a)
	var t: float = clampf((point - a).dot(ab) / len_sq, 0.0, 1.0)
	var closest: Vector2 = a + ab * t
	return point.distance_squared_to(closest)


func _get_cached_texture_image(texture: Texture2D) -> Image:
	var key: String = str(texture.get_rid())
	if _building_texture_image_cache.has(key):
		return _building_texture_image_cache[key] as Image
	var image: Image = texture.get_image()
	if image != null and not image.is_empty() and image.is_compressed():
		image.decompress()
	_building_texture_image_cache[key] = image
	return image


func _extract_boss_part_name_from_body(body: Node) -> String:
	if body == null or not is_instance_valid(body):
		return ""

	var part_name: String = String(body.get_meta("boss_part_name", "")).strip_edges()
	if part_name != "":
		return part_name

	if bool(body.get_meta("is_boss_part", false)):
		var name_from_node: String = String(body.name)
		if name_from_node.begins_with("BossPart_"):
			return name_from_node.trim_prefix("BossPart_")

	if body.is_in_group(BOSS_PART_GROUP):
		var grouped_name: String = String(body.name)
		if grouped_name.begins_with("BossPart_"):
			return grouped_name.trim_prefix("BossPart_")

	return ""


func _queue_boss_part_hit_from_contact(part_name: String, boss_id: int = -1, source_body: Node = null) -> void:
	if _main == null or _main.boss_system == null:
		return
	if _main.state != _main.GameState.BALL_IN_FLIGHT:
		return
	var allow_engagement_boss_hit: bool = bool(_main.get("_boss_home_assault_active")) and int(_main.get("_boss_home_assault_province_id")) == int(_main.get("_active_engagement_province_id"))
	if _main._current_phase != LevelConfig.PHASE_GRAND_MAP and not allow_engagement_boss_hit:
		return
	if not bool(_main.boss_system.is_boss_active(boss_id)):
		return

	var clean_part_name: String = String(part_name).strip_edges()
	if clean_part_name == "":
		return
	if _main.boss_system.has_method("is_friendly_boss") and bool(_main.boss_system.is_friendly_boss(boss_id)):
		clean_part_name = "head"
	if _main.boss_system.has_method("is_valid_boss_part_name") and not bool(_main.boss_system.is_valid_boss_part_name(clean_part_name)):
		return
	if bool(_main.boss_system.is_part_destroyed(clean_part_name, boss_id)):
		return

	var token: String = _make_pending_boss_part_hit_token(boss_id, clean_part_name)
	var current_frame: int = Engine.get_physics_frames()
	var duplicate_contact: bool = token == _last_queued_boss_hit_token and current_frame == _last_queued_boss_hit_frame
	if duplicate_contact:
		return

	if _should_preview_boss_part_hit_flash(clean_part_name, boss_id):
		_trigger_boss_part_hit_flash(clean_part_name, boss_id)

	var existing_tokens: String = String(_main._pending_boss_part_hit).strip_edges()
	if existing_tokens == "":
		_main._pending_boss_part_hit = token
	else:
		_main._pending_boss_part_hit = "%s,%s" % [existing_tokens, token]
	_last_queued_boss_hit_token = token
	_last_queued_boss_hit_frame = current_frame
	_resolve_pending_boss_part_hit_immediately()


func _should_preview_boss_part_hit_flash(part_name: String, boss_id: int) -> bool:
	if _main == null or _main.boss_system == null:
		return false
	if bool(_main.boss_system.is_part_destroyed(part_name, boss_id)):
		return false
	if _main.boss_system.has_method("get_remaining_hit_points_for_part"):
		var remaining: int = int(_main.boss_system.get_remaining_hit_points_for_part(part_name, boss_id))
		return remaining > 1
	if _main.boss_system.has_method("get_required_hits_for_part") and _main.boss_system.has_method("get_hits_taken_for_part"):
		var required_hits: int = int(_main.boss_system.get_required_hits_for_part(part_name, boss_id))
		var hits_taken: int = int(_main.boss_system.get_hits_taken_for_part(part_name, boss_id))
		return hits_taken + 1 < required_hits
	return true


func _prepend_status_line(base_text: String, prefix_text: String) -> String:
	var clean_base: String = String(base_text).strip_edges()
	var clean_prefix: String = String(prefix_text).strip_edges()
	if clean_prefix == "":
		return clean_base
	if clean_base == "":
		return clean_prefix
	return "%s\n%s" % [clean_prefix, clean_base]


func _build_friendly_boss_core_troops_status_text() -> String:
	if _main == null or _main.boss_system == null or _main.province_system == null:
		return ""
	if not _main.boss_system.has_method("get_active_boss_states"):
		return ""
	if not _main.boss_system.has_method("get_boss_home_troop_count"):
		return ""
	var active_states_any: Variant = _main.boss_system.get_active_boss_states()
	if not (active_states_any is Array):
		return ""
	var active_states: Array = active_states_any
	var status_lines: Array[String] = []
	for state_any in active_states:
		if not (state_any is Dictionary):
			continue
		var boss_state: Dictionary = state_any
		if not bool(boss_state.get("is_friendly_boss", false)):
			continue
		var boss_id: int = int(boss_state.get("boss_id", -1))
		if boss_id < 0:
			continue
		var hp_linked_troops: int = maxi(0, int(_main.boss_system.get_boss_home_troop_count(boss_id)))
		var current_id: int = int(boss_state.get("current_province_id", -1))
		var base_troops: int = 0
		var total_moving_troops: int = hp_linked_troops
		if current_id >= 0:
			var idx: int = _main.province_system.find_persistence_index_by_id(current_id)
			if idx >= 0:
				var province_state: Dictionary = _main._province_persistence[idx]
				base_troops = maxi(0, int(province_state.get("friendly_boss_base_troops", 0)))
				total_moving_troops = maxi(0, int(province_state.get("remaining_troops", base_troops + hp_linked_troops)))
		status_lines.append(
			"TOTAL BOSS TROOPS: %d\nFriendly boss troop breakdown: base/home %d + hp-linked core %d." % [
				total_moving_troops,
				base_troops,
				hp_linked_troops
			]
		)
	return "\n".join(status_lines)


func _spawn_boss_home_assault_focus_visual(province_id: int) -> void:
	if _main == null or _main.boss_system == null:
		return
	if not is_instance_valid(_main.obstacles_root):
		return
	var boss_id: int = -1
	if _main.boss_system.has_method("get_boss_id_for_home_province_id"):
		boss_id = int(_main.boss_system.get_boss_id_for_home_province_id(province_id))
	if boss_id < 0:
		boss_id = _get_primary_boss_id()
	if boss_id < 0 or not bool(_main.boss_system.is_boss_active(boss_id)):
		return

	var surviving_limbs: Array[String] = []
	for part_name in ["left_arm", "right_arm", "left_leg", "right_leg"]:
		if not bool(_main.boss_system.is_part_destroyed(part_name, boss_id)):
			surviving_limbs.append(part_name)

	var rng := RandomNumberGenerator.new()
	rng.seed = int(_main.map_seed) * 4099 + int(province_id) * 313 + int(_main.turn_number) * 17 + boss_id * 101
	var focus_part: String = "head"
	var configured_focus: String = ""
	if _main != null and _main.has_method("_get_boss_debug_focus_limb"):
		configured_focus = String(_main.call("_get_boss_debug_focus_limb")).strip_edges()
	if configured_focus != "" and surviving_limbs.has(configured_focus):
		focus_part = configured_focus
	elif not surviving_limbs.is_empty():
		focus_part = surviving_limbs[rng.randi_range(0, surviving_limbs.size() - 1)]

	var world_rect: Rect2 = LevelConfig.get_outer_world_rect()
	var center: Vector2 = world_rect.get_center()
	var base_size: Vector2 = world_rect.size
	var head_radius: float = minf(base_size.x, base_size.y) * 0.70
	var limb_size: Vector2 = Vector2(base_size.x * 0.48, base_size.y * 0.98)

	var corner_sign_x: float = -1.0 if rng.randf() < 0.5 else 1.0
	var corner_sign_y: float = -1.0 if rng.randf() < 0.5 else 1.0
	match focus_part:
		"left_arm":
			corner_sign_x = 1.0
			corner_sign_y = 1.0
		"right_arm":
			corner_sign_x = -1.0
			corner_sign_y = 1.0
		"left_leg":
			corner_sign_x = 1.0
			corner_sign_y = -1.0
		"right_leg":
			corner_sign_x = -1.0
			corner_sign_y = -1.0

	var head_center: Vector2 = center + Vector2(corner_sign_x * base_size.x * 0.48, corner_sign_y * base_size.y * 0.48)
	var head_size: Vector2 = Vector2(head_radius * 2.0, head_radius * 2.0)
	var head_node: Node2D = _create_boss_focus_part_body("head", boss_id, head_center, head_size, 0.0, true)
	if head_node != null:
		_main.obstacles_root.add_child(head_node)
		_attach_boss_hit_sensor_to_part(head_node, "head", boss_id)

	if focus_part != "head":
		var head_half: Vector2 = head_size * 0.5
		var head_anchor: Vector2 = head_center + Vector2(-corner_sign_x * head_half.x, -corner_sign_y * head_half.y)
		var limb_rotation: float = atan2(-corner_sign_y, -corner_sign_x) - PI * 0.5 + PI
		var limb_anchor_local: Vector2 = _get_boss_focus_limb_visual_corner_offset(focus_part, limb_size, corner_sign_x, corner_sign_y)
		var limb_anchor_world: Vector2 = limb_anchor_local.rotated(limb_rotation)
		var limb_center: Vector2 = head_anchor - limb_anchor_world
		var corner_pull: float = float(LevelConfig.get_boss_home_assault_limb_corner_pull(focus_part))
		if absf(corner_pull) > 0.0001:
			var corner_dir: Vector2 = Vector2(corner_sign_x, corner_sign_y).normalized()
			var pull_distance: float = minf(base_size.x, base_size.y) * 0.20 * corner_pull
			limb_center += corner_dir * pull_distance
		var limb_node: Node2D = _create_boss_focus_part_body(focus_part, boss_id, limb_center, limb_size, limb_rotation, false)
		if limb_node != null:
			_main.obstacles_root.add_child(limb_node)
			_attach_boss_hit_sensor_to_part(limb_node, focus_part, boss_id)


func _get_boss_focus_limb_visual_corner_offset(part_name: String, desired_size: Vector2, corner_sign_x: float, corner_sign_y: float) -> Vector2:
	var half_size: Vector2 = desired_size * 0.5
	var default_corner: Vector2 = Vector2(corner_sign_x * half_size.x, corner_sign_y * half_size.y)
	var sprite_path: String = String(LevelConfig.get_boss_limb_sprite_path(part_name)).strip_edges()
	if sprite_path == "" or not ResourceLoader.exists(sprite_path):
		return default_corner
	var texture: Texture2D = load(sprite_path) as Texture2D
	if texture == null:
		return default_corner
	var image: Image = texture.get_image()
	if image == null or image.is_empty():
		return default_corner

	var image_size: Vector2i = image.get_size()
	if image_size.x <= 0 or image_size.y <= 0:
		return default_corner

	var bitmap := BitMap.new()
	bitmap.create_from_image_alpha(image, _get_boss_part_collision_alpha_threshold(part_name, false))
	var polys: Array = bitmap.opaque_to_polygons(Rect2i(Vector2i.ZERO, image_size), 2.0)
	if polys.is_empty():
		return default_corner

	var min_x: float = float(image_size.x)
	var min_y: float = float(image_size.y)
	var max_x: float = 0.0
	var max_y: float = 0.0
	var found: bool = false
	for poly_any in polys:
		if not (poly_any is PackedVector2Array):
			continue
		var poly: PackedVector2Array = poly_any
		for pt in poly:
			min_x = minf(min_x, pt.x)
			min_y = minf(min_y, pt.y)
			max_x = maxf(max_x, pt.x)
			max_y = maxf(max_y, pt.y)
			found = true
	if not found:
		return default_corner

	var corner_x: float = max_x if corner_sign_x > 0.0 else min_x
	var corner_y: float = max_y if corner_sign_y > 0.0 else min_y
	var tex_size: Vector2 = texture.get_size()
	if tex_size.x <= 0.001 or tex_size.y <= 0.001:
		return default_corner
	var centered_corner: Vector2 = Vector2(corner_x - tex_size.x * 0.5, corner_y - tex_size.y * 0.5)
	var scale: Vector2 = Vector2(desired_size.x / tex_size.x, desired_size.y / tex_size.y)
	return Vector2(centered_corner.x * scale.x, centered_corner.y * scale.y)


func on_building_hit(building: Node) -> void:
	if _main == null:
		return
	if not is_instance_valid(building) or building.has_meta("destroyed"):
		return

	if _main.ball and is_instance_valid(_main.ball):
		if _main.ball.has_method("apply_hit_slowdown"):
			_main.ball.apply_hit_slowdown(LevelConfig.BUILDING_SLOWDOWN_FACTOR)

		var impact_speed: float = _main.ball.linear_velocity.length()
		if impact_speed > LevelConfig.BUILDING_DESTRUCTION_THRESHOLD:
			destroy_building(building)


func destroy_building(building: Node) -> void:
	if _main == null or not is_instance_valid(building):
		return

	building.set_meta("destroyed", true)
	building.collision_layer = 0
	building.collision_mask = 0

	var imprint: Polygon2D = Polygon2D.new()
	imprint.global_position = building.global_position
	imprint.color = LevelConfig.BUILDING_IMPRINT_COLOR

	for poly_node in building.get_children():
		if poly_node is Polygon2D and poly_node.name.begins_with("base"):
			imprint.polygon = (poly_node as Polygon2D).polygon
			break

	_main.obstacles_root.add_child(imprint)
	building.queue_free()
	_main._destroyed_buildings_this_level += 1
	_main._destroyed_building_entries_this_level.append({
		"building_type": String(building.get_meta("building_type", "")),
		"tier": int(building.get_meta("building_tier", 1))
	})
	refresh_engagement_live_counter()
	_main._apply_screen_shake(2.5, 0.15)


func _migrate_legacy_friendly_boss_enemy_ownership() -> void:
	if _main == null:
		return
	if not (_main.get("_province_persistence") is Array):
		return
	var target_schema_version: int = 2
	if _main.has_method("get"):
		target_schema_version = int(_main.get("OWNERSHIP_PERSISTENCE_SCHEMA_VERSION"))
	var current_schema_version: int = 1
	if _main.has_method("get_province_persistence_schema_version"):
		current_schema_version = int(_main.call("get_province_persistence_schema_version"))
	if current_schema_version >= target_schema_version:
		return
	var migrated_count: int = 0
	var normalized_count: int = 0
	for idx in range(_main._province_persistence.size()):
		var province_state: Dictionary = _main._province_persistence[idx]
		if not bool(province_state.get("is_friendly_boss_province", false)):
			continue
		var changed: bool = false
		if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) == LevelConfig.PROVINCE_TYPE_ENEMY:
			province_state["type"] = LevelConfig.PROVINCE_TYPE_FRIENDLY
			migrated_count += 1
			changed = true
		var faction_id: int = int(province_state.get("faction_id", 0))
		if faction_id <= 0 and _main.boss_system != null and _main.boss_system.has_method("get_friendly_boss_faction_id"):
			province_state["faction_id"] = int(_main.boss_system.get_friendly_boss_faction_id())
			changed = true
		var normalized_state: Dictionary = province_state
		if _main.province_system != null and _main.province_system.has_method("normalize_owner_fields"):
			normalized_state = _main.province_system.call("normalize_owner_fields", province_state)
		if normalized_state != province_state:
			province_state = normalized_state
			changed = true
		if changed:
			normalized_count += 1
			_main._province_persistence[idx] = province_state
	_set_runtime_meta_value("ownership_migration_legacy_friendly_boss_enemy_count", migrated_count)
	_set_runtime_meta_value("ownership_migration_legacy_friendly_boss_normalized_count", normalized_count)
	if _main.has_method("set_province_persistence_schema_version"):
		_main.call("set_province_persistence_schema_version", target_schema_version)
	_boss_debug_log("Ownership migration v%d->v%d migrated=%d normalized=%d" % [current_schema_version, target_schema_version, migrated_count, normalized_count])


func activate_ball_follow() -> void:
	if _main == null:
		return
	if _main.ball and is_instance_valid(_main.ball):
		_main._camera_follow_active = true
		if _main.camera_controller != null:
			_main.camera_controller.call_deferred("update_ball_follow", 0.0)


var _water_sink_settle_pending: bool = false

func on_ball_sunk_in_water() -> void:
	if _main == null or _main.state != _main.GameState.BALL_IN_FLIGHT:
		return
	if _water_sink_settle_pending:
		return
	_water_sink_settle_pending = true
	var originating_ball: Node = _main.ball
	var originating_province: int = _main._active_engagement_province_id
	var originating_phase: String = _main._current_phase
	_main._last_ball_end_reason = "water"
	if originating_ball != null and is_instance_valid(originating_ball) and _main.province_system != null:
		_main.province_system.cache_ball_end_world_pos(originating_ball.global_position)
	# A previous shot's timer must never resolve a subsequent battle.
	await _main.get_tree().create_timer(2.0).timeout
	_water_sink_settle_pending = false
	if _main == null or not is_instance_valid(_main):
		return
	if _main.state != _main.GameState.BALL_IN_FLIGHT or _main.ball != originating_ball:
		return
	if _main._active_engagement_province_id != originating_province or _main._current_phase != originating_phase:
		return
	if _main._last_ball_end_reason == "water":
		finalize_ball_flight_now()


func finalize_ball_flight_now() -> void:
	if _main == null:
		return

	if _main.ball and is_instance_valid(_main.ball):
		if _main.province_system != null:
			_main.province_system.cache_ball_end_world_pos(_main.ball.global_position)

		var preserve_ball_visual: bool = false
		if _main.ball.has_method("is_sunk_in_water"):
			preserve_ball_visual = bool(_main.ball.call("is_sunk_in_water"))

		if preserve_ball_visual:
			_main.ball.linear_velocity = Vector2.ZERO
			_main.ball.angular_velocity = 0.0
			_main.ball.sleeping = true
			_main.ball.freeze = true
			_main.ball.collision_layer = 0
			_main.ball.collision_mask = 0
			_main.ball.visible = true
			_main.ball.z_index = max(_main.ball.z_index, 50)

	_main._camera_follow_active = false
	_restore_saved_grand_map_camera_if_available()
	if _main.camera_controller != null:
		_main.camera_controller.call_deferred("apply_camera_fit")

	if _main.has_method("_finalize_ball_flight"):
		_main.call("_finalize_ball_flight")
	elif _main.engagement_resolver != null:
		_main.engagement_resolver.end_level()


func advance_after_rest() -> void:
	if _main == null:
		return

	if _main._current_phase == LevelConfig.PHASE_GRAND_MAP:
		generate_grand_map()
	else:
		_main.level_index += 1
		_main.turn_number += 1
		generate_grand_map()


func _apply_persistence_visuals_or_defer_until_previews_finish() -> void:
	if _main == null or _main.province_system == null:
		return
	if _main.has_method("is_auto_engagement_preview_active") and bool(_main.call("is_auto_engagement_preview_active")):
		if _main.has_method("request_grand_map_refresh_after_previews"):
			_main.call("request_grand_map_refresh_after_previews")
		return
	_main.province_system.apply_persistence_to_province_visuals()


func refresh_live_boss_map_presentation() -> void:
	if _main == null:
		return
	if _main.has_method("is_auto_engagement_preview_active") and bool(_main.call("is_auto_engagement_preview_active")):
		if _main.has_method("request_grand_map_refresh_after_previews"):
			_main.call("request_grand_map_refresh_after_previews")
		return
	sync_active_boss_home_province_stats()
	_clear_existing_boss_visual_root()
	_refresh_pending_friendly_boss_invasion_overlays()
	if _main.boss_system == null:
		return
	if not _main.boss_system.has_method("is_boss_active"):
		return
	if not bool(_main.boss_system.is_boss_active()):
		return
	if not is_instance_valid(_main.provinces_root):
		return

	var active_boss_states: Array[Dictionary] = _get_active_boss_states()
	if active_boss_states.is_empty():
		return

	var master_root := Node2D.new()
	master_root.name = BOSS_VISUAL_ROOT_NAME
	master_root.z_as_relative = false
	master_root.z_index = LevelConfig.VISUAL_LAYER_GRAND_MAP_PROVINCE_TROOPS + 40
	_main.provinces_root.add_child(master_root)

	for boss_state in active_boss_states:
		var boss_id: int = int(boss_state.get("boss_id", -1))
		var province_id: int = int(boss_state.get("current_province_id", boss_state.get("home_province_id", -1)))
		if province_id < 0:
			continue
		var use_enemy_sprite: bool = false
		var is_friendly_boss: bool = bool(boss_state.get("is_friendly_boss", false))
		if _main.province_system != null:
			var province_idx: int = _main.province_system.find_persistence_index_by_id(province_id)
			if province_idx >= 0:
				var province_state: Dictionary = _main._province_persistence[province_idx]
				use_enemy_sprite = _is_friendly_boss_invasion_active_for_boss(province_state, boss_id, province_id)
		# When a friendly boss is invading an enemy boss home, render the friendly boss
		# with the enemy-sprite variant at the destination. The pending overlay is an
		# additional indicator and should not be the only visual representation.
		_build_live_boss_visual_root(master_root, boss_id, province_id, use_enemy_sprite)


func _refresh_pending_friendly_boss_invasion_overlays() -> void:
	if _main == null or not is_instance_valid(_main.provinces_root):
		return
	var existing_root: Node = _main.provinces_root.get_node_or_null(FRIENDLY_BOSS_PENDING_OVERLAY_ROOT_NAME)
	if is_instance_valid(existing_root):
		# Remove from the scene tree now, not at the end of the frame: no
		# duplicate hit areas can remain live during a presentation refresh.
		_main.provinces_root.remove_child(existing_root)
		existing_root.queue_free()
	var overlay_root := Node2D.new()
	overlay_root.name = FRIENDLY_BOSS_PENDING_OVERLAY_ROOT_NAME
	overlay_root.z_as_relative = false
	overlay_root.z_index = LevelConfig.VISUAL_LAYER_GRAND_MAP_PROVINCE_TROOPS + 50
	_main.provinces_root.add_child(overlay_root)

	var friendly_texture: Texture2D = load(String(LevelConfig.get_boss_friendly_invading_image_path())) as Texture2D
	if friendly_texture == null:
		return

	var active_friendly_boss_by_id: Dictionary = _get_active_friendly_boss_current_province_by_id()

	for province_state_any in _main._province_persistence:
		if not (province_state_any is Dictionary):
			continue
		var province_state: Dictionary = province_state_any
		var province_id: int = int(province_state.get("id", -1))
		if not _is_friendly_boss_invasion_active_for_boss(province_state, int(province_state.get("friendly_boss_invader_id", -1)), province_id, active_friendly_boss_by_id):
			continue
		if province_id < 0:
			continue
		var province_node: Node2D = _find_live_province_node_by_id(province_id)
		if province_node == null:
			continue
		var poly: PackedVector2Array = province_node.get_meta("province_polygon", PackedVector2Array())
		if poly.is_empty():
			continue
		var bounds: Rect2 = Rect2(poly[0], Vector2.ZERO)
		for pt in poly:
			bounds = bounds.expand(pt)
		if bounds.size.x <= 0.0 or bounds.size.y <= 0.0:
			continue
		var center: Vector2 = bounds.get_center()
		var marker_size: Vector2 = bounds.size * 0.21

		var friendly_boss_id: int = int(province_state.get("friendly_boss_invader_id", -1))
		var sprite_position: Vector2 = center + Vector2(0.0, -bounds.size.y * 0.32)
		_add_pending_friendly_boss_sprite_hit_body(overlay_root, friendly_texture, friendly_boss_id, sprite_position, marker_size)


# The pending friendly-boss marker is a real hittable body, not just a drawn
# sprite. Its collision and hit sensor copy the visible texture's alpha outline.
# Both are at the marker's elevated position, away from the enemy boss's legs.
func _add_pending_friendly_boss_sprite_hit_body(overlay_root: Node2D, texture: Texture2D, boss_id: int, sprite_position: Vector2, displayed_size: Vector2) -> void:
	if overlay_root == null or texture == null or boss_id < 0:
		return
	var tex_size: Vector2 = texture.get_size()
	if tex_size.x <= 0.0 or tex_size.y <= 0.0:
		return

	var body := StaticBody2D.new()
	body.name = "FriendlyBossInvaderHitBody_%d" % boss_id
	body.position = sprite_position
	body.collision_layer = LevelConfig.MASK_WALLS
	body.collision_mask = LevelConfig.MASK_BALL | LevelConfig.MASK_PINS
	body.set_meta("is_boss_part", true)
	body.set_meta("boss_part_name", "head")
	body.set_meta("boss_id", boss_id)
	body.set_meta("is_friendly_boss_invader_sprite_body", true)
	body.add_to_group(BOSS_PART_GROUP)
	var material := PhysicsMaterial.new()
	material.friction = 0.08
	material.bounce = maxf(0.42, float(LevelConfig.BUILDING_BOUNCE))
	body.physics_material_override = material
	overlay_root.add_child(body)

	var friendly_sprite := Sprite2D.new()
	friendly_sprite.texture = texture
	friendly_sprite.centered = true
	friendly_sprite.scale = Vector2(displayed_size.x / tex_size.x, displayed_size.y / tex_size.y)
	body.add_child(friendly_sprite)

	var outline_added: bool = false
	if _main.generator != null and _main.generator.has_method("add_boss_sprite_outline_collision_shapes"):
		outline_added = bool(_main.generator.add_boss_sprite_outline_collision_shapes(body, texture, displayed_size))
	if outline_added:
		_attach_boss_hit_sensor_to_part(body, "head", boss_id)
	else:
		# Do not introduce an invisible rectangular target if outline generation
		# fails: the sprite remains visible, but has no physical hitbox.
		body.collision_layer = 0
		body.collision_mask = 0
		_boss_debug_log("Missing alpha-outline collision for pending friendly boss_id=%d." % boss_id)


func _is_friendly_boss_invasion_active_for_boss(province_state: Dictionary, boss_id: int, province_id: int = -1, active_friendly_boss_by_id: Dictionary = {}) -> bool:
	if not bool(province_state.get("friendly_boss_invasion_pending", false)):
		return false
	if maxi(0, int(province_state.get("friendly_boss_invading_troops", 0))) <= 0:
		return false
	if boss_id < 0:
		return false
	var target_province_id: int = province_id if province_id >= 0 else int(province_state.get("id", -1))
	if target_province_id < 0:
		return false
	var active_map: Dictionary = active_friendly_boss_by_id if not active_friendly_boss_by_id.is_empty() else _get_active_friendly_boss_current_province_by_id()
	if not active_map.has(boss_id):
		return false
	# Guard against stale invasion overlays that can linger on a previously-resolved
	# province after the friendly boss has already advanced to a new province.
	return int(active_map.get(boss_id, -1)) == target_province_id


func _get_display_invading_troops_for_province(province_state: Dictionary) -> int:
	var standard_invaders: int = maxi(0, int(province_state.get("invading_troops", 0)))
	if standard_invaders > 0:
		return standard_invaders
	if bool(province_state.get("friendly_boss_invasion_pending", false)):
		return maxi(0, int(province_state.get("friendly_boss_invading_troops", 0)))
	return 0


func _get_active_friendly_boss_current_province_by_id() -> Dictionary:
	var out: Dictionary = {}
	if _main == null or _main.boss_system == null:
		return out
	if not _main.boss_system.has_method("get_active_boss_states"):
		return out
	var states_any: Variant = _main.boss_system.get_active_boss_states()
	if not (states_any is Array):
		return out
	for state_any in states_any:
		if not (state_any is Dictionary):
			continue
		var state: Dictionary = state_any
		if not bool(state.get("is_friendly_boss", false)):
			continue
		var boss_id: int = int(state.get("boss_id", -1))
		if boss_id < 0:
			continue
		var province_id: int = int(state.get("current_province_id", state.get("home_province_id", -1)))
		if province_id < 0:
			continue
		out[boss_id] = province_id
	return out


func sync_active_boss_home_province_stats() -> void:
	if _main == null or _main.boss_system == null or _main.province_system == null:
		return
	if not _main.boss_system.has_method("get_active_boss_states"):
		return
	var changed: bool = false
	for boss_state_any in _main.boss_system.get_active_boss_states():
		if not (boss_state_any is Dictionary):
			continue
		var boss_state: Dictionary = boss_state_any
		var boss_id: int = int(boss_state.get("boss_id", -1))
		var is_friendly: bool = bool(boss_state.get("is_friendly_boss", false))
		var home_id: int = int(boss_state.get("home_province_id", -1))
		var current_id: int = int(boss_state.get("current_province_id", home_id))
		var province_id: int = current_id if is_friendly else home_id
		var idx: int = _main.province_system.find_persistence_index_by_id(province_id)
		if idx < 0:
			continue
		var province_state: Dictionary = _main._province_persistence[idx]
		var core: int = maxi(0, int(_main.boss_system.get_boss_home_troop_count(boss_id)))
		if is_friendly:
			# An attack on an enemy boss home is an invading force, NOT a resident
			# garrison. Never replace the defending boss's owner or troop pool.
			if bool(province_state.get("friendly_boss_invasion_pending", false)) and int(province_state.get("friendly_boss_invader_id", -1)) == boss_id:
				continue
			# Visiting player/allied ground must not modify its owner, buildings,
			# happiness, construction, or boss-home identity.
			if String(province_state.get("type", "")) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
				continue
			var base: int = maxi(0, int(province_state.get("friendly_boss_base_troops", 0)))
			if int(province_state.get("friendly_boss_resident_id", -1)) != boss_id:
				base = maxi(0, int(province_state.get("remaining_troops", 0)))
				province_state["friendly_boss_resident_id"] = boss_id
				changed = true
			province_state["friendly_boss_base_troops"] = base
			var friendly_total: int = base + core
			if int(province_state.get("remaining_troops", 0)) != friendly_total:
				var before: int = int(province_state.get("remaining_troops", 0))
				province_state["remaining_troops"] = friendly_total
				ProvinceHistoryScript.record_troop_change(province_state, int(_main.get("turn_number")), before, friendly_total, "Friendly boss core synchronization")
				changed = true
			continue
		# Enemy boss troops live solely in BossSystem. Do not overwrite the
		# home's independent ordinary garrison, buildings, or construction.
		var enemy_faction: int = int(boss_state.get("boss_faction_id", 0))
		if String(province_state.get("type", "")) != LevelConfig.PROVINCE_TYPE_ENEMY or int(province_state.get("faction_id", -1)) != enemy_faction:
			province_state["type"] = LevelConfig.PROVINCE_TYPE_ENEMY
			province_state["faction_id"] = enemy_faction
			changed = true
		if not bool(province_state.get("is_boss_home", false)):
			province_state["is_boss_home"] = true
			changed = true
	if changed and _main.province_system.has_method("apply_persistence_to_province_visuals"):
		_apply_persistence_visuals_or_defer_until_previews_finish()


func sync_boss_home_province_stats_for_boss(_boss_id: int) -> void:
	# Shared synchronization prevents the single-boss and full-refresh paths
	# from applying different ownership or garrison rules.
	sync_active_boss_home_province_stats()


func replay_grand_map_boss_part_hit_visual_only(part_name: String, boss_id: int, hit_result: Dictionary = {}) -> void:
	if _main == null or _main.boss_system == null:
		return
	if part_name.strip_edges() == "":
		return
	_trigger_boss_part_hit_flash(part_name, boss_id)
	var destroyed_for_this_hit: bool = bool(hit_result.get("part_destroyed", _main.boss_system.is_part_destroyed(part_name, boss_id)))
	_set_boss_part_destroyed_visual(part_name, destroyed_for_this_hit, boss_id)



func _get_boss_show_up_turn_for_current_run() -> int:
	if _main != null and _main.boss_system != null and _main.boss_system.has_method("get_boss_show_up_turn"):
		return maxi(1, int(_main.boss_system.get_boss_show_up_turn()))
	var campaign_level: int = 1
	var tutorial_active: bool = false
	if _main != null and _main.has_method("get_campaign_current_level_progress"):
		campaign_level = maxi(1, int(_main.call("get_campaign_current_level_progress")))
	if _main != null and _main.has_method("is_opening_gameplay_tutorial_active"):
		tutorial_active = bool(_main.call("is_opening_gameplay_tutorial_active"))
	return maxi(1, int(LevelConfig.get_boss_show_up_turn_for_level(campaign_level, tutorial_active)))


func _get_boss_spawn_roll_threshold_for_current_run() -> int:
	if _main != null and _main.boss_system != null and _main.boss_system.has_method("get_boss_spawn_roll_threshold"):
		return maxi(0, int(_main.boss_system.get_boss_spawn_roll_threshold()))
	return maxi(0, int(LevelConfig.get_boss_spawn_roll_threshold()))


func _should_spawn_boss_for_current_turn() -> bool:
	if _main == null or _main.boss_system == null:
		return false
	if String(_main._current_phase) != String(LevelConfig.PHASE_GRAND_MAP):
		return false
	if int(_main.turn_number) < _get_boss_show_up_turn_for_current_run():
		return false
	if _main.boss_system.has_method("has_spawned_once") and bool(_main.boss_system.has_spawned_once()):
		return false
	if _main.boss_system.has_method("is_boss_active") and bool(_main.boss_system.is_boss_active()):
		return false
	if _main.boss_system.has_method("is_boss_dead") and bool(_main.boss_system.is_boss_dead()):
		return false
	if _main.boss_system.has_method("get_completed_grand_map_rolls"):
		var completed_rolls: int = int(_main.boss_system.get_completed_grand_map_rolls())
		if completed_rolls < _get_boss_spawn_roll_threshold_for_current_run():
			return false
	return true


func _maybe_spawn_boss_for_current_turn() -> String:
	if _main != null and _main.has_method("initialize_freeplay_region") and _main.get("freeplay_enabled") == true:
		return "" # Freeplay arrivals run at the strategic turn boundary.
	if not _should_spawn_boss_for_current_turn():
		return ""
	if _main == null or _main.boss_system == null:
		return ""

	var required_rolls: int = _get_boss_spawn_roll_threshold_for_current_run()
	if _main.boss_system.has_method("get_completed_grand_map_rolls") and _main.boss_system.has_method("set_completed_grand_map_rolls"):
		var current_rolls: int = int(_main.boss_system.get_completed_grand_map_rolls())
		if current_rolls < required_rolls:
			_main.boss_system.set_completed_grand_map_rolls(required_rolls)

	var spawn_result: Dictionary = _spawn_live_boss_on_current_map()
	if not bool(spawn_result.get("spawned", false)):
		return ""

	_maybe_unlock_boss_seen_note(true)
	_sanitize_locked_launch_province_for_active_boss()
	return _build_boss_spawn_status_text(spawn_result)


func try_finalize_live_boss_grand_map_settlement(end_world_pos: Vector2, has_live_ball: bool) -> bool:
	if _main == null or _main.boss_system == null:
		return false

	var boss_active: bool = bool(_main.boss_system.has_method("is_boss_active") and _main.boss_system.is_boss_active())
	var pending_hits: Array[Dictionary] = _parse_pending_boss_part_hit_tokens(String(_main._pending_boss_part_hit))
	var province_data: Dictionary = {}
	if _main.province_system != null:
		province_data = _main.province_system.get_province_data(end_world_pos)
	var landed_province_id: int = int(province_data.get("id", -1))
	var landed_on_boss_home: bool = boss_active and _is_any_active_boss_home_province_id(landed_province_id)

	if boss_active and (not pending_hits.is_empty() or landed_on_boss_home):
		var damage_status_text: String = ""
		if not pending_hits.is_empty():
			var status_lines: Array[String] = []
			for pending_hit_info in pending_hits:
				var pending_part_hit: String = String(pending_hit_info.get("part_name", "")).strip_edges()
				if pending_part_hit == "":
					continue
				var pending_boss_id: int = int(pending_hit_info.get("boss_id", -1))
				if pending_boss_id < 0 and landed_on_boss_home and _main.boss_system.has_method("get_boss_id_for_home_province_id"):
					pending_boss_id = int(_main.boss_system.get_boss_id_for_home_province_id(landed_province_id))
				var hit_result: Dictionary = _main.boss_system.register_part_hit(pending_part_hit, pending_boss_id)
				if not bool(hit_result.get("part_destroyed", false)):
					_trigger_boss_part_hit_flash(String(hit_result.get("part", pending_part_hit)), int(hit_result.get("boss_id", pending_boss_id)))
				status_lines.append(String(_main.boss_system.make_hit_status_text(hit_result)))
				if bool(hit_result.get("boss_killed", false)):
					_on_boss_killed_from_grand_map(int(hit_result.get("boss_id", pending_boss_id)))
			damage_status_text = "\n".join(status_lines)
		elif landed_on_boss_home:
			damage_status_text = "The ball landed in a boss province."

		_main._pending_boss_part_hit = ""
		if damage_status_text.strip_edges() != "":
			var existing_status_text: String = String(_main.get("_pending_boss_damage_status_text")).strip_edges()
			if existing_status_text != "":
				_main.set("_pending_boss_damage_status_text", "%s\n%s" % [existing_status_text, damage_status_text.strip_edges()])
			else:
				_main.set("_pending_boss_damage_status_text", damage_status_text.strip_edges())

		refresh_live_boss_map_presentation()
		return false

	if boss_active:
		return false

	if _main.boss_system.has_method("increment_completed_grand_map_rolls"):
		_main.boss_system.increment_completed_grand_map_rolls()
	return false


func _build_boss_spawn_status_text(spawn_result: Dictionary) -> String:
	var raw_entries: Variant = spawn_result.get("spawn_entries", [])
	var spawn_entries: Array[Dictionary] = []
	if raw_entries is Array:
		for entry in raw_entries:
			if entry is Dictionary:
				spawn_entries.append((entry as Dictionary).duplicate(true))

	if spawn_entries.is_empty():
		var home_id: int = int(spawn_result.get("home_province_id", -1))
		if home_id < 0:
			return "A boss appeared."
		var fallback_text: String = "A boss appeared in %s." % _format_province_label(home_id)
		var raw_seized: Variant = spawn_result.get("conquered_province_ids", [])
		if raw_seized is Array and not (raw_seized as Array).is_empty():
			var seized_labels: Array[String] = []
			for entry in raw_seized:
				seized_labels.append(_format_province_label(int(entry)))
			fallback_text = "A boss appeared in %s and seized %s." % [_format_province_label(home_id), ", ".join(seized_labels)]
		return fallback_text

	if spawn_entries.size() == 1:
		var only_entry: Dictionary = spawn_entries[0]
		var only_home_id: int = int(only_entry.get("home_province_id", -1))
		var only_faction_name: String = String(only_entry.get("boss_display_name", only_entry.get("boss_faction_name", "A boss"))).strip_edges()
		if only_faction_name.is_empty():
			only_faction_name = "A boss"
		var only_expected_home_count: int = maxi(0, int(only_entry.get("expected_home_count", 1)))
		var only_expected_non_home_count: int = maxi(0, int(only_entry.get("expected_non_home_count", 0)))
		var only_seized_labels: Array[String] = []
		var raw_only_seized: Variant = only_entry.get("conquered_province_ids", [])
		if raw_only_seized is Array:
			for entry in raw_only_seized:
				only_seized_labels.append(_format_province_label(int(entry)))
		var line: String = "%s spawn plan — expected home provinces: %d; expected non-home provinces: %d." % [only_faction_name, only_expected_home_count, only_expected_non_home_count]
		line += "\n%s home assignment: %s." % [only_faction_name, _format_province_label(only_home_id)]
		if not only_seized_labels.is_empty():
			line += "\n%s non-home assignments (%d/%d): %s." % [only_faction_name, only_seized_labels.size(), only_expected_non_home_count, ", ".join(only_seized_labels)]
		else:
			line += "\n%s non-home assignments (0/%d): none." % [only_faction_name, only_expected_non_home_count]
		var only_candidate_count: int = maxi(0, int(only_entry.get("spawn_candidate_count", -1)))
		var only_blocked_count: int = maxi(0, int(only_entry.get("blocked_id_count", -1)))
		if only_candidate_count >= 0 and only_blocked_count >= 0:
			line += "\nSpawn debug: candidates=%d, blocked=%d." % [only_candidate_count, only_blocked_count]
		return line

	var lines: Array[String] = ["%d bosses appeared." % spawn_entries.size()]
	var plan_boss_count: int = maxi(0, int(spawn_result.get("target_boss_count", spawn_entries.size())))
	var plan_non_home_count: int = maxi(0, int(spawn_result.get("expected_non_home_per_boss", -1)))
	var plan_candidate_count: int = maxi(0, int(spawn_result.get("candidate_count", -1)))
	var plan_water_safe_candidate_count: int = maxi(0, int(spawn_result.get("water_safe_candidate_count", -1)))
	var plan_seed: int = int(spawn_result.get("spawn_seed", 0))
	if plan_non_home_count >= 0:
		lines.append("Boss spawn plan: target bosses=%d; expected per boss = 1 home + %d non-home provinces." % [plan_boss_count, plan_non_home_count])
	if plan_candidate_count >= 0:
		lines.append("Spawn debug: candidate provinces=%d." % plan_candidate_count)
	if plan_water_safe_candidate_count >= 0:
		lines.append("Spawn debug: water-safe candidate provinces=%d." % plan_water_safe_candidate_count)
	if plan_seed != 0:
		lines.append("Spawn debug: deterministic seed=%d." % plan_seed)
	for index in range(spawn_entries.size()):
		var spawn_entry: Dictionary = spawn_entries[index]
		var faction_name: String = String(spawn_entry.get("boss_display_name", spawn_entry.get("boss_faction_name", "Boss %d" % [index + 1]))).strip_edges()
		if faction_name.is_empty():
			faction_name = "Boss %d" % [index + 1]
		var home_label: String = _format_province_label(int(spawn_entry.get("home_province_id", -1)))
		var expected_home_count: int = maxi(0, int(spawn_entry.get("expected_home_count", 1)))
		var expected_non_home_count: int = maxi(0, int(spawn_entry.get("expected_non_home_count", plan_non_home_count)))
		var seized_labels: Array[String] = []
		var raw_seized_entry: Variant = spawn_entry.get("conquered_province_ids", [])
		if raw_seized_entry is Array:
			for province_id in raw_seized_entry:
				seized_labels.append(_format_province_label(int(province_id)))
		var detail_line: String = "%s plan — home:%d non-home:%d." % [faction_name, expected_home_count, expected_non_home_count]
		detail_line += " Home assignment: %s." % home_label
		if not seized_labels.is_empty():
			detail_line += " Non-home assignments (%d/%d): %s." % [seized_labels.size(), expected_non_home_count, ", ".join(seized_labels)]
		else:
			detail_line += " Non-home assignments (0/%d): none." % expected_non_home_count
		lines.append(detail_line)
	return "\n".join(lines)


func _build_boss_faction_name_for_faction_id(faction_id: int) -> String:
	var safe_faction_id: int = maxi(1, int(faction_id))
	if _main != null and _main.province_system != null and _main.province_system.has_method("get_faction_display_name"):
		var faction_name: String = String(_main.province_system.call("get_faction_display_name", safe_faction_id)).strip_edges()
		if not faction_name.is_empty():
			return faction_name
	var map_seed: int = 1
	if _main != null:
		map_seed = maxi(1, int(_main.get("map_seed")))
	var generated: String = String(LevelConfig.generate_province_name(map_seed, 1000000 + safe_faction_id)).strip_edges()
	if not generated.is_empty():
		return generated
	return "Faction %d" % safe_faction_id


func _refresh_pending_friendly_boss_conquered_provinces(spawn_entry: Dictionary) -> Dictionary:
	var updated_entry: Dictionary = spawn_entry.duplicate(true)
	updated_entry["spawn_mode_log_line"] = "Not found"
	if _main == null or _main.boss_system == null:
		return updated_entry

	var home_id: int = int(updated_entry.get("home_province_id", -1))
	var eligible_lookup: Dictionary = {}
	var used_fallback_mode: bool = false
	if is_instance_valid(_main.provinces_root):
		for province_node_any in _main.provinces_root.get_children():
			var province_node: Node = province_node_any
			if not is_instance_valid(province_node):
				continue
			if not province_node.has_meta("province_data"):
				continue
			var province_state: Dictionary = province_node.get_meta("province_data", {})
			var province_id: int = int(province_state.get("id", -1))
			if province_id < 0 or province_id == home_id:
				continue
			if bool(province_state.get("is_boss_home", false)):
				continue
			var province_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
			if province_type != LevelConfig.PROVINCE_TYPE_FRIENDLY and province_type != LevelConfig.PROVINCE_TYPE_ENEMY:
				continue
			if _main.boss_system.is_boss_faction_province_state(province_state):
				continue
			eligible_lookup[province_id] = true
	if eligible_lookup.is_empty():
		used_fallback_mode = true
		for province_state_any in _main._province_persistence:
			var province_state: Dictionary = province_state_any
			var province_id: int = int(province_state.get("id", -1))
			if province_id < 0 or province_id == home_id:
				continue
			if bool(province_state.get("is_boss_home", false)):
				continue
			var province_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
			if province_type != LevelConfig.PROVINCE_TYPE_FRIENDLY and province_type != LevelConfig.PROVINCE_TYPE_ENEMY:
				continue
			if _main.boss_system.is_boss_faction_province_state(province_state):
				continue
			eligible_lookup[province_id] = true

	var spawn_mode_log_line: String = "Not found"
	if home_id >= 0:
		if used_fallback_mode:
			spawn_mode_log_line = "Fallback Friendly Boss Spawn: Anchor Province %d" % home_id
		else:
			spawn_mode_log_line = "Normal Friendly Boss Spawn: Anchor Province %d" % home_id
	updated_entry["spawn_mode_log_line"] = spawn_mode_log_line
	_log_friendly_boss_spawn_mode(spawn_mode_log_line)

	var eligible_candidates: Array[Dictionary] = []
	for province_id_any in eligible_lookup.keys():
		eligible_candidates.append({"id": int(province_id_any), "is_target": false})
	# Deferred Ally arrivals must use the same contiguous graph expansion as
	# immediate boss spawns; do not randomly scatter satellite provinces.
	var excluded_ids: Array[int] = [home_id]
	var protected_shot_origin_id: int = _get_protected_boss_spawn_origin_province_id()
	if protected_shot_origin_id >= 0 and not excluded_ids.has(protected_shot_origin_id):
		excluded_ids.append(protected_shot_origin_id)
	var next_origin_id: int = int(_main.get("_locked_province_id_after_win"))
	if next_origin_id >= 0 and not excluded_ids.has(next_origin_id):
		excluded_ids.append(next_origin_id)
	if _main.has_method("get_player_capital_province_id"):
		var capital_id: int = int(_main.call("get_player_capital_province_id"))
		if capital_id >= 0 and not excluded_ids.has(capital_id):
			excluded_ids.append(capital_id)
	var selection_rng := RandomNumberGenerator.new()
	selection_rng.seed = int(_main.map_seed) * 130363 + int(_main.turn_number) * 1741 + int(home_id + 1) * 6151
	var refreshed_conquered_ids: Array[int] = _select_contiguous_initial_boss_conquered_ids(home_id, eligible_candidates, excluded_ids, selection_rng, 2)

	updated_entry["conquered_province_ids"] = refreshed_conquered_ids
	return updated_entry


func _log_friendly_boss_spawn_mode(line: String) -> void:
	var trimmed: String = String(line).strip_edges()
	if trimmed == "":
		return
	if _main != null and _main.enemy_turn_system != null and _main.enemy_turn_system.has_method("_append_automated_engagement_log_with_priority"):
		_main.enemy_turn_system.call("_append_automated_engagement_log_with_priority", trimmed, 98)
	else:
		_boss_debug_log(trimmed)


func maybe_activate_pending_friendly_boss_spawn() -> String:
	if _main == null or _main.boss_system == null:
		return ""
	if not _main.has_meta(PENDING_FRIENDLY_BOSS_SPAWN_META):
		return ""
	var pending_any: Variant = _main.get_meta(PENDING_FRIENDLY_BOSS_SPAWN_META, {})
	if not (pending_any is Dictionary):
		_main.remove_meta(PENDING_FRIENDLY_BOSS_SPAWN_META)
		return ""
	var pending: Dictionary = pending_any
	var activate_turn: int = int(pending.get("activate_turn", -1))
	if activate_turn < 0 or int(_main.turn_number) < activate_turn:
		return ""
	var spawn_entry: Dictionary = (pending.get("spawn_entry", {}) as Dictionary).duplicate(true)
	if spawn_entry.is_empty():
		_main.remove_meta(PENDING_FRIENDLY_BOSS_SPAWN_META)
		return ""
	# Delay rather than overwrite the protected launch province if a previously
	# queued Ally home becomes the player\u0027s shooting origin meanwhile.
	var protected_origin: int = _get_protected_boss_spawn_origin_province_id()
	var current_origin: int = int(_main.get("_locked_province_id_after_win"))
	var queued_home: int = int(spawn_entry.get("home_province_id", -1))
	if queued_home >= 0 and (queued_home == protected_origin or queued_home == current_origin):
		pending["activate_turn"] = int(_main.turn_number) + 1
		_main.set_meta(PENDING_FRIENDLY_BOSS_SPAWN_META, pending)
		return "Ally boss arrival deferred: the home province is the protected shooting origin."
	spawn_entry = _refresh_pending_friendly_boss_conquered_provinces(spawn_entry)
	var spawn_entries: Array[Dictionary] = [spawn_entry]
	_apply_live_boss_spawn_entries_to_persistence(spawn_entries, false)
	if _main.boss_system.has_method("append_bosses"):
		_main.boss_system.append_bosses(spawn_entries)
	elif _main.boss_system.has_method("activate_multiple_bosses"):
		_main.boss_system.activate_multiple_bosses(spawn_entries)
	# Replace the temporary zero home garrison with the boss's actual HP-linked troops.
	sync_active_boss_home_province_stats()
	if _main.province_system != null:
		_apply_persistence_visuals_or_defer_until_previews_finish()
	refresh_live_boss_map_presentation()
	_main.remove_meta(PENDING_FRIENDLY_BOSS_SPAWN_META)
	var home_label: String = _format_province_label(int(spawn_entry.get("home_province_id", -1)))
	var faction_name: String = String(spawn_entry.get("boss_faction_name", "")).strip_edges()
	if faction_name.is_empty():
		faction_name = "Friendly Boss"
	var spawn_mode_log_line: String = String(spawn_entry.get("spawn_mode_log_line", "")).strip_edges()
	if spawn_mode_log_line == "":
		return "%s arrived at %s." % [faction_name, home_label]
	return "%s\n%s arrived at %s." % [spawn_mode_log_line, faction_name, home_label]


func _get_protected_boss_spawn_origin_province_id() -> int:
	if _main == null:
		return -1
	# A shot may change the next highlighted province before boss arrivals run.
	# Prefer the actual launch province for the current/just-advanced turn.
	if _main.has_meta("last_grand_map_shot_origin_province_id") and _main.has_meta("last_grand_map_shot_origin_turn"):
		var age: int = int(_main.get("turn_number")) - int(_main.get_meta("last_grand_map_shot_origin_turn"))
		var recent_origin_id: int = int(_main.get_meta("last_grand_map_shot_origin_province_id"))
		if age >= 0 and age <= 2 and recent_origin_id >= 0:
			return recent_origin_id
	var locked_id: int = int(_main.get("_locked_province_id_after_win"))
	if locked_id >= 0:
		return locked_id
	if _main.province_system != null and _main.province_system.has_method("get_player_turn_start_province_id"):
		return int(_main.province_system.get_player_turn_start_province_id())
	return -1


func _choose_lock_province_after_boss_event(preferred_province_id: int) -> int:
	var candidate_id: int = preferred_province_id
	if candidate_id < 0:
		candidate_id = _main._locked_province_id_after_win
	if _main == null or _main.boss_system == null:
		return candidate_id
	if not bool(_main.boss_system.has_method("is_boss_active") and _main.boss_system.is_boss_active()):
		return candidate_id
	if candidate_id >= 0 and not _is_any_active_boss_home_province_id(candidate_id):
		return candidate_id
	var home_ids: Array[int] = _get_active_boss_home_province_ids()
	if home_ids.is_empty():
		return candidate_id
	return _find_nearest_non_boss_province_id(home_ids[0])


func _sanitize_locked_launch_province_for_active_boss() -> void:
	if _main == null or _main.boss_system == null:
		return
	if _main._locked_province_id_after_win < 0:
		return
	if not bool(_main.boss_system.has_method("is_boss_active") and _main.boss_system.is_boss_active()):
		return
	if not _is_any_active_boss_home_province_id(_main._locked_province_id_after_win):
		return
	var redirected_id: int = _find_nearest_player_province_id(_main._locked_province_id_after_win)
	if redirected_id >= 0:
		_main._locked_province_id_after_win = redirected_id


func _find_nearest_player_province_id(reference_province_id: int) -> int:
	if _main == null or _main.province_system == null:
		return -1
	var reference_center: Vector2 = _get_live_province_center_by_id(reference_province_id)
	var best_id: int = -1
	var best_distance: float = INF
	for province_state_any in _main._province_persistence:
		var state: Dictionary = province_state_any
		if String(state.get("type", "")) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
			continue
		var candidate_id: int = int(state.get("id", -1))
		if candidate_id < 0 or _is_any_active_boss_home_province_id(candidate_id):
			continue
		var dist: float = reference_center.distance_squared_to(_get_live_province_center_by_id(candidate_id))
		if dist < best_distance:
			best_distance = dist
			best_id = candidate_id
	return best_id


func _find_nearest_non_boss_province_id(reference_province_id: int) -> int:
	if _main == null or not is_instance_valid(_main.provinces_root):
		return -1
	var reference_center: Vector2 = _get_live_province_center_by_id(reference_province_id)
	var best_id: int = -1
	var best_dist_sq: float = INF
	for province_node_any in _main.provinces_root.get_children():
		var province_node: Node = province_node_any
		if not is_instance_valid(province_node):
			continue
		if String(province_node.name) == BOSS_VISUAL_ROOT_NAME:
			continue
		if not province_node.has_meta("province_data"):
			continue
		var meta_data: Dictionary = province_node.get_meta("province_data")
		var province_id: int = int(meta_data.get("id", -1))
		if province_id < 0 or province_id == reference_province_id:
			continue
		if _is_any_active_boss_home_province_id(province_id):
			continue
		var candidate_center: Vector2 = _get_live_province_center_by_id(province_id)
		var dist_sq: float = reference_center.distance_squared_to(candidate_center)
		if dist_sq < best_dist_sq:
			best_dist_sq = dist_sq
			best_id = province_id
	return best_id


func _get_live_province_center_by_id(province_id: int) -> Vector2:
	var province_node: Node2D = _find_live_province_node_by_id(province_id)
	if province_node == null:
		return Vector2.ZERO
	if province_node.has_meta("province_polygon"):
		var polygon: PackedVector2Array = province_node.get_meta("province_polygon")
		if not polygon.is_empty():
			return _estimate_polygon_center(polygon)
	return province_node.global_position


func _advance_after_boss_grand_map_event(status_text: String, lock_province_id: int = -1) -> void:
	_main.state = _main.GameState.GRAND_MAP
	_main._current_phase = LevelConfig.PHASE_GRAND_MAP
	_main._active_engagement_province_id = -1
	if _main.enemy_turn_system != null:
		_main.enemy_turn_system.advance_grand_map_turn_after_rest(status_text, lock_province_id)
	else:
		_main.level_index += 1
		_main.turn_number += 1
		if lock_province_id != -1:
			_main._locked_province_id_after_win = lock_province_id
		generate_grand_map()
		if _main.ui_bridge != null:
			_main.ui_bridge.ui_set_status(status_text)
			_main.ui_bridge.sync_ui_button_states()


func _get_turn_one_friendly_origin_province_id() -> int:
	if _main == null:
		return -1
	if _main.has_meta(TURN_ONE_FRIENDLY_ORIGIN_PROVINCE_META):
		return int(_main.get_meta(TURN_ONE_FRIENDLY_ORIGIN_PROVINCE_META))
	# Only derive and cache this once on turn 1 so later turns never rebind to a new origin.
	if int(_main.turn_number) != 1:
		return -1
	for province_state_any in _main._province_persistence:
		var province_state: Dictionary = province_state_any
		if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			var province_id: int = int(province_state.get("id", -1))
			if province_id >= 0:
				_main.set_meta(TURN_ONE_FRIENDLY_ORIGIN_PROVINCE_META, province_id)
				return province_id
	return -1

func _spawn_live_boss_on_current_map(region_province_ids: Array = [], region_creation_turn: int = -1) -> Dictionary:
	var result: Dictionary = {
		"spawned": false,
		"home_province_id": -1,
		"conquered_province_ids": [],
		"spawn_entries": [],
		"boss_count": 0,
		"target_boss_count": 0,
		"expected_non_home_per_boss": 0,
		"candidate_count": 0,
		"water_safe_candidate_count": 0,
		"spawn_seed": 0
	}
	if _main == null or _main.boss_system == null or _main.province_system == null:
		return result
	if _main.has_meta(PENDING_FRIENDLY_BOSS_SPAWN_META):
		_main.remove_meta(PENDING_FRIENDLY_BOSS_SPAWN_META)

	var candidates: Array[Dictionary] = _build_live_boss_candidate_provinces()
	var regional_spawn: bool = region_creation_turn >= 0
	if regional_spawn:
		var allowed: Dictionary = {}
		for province_id in region_province_ids:
			allowed[int(province_id)] = true
		candidates = candidates.filter(func(candidate: Dictionary) -> bool: return allowed.has(int(candidate.get("id", -1))) and not _is_any_active_boss_home_province_id(int(candidate.get("id", -1))))
		if candidates.size() < 2:
			return result
	result["candidate_count"] = candidates.size()
	var water_safe_candidate_count: int = 0
	for candidate_any in candidates:
		var candidate: Dictionary = candidate_any
		if bool(candidate.get("is_boss_footprint_water_safe", false)):
			water_safe_candidate_count += 1
	result["water_safe_candidate_count"] = water_safe_candidate_count
	if candidates.is_empty():
		return result

	var target_boss_count: int = 1
	if _main.boss_system.has_method("get_target_boss_count_for_current_level"):
		target_boss_count = maxi(1, int(_main.boss_system.get_target_boss_count_for_current_level()))
	var is_final_campaign_level: bool = false
	if _main.has_method("is_campaign_final_level_active"):
		is_final_campaign_level = bool(_main.call("is_campaign_final_level_active"))
	elif _main.has_method("get_campaign_current_level_progress"):
		is_final_campaign_level = LevelConfig.is_campaign_final_level(int(_main.call("get_campaign_current_level_progress")))
	if regional_spawn:
		is_final_campaign_level = false
		target_boss_count = 2
	elif is_final_campaign_level:
		target_boss_count = 4
	target_boss_count = clampi(target_boss_count, 1, maxi(1, candidates.size()))
	result["target_boss_count"] = target_boss_count

	# Bosses may take player land but cannot eliminate the player's final
	# province by scripted arrival without a playable battle.
	var owned_ids: Array[int] = []
	for province_state_any in _main._province_persistence:
		var province_state: Dictionary = province_state_any
		if String(province_state.get("type", "")) == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			owned_ids.append(int(province_state.get("id", -1)))
	var spawn_rng := RandomNumberGenerator.new()
	spawn_rng.seed = int(_main.map_seed) * 104729 + int(_main.turn_number) * 1009 + int(_main.level_index) * 37 + int(_main.boss_system.get_completed_grand_map_rolls()) * 7919
	var blocked_ids: Array[int] = []
	# Scripted boss arrivals may never seize the current player capital. Use
	# the actual capital (which can change on conquest), not a random province.
	# The block is shared by boss-home and satellite-province selection; normal
	# military invasions remain unrestricted.
	var protected_capital_id: int = -1
	if _main.has_method("get_player_capital_province_id"):
		protected_capital_id = int(_main.call("get_player_capital_province_id"))
	if owned_ids.has(protected_capital_id):
		blocked_ids.append(protected_capital_id)
	elif not owned_ids.is_empty():
		# Preserve the existing last-friendly-province safeguard if no valid
		# capital can be identified.
		blocked_ids.append(owned_ids[spawn_rng.randi_range(0, owned_ids.size() - 1)])
	# The province the player is shooting from cannot be seized by a scripted
	# boss home or satellite takeover, even when it is not the capital.
	var protected_shot_origin_id: int = _get_protected_boss_spawn_origin_province_id()
	if protected_shot_origin_id >= 0 and not blocked_ids.has(protected_shot_origin_id):
		blocked_ids.append(protected_shot_origin_id)
	# Also protect the newly selected origin if the shot changed it.
	var next_shot_origin_id: int = int(_main.get("_locked_province_id_after_win"))
	if next_shot_origin_id >= 0 and not blocked_ids.has(next_shot_origin_id):
		blocked_ids.append(next_shot_origin_id)
	var home_ids: Array[int] = []
	var player_origin_id: int = protected_shot_origin_id if protected_shot_origin_id >= 0 else _get_turn_one_friendly_origin_province_id()
	var sorted_candidates: Array[Dictionary] = candidates.duplicate()
	if player_origin_id >= 0:
		var origin_center := Vector2.ZERO
		var has_origin_center: bool = false
		for candidate_any in candidates:
			var candidate: Dictionary = candidate_any
			if int(candidate.get("id", -1)) == player_origin_id:
				origin_center = candidate.get("center", Vector2.ZERO)
				has_origin_center = true
				break
		if has_origin_center:
			sorted_candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				return Vector2(a.get("center", Vector2.ZERO)).distance_squared_to(origin_center) > Vector2(b.get("center", Vector2.ZERO)).distance_squared_to(origin_center)
			)
	if target_boss_count > 1 and _main.boss_system.has_method("choose_multiple_boss_home_province_ids"):
		home_ids = _main.boss_system.choose_multiple_boss_home_province_ids(sorted_candidates, blocked_ids, target_boss_count, spawn_rng)
	if regional_spawn and home_ids.size() != 2:
		return result
	if home_ids.is_empty():
		var single_home_id: int = int(_main.boss_system.choose_boss_home_province_id(sorted_candidates, blocked_ids, spawn_rng))
		if single_home_id >= 0:
			home_ids.append(single_home_id)
	if home_ids.is_empty():
		return result

	result["spawn_seed"] = int(spawn_rng.seed)

	var globally_excluded_ids: Array[int] = blocked_ids.duplicate()
	for home_id in home_ids:
		if not globally_excluded_ids.has(home_id):
			globally_excluded_ids.append(home_id)

	var spawn_entries: Array[Dictionary] = []
	var conquered_count_per_boss: int = 2
	result["expected_non_home_per_boss"] = conquered_count_per_boss
	for index in range(home_ids.size()):
		var home_id: int = int(home_ids[index])
		# Defense in depth: never include a protected capital in a scripted
		# boss takeover even if a selector is changed in the future.
		if blocked_ids.has(home_id):
			push_warning("Boss spawn excluded the protected player origin/capital from home-province selection.")
			continue
		var is_friendly_boss: bool = is_final_campaign_level and index == home_ids.size() - 1
		var conquered_ids: Array[int] = []
		# Both friendly and enemy bosses take only provinces connected to their home.
		# Never fall back to disconnected territory if the contiguous region is small.
		conquered_ids = _select_contiguous_initial_boss_conquered_ids(home_id, candidates, globally_excluded_ids, spawn_rng, conquered_count_per_boss)
		conquered_ids.erase(protected_capital_id)
		conquered_ids.erase(protected_shot_origin_id)
		for conquered_id in conquered_ids:
			if not globally_excluded_ids.has(conquered_id):
				globally_excluded_ids.append(conquered_id)
		var boss_faction_id: int = int(_main.boss_system.get_friendly_boss_faction_id()) if is_friendly_boss else int(_main.boss_system.get_default_boss_faction_id_for_index(index))
		# Personal boss names stay distinct even though their provinces share one faction.
		var boss_display_name: String = _build_boss_faction_name_for_faction_id(boss_faction_id if is_friendly_boss else boss_faction_id + index)
		var entry: Dictionary = {
			"home_province_id": home_id,
			"conquered_province_ids": conquered_ids.duplicate(),
			"boss_faction_id": boss_faction_id,
			"is_friendly_boss": is_friendly_boss,
			"boss_faction_name": _build_boss_faction_name_for_faction_id(boss_faction_id),
			"boss_display_name": boss_display_name,
			"expected_home_count": 1,
			"expected_non_home_count": conquered_count_per_boss,
			"spawn_candidate_count": candidates.size(),
			"blocked_id_count": blocked_ids.size()
		}
		if regional_spawn:
			entry["freeplay_creation_turn"] = region_creation_turn
		if conquered_ids.size() < conquered_count_per_boss:
			push_warning("Boss spawn assigned fewer non-home provinces than expected for faction %s (got %d, expected %d)." % [String(entry.get("boss_faction_name", "Unknown")), conquered_ids.size(), conquered_count_per_boss])
		spawn_entries.append(entry)

	if spawn_entries.is_empty():
		return result

	# Guard the final application as well as candidate selection: no alternate
	# selector/fallback may ever take the player\u0027s shooting-origin province.
	for spawn_entry in spawn_entries:
		if blocked_ids.has(int(spawn_entry.get("home_province_id", -1))):
			push_error("Boss spawn attempted to seize the protected shooting origin.")
			return result
		for conquered_id in spawn_entry.get("conquered_province_ids", []):
			if blocked_ids.has(int(conquered_id)):
				push_error("Boss satellite takeover attempted to seize the protected shooting origin.")
				return result
	if regional_spawn and spawn_entries.size() != 2:
		return result
	_apply_live_boss_spawn_entries_to_persistence(spawn_entries, not regional_spawn)
	if regional_spawn:
		_main.boss_system.append_bosses(spawn_entries)
	elif _main.boss_system.has_method("activate_multiple_bosses"):
		_main.boss_system.activate_multiple_bosses(spawn_entries)
	elif not spawn_entries.is_empty():
		var first_entry: Dictionary = spawn_entries[0]
		_main.boss_system.activate_boss(
			int(first_entry.get("home_province_id", -1)),
			first_entry.get("conquered_province_ids", []),
			int(first_entry.get("boss_faction_id", _main.boss_system.get_boss_faction_id()))
		)
	# Home defenders are always calculated from remaining boss hit points.
	sync_active_boss_home_province_stats()
	if _main.province_system != null:
		_apply_persistence_visuals_or_defer_until_previews_finish()
		if not (_main.has_method("is_auto_engagement_preview_active") and bool(_main.call("is_auto_engagement_preview_active"))):
			_play_boss_spawn_transfer_flash_sequence(spawn_entries)
	refresh_live_boss_map_presentation()

	if spawn_entries.is_empty():
		return result
	result["spawned"] = true
	result["home_province_id"] = int(spawn_entries[0].get("home_province_id", -1))
	result["conquered_province_ids"] = spawn_entries[0].get("conquered_province_ids", []).duplicate()
	result["spawn_entries"] = spawn_entries.duplicate(true)
	result["boss_count"] = spawn_entries.size()
	return result


func _select_contiguous_initial_boss_conquered_ids(home_id: int, candidate_provinces: Array[Dictionary], excluded_ids: Array[int], gen_rng: RandomNumberGenerator, count: int) -> Array[int]:
	# Expand strictly along the real province-neighbor graph. Never use the
	# former arbitrary fallback for enemy bosses, which split their territory.
	var picked: Array[int] = []
	if _main == null or _main.province_system == null or home_id < 0 or count <= 0:
		return picked
	var eligible: Dictionary = {}
	for candidate in candidate_provinces:
		var province_id: int = int(candidate.get("id", -1))
		if province_id < 0 or province_id == home_id or excluded_ids.has(province_id) or bool(candidate.get("is_target", false)):
			continue
		eligible[province_id] = true
	var connected: Array[int] = [home_id]
	while picked.size() < count:
		var frontier: Array[int] = []
		for connected_id in connected:
			var state_index: int = _main.province_system.find_persistence_index_by_id(connected_id)
			if state_index < 0:
				continue
			var state: Dictionary = _main._province_persistence[state_index]
			for neighbor_id in _main.province_system.normalize_neighbor_ids(state.get("neighbors", [])):
				if eligible.has(neighbor_id) and not connected.has(neighbor_id) and not frontier.has(neighbor_id):
					frontier.append(neighbor_id)
		if frontier.is_empty():
			break
		var chosen_index: int = gen_rng.randi_range(0, frontier.size() - 1) if gen_rng != null else 0
		var chosen_id: int = frontier[chosen_index]
		picked.append(chosen_id)
		connected.append(chosen_id)
		eligible.erase(chosen_id)
	return picked


func _select_fallback_initial_boss_conquered_ids(candidate_provinces: Array[Dictionary], excluded_ids: Array[int], gen_rng: RandomNumberGenerator, count: int) -> Array[int]:
	var desired_count: int = maxi(0, count)
	if desired_count <= 0:
		return []
	var excluded_lookup: Dictionary = {}
	for province_id in excluded_ids:
		excluded_lookup[int(province_id)] = true
	var available_ids: Array[int] = []
	for province_any in candidate_provinces:
		var province: Dictionary = province_any
		var province_id: int = int(province.get("id", -1))
		if province_id < 0:
			continue
		if excluded_lookup.has(province_id):
			continue
		if bool(province.get("is_target", false)):
			continue
		available_ids.append(province_id)
	if available_ids.is_empty():
		return []
	if gen_rng != null:
		for idx in range(available_ids.size() - 1, 0, -1):
			var swap_idx: int = int(gen_rng.randi_range(0, idx))
			var tmp: int = int(available_ids[idx])
			available_ids[idx] = int(available_ids[swap_idx])
			available_ids[swap_idx] = tmp
	var picked: Array[int] = []
	for province_id in available_ids:
		if picked.size() >= desired_count:
			break
		picked.append(int(province_id))
	return picked


func _normalize_persistence_owner_fields(province_state: Dictionary) -> Dictionary:
	if _main == null or _main.province_system == null:
		return province_state
	if not _main.province_system.has_method("normalize_owner_fields"):
		return province_state
	return _main.province_system.normalize_owner_fields(province_state)


func _clear_boss_takeover_invasion_state(province_state: Dictionary) -> void:
	province_state["invading_troops"] = 0
	province_state["invading_source_ids"] = []
	province_state["pending_invasion_started_turn"] = -1
	province_state["friendly_boss_invasion_pending"] = false
	province_state["friendly_boss_invading_troops"] = 0
	province_state["friendly_boss_invader_id"] = -1
	province_state["friendly_boss_defending_enemy_boss_id"] = -1
	province_state["friendly_boss_invasion_started_turn"] = -1


func _apply_live_boss_spawn_entries_to_persistence(spawn_entries: Array[Dictionary], reset_existing_boss_flags: bool = true) -> void:
	if _main == null or _main.province_system == null or _main.boss_system == null:
		return
	var campaign_enemy_troop_increase_per_level: int = int(LevelConfig.get_campaign_enemy_troop_increase_per_level())
	if _main != null and _main.has_method("get_campaign_enemy_troop_increase_per_level"):
		campaign_enemy_troop_increase_per_level = maxi(0, int(_main.call("get_campaign_enemy_troop_increase_per_level")))

	if reset_existing_boss_flags:
		for province_state_any in _main._province_persistence:
			var province_state: Dictionary = province_state_any
			province_state["is_boss_home"] = false
			province_state["is_friendly_boss_province"] = false

	var boss_takeover_province_ids: Array[int] = []

	for spawn_entry in spawn_entries:
		var boss_faction_id: int = int(spawn_entry.get("boss_faction_id", 0))
		var is_friendly_boss: bool = bool(spawn_entry.get("is_friendly_boss", false))
		var home_id: int = int(spawn_entry.get("home_province_id", -1))
		if home_id >= 0 and not boss_takeover_province_ids.has(home_id):
			boss_takeover_province_ids.append(home_id)
		var home_idx: int = _main.province_system.find_persistence_index_by_id(home_id)
		if home_idx != -1:
			var home_state: Dictionary = _main._province_persistence[home_idx]
			var boss_home_before: Dictionary = ProvinceHistoryScript.snapshot(home_state)
			var boss_home_type: String = LevelConfig.PROVINCE_TYPE_FRIENDLY if is_friendly_boss else LevelConfig.PROVINCE_TYPE_ENEMY
			if String(home_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != boss_home_type or int(home_state.get("faction_id", 0)) != boss_faction_id:
				_main.province_system.reset_construction_on_owner_change(home_state, String(home_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)), boss_home_type)
			home_state["type"] = boss_home_type
			var inherited_home_troops: int = maxi(0, int(home_state.get("remaining_troops", 0)))
			# The home keeps its existing ordinary garrison and buildings.
			# Boss HP-linked troops are an independent pool, never a transfer.
			home_state["friendly_boss_base_troops"] = inherited_home_troops if is_friendly_boss else 0
			home_state["friendly_boss_resident_id"] = int(spawn_entry.get("boss_id", -1)) if is_friendly_boss else -1
			home_state["remaining_troops"] = inherited_home_troops
			_clear_boss_takeover_invasion_state(home_state)
			home_state["faction_id"] = boss_faction_id
			home_state["construction_progress"] = 0
			home_state["is_boss_home"] = true
			home_state["is_friendly_boss_province"] = is_friendly_boss
			home_state = _normalize_persistence_owner_fields(home_state)
			_main.province_system.ensure_minimum_conquest_farm(home_state)
			_main._province_persistence[home_idx] = home_state
			if _main.has_method("_record_province_history_event"):
				_main.call("_record_province_history_event", home_state, "troops", "Boss army spawned", "Boss %d took over this province. Its existing %d ordinary garrison troops remain here, separate from boss HP-linked troops." % [
					int(spawn_entry.get("boss_id", -1)), inherited_home_troops
				])
			if _main.has_method("_record_province_history_change"):
				_main.call("_record_province_history_change", home_state, boss_home_before, "Boss arrival", "A boss army took over the home province.")
			if _main.province_system.has_method("clear_province_capture_source_by_id"):
				_main.province_system.clear_province_capture_source_by_id(home_id)

	for spawn_entry in spawn_entries:
		var boss_faction_id: int = int(spawn_entry.get("boss_faction_id", 0))
		var is_friendly_boss: bool = bool(spawn_entry.get("is_friendly_boss", false))
		var conquered_ids: Array[int] = []
		var raw_conquered: Variant = spawn_entry.get("conquered_province_ids", [])
		if raw_conquered is Array:
			for entry in raw_conquered:
				conquered_ids.append(int(entry))

		for province_id in conquered_ids:
			if province_id >= 0 and not boss_takeover_province_ids.has(province_id):
				boss_takeover_province_ids.append(province_id)
			var idx: int = _main.province_system.find_persistence_index_by_id(province_id)
			if idx == -1:
				continue
			var province_state: Dictionary = _main._province_persistence[idx]
			var boss_takeover_before: Dictionary = ProvinceHistoryScript.snapshot(province_state)
			var boss_takeover_type: String = LevelConfig.PROVINCE_TYPE_FRIENDLY if is_friendly_boss else LevelConfig.PROVINCE_TYPE_ENEMY
			if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != boss_takeover_type or int(province_state.get("faction_id", 0)) != boss_faction_id:
				_main.province_system.reset_construction_on_owner_change(province_state, String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)), boss_takeover_type)
			var preserved_troops: int = maxi(0, int(province_state.get("remaining_troops", 0)))
			var preserved_buildings: int = maxi(0, int(province_state.get("remaining_buildings", 0)))
			province_state["type"] = LevelConfig.PROVINCE_TYPE_FRIENDLY if is_friendly_boss else LevelConfig.PROVINCE_TYPE_ENEMY
			province_state["remaining_troops"] = preserved_troops + campaign_enemy_troop_increase_per_level
			province_state["remaining_buildings"] = preserved_buildings
			_clear_boss_takeover_invasion_state(province_state)
			province_state["faction_id"] = boss_faction_id
			province_state["construction_progress"] = 0
			province_state["is_boss_home"] = false
			province_state["is_friendly_boss_province"] = is_friendly_boss
			province_state = _normalize_persistence_owner_fields(province_state)
			_main.province_system.ensure_minimum_conquest_farm(province_state)
			_main._province_persistence[idx] = province_state
			if campaign_enemy_troop_increase_per_level > 0 and _main.has_method("_record_province_history_event"):
				_main.call("_record_province_history_event", province_state, "troops", "Boss campaign reinforcements", "%d troops were allocated by the scripted boss-faction takeover, not recruited or marched from another province. Garrison: %d -> %d." % [
					campaign_enemy_troop_increase_per_level, preserved_troops, int(province_state.get("remaining_troops", 0))
				])
			if _main.has_method("_record_province_history_change"):
				_main.call("_record_province_history_change", province_state, boss_takeover_before, "Boss faction takeover", "This territory was assigned to a spawning boss faction.")
			if _main.province_system.has_method("clear_province_capture_source_by_id"):
				_main.province_system.clear_province_capture_source_by_id(province_id)

	if not boss_takeover_province_ids.is_empty() and _main.has_method("cancel_auto_engagement_previews_for_provinces"):
		_main.call("cancel_auto_engagement_previews_for_provinces", boss_takeover_province_ids)


func _apply_live_boss_spawn_to_persistence(home_id: int, conquered_ids: Array[int]) -> void:
	var boss_faction_id: int = 0
	if _main != null and _main.boss_system != null:
		boss_faction_id = int(_main.boss_system.get_boss_faction_id())
	_apply_live_boss_spawn_entries_to_persistence([{
		"home_province_id": home_id,
		"conquered_province_ids": conquered_ids.duplicate(),
		"boss_faction_id": boss_faction_id
	}])


func _play_boss_spawn_transfer_flash_sequence(spawn_entries: Array[Dictionary]) -> void:
	if _main == null or _main.province_system == null or spawn_entries.is_empty():
		return
	var transfer_order: Array[int] = []
	for spawn_entry in spawn_entries:
		var home_id: int = int(spawn_entry.get("home_province_id", -1))
		if home_id >= 0:
			transfer_order.append(home_id)
	for spawn_entry in spawn_entries:
		var raw_conquered: Variant = spawn_entry.get("conquered_province_ids", [])
		if raw_conquered is Array:
			for province_id_any in raw_conquered:
				var province_id: int = int(province_id_any)
				if province_id >= 0:
					transfer_order.append(province_id)
	if transfer_order.is_empty():
		return
	var flash_duration: float = maxf(0.05, float(LevelConfig.get_boss_spawn_transfer_flash_duration_seconds()))
	var flash_tween: Tween = _main.create_tween()
	for province_id in transfer_order:
		var flash_id: int = int(province_id)
		flash_tween.tween_callback(func() -> void:
			if _main != null and _main.province_system != null and _main.province_system.has_method("flash_province_faction_fill_if_visible"):
				_main.province_system.call("flash_province_faction_fill_if_visible", flash_id, flash_duration)
		)
		flash_tween.tween_interval(flash_duration)


func _build_live_boss_candidate_provinces() -> Array[Dictionary]:
	var all_candidates: Array[Dictionary] = []
	if _main == null:
		return all_candidates
	var live_candidate_by_id: Dictionary = {}
	var can_sample_live_map: bool = is_instance_valid(_main.provinces_root)
	if can_sample_live_map:
		for province_node_any in _main.provinces_root.get_children():
			var province_node: Node = province_node_any
			if not is_instance_valid(province_node):
				continue
			if not province_node.has_meta("province_data"):
				continue
			var meta_data: Dictionary = province_node.get_meta("province_data")
			var province_id: int = int(meta_data.get("id", -1))
			if province_id < 0:
				continue
			var polygon: PackedVector2Array = PackedVector2Array()
			if province_node.has_meta("province_polygon"):
				polygon = province_node.get_meta("province_polygon")
			live_candidate_by_id[province_id] = {
				"center": _estimate_polygon_center(polygon),
				"area": _estimate_polygon_area(polygon),
				"is_target": bool(meta_data.get("is_target", false)),
				"has_live_geometry": polygon.size() >= 3
			}

	if _main._province_persistence.is_empty():
		return all_candidates
	var province_total: int = maxi(1, _main._province_persistence.size())
	for province_state_any in _main._province_persistence:
		if not (province_state_any is Dictionary):
			continue
		var province_state: Dictionary = province_state_any
		var province_id: int = int(province_state.get("id", -1))
		if province_id < 0:
			continue
		var fallback_ratio: float = float(province_id + 1) / float(province_total + 1)
		var fallback_x: float = lerpf(-LevelConfig.GRAND_MAP_PLAYABLE_HALF_EXTENTS.x * 0.75, LevelConfig.GRAND_MAP_PLAYABLE_HALF_EXTENTS.x * 0.75, fallback_ratio)
		var fallback_y: float = sin(float(province_id + 1) * 1.618) * LevelConfig.GRAND_MAP_PLAYABLE_HALF_EXTENTS.y * 0.45
		var center: Vector2 = Vector2(fallback_x, fallback_y)
		var area: float = 0.0
		var is_target: bool = false
		var has_live_geometry: bool = false
		if not live_candidate_by_id.has(province_id) and _main.has_method("initialize_freeplay_region") and bool(_main.get("freeplay_enabled")):
			var definition: Dictionary = FreeplayWorld.find_province(_main.freeplay_regions, province_id)
			var stored_polygon: PackedVector2Array = definition.get("polygon", PackedVector2Array())
			if stored_polygon.size() >= 3:
				center = _estimate_polygon_center(stored_polygon)
				area = _estimate_polygon_area(stored_polygon)
		if live_candidate_by_id.has(province_id):
			var live_entry: Dictionary = live_candidate_by_id[province_id]
			center = Vector2(live_entry.get("center", center))
			area = float(live_entry.get("area", 0.0))
			is_target = bool(live_entry.get("is_target", false))
			has_live_geometry = bool(live_entry.get("has_live_geometry", false))
		all_candidates.append({
			"id": province_id,
			"center": center,
			"area": area,
			"is_target": is_target,
			"type": String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
			"has_live_geometry": has_live_geometry,
			"is_boss_footprint_water_safe": _is_boss_footprint_clear_of_water(center) if has_live_geometry else false
		})

	return all_candidates


func _estimate_polygon_center(polygon: PackedVector2Array) -> Vector2:
	if polygon.is_empty():
		return Vector2.ZERO
	var accum: Vector2 = Vector2.ZERO
	for point in polygon:
		accum += point
	return accum / float(polygon.size())


func _estimate_polygon_area(polygon: PackedVector2Array) -> float:
	if polygon.size() < 3:
		return 0.0
	var twice_area: float = 0.0
	for i in range(polygon.size()):
		var a: Vector2 = polygon[i]
		var b: Vector2 = polygon[(i + 1) % polygon.size()]
		twice_area += a.x * b.y - b.x * a.y
	return absf(twice_area) * 0.5


func _is_boss_footprint_clear_of_water(center: Vector2) -> bool:
	if _main == null or not is_instance_valid(_main.zones_root):
		return true
	for zone_node_any in _main.zones_root.get_children():
		var zone_node: Node = zone_node_any
		if not is_instance_valid(zone_node):
			continue
		if not (zone_node is Area2D):
			continue
		if String(zone_node.get_meta("zone_type", "")) != "water":
			continue
		if _water_zone_overlaps_boss_footprint(zone_node as Area2D, center):
			return false
	return true


func _remove_water_overlapping_boss_footprint(center: Vector2) -> void:
	if _main == null or not is_instance_valid(_main.zones_root):
		return
	var doomed: Array[Node] = []
	for zone_node_any in _main.zones_root.get_children():
		var zone_node: Node = zone_node_any
		if not is_instance_valid(zone_node):
			continue
		if not (zone_node is Area2D):
			continue
		if String(zone_node.get_meta("zone_type", "")) != "water":
			continue
		if _water_zone_overlaps_boss_footprint(zone_node as Area2D, center):
			doomed.append(zone_node)
	for zone_node in doomed:
		if is_instance_valid(zone_node) and zone_node.get_parent() == _main.zones_root:
			_main.zones_root.remove_child(zone_node)
			zone_node.queue_free()


func _water_zone_overlaps_boss_footprint(water_area: Area2D, center: Vector2) -> bool:
	if water_area == null or not is_instance_valid(water_area):
		return false
	var water_center: Vector2 = water_area.global_position
	var radius: float = float(water_area.get_meta("zone_radius", 0.0))
	var aspect: float = maxf(0.42, float(water_area.get_meta("zone_aspect", 1.0)))
	var water_half_size := Vector2(radius * aspect, radius)
	var boss_half_size := BOSS_FOOTPRINT_HALF_SIZE + Vector2.ONE * BOSS_FOOTPRINT_CLEARANCE
	var delta: Vector2 = water_center - center
	return absf(delta.x) <= (water_half_size.x + boss_half_size.x) and absf(delta.y) <= (water_half_size.y + boss_half_size.y)


func _remove_rocks_overlapping_boss_head_spawn(home_polygon: PackedVector2Array) -> void:
	if home_polygon.is_empty():
		return
	if _main == null or not is_instance_valid(_main.obstacles_root):
		return
	if _main.generator == null or not _main.generator.has_method("get_boss_head_spawn_bounds"):
		return

	var head_bounds: Rect2 = _main.generator.get_boss_head_spawn_bounds(home_polygon, BOSS_FOOTPRINT_CLEARANCE)
	if head_bounds.size.x <= 0.001 or head_bounds.size.y <= 0.001:
		return

	var doomed: Array[Node] = []
	for obstacle_any in _main.obstacles_root.get_children():
		var obstacle_node: Node = obstacle_any
		if not is_instance_valid(obstacle_node):
			continue
		if not _is_removable_rock_obstacle_for_boss_head_clearance(obstacle_node):
			continue
		var obstacle_bounds: Rect2 = _compute_collision_object_bounds(obstacle_node)
		if obstacle_bounds.size.x <= 0.001 or obstacle_bounds.size.y <= 0.001:
			continue
		if head_bounds.intersects(obstacle_bounds, true):
			doomed.append(obstacle_node)

	for obstacle_node in doomed:
		if is_instance_valid(obstacle_node) and obstacle_node.get_parent() == _main.obstacles_root:
			_main.obstacles_root.remove_child(obstacle_node)
			obstacle_node.queue_free()


func _is_removable_rock_obstacle_for_boss_head_clearance(node: Node) -> bool:
	if node == null or not is_instance_valid(node):
		return false
	if not (node is CollisionObject2D):
		return false
	if bool(node.get_meta("is_mountain", false)):
		return false
	if bool(node.get_meta("is_caltrop", false)):
		return false
	if bool(node.get_meta("is_boss_part", false)):
		return false

	for child_any in node.get_children():
		var child: Node = child_any
		if child is CollisionShape2D:
			var collision_shape: CollisionShape2D = child as CollisionShape2D
			if collision_shape.disabled:
				continue
			if collision_shape.shape is CircleShape2D:
				return true
	return false


func _compute_collision_object_bounds(node: Node) -> Rect2:
	if node == null or not is_instance_valid(node):
		return Rect2()
	if not (node is Node2D):
		return Rect2()

	var has_bounds: bool = false
	var merged: Rect2 = Rect2()
	for child_any in node.get_children():
		var child: Node = child_any
		var shape_bounds: Rect2 = Rect2()
		if child is CollisionShape2D:
			var collision_shape: CollisionShape2D = child as CollisionShape2D
			if collision_shape.disabled or collision_shape.shape == null:
				continue
			var center: Vector2 = collision_shape.global_position
			var scale_x: float = absf(collision_shape.global_scale.x)
			var scale_y: float = absf(collision_shape.global_scale.y)
			if collision_shape.shape is CircleShape2D:
				var radius: float = (collision_shape.shape as CircleShape2D).radius * maxf(scale_x, scale_y)
				shape_bounds = Rect2(center - Vector2.ONE * radius, Vector2.ONE * (radius * 2.0))
			elif collision_shape.shape is RectangleShape2D:
				var rect_size: Vector2 = (collision_shape.shape as RectangleShape2D).size * Vector2(scale_x, scale_y)
				shape_bounds = Rect2(center - rect_size * 0.5, rect_size)
			elif collision_shape.shape is CapsuleShape2D:
				var capsule: CapsuleShape2D = collision_shape.shape as CapsuleShape2D
				var half_w: float = capsule.radius * scale_x
				var half_h: float = (capsule.height * 0.5 + capsule.radius) * scale_y
				shape_bounds = Rect2(center - Vector2(half_w, half_h), Vector2(half_w * 2.0, half_h * 2.0))
			else:
				continue
		elif child is CollisionPolygon2D:
			var collision_poly: CollisionPolygon2D = child as CollisionPolygon2D
			if collision_poly.disabled:
				continue
			var poly: PackedVector2Array = collision_poly.polygon
			if poly.is_empty():
				continue
			var xf: Transform2D = collision_poly.global_transform
			var min_v: Vector2 = xf * poly[0]
			var max_v: Vector2 = min_v
			for i in range(1, poly.size()):
				var p: Vector2 = xf * poly[i]
				min_v.x = minf(min_v.x, p.x)
				min_v.y = minf(min_v.y, p.y)
				max_v.x = maxf(max_v.x, p.x)
				max_v.y = maxf(max_v.y, p.y)
			shape_bounds = Rect2(min_v, max_v - min_v)
		else:
			continue

		if not has_bounds:
			merged = shape_bounds
			has_bounds = true
		else:
			merged = merged.merge(shape_bounds)

	return merged if has_bounds else Rect2()


func _clear_existing_boss_visual_root() -> void:
	if _main == null or not is_instance_valid(_main.provinces_root):
		_boss_debug_log("Skipped clearing boss visuals: provinces_root missing or invalid.")
		return
	var existing: Node = _main.provinces_root.get_node_or_null(BOSS_VISUAL_ROOT_NAME)
	if existing != null and is_instance_valid(existing):
		_boss_debug_log("Clearing existing boss visual root node.")
		_main.provinces_root.remove_child(existing)
		existing.queue_free()


func _get_live_boss_master_root() -> Node:
	if _main == null or not is_instance_valid(_main.provinces_root):
		return null
	var root: Node = _main.provinces_root.get_node_or_null(BOSS_VISUAL_ROOT_NAME)
	if root == null or not is_instance_valid(root):
		return null
	return root


func _get_live_boss_visual_container(boss_id: int) -> Node:
	if boss_id < 0:
		return null
	var master_root: Node = _get_live_boss_master_root()
	if master_root == null:
		return null
	var container: Node = master_root.get_node_or_null("%s%d" % [BOSS_VISUAL_CONTAINER_PREFIX, boss_id])
	if container == null or not is_instance_valid(container):
		return null
	return container


func _build_live_boss_visual_root(master_root: Node2D, boss_id: int, home_province_id: int, use_enemy_sprite: bool = false) -> void:
	if _main == null or not is_instance_valid(_main.provinces_root):
		_boss_debug_log("Build aborted for boss_id=%d: main/provinces_root invalid." % boss_id)
		return
	if master_root == null or not is_instance_valid(master_root):
		_boss_debug_log("Build aborted for boss_id=%d: master_root invalid." % boss_id)
		return
	var home_node: Node2D = _find_live_province_node_by_id(home_province_id)
	if home_node == null:
		_boss_debug_log("Build aborted for boss_id=%d: home province node missing (province_id=%d)." % [boss_id, home_province_id])
		return
	var home_polygon: PackedVector2Array = PackedVector2Array()
	if home_node.has_meta("province_polygon"):
		home_polygon = home_node.get_meta("province_polygon")
	if home_polygon.is_empty():
		_boss_debug_log("Build aborted for boss_id=%d: home polygon empty for province_id=%d." % [boss_id, home_province_id])
		return

	var center: Vector2 = _estimate_polygon_center(home_polygon)
	_boss_debug_log("Building visuals for boss_id=%d home_id=%d center=%s enemy_sprite=%s." % [boss_id, home_province_id, str(center), str(use_enemy_sprite)])
	_remove_water_overlapping_boss_footprint(center)

	if _main.generator == null:
		_main.generator = LevelGenerator.new()

	_remove_rocks_overlapping_boss_head_spawn(home_polygon)

	var container := Node2D.new()
	container.name = "%s%d" % [BOSS_VISUAL_CONTAINER_PREFIX, boss_id]
	container.z_as_relative = false
	container.z_index = LevelConfig.VISUAL_LAYER_GRAND_MAP_PROVINCE_TROOPS + 40
	container.set_meta("boss_id", boss_id)
	container.set_meta("boss_home_province_id", home_province_id)
	master_root.add_child(container)

	var part_state_map: Dictionary = _get_live_boss_part_state_map(boss_id)
	var is_friendly_boss: bool = false
	if _main.boss_system != null and _main.boss_system.has_method("is_friendly_boss"):
		is_friendly_boss = bool(_main.boss_system.is_friendly_boss(boss_id))
	if use_enemy_sprite:
		is_friendly_boss = false
	var root: Node2D = null
	if _main.generator != null and _main.generator.has_method("build_or_refresh_boss_visuals"):
		root = _main.generator.build_or_refresh_boss_visuals(container, home_polygon, part_state_map, is_friendly_boss, use_enemy_sprite)
	if root == null:
		_boss_debug_log("Build failed for boss_id=%d: generator returned null." % boss_id)
		return

	root.set_meta("boss_id", boss_id)
	root.set_meta("boss_home_province_id", home_province_id)

	for part_name in ["head", "left_arm", "right_arm", "left_leg", "right_leg"]:
		var part_body: Node = root.get_node_or_null("BossPart_%s" % part_name)
		if part_body != null and is_instance_valid(part_body):
			part_body.set_meta("boss_id", boss_id)

	if root.has_method("refresh_animation_setup"):
		root.call_deferred("refresh_animation_setup")
	elif root.has_method("_cache_base_positions"):
		root.call("_cache_base_positions")

	_attach_boss_hit_sensors(root, boss_id)

	for part_name in ["head", "left_arm", "right_arm", "left_leg", "right_leg"]:
		_set_boss_part_destroyed_visual(part_name, bool(_main.boss_system.is_part_destroyed(part_name, boss_id)), boss_id)
	if use_enemy_sprite:
		# A pending friendly-boss invasion formerly left a second, enemy-shaped
		# set of colliders over the defending boss. Keep those visuals untouched,
		# but only the elevated sprite's outline may hit the friendly boss.
		for part_name in ["head", "left_arm", "right_arm", "left_leg", "right_leg"]:
			var duplicate_part: Node = root.get_node_or_null("BossPart_%s" % part_name)
			if duplicate_part == null:
				continue
			duplicate_part.set_meta("is_friendly_boss_pending_duplicate", true)
			if duplicate_part is CollisionObject2D:
				(duplicate_part as CollisionObject2D).collision_layer = 0
				(duplicate_part as CollisionObject2D).collision_mask = 0
			_set_collision_descendants_disabled(duplicate_part, true)
	_boss_debug_log("Build completed for boss_id=%d friendly=%s container=%s." % [boss_id, str(is_friendly_boss), container.name])


func _get_live_boss_part_state_map(boss_id: int = -1) -> Dictionary:
	if _main == null or _main.boss_system == null:
		return {}
	if _main.boss_system.has_method("get_boss_state"):
		var boss_state: Dictionary = _main.boss_system.get_boss_state(boss_id)
		return boss_state.get("parts", {}).duplicate(true)
	if not _main.boss_system.has_method("get_runtime_state"):
		return {}
	var runtime_state: Dictionary = _main.boss_system.get_runtime_state()
	return runtime_state.get("parts", {}).duplicate(true)


func _attach_boss_hit_sensors(root: Node, boss_id: int = -1) -> void:
	if root == null or not is_instance_valid(root):
		return
	for part_name in ["head", "left_arm", "right_arm", "left_leg", "right_leg"]:
		var part_body: Node = root.get_node_or_null("BossPart_%s" % part_name)
		_attach_boss_hit_sensor_to_part(part_body, part_name, boss_id)


func _attach_boss_hit_sensor_to_part(part_body: Node, part_name: String, boss_id: int = -1) -> void:
	if part_body == null or not is_instance_valid(part_body):
		_boss_debug_log("Sensor attach skipped: missing part body for part=%s boss_id=%d." % [part_name, boss_id])
		return
	var body_2d: CollisionObject2D = part_body as CollisionObject2D
	if body_2d == null:
		_boss_debug_log("Sensor attach skipped: non-collision node for part=%s boss_id=%d." % [part_name, boss_id])
		return

	var existing_sensor: Area2D = part_body.get_node_or_null("HitSensor") as Area2D
	if existing_sensor != null and is_instance_valid(existing_sensor):
		existing_sensor.queue_free()

	var sensor := Area2D.new()
	sensor.name = "HitSensor"
	sensor.collision_layer = 0
	sensor.collision_mask = LevelConfig.MASK_BALL
	sensor.monitoring = true
	sensor.monitorable = true
	sensor.input_pickable = false
	sensor.set_meta("boss_part_name", part_name)
	sensor.set_meta("boss_id", boss_id)
	sensor.body_entered.connect(Callable(self, "_on_boss_part_body_entered").bind(part_name, boss_id, part_body))
	part_body.add_child(sensor)

	var copied_shape_count: int = 0
	for child_any in part_body.get_children():
		var child: Node = child_any
		if child == sensor:
			continue
		if child is CollisionShape2D:
			var source_shape: Shape2D = (child as CollisionShape2D).shape
			if source_shape == null:
				continue
			var sensor_shape := CollisionShape2D.new()
			sensor_shape.position = (child as CollisionShape2D).position
			sensor_shape.rotation = (child as CollisionShape2D).rotation
			sensor_shape.scale = (child as CollisionShape2D).scale
			sensor_shape.disabled = bool((child as CollisionShape2D).disabled)
			sensor_shape.shape = source_shape.duplicate(true)
			sensor.add_child(sensor_shape)
			copied_shape_count += 1
		elif child is CollisionPolygon2D:
			var source_polygon: PackedVector2Array = (child as CollisionPolygon2D).polygon
			if source_polygon.is_empty():
				continue
			var sensor_poly := CollisionPolygon2D.new()
			sensor_poly.position = (child as CollisionPolygon2D).position
			sensor_poly.rotation = (child as CollisionPolygon2D).rotation
			sensor_poly.scale = (child as CollisionPolygon2D).scale
			sensor_poly.disabled = bool((child as CollisionPolygon2D).disabled)
			sensor_poly.polygon = source_polygon
			sensor.add_child(sensor_poly)
			copied_shape_count += 1

	if copied_shape_count <= 0:
		_boss_debug_log("Sensor attach fallback circle used for part=%s boss_id=%d." % [part_name, boss_id])
		var fallback_shape := CollisionShape2D.new()
		var fallback_circle := CircleShape2D.new()
		fallback_circle.radius = 18.0
		fallback_shape.shape = fallback_circle
		sensor.add_child(fallback_shape)
	else:
		_boss_debug_log("Sensor attached for part=%s boss_id=%d copied_shapes=%d." % [part_name, boss_id, copied_shape_count])
	var existing_debug_draw: Node2D = part_body.get_node_or_null("HitSensorDebugDraw") as Node2D
	if existing_debug_draw != null and is_instance_valid(existing_debug_draw):
		existing_debug_draw.queue_free()
	if _should_show_boss_hit_sensor_debug_overlay():
		var sensor_debug_draw: Node2D = HitSensorDebugDrawScript.new()
		sensor_debug_draw.name = "HitSensorDebugDraw"
		if sensor_debug_draw.has_method("set_target_sensor"):
			sensor_debug_draw.call("set_target_sensor", sensor)
		part_body.add_child(sensor_debug_draw)
		_boss_debug_log("Sensor debug draw attached for part=%s boss_id=%d sensor_children=%d part_children=%d sensor_valid=%s." % [part_name, boss_id, sensor.get_child_count(), part_body.get_child_count(), str(is_instance_valid(sensor))])


func _should_show_boss_hit_sensor_debug_overlay() -> bool:
	if _main == null:
		return false
	if not bool(RunConfig.show_hit_box_visual_display):
		return false
	if String(_main._current_phase) == String(LevelConfig.PHASE_GRAND_MAP):
		return true
	var boss_home_assault_active: bool = bool(_main.get("_boss_home_assault_active"))
	if not boss_home_assault_active:
		return false
	var boss_home_assault_province_id: int = int(_main.get("_boss_home_assault_province_id"))
	var active_engagement_province_id: int = int(_main.get("_active_engagement_province_id"))
	return active_engagement_province_id >= 0 and active_engagement_province_id == boss_home_assault_province_id


func _get_live_boss_visual_root(boss_id: int = -1) -> Node:
	if boss_id < 0:
		boss_id = _get_primary_boss_id()
	var container: Node = _get_live_boss_visual_container(boss_id)
	if container != null:
		var root: Node = container.get_node_or_null(BOSS_VISUAL_ROOT_NAME)
		if root != null and is_instance_valid(root):
			return root
	return null


func _get_boss_part_node(part_name: String, boss_id: int = -1) -> Node:
	var root: Node = _get_live_boss_visual_root(boss_id)
	if root == null:
		return null
	return root.get_node_or_null("BossPart_%s" % part_name)


func _trigger_boss_part_hit_flash(part_name: String, boss_id: int = -1) -> void:
	var clean_part_name: String = String(part_name).strip_edges()
	if clean_part_name == "":
		return
	_spawn_boss_part_hit_icon(clean_part_name, boss_id)
	var root: Node = _get_live_boss_visual_root(boss_id)
	if root == null:
		return
	if root.has_method("trigger_part_hit_flash"):
		root.call("trigger_part_hit_flash", clean_part_name)


func _spawn_boss_part_hit_icon(part_name: String, boss_id: int = -1) -> void:
	var nodes: Array[Node] = _get_all_boss_part_nodes(part_name, boss_id)
	for node in nodes:
		_spawn_hit_icon_for_part_node(node)


func _spawn_hit_icon_for_part_node(root_node: Node) -> void:
	if root_node == null or not is_instance_valid(root_node):
		return
	var icon_texture: Texture2D = load(BOSS_PART_HIT_ICON_PATH) as Texture2D
	if icon_texture == null:
		return
	var bounds: Rect2 = _compute_collision_object_bounds(root_node)
	if bounds.size.x <= 0.001 or bounds.size.y <= 0.001:
		bounds = _compute_source_canvas_item_bounds(root_node)
	var marker := Sprite2D.new()
	marker.texture = icon_texture
	marker.centered = true
	marker.top_level = true
	marker.z_as_relative = false
	marker.z_index = LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES + 400
	marker.global_position = bounds.get_center() if bounds.size.length() > 0.001 else (root_node as Node2D).global_position if root_node is Node2D else Vector2.ZERO
	var target_size: float = maxf(32.0, maxf(bounds.size.x, bounds.size.y) * 0.7)
	var tex_size: Vector2 = icon_texture.get_size()
	if tex_size.x > 0.001 and tex_size.y > 0.001:
		marker.scale = Vector2.ONE * (target_size / maxf(tex_size.x, tex_size.y))
	marker.modulate = Color(1.0, 1.0, 1.0, 0.95)
	if _main != null and is_instance_valid(_main.obstacles_root):
		_main.obstacles_root.add_child(marker)
	else:
		root_node.add_child(marker)
	var duration: float = maxf(0.08, float(LevelConfig.get_boss_hit_flash_duration_seconds()) * 9.0)
	var tween: Tween = (_main.create_tween() if _main != null else marker.get_tree().create_tween())
	tween.set_parallel(true)
	tween.tween_property(marker, "modulate:a", 0.0, duration)
	tween.tween_property(marker, "scale", marker.scale * 1.1, duration)
	tween.chain().tween_callback(marker.queue_free)


func _create_boss_focus_part_body(part_name: String, boss_id: int, world_pos: Vector2, desired_size: Vector2, world_rotation: float, is_head: bool) -> Node2D:
	var body := StaticBody2D.new()
	body.name = "BossPart_%s" % part_name
	body.global_position = world_pos
	body.global_rotation = world_rotation
	body.collision_layer = LevelConfig.MASK_WALLS
	body.collision_mask = LevelConfig.MASK_BALL | LevelConfig.MASK_PINS
	body.z_as_relative = false
	body.z_index = LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES + 50
	body.add_to_group(BOSS_PART_GROUP)
	body.set_meta("boss_part_name", part_name)
	body.set_meta("boss_id", boss_id)
	body.set_meta("is_boss_part", true)

	var added_sprite_collision: bool = _add_focus_part_collision_from_sprite(body, part_name, is_head, desired_size)
	var source_part: Node = _get_boss_part_node(part_name, boss_id)
	var copied_visual: bool = false
	if source_part != null and is_instance_valid(source_part):
		copied_visual = _copy_boss_part_collision_and_visual_from_source(body, source_part, desired_size)
	if not copied_visual:
		var collision := CollisionShape2D.new()
		if added_sprite_collision:
			collision = null
		if collision != null:
			if is_head:
				var circle := CircleShape2D.new()
				circle.radius = desired_size.x * 0.5
				collision.shape = circle
			else:
				var rect := RectangleShape2D.new()
				rect.size = desired_size
				collision.shape = rect
			body.add_child(collision)
		var fallback_texture_path: String = LevelConfig.get_boss_head_image_path() if is_head else LevelConfig.get_boss_limb_sprite_path(part_name)
		if ResourceLoader.exists(fallback_texture_path):
			var fallback_texture: Texture2D = load(fallback_texture_path) as Texture2D
			if fallback_texture != null:
				var sprite := Sprite2D.new()
				sprite.name = "Visual"
				sprite.texture = fallback_texture
				sprite.centered = true
				sprite.z_index = 55
				var tex_size: Vector2 = fallback_texture.get_size()
				if tex_size.x > 0.001 and tex_size.y > 0.001:
					sprite.scale = Vector2(desired_size.x / tex_size.x, desired_size.y / tex_size.y)
				body.add_child(sprite)
			else:
				var visual := Polygon2D.new()
				visual.name = "Visual"
				visual.color = Color(0.85, 0.2, 0.2, 0.55)
				visual.z_index = 55
				visual.polygon = _create_circle_polygon(desired_size.x * 0.5, 18) if is_head else _create_rectangle_polygon(desired_size)
				body.add_child(visual)
		else:
			var visual := Polygon2D.new()
			visual.name = "Visual"
			visual.color = Color(0.85, 0.2, 0.2, 0.55)
			visual.z_index = 55
			visual.polygon = _create_circle_polygon(desired_size.x * 0.5, 18) if is_head else _create_rectangle_polygon(desired_size)
			body.add_child(visual)
	if not is_head:
		body.rotation += LevelConfig.get_boss_home_assault_limb_visual_rotation_radians(part_name)
	return body


func _add_focus_part_collision_from_sprite(body: StaticBody2D, part_name: String, is_head: bool, desired_size: Vector2) -> bool:
	if body == null:
		return false
	var texture_path: String = LevelConfig.get_boss_head_image_path() if is_head else LevelConfig.get_boss_limb_sprite_path(part_name)
	if not ResourceLoader.exists(texture_path):
		return false
	var texture: Texture2D = load(texture_path) as Texture2D
	if texture == null:
		return false
	var image: Image = texture.get_image()
	if image == null or image.is_empty():
		return false
	var image_size: Vector2i = image.get_size()
	if image_size.x <= 0 or image_size.y <= 0:
		return false
	var bitmap := BitMap.new()
	bitmap.create_from_image_alpha(image, _get_boss_part_collision_alpha_threshold(part_name, is_head))
	var alpha_polys: Array = bitmap.opaque_to_polygons(Rect2i(Vector2i.ZERO, image_size), 2.0)
	if alpha_polys.is_empty():
		return false
	var added: bool = false
	for alpha_poly_any in alpha_polys:
		if not (alpha_poly_any is PackedVector2Array):
			continue
		var alpha_poly: PackedVector2Array = alpha_poly_any
		if alpha_poly.size() < 3:
			continue
		var local_collision_poly := PackedVector2Array()
		var mirror_x: bool = (not is_head and (part_name == "left_leg" or part_name == "right_leg"))
		var collision_rotation_radians: float = 0.0
		if not is_head and mirror_x:
			collision_rotation_radians = _get_leg_hit_collision_rotation_radians(part_name)
		for tex_point in alpha_poly:
			var normalized_x: float = tex_point.x / float(image_size.x)
			if mirror_x:
				normalized_x = 1.0 - normalized_x
			var local_point := Vector2(
				(normalized_x - 0.5) * desired_size.x,
				(tex_point.y / float(image_size.y) - 0.5) * desired_size.y
			)
			if absf(collision_rotation_radians) > 0.0001:
				local_point = local_point.rotated(collision_rotation_radians)
			local_collision_poly.append(local_point)
		if local_collision_poly.size() < 3:
			continue
		var collision := CollisionPolygon2D.new()
		collision.name = "SpriteCollision"
		collision.polygon = local_collision_poly
		collision.disabled = false
		body.add_child(collision)
		added = true
	return added


func _get_leg_hit_collision_rotation_radians(part_name: String) -> float:
	if _main != null and _main._current_phase == LevelConfig.PHASE_GRAND_MAP:
		return LevelConfig.get_grand_map_boss_leg_hit_collision_rotation_radians(part_name)
	return LevelConfig.get_boss_home_assault_leg_hit_collision_rotation_radians(part_name)


func _get_boss_part_collision_alpha_threshold(part_name: String, is_head: bool) -> float:
	if is_head:
		return 0.16
	var clean_name: String = String(part_name).strip_edges().to_lower()
	if clean_name == "left_leg" or clean_name == "right_leg":
		# Legs contain soft-edge alpha and antialiasing near silhouette boundaries.
		# Use a stricter threshold so collision tracks visibly solid pixels only.
		return 0.18
	if clean_name == "left_arm" or clean_name == "right_arm":
		return 0.28
	return 0.22


func _copy_boss_part_collision_and_visual_from_source(target_body: StaticBody2D, source_part: Node, desired_size: Vector2) -> bool:
	if target_body == null or source_part == null:
		return false
	var source_bounds: Rect2 = _compute_collision_object_bounds(source_part)
	if source_bounds.size.x <= 0.001 or source_bounds.size.y <= 0.001:
		source_bounds = _compute_source_canvas_item_bounds(source_part)
	if source_bounds.size.x <= 0.001 or source_bounds.size.y <= 0.001:
		return false
	var scale_factor: float = minf(desired_size.x / source_bounds.size.x, desired_size.y / source_bounds.size.y)
	scale_factor = maxf(scale_factor, 0.01)
	target_body.scale = Vector2.ONE * scale_factor

	var source_clone: Node = source_part.duplicate(Node.DUPLICATE_USE_INSTANTIATION | Node.DUPLICATE_GROUPS)
	if source_clone == null:
		return false
	if source_clone is Node2D:
		var source_clone_2d: Node2D = source_clone as Node2D
		source_clone_2d.position = Vector2.ZERO
		source_clone_2d.rotation = 0.0
		source_clone_2d.scale = Vector2.ONE
	_disable_collision_for_visual_clone(source_clone)
	target_body.add_child(source_clone)
	if target_body.get_child_count() <= 0:
		return false
	return true


func _disable_collision_for_visual_clone(node: Node) -> void:
	if node == null:
		return
	if node is CollisionObject2D:
		var collision_node: CollisionObject2D = node as CollisionObject2D
		collision_node.collision_layer = 0
		collision_node.collision_mask = 0
	for child_any in node.get_children():
		_disable_collision_for_visual_clone(child_any as Node)


func _clone_boss_part_visual_subtree(source: Node) -> Node:
	if source == null or not is_instance_valid(source):
		return null
	var allow_self: bool = (
		source is Node2D
		or source is CollisionShape2D
		or source is CollisionPolygon2D
		or source is CanvasItem
	)
	if not allow_self:
		return null

	# Preserve render hierarchy/transforms from source parts while avoiding gameplay object trees.
	var clone_flags: int = Node.DUPLICATE_USE_INSTANTIATION
	var cloned: Node = source.duplicate(clone_flags)
	if cloned == null:
		return null

	for cloned_child_any in cloned.get_children():
		var cloned_child: Node = cloned_child_any
		cloned.remove_child(cloned_child)
		cloned_child.free()

	var copied_descendant: bool = false
	for child_any in source.get_children():
		var child: Node = child_any
		var child_clone: Node = _clone_boss_part_visual_subtree(child)
		if child_clone != null:
			cloned.add_child(child_clone)
			copied_descendant = true

	var is_direct_visual: bool = (
		source is CollisionShape2D
		or source is CollisionPolygon2D
		or source is CanvasItem
	)
	if not is_direct_visual and not copied_descendant:
		return null
	return cloned


func _compute_source_canvas_item_bounds(node: Node) -> Rect2:
	if node == null or not is_instance_valid(node):
		return Rect2()
	var merged := Rect2()
	var has_bounds: bool = false
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is CanvasItem and cur.has_method("get_rect"):
			var rect_any: Variant = cur.call("get_rect")
			if rect_any is Rect2:
				var local_rect: Rect2 = rect_any
				if local_rect.size.x > 0.001 and local_rect.size.y > 0.001:
					var xf: Transform2D = (cur as CanvasItem).get_global_transform_with_canvas()
					var p0: Vector2 = xf * local_rect.position
					var p1: Vector2 = xf * (local_rect.position + Vector2(local_rect.size.x, 0.0))
					var p2: Vector2 = xf * (local_rect.position + local_rect.size)
					var p3: Vector2 = xf * (local_rect.position + Vector2(0.0, local_rect.size.y))
					var min_v: Vector2 = Vector2(minf(minf(p0.x, p1.x), minf(p2.x, p3.x)), minf(minf(p0.y, p1.y), minf(p2.y, p3.y)))
					var max_v: Vector2 = Vector2(maxf(maxf(p0.x, p1.x), maxf(p2.x, p3.x)), maxf(maxf(p0.y, p1.y), maxf(p2.y, p3.y)))
					var world_rect := Rect2(min_v, max_v - min_v)
					if not has_bounds:
						merged = world_rect
						has_bounds = true
					else:
						merged = merged.merge(world_rect)
		for child_any in cur.get_children():
			stack.append(child_any)
	return merged if has_bounds else Rect2()


func _create_rectangle_polygon(size: Vector2) -> PackedVector2Array:
	var half: Vector2 = size * 0.5
	return PackedVector2Array([
		Vector2(-half.x, -half.y),
		Vector2(half.x, -half.y),
		Vector2(half.x, half.y),
		Vector2(-half.x, half.y)
	])


func _create_circle_polygon(radius: float, points: int = 18) -> PackedVector2Array:
	var poly := PackedVector2Array()
	var count: int = maxi(8, points)
	for i in range(count):
		var angle: float = TAU * float(i) / float(count)
		poly.append(Vector2(cos(angle), sin(angle)) * radius)
	return poly



func _get_all_boss_part_nodes(part_name: String, boss_id: int = -1) -> Array[Node]:
	var nodes: Array[Node] = []
	var live_node: Node = _get_boss_part_node(part_name, boss_id)
	if live_node != null and is_instance_valid(live_node):
		nodes.append(live_node)
	# Include the elevated sprite body in normal head-hit disable/hide logic.
	# Otherwise the pending overlay could keep bouncing the ball after death.
	if part_name == "head" and _main != null and is_instance_valid(_main.provinces_root):
		var pending_root: Node = _main.provinces_root.get_node_or_null(FRIENDLY_BOSS_PENDING_OVERLAY_ROOT_NAME)
		if pending_root != null:
			for child in pending_root.get_children():
				if child is CollisionObject2D and bool(child.get_meta("is_friendly_boss_invader_sprite_body", false)):
					if boss_id < 0 or int(child.get_meta("boss_id", -1)) == boss_id:
						nodes.append(child)
	if _main == null or not is_instance_valid(_main.obstacles_root):
		return nodes
	for child_any in _main.obstacles_root.get_children():
		var child: Node = child_any
		if child == null or not is_instance_valid(child):
			continue
		if not bool(child.get_meta("is_boss_part", false)):
			continue
		if String(child.get_meta("boss_part_name", "")).strip_edges() != part_name:
			continue
		var node_boss_id: int = int(child.get_meta("boss_id", -1))
		if boss_id >= 0 and node_boss_id >= 0 and node_boss_id != boss_id:
			continue
		if not nodes.has(child):
			nodes.append(child)
	return nodes


func _set_boss_part_destroyed_visual(part_name: String, destroyed: bool, boss_id: int = -1) -> void:
	var nodes: Array[Node] = _get_all_boss_part_nodes(part_name, boss_id)
	if nodes.is_empty():
		_boss_debug_log("No nodes found for destroyed toggle part=%s boss_id=%d destroyed=%s." % [part_name, boss_id, str(destroyed)])
		return
	_boss_debug_log("Applying destroyed toggle part=%s boss_id=%d destroyed=%s nodes=%d." % [part_name, boss_id, str(destroyed), nodes.size()])

	for node in nodes:
		node.set_meta("boss_destroyed", destroyed)

		if node is CollisionObject2D:
			(node as CollisionObject2D).collision_layer = 0 if destroyed else LevelConfig.MASK_WALLS
			(node as CollisionObject2D).collision_mask = 0 if destroyed else LevelConfig.MASK_BALL | LevelConfig.MASK_PINS

		_set_collision_descendants_disabled(node, destroyed)

		var swing_root: Node = node.get_node_or_null("SwingRoot")
		if swing_root != null and is_instance_valid(swing_root):
			for child in swing_root.get_children():
				if child is CanvasItem:
					(child as CanvasItem).modulate.a = 0.0 if destroyed else 1.0
		elif node is CanvasItem:
			(node as CanvasItem).modulate.a = 0.0 if destroyed else 1.0

		if destroyed:
			node.set_deferred("visible", false)
		else:
			node.set_deferred("visible", true)



func _set_collision_descendants_disabled(node: Node, disabled: bool) -> void:
	if node == null or not is_instance_valid(node):
		return
	for child in node.get_children():
		if child is CollisionShape2D:
			(child as CollisionShape2D).disabled = disabled
		elif child is CollisionPolygon2D:
			(child as CollisionPolygon2D).disabled = disabled
		elif child is Area2D:
			(child as Area2D).monitoring = not disabled
		_set_collision_descendants_disabled(child, disabled)

func _resolve_pending_boss_part_hit_immediately() -> void:
	if _main == null or _main.boss_system == null:
		return
	var pending_hits: Array[Dictionary] = _parse_pending_boss_part_hit_tokens(String(_main._pending_boss_part_hit))
	if pending_hits.is_empty():
		return
	_boss_debug_log("Resolving pending boss hits (%d): %s." % [pending_hits.size(), String(_main._pending_boss_part_hit)])
	_main._pending_boss_part_hit = ""
	var status_lines: Array[String] = []
	for pending_hit_info in pending_hits:
		var pending_part_hit: String = String(pending_hit_info.get("part_name", "")).strip_edges()
		if pending_part_hit == "":
			continue
		var pending_boss_id: int = int(pending_hit_info.get("boss_id", -1))
		if pending_boss_id < 0 and _main.boss_system.has_method("get_primary_boss_id"):
			pending_boss_id = int(_main.boss_system.get_primary_boss_id())
		if pending_boss_id < 0:
			continue
		if _main._current_phase != LevelConfig.PHASE_GRAND_MAP:
			_main._engagement_boss_part_hits = int(_main._engagement_boss_part_hits) + 1
		var hit_result: Dictionary = _main.boss_system.register_part_hit(pending_part_hit, pending_boss_id)
		if _main._current_phase != LevelConfig.PHASE_GRAND_MAP and bool(hit_result.get("boss_killed", false)):
			var killed_id: int = int(hit_result.get("boss_id", pending_boss_id))
			if killed_id >= 0 and not _main.boss_system.is_friendly_boss(killed_id) and _main.boss_system.get_boss_home_province_id(killed_id) == int(_main.get("_active_engagement_province_id")):
				_main._engagement_boss_killed_by_part_hit = true
		_boss_debug_log("Hit registered part=%s boss_id=%d result=%s." % [pending_part_hit, pending_boss_id, str(hit_result)])
		var resolved_part_name: String = String(hit_result.get("part", pending_part_hit)).strip_edges()
		var resolved_boss_id: int = int(hit_result.get("boss_id", pending_boss_id))
		if _main._current_phase != LevelConfig.PHASE_GRAND_MAP and not bool(hit_result.get("part_destroyed", false)):
			_trigger_boss_part_hit_flash(resolved_part_name, resolved_boss_id)
		if _main.boss_system.has_method("make_hit_status_text"):
			var hit_text: String = String(_main.boss_system.make_hit_status_text(hit_result)).strip_edges()
			if hit_text != "":
				status_lines.append(hit_text)
			if _main._current_phase == LevelConfig.PHASE_GRAND_MAP:
				sync_boss_home_province_stats_for_boss(resolved_boss_id)
				replay_grand_map_boss_part_hit_visual_only(resolved_part_name, resolved_boss_id, hit_result)
				if _main.has_method("_queue_grand_map_boss_part_hit_screenshot"):
					_boss_debug_log("Queueing grand map screenshot for part=%s boss_id=%d." % [resolved_part_name, resolved_boss_id])
					_main.call("_queue_grand_map_boss_part_hit_screenshot", "%d_%s" % [resolved_boss_id, resolved_part_name])
			else:
				refresh_live_boss_map_presentation()
				if int(_main.get("_active_engagement_province_id")) >= 0 and _main.has_method("_queue_engagement_boss_part_hit_screenshot"):
					_boss_debug_log("Queueing engagement screenshot for part=%s boss_id=%d." % [resolved_part_name, resolved_boss_id])
					_main.call("_queue_engagement_boss_part_hit_screenshot", "%d_%s" % [resolved_boss_id, resolved_part_name])
		if bool(hit_result.get("part_destroyed", false)):
			_hide_boss_part_visual_immediately(resolved_part_name, resolved_boss_id)
			call_deferred("_set_boss_part_destroyed_visual", resolved_part_name, true, resolved_boss_id)
		if bool(hit_result.get("boss_killed", false)):
			_boss_debug_log("Boss killed by pending hit boss_id=%d." % int(hit_result.get("boss_id", pending_boss_id)))
			if _main._current_phase == LevelConfig.PHASE_GRAND_MAP:
				_on_boss_killed_from_grand_map(int(hit_result.get("boss_id", pending_boss_id)))
	if not status_lines.is_empty():
		var existing_status_text: String = String(_main.get("_pending_boss_damage_status_text")).strip_edges()
		var damage_status_text: String = "\n".join(status_lines)
		if existing_status_text != "":
			_main.set("_pending_boss_damage_status_text", "%s\n%s" % [existing_status_text, damage_status_text])
		else:
			_main.set("_pending_boss_damage_status_text", damage_status_text)


func _hide_boss_part_visual_immediately(part_name: String, boss_id: int = -1) -> void:
	var nodes: Array[Node] = _get_all_boss_part_nodes(part_name, boss_id)
	_boss_debug_log("Immediate hide for part=%s boss_id=%d nodes=%d." % [part_name, boss_id, nodes.size()])
	for node in nodes:
		node.set_meta("boss_destroyed", true)
		var swing_root: Node = node.get_node_or_null("SwingRoot")
		if swing_root != null and is_instance_valid(swing_root):
			for child in swing_root.get_children():
				if child is CanvasItem:
					(child as CanvasItem).modulate.a = 0.0
		elif node is CanvasItem:
			(node as CanvasItem).modulate.a = 0.0
		if bool(node.get_meta("is_friendly_boss_invader_sprite_body", false)):
			if node is CollisionObject2D:
				(node as CollisionObject2D).collision_layer = 0
				(node as CollisionObject2D).collision_mask = 0
			_set_collision_descendants_disabled(node, true)
		node.visible = false


func _find_live_province_node_by_id(province_id: int) -> Node2D:
	if _main == null or not is_instance_valid(_main.provinces_root):
		return null
	for province_node_any in _main.provinces_root.get_children():
		var province_node: Node = province_node_any
		if not is_instance_valid(province_node):
			continue
		if String(province_node.name) == BOSS_VISUAL_ROOT_NAME:
			continue
		if not province_node.has_meta("province_data"):
			continue
		var meta_data: Dictionary = province_node.get_meta("province_data")
		if int(meta_data.get("id", -1)) == province_id:
			return province_node as Node2D
	return null


func _on_boss_part_body_entered(body: Node, part_name: String, boss_id: int = -1, source_part: Node = null) -> void:
	if _main == null or _main.boss_system == null:
		return
	# A sensor signal emitted just before a refresh must not resurrect hits from
	# the hidden overlapping geometry of an invading friendly boss.
	if is_instance_valid(source_part) and bool(source_part.get_meta("is_friendly_boss_pending_duplicate", false)):
		return
	if _main.state != _main.GameState.BALL_IN_FLIGHT:
		_boss_debug_log("Ignoring boss contact part=%s boss_id=%d: state=%s." % [part_name, boss_id, str(_main.state)])
		return
	if _main._current_phase != LevelConfig.PHASE_GRAND_MAP:
		_boss_debug_log("Ignoring boss contact part=%s boss_id=%d: phase=%s." % [part_name, boss_id, String(_main._current_phase)])
		return
	if not is_instance_valid(body):
		return
	if body != _main.ball:
		_boss_debug_log("Ignoring boss contact part=%s boss_id=%d: collider was not main ball." % [part_name, boss_id])
		return
	_boss_debug_log("Accepting boss contact part=%s boss_id=%d; queueing hit." % [part_name, boss_id])
	_queue_boss_part_hit_from_contact(part_name, boss_id, body)


func _on_boss_killed_from_grand_map(boss_id: int = -1) -> void:
	# A grand-map kill is never a conquest. Cancel a now-invalid boss duel
	# without touching the ordinary garrison or the friendly boss's pool.
	if _main == null or _main.boss_system == null or _main.province_system == null:
		return
	var home_id: int = int(_main.boss_system.get_boss_home_province_id(boss_id))
	var home_idx: int = _main.province_system.find_persistence_index_by_id(home_id)
	if home_idx < 0:
		return
	var home_state: Dictionary = _main._province_persistence[home_idx]
	home_state["is_boss_home"] = false
	if int(home_state.get("friendly_boss_defending_enemy_boss_id", -1)) == boss_id:
		home_state["friendly_boss_invasion_pending"] = false
		home_state["friendly_boss_invading_troops"] = 0
		home_state["friendly_boss_invader_id"] = -1
		home_state["friendly_boss_defending_enemy_boss_id"] = -1
		home_state["friendly_boss_invasion_started_turn"] = -1
	_boss_debug_log("Boss %d defeated at province %d; regular garrison, buildings and ownership preserved." % [boss_id, home_id])
	_apply_persistence_visuals_or_defer_until_previews_finish()
