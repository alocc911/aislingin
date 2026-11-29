extends Node2D
"""
Main coordinator for Sunny Slopes.

Owns shared runtime state, scene references, helper setup, and top-level
loop/orchestration. Gameplay subsystems live in the helper scripts.

NEW MULTI-FACTION ENEMY SYSTEM (March 2026):
- ENEMY_FACTION_COUNT (set in LevelConfig.gd) controls how many enemy factions exist by default; pre-level debug can override via runtime.
- When > 1, enemy provinces of DIFFERENT factions will invade each other on the Grand Map
  using the exact rules you specified: 1-for-1 troop attrition first, then surviving invaders
  destroy buildings (1 troop = 1/3 building floored), full conquest switches faction and gives
  2 buildings + leftover troops.
- Same-faction enemies treat each other as friendly (no invasion).
- Player conquest always turns any enemy province friendly (faction cleared).
- All other logic (pins, ball, camera, UI, etc.) is completely unchanged.

UNIFIED ENGAGEMENTS (March 2026):
- All offensive / defensive / neutral logic removed.
- Every engagement now goes through EngagementResolver.resolve_engagement() with a clean input dict.
- Player results (downed troops + destroyed buildings) + province context determine everything deterministically.
- Non-player invasions still use the exact same 1-for-1 + building damage rules.
"""

const LevelConfig = preload("res://scripts/LevelConfig.gd")
const LevelGenerator = preload("res://scripts/LevelGenerator.gd")
const MapDiagnostics = preload("res://scripts/MapDiagnostics.gd")
const MainLevelFlowScript = preload("res://scripts/MainLevelFlow.gd")
const ProvinceSystemScript = preload("res://scripts/ProvinceSystem.gd")
const ProvinceHistoryScript = preload("res://scripts/ProvinceHistory.gd")
const EnemyTurnSystemScript = preload("res://scripts/EnemyTurnSystem.gd")
const EngagementResolverScript = preload("res://scripts/EngagementResolver.gd")
const InputControllerScript = preload("res://scripts/InputController.gd")
const CameraControllerScript = preload("res://scripts/CameraController.gd")
const BossSystemScript = preload("res://scripts/BossSystem.gd")
const MainUIBridgeScript = preload("res://scripts/MainUIBridge.gd")
const TutorialGuideScript = preload("res://scripts/TutorialGuide.gd")
const PerformanceDiagnosticsScript = preload("res://scripts/PerformanceDiagnostics.gd")
const CutsceneLibraryScript = preload("res://scripts/CutsceneLibrary.gd")
const RunConfig = preload("res://scripts/RunConfig.gd")
const FreeplayWorld = preload("res://scripts/FreeplayWorld.gd")

@onready var camera_2d: Camera2D = $Camera2D
@onready var zones_root: Node2D = $World/Zones
@onready var obstacles_root: Node2D = $World/Obstacles
@onready var pins_root: Node2D = $World/Pins
@onready var provinces_root: Node2D = $World/Provinces
@onready var ball_holder: Node2D = $World/BallHolder
@onready var ui = $UIOverlay
@onready var bounds_root: Node2D = $World/Bounds
@onready var wall_top: StaticBody2D = $World/Bounds/WallTop
@onready var wall_bottom: StaticBody2D = $World/Bounds/WallBottom
@onready var wall_left: StaticBody2D = $World/Bounds/WallLeft
@onready var wall_right: StaticBody2D = $World/Bounds/WallRight
@onready var wall_top_shape: CollisionShape2D = $World/Bounds/WallTop/CollisionShape2D
@onready var wall_bottom_shape: CollisionShape2D = $World/Bounds/WallBottom/CollisionShape2D
@onready var wall_left_shape: CollisionShape2D = $World/Bounds/WallLeft/CollisionShape2D
@onready var wall_right_shape: CollisionShape2D = $World/Bounds/WallRight/CollisionShape2D
@onready var playable_edge_line: Line2D = $World/Bounds/PlayableEdgeLine

const GLOBAL_BACKGROUND_BACKDROP_NAME: String = "GlobalBackgroundBackdrop"
const OWNERSHIP_PERSISTENCE_SCHEMA_VERSION: int = 2
const OWNERSHIP_PERSISTENCE_SCHEMA_VERSION_LEGACY: int = 1

var aim_line: Line2D
var projection_line: Line2D
var preview_ball: RigidBody2D = null
var ball: RigidBody2D = null

enum GameState { GRAND_MAP, DRAGGING, BALL_IN_FLIGHT, ENGAGEMENT, LEVEL_END, GAME_OVER }
enum DragSource { NONE, TOUCH, MOUSE }

var state: GameState = GameState.GRAND_MAP
var drag_source: DragSource = DragSource.NONE
var is_paused: bool = false
var performance_diagnostics: CanvasLayer = null

var level_index: int = 1
var map_seed: int = 0
var turn_number: int = 1
var _grand_map_generation_level: int = 1
var gold_balance: int = 0

var campaign_level_progress: int = 1
var campaign_selected_level_mode: String = LevelConfig.CAMPAIGN_LEVEL_MODE_EASY
var campaign_last_completed_level_mode: String = ""
var campaign_total_cleared_levels: int = 0
var campaign_total_easy_clears: int = 0
var campaign_total_hard_clears: int = 0
var campaign_total_boss_progress_steps: int = 0
var campaign_enemy_troop_level_bonus_total: int = 0
var campaign_debug_bonus_gold_per_turn: int = 0
var campaign_boss_defensive_bonus_map: Dictionary = {}
var campaign_boss_offensive_bonus_map: Dictionary = {}
var campaign_between_level_summary_text: String = ""
var campaign_permanent_upgrade_points_unspent: int = 0
var campaign_permanent_upgrade_discount_map: Dictionary = {}
var _post_tutorial_cutscene_has_played: bool = false
var _seen_cutscene_ids: Dictionary = {}
var _awaiting_campaign_level_mode_choice: bool = false
var _awaiting_pre_level_debug_config_choice: bool = false
var _pending_campaign_level_choice_summary_text: String = ""
var _pending_campaign_upgrade_summary_text: String = ""
var _pending_campaign_upgrade_previous_level: int = 1
var _campaign_level_boss_spawn_committed: bool = false

var bigger_count: int = 0
var heavier_count: int = 0
var poison_count: int = 0
var wind_control_decrease_mode: bool = false
var forcefield_count: int = 0
var magnet_count: int = 0

var permanent_bigger_count: int = 0
var permanent_heavier_count: int = 0
var permanent_poison_count: int = 0
var permanent_forcefield_count: int = 0
var permanent_magnet_count: int = 0
var _economy_initialized_turn: int = -1

var dragging: bool = false
var drag_pointer_id: int = -1
var drag_anchor_world: Vector2 = Vector2.ZERO
var drag_current_world: Vector2 = Vector2.ZERO
var _mouse_drag_start_screen: Vector2 = Vector2.ZERO
var _mouse_drag_start_msec: int = 0

const MIN_DRAG_THRESHOLD_PIXELS: float = 18.0
const WALL_GRACE_SECONDS: float = 0.28
const SETTLE_DELAY_SECONDS: float = 2.0
const PINS_UI_REFRESH_INTERVAL: float = 0.12
const IDLE_MAP_THROTTLE_INTERVAL_SECONDS: float = 0.12

var _last_move_time: float = 0.0
var _is_auto_charging: bool = false
var _wall_grace_end_time: float = 0.0
var _drag_pending: bool = false
var _drag_potential_start_screen: Vector2 = Vector2.ZERO
var _last_drag_screen_pos: Vector2 = Vector2.ZERO
var _virtual_screen_pos: Vector2 = Vector2.ZERO
var _final_launch_radius: float = 0.0
var _final_launch_velocity: Vector2 = Vector2.ZERO
var _preview_radius: float = 0.0
var _preview_velocity: Vector2 = Vector2.ZERO

var rest_timer: float = 1.0
var settle_timer: float = 2.0
var flight_timer: float = 8.0
var _pins_ui_accum: float = 0.0
var _idle_map_throttle_accum: float = 0.0
var _ui_low_motion_applied: bool = false

var generator: LevelGenerator
var level_flow = null
var province_system = null
var enemy_turn_system = null
var engagement_resolver = null
var input_controller = null
var camera_controller = null
var boss_system = null
var ui_bridge = null
var tutorial_guide: RefCounted = null
var _opening_gameplay_tutorial_session_started: bool = false
var _opening_gameplay_tutorial_session_consumed: bool = false

var _shake_amount: float = 0.0
var _shake_timer: float = 0.0

var _initial_pin_count: int = 0
var _engagement_actual_troops: int = 0
var _capital_province_id: int = -1
var _player_province_held_since: Dictionary = {}
var _browser_save_load_callback: JavaScriptObject = null
var _current_phase: String = "grand_map"
var _hit_location: String = ""

var camera_pan_offset: Vector2 = Vector2.ZERO
var current_camera_zoom: float = 1.0
var _saved_grand_map_pan_offset: Vector2 = Vector2.ZERO
var _saved_grand_map_zoom: float = 1.0
var _has_saved_grand_map_camera: bool = false
var pan_dragging: bool = false
var pan_drag_start_screen: Vector2 = Vector2.ZERO
var pan_drag_start_offset: Vector2 = Vector2.ZERO
var pan_drag_pointer_ids: Array[int] = []
var pan_drag_pointer_positions: Dictionary = {}
var _grand_map_fit_zoom: float = 0.0
var _auto_engagement_preview_queue: Array[Dictionary] = []
var _auto_engagement_preview_running: bool = false
var _auto_engagement_preview_visual_baseline: Dictionary = {}
var _auto_engagement_preview_visual_baseline_restored: bool = false
var _canceled_auto_engagement_preview_province_ids: Dictionary = {}
var _grand_map_auto_engagement_visuals_enabled: bool = true
var _automated_turn_resolution_depth: int = 0
var _automated_turn_visual_flush_pending: bool = false
var _skip_to_end_visual_flush_pending: bool = false
var _global_background_backdrop_seed: int = -1
var _global_background_backdrop_freeplay: bool = false
var _construction_build_mode_enabled: bool = false
var _boss_clash_preview_queue: Array[Dictionary] = []
var _boss_clash_preview_running: bool = false
var _grand_map_refresh_pending_after_previews: bool = false
var _grand_map_turn_refresh_serial: int = 0
var _current_wall_center_half_extents: Vector2 = LevelConfig.WORLD_HALF_EXTENTS
var _current_playable_half_extents: Vector2 = LevelConfig.WORLD_HALF_EXTENTS - Vector2(LevelConfig.WORLD_WALL_THICKNESS * 0.5, LevelConfig.WORLD_WALL_THICKNESS * 0.5)
var _last_touch_distance: float = 0.0
var _last_touch_midpoint: Vector2 = Vector2.ZERO
var _camera_follow_active: bool = false
var _total_active_touches: int = 0
var _post_launch_input_lock_until: float = 0.0
var _right_mouse_pan_active: bool = false
var _input_locked_until: float = 0.0

var _destroyed_buildings_this_level: int = 0
var _destroyed_building_entries_this_level: Array[Dictionary] = []
var _engagement_initial_buildings: int = 0

var _poison_live_touched_pins: Dictionary = {}
var _poison_probe_ball_instance_id: int = -1
var _poison_probe_last_ball_pos: Vector2 = Vector2.ZERO
var _poison_probe_has_last_ball_pos: bool = false
var _active_pin_scan_cache: Array = []
var _active_pin_scan_cache_dirty: bool = true
var _magnet_placement_armed: bool = false

var _province_persistence: Array[Dictionary] = []
var _province_persistence_schema_version: int = OWNERSHIP_PERSISTENCE_SCHEMA_VERSION
const FRIENDLY_MARCH_THRESHOLD: int = LevelConfig.FRIENDLY_MARCH_THRESHOLD
const ENEMY_MARCH_THRESHOLD: int = LevelConfig.ENEMY_MARCH_THRESHOLD
const BOSS_MARCH_THRESHOLD: int = LevelConfig.BOSS_MARCH_THRESHOLD
const ENEMY_MARCH_LEAVE_BEHIND: int = LevelConfig.ENEMY_MARCH_LEAVE_BEHIND
const INVASION_BUILDING_DAMAGE_TROOPS_PER_POINT: int = 3

var _friendly_march_threshold: int = FRIENDLY_MARCH_THRESHOLD
var _enemy_march_threshold: int = ENEMY_MARCH_THRESHOLD
var _boss_march_threshold: int = BOSS_MARCH_THRESHOLD
# A destination that receives troops cannot send troops again during this turn.
var _troop_arrival_locks: Dictionary = {}
var _player_troop_order_phase_active: bool = true

var _locked_province_id_after_win: int = -1
var _active_engagement_province_id: int = -1

var _last_ball_end_world_pos: Vector2 = Vector2.ZERO
var _has_last_ball_end_world_pos: bool = false
var _last_ball_end_reason: String = ""
var _campaign_transition_in_progress: bool = false
var _pending_campaign_completion_status_text: String = ""
var _pending_campaign_victory_cutscene_summary_text: String = ""
var _campaign_loop_depth: int = 0
var _awaiting_campaign_upgrade_choice: bool = false
var _pending_boss_part_hit: String = ""
var _engagement_pending_boss_hits_baseline: int = 0
var _engagement_boss_part_hits: int = 0
var _pending_boss_damage_status_text: String = ""
var _last_boss_part_resolution_killed: bool = false
var _engagement_boss_killed_by_part_hit: bool = false
var _pending_boss_grand_map_shot_status_lines: Array[String] = []
var _boss_home_assault_active: bool = false
var _boss_home_assault_province_id: int = -1
var _boss_home_assault_troop_count: int = 0
var _skip_to_end_running: bool = false
var _skip_to_end_cancel_requested: bool = false
var _skip_to_end_suppress_terminal_resolution: bool = false
const SKIP_TO_END_TRACE_LOG_PATH: String = "user://skip_to_end_trace.log"
const BUG_REPORT_LOG_PATH: String = "user://bug_reports.log"
const BUG_RING_BUFFER_MAX_EVENTS: int = 240

# Legacy flags kept for smooth transition (will be removed after full rollout)
var _awaiting_engagement_summary_ack: bool = false
var _pending_post_summary_status_text: String = ""
var _pending_post_summary_lock_province_id: int = -1
var _pending_post_summary_enemy_turns: int = 0
var _pending_post_summary_skip_province_id: int = -1
var _pending_post_summary_preexisting_invaded_ids: Array[int] = []
var _friendly_boss_assist_phase_active: bool = false
var _friendly_boss_assist_province_id: int = -1
var _bug_black_box_events: Array[Dictionary] = []
var _friendly_boss_debug_turns: Array[Dictionary] = []
var _friendly_boss_debug_tick_counter: int = 0
var _troop_debug_turns: Array[Dictionary] = []
var _troop_debug_tick_counter: int = 0
var _troop_debug_previous_end_snapshot: Dictionary = {}


func get_friendly_march_threshold() -> int:
	return maxi(1, _friendly_march_threshold)


func get_enemy_march_threshold() -> int:
	return maxi(1, _enemy_march_threshold)


func get_boss_march_threshold() -> int:
	return maxi(1, _boss_march_threshold)


func _reset_march_thresholds_to_defaults() -> void:
	_friendly_march_threshold = FRIENDLY_MARCH_THRESHOLD
	_enemy_march_threshold = ENEMY_MARCH_THRESHOLD
	_boss_march_threshold = BOSS_MARCH_THRESHOLD


func get_player_march_threshold_ui_state(province_id: int = -1) -> Dictionary:
	var authority: Dictionary = {}
	if province_system != null and province_system.has_method("get_player_march_threshold_authority"):
		var authority_any: Variant = province_system.call("get_player_march_threshold_authority", province_id)
		if authority_any is Dictionary:
			authority = authority_any
	return {
		"friendly": get_friendly_march_threshold(),
		"enemy": get_enemy_march_threshold(),
		"boss": get_boss_march_threshold(),
		"can_set": bool(authority.get("can_set", false)),
		"status": String(authority.get("status", "Upgrade Home Cave to set march thresholds."))
	}


func _on_province_march_thresholds_requested(province_id: int, friendly_threshold: int, enemy_threshold: int, boss_threshold: int) -> void:
	if province_system == null or not province_system.has_method("get_player_march_threshold_authority"):
		if ui_bridge != null:
			ui_bridge.ui_set_status("March threshold controls unavailable.")
		return
	var authority_any: Variant = province_system.call("get_player_march_threshold_authority", province_id)
	var authority: Dictionary = authority_any if authority_any is Dictionary else {}
	if not bool(authority.get("can_set", false)):
		if ui_bridge != null:
			ui_bridge.ui_set_status(String(authority.get("status", "March threshold controls locked.")))
		_refresh_province_economy_debug_popup(province_id)
		return
	_friendly_march_threshold = maxi(1, friendly_threshold)
	_enemy_march_threshold = maxi(1, enemy_threshold)
	_boss_march_threshold = maxi(1, boss_threshold)
	if ui_bridge != null:
		ui_bridge.ui_set_status("March thresholds set: friendly %d, enemy %d, boss %d." % [_friendly_march_threshold, _enemy_march_threshold, _boss_march_threshold])
	_refresh_province_economy_debug_popup(province_id)


func get_enemy_march_leave_behind() -> int:
	return maxi(0, ENEMY_MARCH_LEAVE_BEHIND)


func record_black_box_event(event_name: String, details: Dictionary = {}) -> void:
	var entry: Dictionary = {
		"t_ms": Time.get_ticks_msec(),
		"event": event_name,
		"state": int(state),
		"phase": String(_current_phase),
		"turn": turn_number,
		"level": level_index,
		"details": details.duplicate(true)
	}
	_bug_black_box_events.append(entry)
	if _bug_black_box_events.size() > BUG_RING_BUFFER_MAX_EVENTS:
		_bug_black_box_events.remove_at(0)


func _vec2_to_array(v: Vector2) -> Array:
	return [snappedf(v.x, 0.001), snappedf(v.y, 0.001)]


func _build_ghost_replay_frames() -> Array[Dictionary]:
	var frames: Array[Dictionary] = []
	if ball == null or not is_instance_valid(ball):
		return frames
	if not ball.has_method("get_trail_points"):
		return frames
	var trail_variant: Variant = ball.call("get_trail_points")
	if not (trail_variant is Array):
		return frames
	var trail: Array = trail_variant
	if trail.is_empty():
		return frames
	var velocity: Vector2 = ball.linear_velocity
	var angular_velocity: float = float(ball.angular_velocity)
	for i in range(trail.size()):
		var p_variant: Variant = trail[i]
		if not (p_variant is Vector2):
			continue
		var p: Vector2 = p_variant
		frames.append({
			"i": i,
			"ball_pos": _vec2_to_array(p),
			"ball_linear_velocity": _vec2_to_array(velocity),
			"ball_angular_velocity": snappedf(angular_velocity, 0.001)
		})
	return frames


func _build_ghost_replay_pin_snapshot() -> Array[Dictionary]:
	var pins: Array[Dictionary] = []
	if pins_root == null or not is_instance_valid(pins_root):
		return pins
	for child in pins_root.get_children():
		if child == null or not is_instance_valid(child):
			continue
		if not (child is Node2D):
			continue
		var pin_node: Node2D = child as Node2D
		var standing: bool = false
		if pin_node.has_method("is_standing"):
			standing = bool(pin_node.call("is_standing"))
		pins.append({
			"name": pin_node.name,
			"standing": standing,
			"position": _vec2_to_array(pin_node.global_position),
			"rotation": snappedf(pin_node.global_rotation, 0.001)
		})
	return pins


func _build_replay_token() -> String:
	var payload: Dictionary = {
		"schema_version": 2,
		"mode": "ghost_replay",
		"captured_utc": Time.get_datetime_string_from_system(true, true),
		"session": {
			"seed": map_seed,
			"turn": turn_number,
			"level": level_index,
			"phase": String(_current_phase),
			"state": int(state),
			"gold": gold_balance,
			"upgrades": {
				"bigger": bigger_count,
				"heavier": heavier_count,
				"poison": poison_count,
				"forcefield": forcefield_count,
				"magnet": magnet_count
			}
		},
		"input_events": _bug_black_box_events.duplicate(true),
		"ghost": {
			"ball_frames": _build_ghost_replay_frames(),
			"pin_snapshot": _build_ghost_replay_pin_snapshot()
		}
	}
	return Marshalls.raw_to_base64(JSON.stringify(payload).to_utf8_buffer())


func _build_debug_dump_invariants() -> Array[Dictionary]:
	# Built only on demand. The ordinary game loop incurs no extra checking.
	var issues: Array[Dictionary] = []
	for province in _province_persistence:
		if not (province is Dictionary):
			continue
		var province_id: int = int(province.get("id", -1))
		var troops: int = int(province.get("remaining_troops", 0))
		if troops < 0:
			issues.append({"province_id": province_id, "issue": "negative_garrison", "troops": troops})
		var queue_any: Variant = province.get("construction_queue", [])
		if not (queue_any is Array):
			issues.append({"province_id": province_id, "issue": "invalid_queue_type"})
			continue
		var queue: Array = queue_any
		if queue.size() > 5:
			issues.append({"province_id": province_id, "issue": "queue_over_capacity", "count": queue.size()})
		var saw_auto: bool = false
		for i in range(queue.size()):
			if not (queue[i] is Dictionary):
				issues.append({"province_id": province_id, "issue": "invalid_queue_item", "index": i})
				continue
			var order: Dictionary = queue[i]
			if bool(order.get("automatic_recommendation", false)):
				saw_auto = true
			elif saw_auto:
				issues.append({"province_id": province_id, "issue": "protected_order_after_ai_suffix", "index": i})
			if bool(order.get("prepaid", false)):
				issues.append({"province_id": province_id, "issue": "legacy_prepaid_order", "index": i, "gold": int(order.get("prepaid_gold", 0))})
		var happiness: Dictionary = province.get("happiness", {})
		var food: Dictionary = province.get("food", {})
		if float(food.get("surplus", 0.0)) < 0.0 and (float(happiness.get("natives", 100.0)) < 25.0 or float(happiness.get("outlanders", 100.0)) < 25.0):
			issues.append({"province_id": province_id, "issue": "starvation_and_revolt_risk", "food": food.duplicate(true), "happiness": happiness.duplicate(true)})
	return issues


func _build_data_dump() -> Dictionary:
	var province_summaries: Array[Dictionary] = []
	if province_system != null and province_system.has_method("build_province_management_summary"):
		for province in _province_persistence:
			if province is Dictionary:
				var province_id: int = int(province.get("id", -1))
				if province_id >= 0:
					province_summaries.append(province_system.build_province_management_summary(province_id))
	var march_records: Array = []
	var automated_log: Array = []
	if enemy_turn_system != null:
		if enemy_turn_system.has_method("get_march_diagnostic_records"):
			march_records = enemy_turn_system.get_march_diagnostic_records()
		if enemy_turn_system.has_method("get_automated_engagement_log_lines"):
			automated_log = enemy_turn_system.get_automated_engagement_log_lines()
	return {
		"schema_version": 2,
		"ownership_persistence_schema_version": _province_persistence_schema_version,
		"captured_utc": Time.get_datetime_string_from_system(true, true),
		"build": ProjectSettings.get_setting("application/config/version", "dev"),
		"session": {
			"seed": map_seed,
			"turn": turn_number,
			"level": level_index,
			"phase": String(_current_phase),
			"state": int(state),
			"gold_balance": gold_balance
		},
		"deterministic_replay_token": _build_replay_token(),
		"recent_events": _bug_black_box_events.duplicate(true),
		"save_snapshot": _build_browser_save_payload(),
		"province_summaries": province_summaries,
		"troop_turn_snapshots": _troop_debug_turns.duplicate(true),
		"friendly_boss_turns": _friendly_boss_debug_turns.duplicate(true),
		"march_planning_and_results": march_records,
		"automated_engagement_log": automated_log,
		"current_troop_snapshot": _capture_province_troop_snapshot(),
		"player_control": {
			"capital_id": _capital_province_id,
			"locked_province_after_win": _locked_province_id_after_win,
			"arrivals_locked": _troop_arrival_locks.duplicate(true),
			"active_engagement_province_id": _active_engagement_province_id
		},
		"runtime_diagnostics": _build_debug_dump_invariants(),
		"diagnostic_coverage": {
			"province_events_per_province": 100,
			"happiness_points_per_province": 100,
			"troop_turn_snapshots": 64,
			"march_records": 512,
			"black_box_events": BUG_RING_BUFFER_MAX_EVENTS,
			"note": "Not every prior physics event or queue decision is reconstructible; this export collects only records already retained."
		}
	}


func get_province_persistence_schema_version() -> int:
	return maxi(OWNERSHIP_PERSISTENCE_SCHEMA_VERSION_LEGACY, int(_province_persistence_schema_version))


func set_province_persistence_schema_version(version: int) -> void:
	_province_persistence_schema_version = maxi(OWNERSHIP_PERSISTENCE_SCHEMA_VERSION_LEGACY, int(version))


func _on_map_diagnostics_requested() -> void:
	if _current_phase != LevelConfig.PHASE_GRAND_MAP:
		if ui_bridge != null:
			ui_bridge.ui_set_status("Map diagnostics can be exported while viewing the grand map.")
		return
	var snapshot: Dictionary = {}
	if generator != null and generator.has_method("get_grand_map_diagnostic_snapshot"):
		snapshot = generator.get_grand_map_diagnostic_snapshot()
	var matches_current_map: bool = int(snapshot.get("requested_seed", -1)) == map_seed and int(snapshot.get("level_index", -1)) == _grand_map_generation_level
	if not matches_current_map:
		snapshot = {"schema_version": 1, "generation_trace_available": false, "note": "This map was restored without a generation trace, or uses the fixed tutorial geometry."}
	else:
		snapshot["generation_trace_available"] = true
	var payload: Dictionary = {
		"file_type": "SunnySlopesMapDiagnostics",
		"schema_version": 1,
		"captured_utc": Time.get_datetime_string_from_system(true, true),
		"application_version": String(ProjectSettings.get_setting("application/config/version", "dev")),
		"session": {
			"requested_seed": map_seed,
			"level_index": level_index,
			"map_generation_level": _grand_map_generation_level,
			"turn": turn_number,
			"phase": String(_current_phase)
		},
		"generation": snapshot,
		"live_provinces": MapDiagnostics.capture_live_provinces(provinces_root),
		"outer_wall_bodies": MapDiagnostics.capture_outer_wall_bodies(obstacles_root),
		"terrain_colliders": MapDiagnostics.capture_terrain_colliders(obstacles_root),
		"world_bounds": {
			"half_extents": MapDiagnostics.point(LevelConfig.GRAND_MAP_HALF_EXTENTS),
			"playable_half_extents": MapDiagnostics.point(LevelConfig.GRAND_MAP_PLAYABLE_HALF_EXTENTS)
		}
	}
	var dump_text: String = JSON.stringify(payload, "\t")
	var file_name: String = "sunnyslopes-map-diagnostics-level-%d-seed-%d.json" % [level_index, map_seed]
	if OS.has_feature("web"):
		JavaScriptBridge.download_buffer(dump_text.to_utf8_buffer(), file_name, "application/json")
	else:
		DisplayServer.clipboard_set(dump_text)
	var file: FileAccess = FileAccess.open("user://map_diagnostics_latest.json", FileAccess.WRITE)
	if file != null:
		file.store_string(dump_text)
	if ui_bridge != null:
		ui_bridge.ui_set_status("Map diagnostics exported. Include the JSON file and a screenshot when reporting the issue.")


func _on_data_dump_requested() -> void:
	print("[BugReportFlow][Main] _on_data_dump_requested entered.")
	record_black_box_event("ui_data_dump_requested")
	var dump: Dictionary = _build_data_dump()
	var dump_text: String = JSON.stringify(dump, "\t")
	print("[BugReportFlow][Main] Built data dump; length=%d." % dump_text.length())
	if OS.has_feature("web"):
		JavaScriptBridge.download_buffer(dump_text.to_utf8_buffer(), "sunnyslopes-debug-level-%d-turn-%d.json" % [level_index, turn_number], "application/json")
	else:
		DisplayServer.clipboard_set(dump_text)
	var file := FileAccess.open("user://bug_dump_latest.json", FileAccess.WRITE)
	if file != null:
		file.store_string(dump_text)
		print("[BugReportFlow][Main] Wrote user://bug_dump_latest.json.")
	else:
		print("[BugReportFlow][Main] Failed to open user://bug_dump_latest.json for write.")
	if ui_bridge != null:
		ui_bridge.ui_set_status("Debug dump exported as JSON. Include this file when reporting a bug.")
	if ui != null and ui.has_method("open_bug_report_wizard"):
		print("[BugReportFlow][Main] Calling ui.open_bug_report_wizard.")
		ui.call("open_bug_report_wizard", dump_text)
	else:
		print("[BugReportFlow][Main] UI missing or open_bug_report_wizard unavailable.")


func _on_bug_report_submitted(report_payload: Dictionary) -> void:
	record_black_box_event("bug_report_submitted", {"title": String(report_payload.get("title", ""))})
	var combined: Dictionary = {
		"report": report_payload.duplicate(true),
		"dump": _build_data_dump()
	}
	var file := FileAccess.open(BUG_REPORT_LOG_PATH, FileAccess.WRITE_READ)
	if file != null:
		file.seek_end()
		file.store_line(JSON.stringify(combined))


# Capital remains the initial province until lost, then moves to the
# continuously longest-held friendly province and does not revert on recapture.
func _refresh_player_capital_status() -> void:
	var owned: Dictionary = {}
	for province in _province_persistence:
		if String(province.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
			continue
		var province_id: int = int(province.get("id", -1))
		if province_id < 0:
			continue
		owned[province_id] = true
		if not _player_province_held_since.has(province_id):
			_player_province_held_since[province_id] = turn_number
	for held_id in _player_province_held_since.keys():
		if not owned.has(held_id):
			_player_province_held_since.erase(held_id)
	if owned.has(_capital_province_id):
		return
	var next_id: int = -1
	var oldest_turn: int = 2147483647
	for candidate_id in owned.keys():
		var held_turn: int = int(_player_province_held_since[candidate_id])
		if held_turn < oldest_turn or (held_turn == oldest_turn and (next_id < 0 or int(candidate_id) < next_id)):
			next_id = int(candidate_id)
			oldest_turn = held_turn
	_capital_province_id = next_id


func get_player_capital_province_id() -> int:
	_refresh_player_capital_status()
	return _capital_province_id


func _record_province_history_event(province_state: Dictionary, category: String, title: String, detail: String) -> void:
	ProvinceHistoryScript.add_event(province_state, turn_number, category, title, detail)


func _record_province_history_change(province_state: Dictionary, before: Dictionary, cause: String, detail: String = "") -> void:
	if String(before.get("type", "")) != String(province_state.get("type", "")):
		_refresh_player_capital_status()
	var loss: Dictionary = ProvinceHistoryScript.record_changes(province_state, before, turn_number, cause, detail)
	if not loss.is_empty() and ui != null and ui.has_method("show_province_loss_notification"):
		var province_id: int = int(loss.get("province_id", -1))
		var display_name: String = province_system.get_province_display_name(province_id, province_state) if province_system != null else "Province %d" % province_id
		ui.call("show_province_loss_notification", province_id, display_name, String(loss.get("cause", cause)), String(loss.get("detail", detail)), turn_number)


func _on_province_history_requested(province_id: int) -> void:
	if province_id < 0:
		return
	_refresh_province_economy_debug_popup(province_id)
	if ui != null and ui.has_method("select_province_history_tab"):
		ui.call("select_province_history_tab")


func _refresh_province_economy_debug_popup(province_id: int) -> void:
	if ui == null:
		return
	if not ui.has_method("show_province_management_panel") and not ui.has_method("show_province_economy_debug_popup"):
		return
	if province_system == null:
		return
	var province_index: int = province_system.find_persistence_index_by_id(province_id) if province_system.has_method("find_persistence_index_by_id") else -1
	var province_state: Dictionary = _province_persistence[province_index] if province_index >= 0 and province_index < _province_persistence.size() else {}
	var summary: Dictionary = {}
	if province_system.has_method("build_province_management_summary"):
		var summary_any: Variant = province_system.call("build_province_management_summary", province_id)
		if summary_any is Dictionary:
			summary = summary_any
	var title_text: String = String(summary.get("title", "Province %d" % province_id))
	if title_text.strip_edges() == "" and province_system.has_method("get_province_display_name"):
		title_text = String(province_system.call("get_province_display_name", province_id, province_state))
	var body_text: String = String(summary.get("technical_text", ""))
	if body_text == "" and province_system.has_method("build_province_economy_debug_text"):
		body_text = String(province_system.call("build_province_economy_debug_text", province_id))
	var actions: Array = []
	if province_system.has_method("build_province_construction_actions"):
		var actions_any: Variant = province_system.call("build_province_construction_actions", province_id)
		if actions_any is Array:
			actions = actions_any
	var troop_targets: Array = []
	if province_system.has_method("build_player_troop_order_targets"):
		var targets_any: Variant = province_system.call("build_player_troop_order_targets", province_id)
		if targets_any is Array:
			troop_targets = targets_any
	var max_troops: int = 0
	if province_system.has_method("get_player_troop_order_max_count"):
		max_troops = int(province_system.call("get_player_troop_order_max_count", province_id))
	var march_threshold_state: Dictionary = get_player_march_threshold_ui_state(province_id)
	if ui.has_method("show_province_management_panel"):
		ui.call("show_province_management_panel", title_text, body_text, province_id, actions, troop_targets, max_troops, march_threshold_state, summary)
	else:
		ui.call("show_province_economy_debug_popup", title_text, body_text, province_id, actions, troop_targets, max_troops, march_threshold_state, summary)


func _on_province_construction_requested(province_id: int, request_type: String, building_type: String, tier: int) -> void:
	if province_system == null or not province_system.has_method("enqueue_province_construction_order"):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Construction unavailable.")
		return
	var result: Dictionary = province_system.enqueue_province_construction_order(province_id, {
		"request_type": request_type, "building_type": building_type, "tier": tier
	})
	if ui_bridge != null:
		ui_bridge.ui_set_status(String(result.get("message", "Construction order processed.")))
	_refresh_province_economy_debug_popup(province_id)


func _on_province_construction_queue_cancel_all_requested(province_id: int) -> void:
	if province_system == null:
		return
	var result: Dictionary = province_system.clear_queued_province_construction_orders(province_id)
	if ui_bridge != null:
		ui_bridge.ui_set_status(String(result.get("message", "Construction queue updated.")))
	_refresh_province_economy_debug_popup(province_id)


func _on_province_construction_queue_cancel_requested(province_id: int, queue_index: int) -> void:
	if province_system == null:
		return
	var result: Dictionary = province_system.remove_queued_province_construction_order(province_id, queue_index)
	if ui_bridge != null:
		ui_bridge.ui_set_status(String(result.get("message", "Construction queue updated.")))
	_refresh_province_economy_debug_popup(province_id)


func _on_province_construction_queue_move_requested(province_id: int, queue_index: int, direction: int) -> void:
	if province_system == null:
		return
	var result: Dictionary = province_system.move_queued_province_construction_order(province_id, queue_index, direction)
	if ui_bridge != null:
		ui_bridge.ui_set_status(String(result.get("message", "Construction queue updated.")))
	_refresh_province_economy_debug_popup(province_id)


func _on_build_mode_toggled(enabled: bool) -> void:
	_construction_build_mode_enabled = enabled
	if province_system != null and province_system.has_method("apply_persistence_to_province_visuals"):
		province_system.call("apply_persistence_to_province_visuals")
	if ui_bridge != null:
		var status: String = "Build mode: click a build sprite, double-click existing buildings to upgrade, or right-click them to demolish." if enabled else "Build mode off."
		if enabled and province_system != null and province_system.has_method("get_build_mode_layer_debug_summary"):
			status += " " + String(province_system.call("get_build_mode_layer_debug_summary"))
		ui_bridge.ui_set_status(status)


func _on_build_mode_debug_dump_requested() -> void:
	if province_system == null or not province_system.has_method("collect_build_mode_layer_debug_report"):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Build-mode debug unavailable.")
		return
	var payload_any: Variant = province_system.call("collect_build_mode_layer_debug_report")
	var payload: Dictionary = payload_any if payload_any is Dictionary else {}
	_write_debug_dump_file("build_mode_layer", payload)
	if province_system.has_method("get_build_mode_layer_debug_summary"):
		var summary: String = String(province_system.call("get_build_mode_layer_debug_summary"))
		print("[BuildModeDebug] %s" % summary)
		if ui_bridge != null:
			ui_bridge.ui_set_status("Build-mode debug dump saved. %s" % summary)


func _on_build_mode_debug_visuals_toggled(enabled: bool) -> void:
	if province_system == null or not province_system.has_method("set_build_mode_debug_visuals_enabled"):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Build-mode debug visuals unavailable.")
		return
	province_system.call("set_build_mode_debug_visuals_enabled", enabled)
	if province_system.has_method("apply_persistence_to_province_visuals"):
		province_system.call("apply_persistence_to_province_visuals")
	if ui_bridge != null:
		ui_bridge.ui_set_status("Build-mode debug visuals: %s." % ("on" if enabled else "off"))


func _try_handle_build_mode_click(world_pos: Vector2, mouse_button: int = MOUSE_BUTTON_LEFT, is_double_click: bool = false) -> bool:
	if not _construction_build_mode_enabled:
		return false
	if _current_phase != LevelConfig.PHASE_GRAND_MAP:
		return false
	if province_system == null or not province_system.has_method("try_handle_build_mode_click"):
		return false
	var result_any: Variant = province_system.call("try_handle_build_mode_click", world_pos, mouse_button, is_double_click)
	var result: Dictionary = result_any if result_any is Dictionary else {}
	if result.is_empty():
		return false
	var message: String = String(result.get("message", "Construction queue updated."))
	if ui_bridge != null:
		ui_bridge.ui_set_status(message)
	if province_system != null and province_system.has_method("apply_persistence_to_province_visuals"):
		province_system.call("apply_persistence_to_province_visuals")
	return true


func end_player_troop_order_phase() -> void:
	_player_troop_order_phase_active = false
	_troop_arrival_locks.clear()


func begin_player_troop_order_phase() -> void:
	_troop_arrival_locks.clear()
	_player_troop_order_phase_active = true


func mark_province_troop_destination_locked(province_id: int) -> void:
	if province_id < 0 or not _player_troop_order_phase_active:
		return
	for old_id in _troop_arrival_locks.keys():
		if int(_troop_arrival_locks[old_id]) != turn_number:
			_troop_arrival_locks.erase(old_id)
	_troop_arrival_locks[province_id] = turn_number


func is_province_troop_destination_locked(province_id: int) -> bool:
	return _player_troop_order_phase_active and province_id >= 0 and int(_troop_arrival_locks.get(province_id, -1)) == turn_number


func _on_province_troop_target_selection_requested(source_province_id: int) -> void:
	if input_controller != null and input_controller.has_method("begin_troop_target_selection"):
		input_controller.begin_troop_target_selection(source_province_id)


func _show_troop_march_confirmation(source_province_id: int, target_province_id: int) -> void:
	if _skip_to_end_running or province_system == null or ui == null:
		return
	if _current_phase != LevelConfig.PHASE_GRAND_MAP or not ui.has_method("show_troop_march_confirmation"):
		return
	var source_idx: int = province_system.find_persistence_index_by_id(source_province_id)
	var target_idx: int = province_system.find_persistence_index_by_id(target_province_id)
	if source_idx < 0 or target_idx < 0:
		return
	var available: int = province_system.get_player_troop_order_max_count(source_province_id)
	if available <= 0:
		return
	var is_eligible: bool = false
	for target in province_system.build_player_troop_order_targets(source_province_id):
		if int(target.get("id", -1)) == target_province_id:
			is_eligible = true
			break
	if not is_eligible:
		return
	var source_data: Dictionary = _province_persistence[source_idx]
	var target_data: Dictionary = _province_persistence[target_idx]
	var minimum_to_conquer_text: String = ""
	var target_relation: String = province_system.get_relation_to_player_for_province_state(target_data)
	if target_relation == province_system.RELATION_SELF:
		minimum_to_conquer_text = "N/A (reinforcements)"
	elif target_relation == province_system.RELATION_ALLY:
		minimum_to_conquer_text = "N/A (ally)"
	else:
		# Match the ordinary auto-combat rule, including tiered Trap Factory
		# casualties before garrison combat and three troops per building.
		var defense_losses: int = province_system.get_province_defense_strength(target_data)
		var defending_troops: int = maxi(0, int(target_data.get("remaining_troops", 0)))
		if boss_system != null and boss_system.has_method("get_boss_home_troop_count_for_home_province_id"):
			var target_boss_id: int = int(boss_system.get_boss_id_for_home_province_id(target_province_id))
			if target_boss_id >= 0 and not boss_system.is_friendly_boss(target_boss_id):
				defending_troops += maxi(0, int(boss_system.get_boss_home_troop_count(target_boss_id)))
		var defending_buildings: int = maxi(0, int(target_data.get("remaining_buildings", 0)))
		var troops_to_destroy_buildings: int = defending_buildings * INVASION_BUILDING_DAMAGE_TROOPS_PER_POINT
		minimum_to_conquer_text = str(defense_losses + defending_troops + maxi(1, troops_to_destroy_buildings))
	var ordinary_destination_defenders: int = maxi(0, int(target_data.get("remaining_troops", 0)))
	var destination_visible_defenders: int = ordinary_destination_defenders
	var destination_enemy_boss_pool: int = 0
	if boss_system != null and boss_system.has_method("get_boss_id_for_home_province_id"):
		var destination_boss_id: int = int(boss_system.get_boss_id_for_home_province_id(target_province_id))
		if destination_boss_id >= 0 and not boss_system.is_friendly_boss(destination_boss_id) and boss_system.is_boss_active(destination_boss_id):
			destination_enemy_boss_pool = maxi(0, int(boss_system.get_boss_home_troop_count(destination_boss_id)))
			destination_visible_defenders += destination_enemy_boss_pool
	var target_pool_detail: String = ""
	if destination_enemy_boss_pool > 0:
		target_pool_detail = "\nBoss troops: %d  |  Ordinary garrison: %d" % [destination_enemy_boss_pool, ordinary_destination_defenders]
	ui.call("show_troop_march_confirmation",
		source_province_id, target_province_id,
		province_system.get_province_display_name(source_province_id, source_data),
		province_system.get_province_display_name(target_province_id, target_data),
		int(source_data.get("remaining_troops", 0)),
		destination_visible_defenders,
		available, minimum_to_conquer_text, target_pool_detail
	)


func _on_province_troop_order_requested(source_province_id: int, target_province_id: int, troop_count: int) -> void:
	if is_opening_gameplay_tutorial_active() and level_flow != null:
		var tutorial_stage: String = String(level_flow.call("get_opening_gameplay_tutorial_stage"))
		if tutorial_stage == "order" and (source_province_id != 1 or target_province_id != 4 or troop_count < 4):
			if ui_bridge != null:
				ui_bridge.ui_set_status("Tutorial: send at least 4 troops from First Target into Rebel Outpost.")
			return
		if tutorial_stage != "order" and tutorial_stage != "free":
			if ui_bridge != null:
				ui_bridge.ui_set_status("Tutorial: finish the current shot and watch the AI turn before issuing troop orders.")
			return
	if province_system == null or not province_system.has_method("validate_player_troop_order"):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Troop orders unavailable.")
		return
	if enemy_turn_system == null or not enemy_turn_system.has_method("resolve_march_arrival"):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Troop order resolver unavailable.")
		return

	var validation_any: Variant = province_system.call("validate_player_troop_order", source_province_id, target_province_id, troop_count)
	var validation: Dictionary = validation_any if validation_any is Dictionary else {}
	if not bool(validation.get("ok", false)):
		if ui_bridge != null:
			ui_bridge.ui_set_status(String(validation.get("message", "Troop order rejected.")))
		_refresh_province_economy_debug_popup(source_province_id)
		return

	var source_index: int = province_system.find_persistence_index_by_id(source_province_id) if province_system.has_method("find_persistence_index_by_id") else -1
	if source_index < 0 or source_index >= _province_persistence.size():
		if ui_bridge != null:
			ui_bridge.ui_set_status("Troop order rejected: source province was not found.")
		_refresh_province_economy_debug_popup(source_province_id)
		return

	var source_state: Dictionary = _province_persistence[source_index]
	var source_owner_before: String = String(source_state.get("type", LevelConfig.PROVINCE_TYPE_FRIENDLY))
	var source_faction_before: int = int(source_state.get("faction_id", 0))
	var source_capture_before: String = String(source_state.get("capture_source", ""))
	source_state["remaining_troops"] = maxi(0, int(source_state.get("remaining_troops", 0)) - troop_count)
	if boss_system != null and boss_system.has_method("sync_friendly_boss_garrison_from_display"):
		boss_system.sync_friendly_boss_garrison_from_display(source_state)
	var arrival_applied: bool = bool(enemy_turn_system.call(
		"resolve_march_arrival",
		target_province_id,
		troop_count,
		LevelConfig.PROVINCE_TYPE_FRIENDLY,
		0,
		source_province_id
	))
	# Sending troops may change the destination, never the source owner.
	if String(source_state.get("type", "")) != source_owner_before or int(source_state.get("faction_id", 0)) != source_faction_before:
		push_warning("Troop march changed source province ownership; restoring source owner.")
		source_state["type"] = source_owner_before
		source_state["faction_id"] = source_faction_before
		source_state["capture_source"] = source_capture_before
	if not arrival_applied:
		source_state["remaining_troops"] = int(source_state.get("remaining_troops", 0)) + troop_count
		if boss_system != null and boss_system.has_method("sync_friendly_boss_garrison_from_display"):
			boss_system.sync_friendly_boss_garrison_from_display(source_state)
		if ui_bridge != null:
			ui_bridge.ui_set_status("Troop order failed; troops were returned to the source province.")
	else:
		mark_province_troop_destination_locked(target_province_id)
		if is_opening_gameplay_tutorial_active() and level_flow != null and String(level_flow.call("get_opening_gameplay_tutorial_stage")) == "order" and target_province_id == 4:
			var tutorial_rebel_idx: int = province_system.find_persistence_index_by_id(target_province_id)
			if tutorial_rebel_idx >= 0 and String((_province_persistence[tutorial_rebel_idx] as Dictionary).get("type", "")) == LevelConfig.PROVINCE_TYPE_FRIENDLY:
				level_flow.call("on_opening_tutorial_rebel_captured")
		var destination_index: int = province_system.find_persistence_index_by_id(target_province_id)
		var destination_label: String = "province %d" % target_province_id
		if destination_index >= 0:
			destination_label = "%s (province %d)" % [
				province_system.get_province_display_name(target_province_id, _province_persistence[destination_index]), target_province_id
			]
		_record_province_history_event(source_state, "troop_departure", "Troops departed", "%d troops marched to %s. Garrison: %d -> %d." % [
			troop_count, destination_label, int(source_state.get("remaining_troops", 0)) + troop_count, int(source_state.get("remaining_troops", 0))
		])
		if province_system.has_method("apply_persistence_to_province_visuals"):
			province_system.call("apply_persistence_to_province_visuals")
		if ui_bridge != null:
			ui_bridge.ui_set_status(String(validation.get("message", "Troop order sent.")))
	_refresh_province_economy_debug_popup(source_province_id)


func _on_grand_map_clean_view_toggled(enabled: bool) -> void:
	if province_system != null and province_system.has_method("set_grand_map_clean_view_enabled"):
		province_system.call("set_grand_map_clean_view_enabled", enabled)


func _on_engagement_clean_map_toggled(enabled: bool) -> void:
	if pins_root != null and _current_phase != LevelConfig.PHASE_GRAND_MAP:
		pins_root.visible = not enabled


func _start_enemy_province_landing_engagement(province_id: int) -> void:
	if province_system == null or level_flow == null:
		return
	var province_idx: int = province_system.find_persistence_index_by_id(province_id)
	if province_idx < 0 or province_idx >= _province_persistence.size():
		return
	_active_engagement_province_id = province_id
	_clear_boss_home_assault_runtime_state(false)
	_current_phase = LevelConfig.PHASE_OFFENSIVE
	level_flow.spawn_engagement(province_id)
	state = GameState.ENGAGEMENT


func _record_friendly_boss_turn_debug(turn_value: int, log_lines: Array[String]) -> void:
	var friendly_lines: Array[String] = []
	var troop_lines: Array[String] = []
	var move_plan_line: String = ""
	var move_result_line: String = ""
	var move_visual_line: String = ""
	var lifecycle_events: Array[String] = []
	var has_no_active_boss_line: bool = false
	for line in log_lines:
		var text: String = String(line)
		var lower_text: String = text.to_lower()
		if text.begins_with("Friendly boss move plan:"):
			move_plan_line = text
		elif text.begins_with("Friendly boss move result:"):
			move_result_line = text
		elif text.begins_with("Friendly boss visual expectation:"):
			move_visual_line = text
		if lower_text.find("no active friendly boss was found") != -1:
			has_no_active_boss_line = true
		if text.find("Friendly boss move debug:") != -1 or text.find("Friendly boss move result:") != -1:
			lifecycle_events.append(text)
		if lower_text.find("friendly boss") != -1 or text.find("Boss-home march debug") != -1 or text.find(" moved ") != -1:
			friendly_lines.append(text)
		if text.find(" moved ") != -1 and text.find(" troops from ") != -1:
			troop_lines.append(text)
	if friendly_lines.is_empty():
		if log_lines.is_empty():
			friendly_lines.append("No automated engagement events were recorded for this turn.")
		else:
			friendly_lines.append("No boss-related movement events matched the debug filter this turn.")
	_friendly_boss_debug_tick_counter += 1
	_friendly_boss_debug_turns.append({
		"turn": turn_value,
		"tick_id": _friendly_boss_debug_tick_counter,
		"lines": friendly_lines,
		"move_plan_line": move_plan_line,
		"move_result_line": move_result_line,
		"move_visual_line": move_visual_line,
		"lifecycle_events": lifecycle_events,
		"lookup_failed_no_active_boss": has_no_active_boss_line
	})
	if _friendly_boss_debug_turns.size() > 64:
		_friendly_boss_debug_turns.remove_at(0)
	_troop_debug_tick_counter += 1
	var end_snapshot: Dictionary = _capture_province_troop_snapshot()
	var start_snapshot: Dictionary = _troop_debug_previous_end_snapshot.duplicate(true)
	if start_snapshot.is_empty():
		start_snapshot = _capture_province_troop_snapshot_from_live_scene()
	if start_snapshot.is_empty() and not end_snapshot.is_empty():
		start_snapshot = end_snapshot.duplicate(true)
	_troop_debug_turns.append({
		"turn": turn_value,
		"tick_id": _troop_debug_tick_counter,
		"lines": troop_lines,
		"start_snapshot": start_snapshot,
		"end_snapshot": end_snapshot
	})
	_troop_debug_previous_end_snapshot = end_snapshot.duplicate(true)
	if _troop_debug_turns.size() > 64:
		_troop_debug_turns.remove_at(0)


func _on_friendly_boss_debug_dump_requested() -> void:
	var captured_at: String = Time.get_datetime_string_from_system(true, true)
	var records: Array[Dictionary] = []
	var previous_turn: int = -1
	var previous_seen_location: String = "n/a"
	var previous_seen_tick: int = -1
	for entry_any in _friendly_boss_debug_turns:
		var entry: Dictionary = entry_any
		var turn_number: int = int(entry.get("turn", -1))
		var tick_id: int = int(entry.get("tick_id", -1))
		var continuity_warning: String = ""
		if previous_turn >= 0 and turn_number != previous_turn + 1:
			continuity_warning = "previous turn was %d; expected %d but got %d" % [previous_turn, previous_turn + 1, turn_number]
		var move_plan_line: String = String(entry.get("move_plan_line", ""))
		var move_result_line: String = String(entry.get("move_result_line", ""))
		var move_visual_line: String = String(entry.get("move_visual_line", ""))
		var plan_fields: Dictionary = _parse_debug_kv_line(move_plan_line)
		var result_fields: Dictionary = _parse_debug_kv_line(move_result_line)
		var visual_fields: Dictionary = _parse_debug_kv_line(move_visual_line)
		var start_location: String = String(plan_fields.get("source", "n/a"))
		var start_core_troops: String = String(plan_fields.get("boss_troops", "n/a"))
		var start_other_troops: String = "n/a"
		if plan_fields.has("troops") and plan_fields.has("boss_troops"):
			var total_troops: int = int(plan_fields.get("troops", 0))
			var core_troops: int = int(plan_fields.get("boss_troops", 0))
			start_other_troops = "friendly=%d, enemy=0" % maxi(0, total_troops - core_troops)
		var destination_faction_name: String = _friendly_boss_debug_faction_name(int(result_fields.get("destination_faction", -9999)))
		var destination_total_troops: int = int(result_fields.get("destination_base", 0)) + int(result_fields.get("boss_troops", 0))
		var destination_non_core_troops: int = maxi(0, destination_total_troops - int(result_fields.get("boss_troops", 0)))
		var end_location: String = String(result_fields.get("destination", start_location))
		var end_core_troops: String = String(result_fields.get("boss_troops", start_core_troops))
		var lookup_failed_no_active_boss: bool = bool(entry.get("lookup_failed_no_active_boss", false))
		var lifecycle_any: Variant = entry.get("lifecycle_events", [])
		var lifecycle_events: Array[String] = []
		if lifecycle_any is Array and not (lifecycle_any as Array).is_empty():
			for event_any in lifecycle_any:
				lifecycle_events.append(String(event_any))
		var lines_any: Variant = entry.get("lines", [])
		var filtered_lines: Array[String] = []
		if lines_any is Array:
			for line_any in lines_any:
				var line_text: String = String(line_any)
				if line_text.begins_with("Friendly boss move plan:") or line_text.begins_with("Friendly boss move result:"):
					continue
				filtered_lines.append(line_text)
		records.append({
			"turn": turn_number,
			"tick_id": tick_id,
			"phase": "end_of_enemy_turn",
			"continuity_warning": continuity_warning,
			"start": {
				"location": start_location,
				"boss_core_troops": start_core_troops,
				"other_troops_display": start_other_troops
			},
			"decision": {
				"raw_plan_line": move_plan_line if move_plan_line != "" else "n/a",
				"parsed_plan_fields": plan_fields
			},
			"execution": {
				"raw_result_line": move_result_line if move_result_line != "" else "n/a",
				"raw_visual_line": move_visual_line if move_visual_line != "" else "n/a",
				"source": String(result_fields.get("source", "n/a")),
				"destination": end_location,
				"destination_type": String(result_fields.get("destination_type", "n/a")),
				"destination_faction": destination_faction_name,
				"destination_enemy_boss_home": String(result_fields.get("destination_enemy_boss_home", "n/a")),
				"invasion_pending": String(result_fields.get("invasion_pending", "n/a")),
				"visual_expected_sprite": String(visual_fields.get("expected_sprite", "n/a")),
				"visual_expected_anchor_province": String(visual_fields.get("expected_anchor_province", "n/a")),
				"visual_expected_anchor_mode": String(visual_fields.get("expected_anchor_mode", "n/a")),
				"visual_expected_over_enemy_boss_id": int(visual_fields.get("expected_over_enemy_boss_id", -1)),
				"visual_expected_pending_invasion": String(visual_fields.get("pending_invasion", "n/a")),
				"destination_non_core_troops": destination_non_core_troops,
				"boss_core_troops": end_core_troops
			},
			"diagnostics": {
				"lookup_failed_no_active_boss": lookup_failed_no_active_boss,
				"last_seen_location": previous_seen_location,
				"last_seen_tick": previous_seen_tick
			},
			"lifecycle_events": lifecycle_events,
			"lines": filtered_lines
		})
		if end_location != "n/a":
			previous_seen_location = end_location
			previous_seen_tick = tick_id
		previous_turn = turn_number
	var payload: Dictionary = {
		"schema": "friendly_boss_debug_dump_v4",
		"captured_utc": captured_at,
		"record_count": records.size(),
		"records": records
	}
	_write_debug_dump_file("friendly_boss_debug", payload)






func _get_enemy_boss_troops_for_province(province_id: int) -> int:
	if province_id < 0 or boss_system == null:
		return 0
	if not boss_system.has_method("get_boss_id_for_home_province_id"):
		return 0
	var boss_id: int = int(boss_system.get_boss_id_for_home_province_id(province_id))
	if boss_id < 0 or boss_system.is_friendly_boss(boss_id):
		return 0
	return maxi(0, int(boss_system.get_boss_home_troop_count(boss_id)))


func get_live_troop_log_schema_snapshot() -> Dictionary:
	var snapshot_by_province: Dictionary = _capture_province_troop_snapshot()
	var active_boss_id: int = -1
	var active_boss_faction_id: int = -1
	var occupant_boss_ids_by_province: Dictionary = {}
	if boss_system != null and boss_system.has_method("get_active_boss_ids"):
		var ids_any: Variant = boss_system.call("get_active_boss_ids")
		if ids_any is Array and not (ids_any as Array).is_empty():
			active_boss_id = int((ids_any as Array)[0])
	if active_boss_id >= 0 and boss_system != null and boss_system.has_method("get_boss_state"):
		var boss_state_any: Variant = boss_system.call("get_boss_state", active_boss_id)
		if boss_state_any is Dictionary:
			active_boss_faction_id = int((boss_state_any as Dictionary).get("boss_faction_id", -1))
	if boss_system != null and boss_system.has_method("get_active_boss_states"):
		var active_states_any: Variant = boss_system.call("get_active_boss_states")
		if active_states_any is Array:
			for state_any in (active_states_any as Array):
				if not (state_any is Dictionary):
					continue
				var state: Dictionary = state_any
				var province_id: int = int(state.get("current_province_id", -1))
				if province_id < 0:
					continue
				occupant_boss_ids_by_province[province_id] = int(state.get("boss_id", -1))

	var now_unix: int = int(Time.get_unix_time_from_system())
	var now_ticks: int = int(Time.get_ticks_msec())
	var events: Array = []
	var turns_included: Array[int] = []
	var turn_entries: Array = _troop_debug_turns.duplicate(true)
	if turn_entries.is_empty():
		turn_entries.append({
			"turn": turn_number,
			"start_snapshot": snapshot_by_province.duplicate(true),
			"end_snapshot": snapshot_by_province.duplicate(true)
		})
	for turn_entry_any in turn_entries:
		if not (turn_entry_any is Dictionary):
			continue
		var turn_entry: Dictionary = turn_entry_any
		var entry_turn: int = int(turn_entry.get("turn", turn_number))
		var start_snapshot: Dictionary = turn_entry.get("start_snapshot", {}) as Dictionary
		var end_snapshot: Dictionary = turn_entry.get("end_snapshot", {}) as Dictionary
		var turn_events: Array = _build_live_troop_log_schema_events_for_snapshot_pair(
			start_snapshot,
			end_snapshot,
			entry_turn,
			now_ticks,
			occupant_boss_ids_by_province
		)
		if not turn_events.is_empty():
			turns_included.append(entry_turn)
			events.append_array(turn_events)

	var province_ids: Array[int] = []
	for province_id_any in snapshot_by_province.keys():
		province_ids.append(int(province_id_any))
	province_ids.sort()

	return {
		"schema_version": "troop-debug-v1",
		"run_id": "runtime-%d" % now_unix,
		"tick_id": _troop_debug_tick_counter,
		"turn": turn_number,
		"phase": String(_current_phase),
		"subphase": "ui_snapshot",
		"ts_utc": Time.get_datetime_string_from_system(true, true),
		"actor": {
			"type": "boss" if active_boss_id >= 0 else "system",
			"id": active_boss_id,
			"faction_id": active_boss_faction_id
		},
		"bucket_definitions": {
			"garrison": "province ordinary stationed troops (friendly boss provinces may combine their linked army)",
			"enemy_boss_hp_linked": "enemy boss troops tracked separately from ordinary province garrison",
			"invasion_pending": "pending invaders keyed by source"
		},
		"correlation_id": "corr-live-%d-all" % turn_number,
		"event_type": "province_state_delta_batch",
		"province_count": province_ids.size(),
		"turns_included": turns_included,
		"turn_count": turns_included.size(),
		"events": events
	}


func _build_live_troop_log_schema_events_for_snapshot_pair(start_snapshot: Dictionary, end_snapshot: Dictionary, entry_turn: int, now_ticks: int, occupant_boss_ids_by_province: Dictionary) -> Array:
	var correlation_id: String = "corr-live-%d-all" % entry_turn
	var province_ids: Array[int] = []
	for province_id_any in end_snapshot.keys():
		province_ids.append(int(province_id_any))
	province_ids.sort()
	var events: Array = []
	for province_id in province_ids:
		var province_key: Variant = province_id
		var data: Dictionary = end_snapshot.get(province_key, {}) as Dictionary
		var garrison: int = int(data.get("troops", 0))
		var invading: int = int(data.get("invading_troops", 0))
		var enemy_boss_core: int = int(data.get("enemy_boss_troops", 0))
		var owner_faction_id: int = int(data.get("faction_id", 0))
		var previous_data: Dictionary = start_snapshot.get(province_key, {}) as Dictionary
		var previous_owner_faction_id: int = int(previous_data.get("faction_id", owner_faction_id))
		var previous_garrison: int = int(previous_data.get("troops", garrison))
		var previous_invading: int = int(previous_data.get("invading_troops", invading))
		var previous_enemy_boss_core: int = int(previous_data.get("enemy_boss_troops", enemy_boss_core))
		var event_id: String = "live-%d-%d-%d" % [now_ticks, entry_turn, province_id]
		var troop_buckets: Dictionary = {
			"garrison": garrison,
			"enemy_boss_hp_linked": enemy_boss_core,
			"invasion_pending": {
				"aggregate": invading
			}
		}
		var delta: Dictionary = {
			"troop_buckets": {
				"garrison": garrison - previous_garrison,
				"enemy_boss_hp_linked": enemy_boss_core - previous_enemy_boss_core,
				"invasion_pending": {
					"aggregate": invading - previous_invading
				}
			},
			"owner_faction_id": owner_faction_id - previous_owner_faction_id
		}
		var ownership_transition: Dictionary = {
			"changed": previous_owner_faction_id != owner_faction_id,
			"previous_owner_faction_id": previous_owner_faction_id,
			"previous_owner_label": _friendly_boss_debug_faction_name(previous_owner_faction_id),
			"new_owner_faction_id": owner_faction_id,
			"new_owner_label": _friendly_boss_debug_faction_name(owner_faction_id)
		}
		events.append({
			"event_id": event_id,
			"correlation_id": correlation_id,
			"event_type": "province_state_delta",
			"order_index": province_id,
			"turn": entry_turn,
			"province": {
				"id": province_id,
				"name": String(data.get("name", "Province %d" % province_id)),
				"selection_reason": "all_provinces"
			},
			"payload": {
				"reason_code": "live_snapshot_all_provinces",
				"snapshot": {
					"owner_faction_id": owner_faction_id,
					"owner_label": _friendly_boss_debug_faction_name(owner_faction_id),
					"occupant_boss_id": int(occupant_boss_ids_by_province.get(province_id, -1)),
					"troop_buckets": troop_buckets,
					"derived_totals": {
						"defending_total": garrison + enemy_boss_core,
						"visible_total": garrison + enemy_boss_core + invading
					}
				},
				"delta": delta,
				"ownership_transition": ownership_transition,
				"invariant_checks": [
					{
						"name": "no_negative_visible_totals",
						"status": "pass" if garrison >= 0 and enemy_boss_core >= 0 and invading >= 0 else "fail",
						"details": {"visible_total": garrison + enemy_boss_core + invading}
					}
				]
			}
		})
	return events


func _capture_province_troop_snapshot_from_live_scene() -> Dictionary:
	var snapshot: Dictionary = {}
	if provinces_root == null or not is_instance_valid(provinces_root):
		return snapshot
	for child in provinces_root.get_children():
		if child == null or not is_instance_valid(child):
			continue
		if not child.has_meta("province_data"):
			continue
		var province_data: Variant = child.get_meta("province_data")
		if not (province_data is Dictionary):
			continue
		var province_state: Dictionary = province_data
		var province_id: int = int(province_state.get("id", -1))
		if province_id < 0:
			continue
		var fill_color: Color = _get_troop_debug_snapshot_fill_color(province_state, province_id)
		snapshot[province_id] = {
			"name": String(province_state.get("name", "Province %d" % province_id)),
			"troops": maxi(0, int(province_state.get("troops", province_state.get("remaining_troops", 0)))),
			"enemy_boss_troops": _get_enemy_boss_troops_for_province(province_id),
			"invading_troops": maxi(0, int(province_state.get("invading_troops", 0))),
			"type": String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
			"faction_id": int(province_state.get("faction_id", 0)),
			"fill_color": _troop_debug_format_color(fill_color)
		}
	return snapshot


func _capture_province_troop_snapshot() -> Dictionary:
	var snapshot: Dictionary = {}
	if _province_persistence is Array and not _province_persistence.is_empty():
		for province_any in _province_persistence:
			if not (province_any is Dictionary):
				continue
			var province_state: Dictionary = province_any
			var province_id: int = int(province_state.get("id", -1))
			if province_id < 0:
				continue
			var province_name: String = "Province %d" % province_id
			if province_system != null and province_system.has_method("get_province_display_name"):
				province_name = String(province_system.call("get_province_display_name", province_id, province_state))
			var fill_color: Color = _get_troop_debug_snapshot_fill_color(province_state, province_id)
			snapshot[province_id] = {
				"name": province_name,
				"troops": maxi(0, int(province_state.get("remaining_troops", province_state.get("troops", 0)))),
				"enemy_boss_troops": _get_enemy_boss_troops_for_province(province_id),
				"invading_troops": maxi(0, int(province_state.get("invading_troops", 0))),
				"type": String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
				"faction_id": int(province_state.get("faction_id", 0)),
				"fill_color": _troop_debug_format_color(fill_color)
			}
		return snapshot
	if provinces_root == null or not is_instance_valid(provinces_root):
		return snapshot
	for child in provinces_root.get_children():
		if child == null or not is_instance_valid(child):
			continue
		if not child.has_meta("province_data"):
			continue
		var province_data: Variant = child.get_meta("province_data")
		if not (province_data is Dictionary):
			continue
		var province_state: Dictionary = province_data
		var province_id: int = int(province_state.get("id", -1))
		if province_id < 0:
			continue
		var fill_color: Color = _get_troop_debug_snapshot_fill_color(province_state, province_id)
		snapshot[province_id] = {
			"name": String(province_state.get("name", "Province %d" % province_id)),
			"troops": maxi(0, int(province_state.get("troops", province_state.get("remaining_troops", 0)))),
			"enemy_boss_troops": _get_enemy_boss_troops_for_province(province_id),
			"invading_troops": maxi(0, int(province_state.get("invading_troops", 0))),
			"type": String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
			"faction_id": int(province_state.get("faction_id", 0)),
			"fill_color": _troop_debug_format_color(fill_color)
		}
	return snapshot


func _get_troop_debug_snapshot_fill_color(province_state: Dictionary, province_id: int) -> Color:
	if province_system != null and province_system.has_method("_get_cached_province_node_by_id") and province_system.has_method("get_province_fill_node"):
		var province_node_any: Variant = province_system.call("_get_cached_province_node_by_id", province_id)
		if province_node_any is Node and is_instance_valid(province_node_any):
			var fill_node_any: Variant = province_system.call("get_province_fill_node", province_node_any)
			if fill_node_any is Polygon2D and is_instance_valid(fill_node_any):
				return (fill_node_any as Polygon2D).color
	if province_system != null and province_system.has_method("get_base_province_fill_color"):
		return province_system.call("get_base_province_fill_color", province_state, province_id)
	return Color.WHITE


func _troop_debug_format_color(color: Color) -> String:
	return color.to_html(true)


func _troop_debug_owner_type_display(owner_type: String) -> String:
	if owner_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return "friendly"
	if owner_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		return "enemy"
	if owner_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
		return "neutral"
	return owner_type


func _append_troop_debug_snapshot_lines(out: Array[String], prefix: String, snapshot: Dictionary) -> void:
	if snapshot.is_empty():
		out.append("- %s: unavailable" % prefix)
		return
	var province_ids: Array[int] = []
	for key in snapshot.keys():
		province_ids.append(int(key))
	province_ids.sort()
	out.append("- %s:" % prefix)
	for province_id in province_ids:
		var entry: Dictionary = snapshot.get(province_id, {})
		var province_name: String = String(entry.get("name", "Province %d" % province_id))
		var resident_troops: int = maxi(0, int(entry.get("troops", 0)))
		var invading_troops: int = maxi(0, int(entry.get("invading_troops", 0)))
		var owner_type: String = _troop_debug_owner_type_display(String(entry.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)))
		var faction_id: int = int(entry.get("faction_id", 0))
		var faction_name: String = _friendly_boss_debug_faction_name(faction_id)
		var fill_color: String = String(entry.get("fill_color", _troop_debug_format_color(Color.WHITE)))
		if invading_troops > 0:
			out.append("  * %s: %d (type: %s, faction: %s [%d], fill: #%s, invading: %d)" % [province_name, resident_troops, owner_type, faction_name, faction_id, fill_color, invading_troops])
		else:
			out.append("  * %s: %d (type: %s, faction: %s [%d], fill: #%s)" % [province_name, resident_troops, owner_type, faction_name, faction_id, fill_color])


func _append_troop_debug_invasion_diagnostics(out: Array[String], entry: Dictionary) -> void:
	var turn_value: int = int(entry.get("turn", -1))
	var tick_id: int = int(entry.get("tick_id", -1))
	var lines: Array = entry.get("lines", [])
	var start_snapshot: Dictionary = entry.get("start_snapshot", {})
	var end_snapshot: Dictionary = entry.get("end_snapshot", {})
	var pending_entries: Array[Dictionary] = []
	var event_seq: int = 0
	for line_any in lines:
		var line: String = String(line_any)
		if line.find("The invasion is pending") == -1 and line.find("invasion resolved") == -1:
			continue
		var pending_entry_id: String = "inv-%d-%d-%d" % [turn_value, tick_id, event_seq]
		var resolve_reason: String = "normal"
		if line.find("invasion resolved") != -1 and line.find("Both sides lost 0 troops") != -1:
			resolve_reason = "zero_loss_resolution"
		pending_entries.append({
			"pending_entry_id": pending_entry_id,
			"turn": turn_value,
			"tick": tick_id,
			"event_seq": event_seq,
			"phase_seq": event_seq,
			"source_system": "troop_debug_stream",
			"event_text": line,
			"resolve_reason": resolve_reason,
			"attacker_actor_id": "unknown",
			"defender_actor_id": "unknown",
			"attacker_troops_before": "unknown",
			"defender_troops_before": "unknown",
			"attacker_troops_after": "unknown",
			"defender_troops_after": "unknown",
			"state_mutation_applied": "unknown"
		})
		event_seq += 1
	out.append("- Invasion resolution diagnostics:")
	if pending_entries.is_empty():
		out.append("  * No invasion pending/resolution lines were recorded in this turn's troop stream.")
	else:
		for diag in pending_entries:
			out.append("  * pending_entry_id=%s created_turn=%d created_tick=%d resolved_turn=%d resolved_tick=%d event_seq=%d phase_seq=%d source_system=%s resolve_reason=%s attacker_actor_id=%s defender_actor_id=%s attacker_before=%s defender_before=%s attacker_after=%s defender_after=%s state_mutation_applied=%s event=\"%s\"" % [
				String(diag.get("pending_entry_id", "unknown")),
				int(diag.get("turn", -1)),
				int(diag.get("tick", -1)),
				int(diag.get("turn", -1)),
				int(diag.get("tick", -1)),
				int(diag.get("event_seq", -1)),
				int(diag.get("phase_seq", -1)),
				String(diag.get("source_system", "unknown")),
				String(diag.get("resolve_reason", "unknown")),
				String(diag.get("attacker_actor_id", "unknown")),
				String(diag.get("defender_actor_id", "unknown")),
				String(diag.get("attacker_troops_before", "unknown")),
				String(diag.get("defender_troops_before", "unknown")),
				String(diag.get("attacker_troops_after", "unknown")),
				String(diag.get("defender_troops_after", "unknown")),
				String(diag.get("state_mutation_applied", "unknown")),
				String(diag.get("event_text", ""))
			])
	out.append("- Province bucket checks (garrison/invasion_pending):")
	if start_snapshot.is_empty() or end_snapshot.is_empty():
		out.append("  * Snapshot data unavailable for pre/post bucket diagnostics.")
		return
	var province_ids: Array[int] = []
	for key in end_snapshot.keys():
		province_ids.append(int(key))
	province_ids.sort()
	for province_id in province_ids:
		var start_entry: Dictionary = start_snapshot.get(province_id, {})
		var end_entry: Dictionary = end_snapshot.get(province_id, {})
		var start_garrison: int = maxi(0, int(start_entry.get("troops", 0)))
		var end_garrison: int = maxi(0, int(end_entry.get("troops", 0)))
		var start_pending: int = maxi(0, int(start_entry.get("invading_troops", 0)))
		var end_pending: int = maxi(0, int(end_entry.get("invading_troops", 0)))
		var name: String = String(end_entry.get("name", start_entry.get("name", "Province %d" % province_id)))
		out.append("  * province=%s [%d] garrison_before=%d garrison_after=%d invasion_pending_before=%d invasion_pending_after=%d delta_garrison=%d delta_invasion_pending=%d" % [
			name,
			province_id,
			start_garrison,
			end_garrison,
			start_pending,
			end_pending,
			end_garrison - start_garrison,
			end_pending - start_pending
		])

func _on_troop_debug_dump_requested() -> void:
	var records: Array[Dictionary] = []
	var previous_turn: int = -1
	for entry_any in _troop_debug_turns:
		var entry: Dictionary = entry_any
		var turn_value: int = int(entry.get("turn", -1))
		var tick_id: int = int(entry.get("tick_id", -1))
		var continuity_warning: String = ""
		if previous_turn >= 0 and turn_value != previous_turn + 1:
			continuity_warning = "previous turn was %d; expected %d but got %d" % [previous_turn, previous_turn + 1, turn_value]
		var start_snapshot: Dictionary = entry.get("start_snapshot", {})
		var end_snapshot: Dictionary = entry.get("end_snapshot", {})
		var lines_any: Variant = entry.get("lines", [])
		var movement_lines: Array[String] = []
		if lines_any is Array and not (lines_any as Array).is_empty():
			for line_any in lines_any:
				movement_lines.append(String(line_any))
		var invasion_diagnostics: Array[Dictionary] = _build_troop_debug_invasion_diagnostics(entry)
		records.append({
			"turn": turn_value,
			"tick_id": tick_id,
			"phase": "end_of_enemy_turn",
			"continuity_warning": continuity_warning,
			"start_snapshot": start_snapshot,
			"end_snapshot": end_snapshot,
			"movement_lines": movement_lines,
			"invasion_diagnostics": invasion_diagnostics
		})
		previous_turn = turn_value
	var payload: Dictionary = {
		"schema": "troop_debug_dump_v3",
		"captured_utc": Time.get_datetime_string_from_system(true, true),
		"record_count": records.size(),
		"records": records
	}
	_write_debug_dump_file("troop_debug", payload)


func _on_march_debug_dump_requested() -> void:
	var records: Array[Dictionary] = []
	if enemy_turn_system != null and enemy_turn_system.has_method("get_march_diagnostic_records"):
		var records_any: Variant = enemy_turn_system.call("get_march_diagnostic_records")
		if records_any is Array:
			for record_any in records_any:
				if record_any is Dictionary:
					records.append((record_any as Dictionary).duplicate(true))
	var payload: Dictionary = {
		"schema": "march_debug_dump_v1",
		"captured_utc": Time.get_datetime_string_from_system(true, true),
		"turn": turn_number,
		"phase": String(_current_phase),
		"record_count": records.size(),
		"current_snapshot": _capture_province_troop_snapshot(),
		"records": records,
		"notes": {
			"purpose": "Compare march planning estimates against executed province outcomes.",
			"key_fields": [
				"plan.selected_candidate_diagnostic.estimate.total_troops_needed_to_conquer_before_pending",
				"plan.selected_candidate_diagnostic.estimate.troops_needed_to_conquer_after_pending_and_margin",
				"plan.selected_candidate_diagnostic.estimate.max_moving_troops_available",
				"plan.selected_candidate_diagnostic.estimate.sent_enough_for_conquest_with_margin",
				"destination_before",
				"destination_after"
			]
		}
	}
	_write_debug_dump_file("march_debug", payload)


func _build_troop_debug_invasion_diagnostics(entry: Dictionary) -> Array[Dictionary]:
	var diagnostics: Array[Dictionary] = []
	var turn_value: int = int(entry.get("turn", -1))
	var tick_id: int = int(entry.get("tick_id", -1))
	var lines: Array = entry.get("lines", [])
	var event_seq: int = 0
	for line_any in lines:
		var line: String = String(line_any)
		if line.find("The invasion is pending") == -1 and line.find("invasion resolved") == -1:
			continue
		var resolve_reason: String = "normal"
		if line.find("invasion resolved") != -1 and line.find("Both sides lost 0 troops") != -1:
			resolve_reason = "zero_loss_resolution"
		diagnostics.append({
			"pending_entry_id": "inv-%d-%d-%d" % [turn_value, tick_id, event_seq],
			"turn": turn_value,
			"tick_id": tick_id,
			"event_seq": event_seq,
			"source_system": "troop_debug_stream",
			"resolve_reason": resolve_reason,
			"event_text": line
		})
		event_seq += 1
	return diagnostics


func _write_debug_dump_file(prefix: String, payload: Dictionary) -> void:
	var dir_path: String = ProjectSettings.globalize_path("user://debug_dumps")
	var mkdir_error: Error = DirAccess.make_dir_recursive_absolute(dir_path)
	if mkdir_error != OK and not DirAccess.dir_exists_absolute(dir_path):
		push_warning("Debug dump write skipped: failed to create directory at %s (error %d)." % [dir_path, int(mkdir_error)])
		return
	var timestamp: String = Time.get_datetime_string_from_system(false, true).replace(":", "-")
	var file_path: String = "%s/%s_%s.json" % [dir_path, prefix, timestamp]
	var file: FileAccess = FileAccess.open(file_path, FileAccess.WRITE)
	if file == null:
		push_warning("Debug dump write skipped: failed to open %s for write." % file_path)
		return
	file.store_string(JSON.stringify(payload, "\t"))
	file.flush()


func _parse_debug_kv_line(line: String) -> Dictionary:
	var fields: Dictionary = {}
	var idx: int = line.find(":")
	if idx < 0:
		return fields
	var body: String = line.substr(idx + 1).strip_edges()
	var segments: PackedStringArray = body.split(" ")
	for segment in segments:
		var eq_index: int = segment.find("=")
		if eq_index <= 0:
			continue
		var key: String = segment.substr(0, eq_index).strip_edges()
		var value: String = segment.substr(eq_index + 1).strip_edges()
		fields[key] = value.trim_suffix(".")
	return fields


func _friendly_boss_debug_faction_name(faction_id: int) -> String:
	if faction_id < 0:
		return "Unknown"
	if faction_id == 0:
		return "Friendly"
	if boss_system != null and boss_system.has_method("is_friendly_boss_faction_id") and bool(boss_system.call("is_friendly_boss_faction_id", faction_id)):
		return "Friendly Boss"
	if province_system != null and province_system.has_method("get_faction_display_name"):
		return String(province_system.call("get_faction_display_name", maxi(1, faction_id)))
	return "Faction %d" % faction_id


func get_campaign_current_level_progress() -> int:
	return LevelConfig.clamp_campaign_level_progress(campaign_level_progress)


func get_campaign_total_levels() -> int:
	return LevelConfig.get_campaign_total_levels()


func is_campaign_final_level_active() -> bool:
	return LevelConfig.is_campaign_final_level(get_campaign_current_level_progress())


func get_campaign_selected_level_mode() -> String:
	return LevelConfig.normalize_campaign_level_mode(campaign_selected_level_mode)


func get_campaign_selected_level_mode_display_name() -> String:
	return LevelConfig.get_campaign_level_mode_display_name(get_campaign_selected_level_mode())


func set_campaign_selected_level_mode(level_mode: String) -> void:
	campaign_selected_level_mode = LevelConfig.normalize_campaign_level_mode(level_mode)


func get_campaign_next_boss_count() -> int:
	return LevelConfig.get_campaign_boss_count_for_mode(get_campaign_selected_level_mode(), get_campaign_current_level_progress())


func get_campaign_enemy_troop_level_bonus_total() -> int:
	return maxi(0, campaign_enemy_troop_level_bonus_total)

func get_campaign_enemy_troop_increase_per_level() -> int:
	return LevelConfig.get_campaign_enemy_troop_increase_per_level()


func get_campaign_boss_progress_steps_total() -> int:
	return maxi(0, campaign_total_boss_progress_steps)


func get_campaign_expected_boss_show_up_turn() -> int:
	var level_progress: int = get_campaign_current_level_progress()
	var tutorial_active: bool = false
	if has_method("is_opening_gameplay_tutorial_active"):
		tutorial_active = bool(call("is_opening_gameplay_tutorial_active"))
	return maxi(1, int(LevelConfig.get_boss_show_up_turn_for_level(level_progress, tutorial_active)))




func _has_any_live_boss_presence_on_map_or_runtime() -> bool:
	if boss_system != null:
		if boss_system.has_method("is_boss_active") and bool(boss_system.is_boss_active()):
			return true
		if boss_system.has_method("get_active_boss_ids"):
			var active_ids_variant: Variant = boss_system.call("get_active_boss_ids")
			if active_ids_variant is Array and not active_ids_variant.is_empty():
				return true
	for province_state_any in _province_persistence:
		if not (province_state_any is Dictionary):
			continue
		var province_state: Dictionary = province_state_any
		if bool(province_state.get("is_boss_home", false)):
			return true
		if bool(province_state.get("is_boss_faction_province", false)):
			return true
	return false


func get_campaign_boss_defensive_bonus_map() -> Dictionary:
	return campaign_boss_defensive_bonus_map.duplicate()


func get_campaign_boss_offensive_bonus_map() -> Dictionary:
	return campaign_boss_offensive_bonus_map.duplicate()


func get_campaign_boss_part_extra_hits_to_kill(part_name: String) -> int:
	return maxi(0, int(campaign_boss_defensive_bonus_map.get(String(part_name), 0)))


func get_campaign_boss_offense_bonus_value(bonus_key: String) -> int:
	return maxi(0, int(campaign_boss_offensive_bonus_map.get(String(bonus_key), 0)))


func get_campaign_between_level_summary_text() -> String:
	return String(campaign_between_level_summary_text).strip_edges()


func _create_empty_campaign_upgrade_discount_map() -> Dictionary:
	return {
		"bigger": 0,
		"heavier": 0,
		"poison": 0,
		"forcefield": 0,
		"magnet": 0
	}


func get_campaign_permanent_upgrade_points_unspent() -> int:
	return maxi(0, campaign_permanent_upgrade_points_unspent)


func get_campaign_permanent_upgrade_discount_map() -> Dictionary:
	# Records accumulated price increases that the player chose to prevent.
	var sanitized_map: Dictionary = _create_empty_campaign_upgrade_discount_map()
	for upgrade_type in sanitized_map.keys():
		var key: String = String(upgrade_type)
		sanitized_map[key] = maxi(0, int(campaign_permanent_upgrade_discount_map.get(key, 0)))
	return sanitized_map


func get_permanent_upgrade_cost_reduction(upgrade_type: String) -> int:
	return maxi(0, int(get_campaign_permanent_upgrade_discount_map().get(String(upgrade_type), 0)))


func get_discounted_upgrade_cost_for_level(upgrade_type: String, level_number: int) -> int:
	var base_cost: int = LevelConfig.get_upgrade_base_cost_for_type(upgrade_type)
	var standard_cost: int = LevelConfig.get_upgrade_cost_for_level(upgrade_type, level_number)
	if base_cost >= 999999999:
		return standard_cost
	return maxi(base_cost, standard_cost - get_permanent_upgrade_cost_reduction(upgrade_type))


func get_discounted_upgrade_purchase_cost(upgrade_type: String) -> int:
	return get_discounted_upgrade_cost_for_level(upgrade_type, get_campaign_current_level_progress())


func get_discounted_upgrade_purchase_cost_map() -> Dictionary:
	return {
		"bigger": get_discounted_upgrade_purchase_cost("bigger"),
		"heavier": get_discounted_upgrade_purchase_cost("heavier"),
		"poison": get_discounted_upgrade_purchase_cost("poison"),
		"forcefield": get_discounted_upgrade_purchase_cost("forcefield"),
		"magnet": get_discounted_upgrade_purchase_cost("magnet")
	}


func _can_protect_campaign_upgrade_price(upgrade_type: String) -> bool:
	var previous_level: int = maxi(1, _pending_campaign_upgrade_previous_level)
	var next_level: int = get_campaign_current_level_progress()
	if next_level <= previous_level:
		return false
	return get_discounted_upgrade_cost_for_level(upgrade_type, next_level) > get_discounted_upgrade_cost_for_level(upgrade_type, previous_level)


func _protect_campaign_upgrade_price(upgrade_type: String) -> bool:
	if not _can_protect_campaign_upgrade_price(upgrade_type):
		return false
	var previous_cost: int = get_discounted_upgrade_cost_for_level(upgrade_type, _pending_campaign_upgrade_previous_level)
	var next_standard_cost: int = LevelConfig.get_upgrade_cost_for_level(upgrade_type, get_campaign_current_level_progress())
	campaign_permanent_upgrade_discount_map[upgrade_type] = maxi(0, next_standard_cost - previous_cost)
	campaign_permanent_upgrade_discount_map = get_campaign_permanent_upgrade_discount_map()
	return true


func _rebuild_campaign_runtime_scalars() -> void:
	campaign_level_progress = LevelConfig.clamp_campaign_level_progress(campaign_level_progress)
	campaign_selected_level_mode = LevelConfig.normalize_campaign_level_mode(campaign_selected_level_mode)
	campaign_total_cleared_levels = maxi(0, campaign_total_cleared_levels)
	campaign_total_easy_clears = maxi(0, campaign_total_easy_clears)
	campaign_total_hard_clears = maxi(0, campaign_total_hard_clears)
	campaign_total_boss_progress_steps = maxi(0, campaign_total_boss_progress_steps)
	campaign_enemy_troop_level_bonus_total = maxi(0, campaign_enemy_troop_level_bonus_total)
	campaign_permanent_upgrade_points_unspent = maxi(0, campaign_permanent_upgrade_points_unspent)
	campaign_permanent_upgrade_discount_map = get_campaign_permanent_upgrade_discount_map()
	campaign_boss_defensive_bonus_map = LevelConfig.build_campaign_boss_defensive_bonus_map(campaign_level_progress - 1)
	campaign_boss_offensive_bonus_map = LevelConfig.build_campaign_boss_offensive_bonus_map(campaign_total_boss_progress_steps)
	LevelConfig.set_runtime_campaign_level_progress(campaign_level_progress)
	LevelConfig.set_runtime_campaign_enemy_troop_level_bonus_total(campaign_enemy_troop_level_bonus_total)


func _reset_campaign_progression_state() -> void:
	campaign_level_progress = 1
	campaign_selected_level_mode = LevelConfig.CAMPAIGN_LEVEL_MODE_EASY
	campaign_last_completed_level_mode = ""
	campaign_total_cleared_levels = 0
	campaign_total_easy_clears = 0
	campaign_total_hard_clears = 0
	campaign_total_boss_progress_steps = 0
	campaign_enemy_troop_level_bonus_total = 0
	campaign_debug_bonus_gold_per_turn = 0
	campaign_between_level_summary_text = ""
	campaign_permanent_upgrade_points_unspent = 0
	campaign_permanent_upgrade_discount_map = _create_empty_campaign_upgrade_discount_map()
	_pending_campaign_upgrade_summary_text = ""
	_pending_campaign_victory_cutscene_summary_text = ""
	_campaign_level_boss_spawn_committed = false
	_rebuild_campaign_runtime_scalars()


func _get_campaign_boss_defensive_label_map() -> Dictionary:
	return {
		LevelConfig.BOSS_PART_LEFT_ARM: "Left arm",
		LevelConfig.BOSS_PART_RIGHT_ARM: "Right arm",
		LevelConfig.BOSS_PART_LEFT_LEG: "Left leg",
		LevelConfig.BOSS_PART_RIGHT_LEG: "Right leg",
		LevelConfig.BOSS_PART_HEAD: "Head"
	}


func _get_campaign_boss_offensive_label_map() -> Dictionary:
	return {
		LevelConfig.BOSS_OFFENSE_LEFT_ARM_PUNCH: "Left arm punch kills",
		LevelConfig.BOSS_OFFENSE_RIGHT_ARM_PUNCH: "Right arm punch kills",
		LevelConfig.BOSS_OFFENSE_LEFT_LEG_KICK: "Left leg kick buildings",
		LevelConfig.BOSS_OFFENSE_RIGHT_LEG_KICK: "Right leg kick buildings",
		LevelConfig.BOSS_OFFENSE_RECRUIT: "Boss recruit bonus"
	}


func _get_campaign_upgrade_label_map() -> Dictionary:
	return {
		"bigger": "Bigger Ball",
		"heavier": "Heavier Ball",
		"poison": "Wind Control",
		"forcefield": "Forcefield",
		"magnet": "Magnet"
	}


func _build_campaign_upgrade_discount_summary_line() -> String:
	var label_map: Dictionary = _get_campaign_upgrade_label_map()
	var ordered_keys: Array[String] = ["bigger", "heavier", "poison", "forcefield", "magnet"]
	var parts: Array[String] = []
	for key in ordered_keys:
		var reduction: int = get_permanent_upgrade_cost_reduction(key)
		if reduction <= 0:
			continue
		var base_cost: int = LevelConfig.get_upgrade_base_cost_for_type(key)
		var discounted_cost: int = get_discounted_upgrade_purchase_cost(key)
		parts.append("%s %d→%d" % [String(label_map.get(key, key.capitalize())), base_cost, discounted_cost])
	if parts.is_empty():
		return "Permanent upgrade discounts: none allocated yet."
	return "Permanent upgrade discounts: %s." % ", ".join(parts)


func _format_campaign_bonus_map_lines(bonus_map: Dictionary, ordered_keys: Array, label_map: Dictionary, suffix: String) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for raw_key in ordered_keys:
		var key: String = String(raw_key)
		var value: int = int(bonus_map.get(key, 0))
		if value <= 0:
			continue
		parts.append("%s +%d%s" % [String(label_map.get(key, key)), value, suffix])
	if parts.is_empty():
		return "None yet"
	return ", ".join(parts)


func _build_campaign_progression_summary(result: Dictionary) -> String:
	var lines: PackedStringArray = PackedStringArray()
	var completed_level: int = int(result.get("completed_level", get_campaign_current_level_progress()))
	var next_level: int = int(result.get("next_level", get_campaign_current_level_progress()))
	var level_mode: String = String(result.get("mode", get_campaign_selected_level_mode()))
	var mode_name: String = LevelConfig.get_campaign_level_mode_display_name(level_mode)
	var step_advance: int = int(result.get("step_advance", 0))
	var boss_step_gain: int = int(result.get("boss_progress_steps_gained", 0))
	var troop_bonus_gain: int = int(result.get("troop_bonus_gained", 0))
	var reward_points_gain: int = int(result.get("reward_points_gained", 0))
	var next_boss_count: int = int(result.get("next_level_boss_count", 1))
	var completed_campaign: bool = bool(result.get("campaign_completed", false))

	lines.append("Level %d cleared on %s." % [completed_level, mode_name])
	if completed_campaign:
		lines.append("Campaign complete. You cleared Level %d/%d." % [completed_level, get_campaign_total_levels()])
	else:
		lines.append("Advance +%d step(s). Next level: %d/%d." % [step_advance, next_level, get_campaign_total_levels()])

	lines.append("Enemy province troop level bonus: +%d total (+%d this clear)." % [get_campaign_enemy_troop_level_bonus_total(), troop_bonus_gain])
	lines.append("Boss HP is based on campaign Level %d; offensive progression gained this clear: +%d step(s)." % [next_level, boss_step_gain])
	lines.append("Ball-upgrade prices rise with campaign level and stay fixed across turns within a level.")
	if not completed_campaign:
		lines.append("Next level boss count: %d." % next_boss_count)

	var defensive_lines: String = _format_campaign_bonus_map_lines(
		campaign_boss_defensive_bonus_map,
		LevelConfig.get_campaign_boss_defensive_rotation(),
		_get_campaign_boss_defensive_label_map(),
		" hit"
	)
	lines.append("Level-based boss defensive boosts: %s." % defensive_lines)
	lines.append("Level clears so far — Easy: %d, Hard: %d." % [campaign_total_easy_clears, campaign_total_hard_clears])
	return "\n".join(lines)


func _apply_campaign_level_completion(level_mode: String) -> Dictionary:
	var normalized_mode: String = LevelConfig.normalize_campaign_level_mode(level_mode)
	var completed_level: int = get_campaign_current_level_progress()
	var was_final_level: bool = LevelConfig.is_campaign_final_level(completed_level)
	var step_advance: int = 0 if was_final_level else LevelConfig.get_campaign_step_advance_for_mode(normalized_mode)
	var boss_progress_gain: int = LevelConfig.get_campaign_boss_progress_steps_for_mode(normalized_mode)
	var troop_bonus_gain: int = LevelConfig.get_campaign_enemy_troop_bonus_gain_for_mode(normalized_mode)
	var reward_points_gain: int = 0

	campaign_last_completed_level_mode = normalized_mode
	campaign_total_cleared_levels += 1
	if normalized_mode == LevelConfig.CAMPAIGN_LEVEL_MODE_HARD:
		campaign_total_hard_clears += 1
	else:
		campaign_total_easy_clears += 1
	campaign_total_boss_progress_steps += boss_progress_gain
	campaign_enemy_troop_level_bonus_total += troop_bonus_gain
	campaign_permanent_upgrade_points_unspent += reward_points_gain

	if not was_final_level:
		campaign_level_progress = LevelConfig.clamp_campaign_level_progress(completed_level + step_advance)
	else:
		campaign_level_progress = completed_level

	_rebuild_campaign_runtime_scalars()

	var next_level: int = get_campaign_current_level_progress()
	var completed_campaign: bool = was_final_level
	var next_boss_count: int = 1 if completed_campaign else LevelConfig.get_campaign_boss_count_for_mode(get_campaign_selected_level_mode(), next_level)
	var result: Dictionary = {
		"mode": normalized_mode,
		"completed_level": completed_level,
		"step_advance": step_advance,
		"boss_progress_steps_gained": boss_progress_gain,
		"troop_bonus_gained": troop_bonus_gain,
		"reward_points_gained": reward_points_gain,
		"next_level": next_level,
		"next_level_boss_count": next_boss_count,
		"campaign_completed": completed_campaign
	}
	campaign_between_level_summary_text = _build_campaign_progression_summary(result)
	result["summary_text"] = campaign_between_level_summary_text
	return result


func _complete_current_campaign_level_from_conquest() -> void:
	var completion_result: Dictionary = _apply_campaign_level_completion(get_campaign_selected_level_mode())
	var summary_text: String = String(completion_result.get("summary_text", "")).strip_edges()
	if bool(completion_result.get("campaign_completed", false)):
		_show_campaign_victory_cutscene_then_complete(summary_text)
		return
	_begin_campaign_upgrade_choice(summary_text, int(completion_result.get("completed_level", 1)))


func _show_campaign_victory_cutscene_then_complete(summary_text: String) -> void:
	var cutscene_id: String = "trigger_33"
	if ui == null or not ui.has_method("show_cutscene") or _seen_cutscene_ids.has(cutscene_id):
		_enter_campaign_complete_state(summary_text)
		return

	var cutscene: Dictionary = CutsceneLibraryScript.get_cutscene_definition(cutscene_id)
	if cutscene.is_empty():
		_enter_campaign_complete_state(summary_text)
		return

	_pending_campaign_victory_cutscene_summary_text = summary_text.strip_edges()
	cutscene["level"] = maxi(1, int(get_campaign_current_level_progress()))
	_seen_cutscene_ids[cutscene_id] = true
	if ui.has_signal("cutscene_finished"):
		var done_callable: Callable = Callable(self, "_on_campaign_victory_cutscene_finished")
		if not ui.cutscene_finished.is_connected(done_callable):
			ui.cutscene_finished.connect(done_callable)
	ui.call("show_cutscene", cutscene)


func _on_campaign_victory_cutscene_finished(cutscene_id: String) -> void:
	if cutscene_id != "trigger_33":
		return
	if ui != null and ui.has_signal("cutscene_finished"):
		var done_callable: Callable = Callable(self, "_on_campaign_victory_cutscene_finished")
		if ui.cutscene_finished.is_connected(done_callable):
			ui.cutscene_finished.disconnect(done_callable)
	var summary_text: String = _pending_campaign_victory_cutscene_summary_text
	_pending_campaign_victory_cutscene_summary_text = ""
	_enter_campaign_complete_state(summary_text)


func _is_skip_to_end_running() -> bool:
	return _skip_to_end_running


func _can_show_skip_to_end_button() -> bool:
	# Freeplay has no end to skip to. Keep ordinary rest/turn controls.
	if freeplay_enabled:
		return false
	if _current_phase != LevelConfig.PHASE_GRAND_MAP:
		return false
	if state == GameState.GAME_OVER:
		return false
	if _campaign_transition_in_progress:
		return false
	if _awaiting_campaign_upgrade_choice:
		return false
	if _awaiting_engagement_summary_ack:
		return false
	if _skip_to_end_running:
		return true
	# Do not start a skip while an older battle preview still owns the camera.
	if is_auto_engagement_preview_active():
		return false
	if is_paused:
		return false
	if dragging or _drag_pending:
		return false
	if ball != null and is_instance_valid(ball):
		return false
	if state != GameState.GRAND_MAP:
		return false
	return _count_player_controlled_provinces() > 0 and _count_total_provinces() > 0


func _get_skip_to_end_pause_seconds() -> float:
	return maxf(0.0, float(LevelConfig.GRAND_MAP_SKIP_TO_END_TURN_PAUSE_SECONDS))


func _append_skip_to_end_trace_line(line: String) -> void:
	var trimmed_line: String = line.strip_edges()
	if trimmed_line == "":
		return
	print(trimmed_line)
	var file: FileAccess = FileAccess.open(SKIP_TO_END_TRACE_LOG_PATH, FileAccess.READ_WRITE)
	if file == null:
		file = FileAccess.open(SKIP_TO_END_TRACE_LOG_PATH, FileAccess.WRITE)
	if file == null:
		return
	file.seek_end()
	file.store_line(trimmed_line)


func _reset_skip_to_end_trace_log() -> void:
	var file: FileAccess = FileAccess.open(SKIP_TO_END_TRACE_LOG_PATH, FileAccess.WRITE)
	if file == null:
		return
	file.store_line("=== Skip-to-End trace started: %s ===" % Time.get_datetime_string_from_system())


func _log_skip_to_end_trace(stage: String, details: String = "") -> void:
	var detail_suffix: String = ""
	if details.strip_edges() != "":
		detail_suffix = " | %s" % details.strip_edges()
	_append_skip_to_end_trace_line("[SkipToEndTrace] %s | turn=%d level=%d phase=%s state=%s player=%d/%d invaded=%d%s" % [
		stage,
		int(turn_number),
		int(level_index),
		String(_current_phase),
		str(state),
		_count_player_controlled_provinces(),
		_count_total_provinces(),
		enemy_turn_system.get_invaded_friendly_province_ids().size() if enemy_turn_system != null and enemy_turn_system.has_method("get_invaded_friendly_province_ids") else -1,
		detail_suffix
	])


func _cancel_skip_to_end() -> void:
	# Stop at the next completed turn boundary; no battle previews are queued
	# during Skip to End, so only the strategic turn and map sync must finish.
	_skip_to_end_cancel_requested = true
	_log_skip_to_end_trace("cancel_requested")
	if ui_bridge != null:
		ui_bridge.sync_ui_button_states()


func _get_skip_to_end_terminal_state() -> String:
	var total_provinces: int = _count_total_provinces()
	if total_provinces <= 0:
		return "defeat"
	var player_controlled: int = _count_player_controlled_provinces()
	if player_controlled <= 0:
		return "defeat"
	if _has_met_campaign_conquest_victory_condition():
		return "victory"
	return ""


func _resolve_skip_to_end_terminal_state(terminal_state: String) -> void:
	match terminal_state:
		"victory":
			if _handle_full_conquest_before_boss_arrival():
				if ui_bridge != null:
					ui_bridge.sync_ui_button_states()
				return
			_complete_current_campaign_level_from_conquest()
		"defeat":
			_enter_game_over_state()
		_:
			if ui_bridge != null:
				ui_bridge.sync_ui_button_states()


func _run_skip_to_end_loop() -> void:
	# Draw the status/button before starting the first potentially expensive turn.
	await get_tree().process_frame
	while _skip_to_end_running and not _skip_to_end_cancel_requested:
		_log_skip_to_end_trace("loop_start")
		var terminal_state_before: String = _get_skip_to_end_terminal_state()
		if terminal_state_before != "":
			_log_skip_to_end_trace("terminal_before", terminal_state_before)
			_skip_to_end_running = false
			_skip_to_end_cancel_requested = false
			_skip_to_end_suppress_terminal_resolution = false
			flush_pending_skip_to_end_visuals()
			_resolve_skip_to_end_terminal_state(terminal_state_before)
			return

		if enemy_turn_system == null or level_flow == null:
			_cancel_skip_to_end()
			break

		_clear_engagement_summary_wait_state()
		_set_magnet_placement_armed(false)
		_current_phase = LevelConfig.PHASE_GRAND_MAP
		state = GameState.GRAND_MAP
		_active_engagement_province_id = -1

		_skip_to_end_suppress_terminal_resolution = true
		var refresh_serial_before: int = _grand_map_turn_refresh_serial
		var next_turn_number: int = turn_number + 1
		_log_skip_to_end_trace("before_advance", "next_turn=%d" % next_turn_number)
		# Identical strategic calculation to an ordinary completed turn; only
		# the player action is absent.
		enemy_turn_system.advance_grand_map_turn_after_rest("Skip to End — resolved turn %d automatically." % next_turn_number)
		_log_skip_to_end_trace("after_advance")

		# Skip always resolves combat numerically and refreshes the grand map
		# once per turn, regardless of the normal autobattle visual preference.
		if should_batch_skip_to_end_visual_flush():
			flush_pending_skip_to_end_visuals()
		await get_tree().process_frame
		while is_auto_engagement_preview_active():
			await get_tree().process_frame
		# Drain callbacks normally flush automatically. These guards also handle
		# empty/cancelled preview queues without silently skipping a map update.
		_flush_grand_map_refresh_after_previews()
		flush_pending_skip_to_end_visuals()
		if _grand_map_turn_refresh_serial == refresh_serial_before:
			_perform_grand_map_turn_refresh()
		# Let Godot present the fully refreshed turn, not just mutate its data.
		await get_tree().process_frame
		_skip_to_end_suppress_terminal_resolution = false
		_log_skip_to_end_trace("after_presentation")

		var pause_seconds: float = _get_skip_to_end_pause_seconds()
		if pause_seconds > 0.0:
			await get_tree().create_timer(pause_seconds).timeout
			_log_skip_to_end_trace("after_pause", "pause_seconds=%.3f" % pause_seconds)

		# Even when Stop Skipping was pressed mid-battle, an already completed
		# victory/defeat must still resolve at the presentation boundary.
		var terminal_state_after: String = _get_skip_to_end_terminal_state()
		if terminal_state_after != "":
			_log_skip_to_end_trace("terminal_after", terminal_state_after)
			_skip_to_end_running = false
			_skip_to_end_cancel_requested = false
			_skip_to_end_suppress_terminal_resolution = false
			_resolve_skip_to_end_terminal_state(terminal_state_after)
			return

		if _skip_to_end_cancel_requested or not _skip_to_end_running:
			_log_skip_to_end_trace("loop_break", "running=%s cancel=%s" % [str(_skip_to_end_running), str(_skip_to_end_cancel_requested)])
			break

	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false
	_log_skip_to_end_trace("loop_exit")
	_flush_grand_map_refresh_after_previews()
	flush_pending_skip_to_end_visuals()
	if ui_bridge != null:
		ui_bridge.sync_ui_button_states()

func _ready() -> void:
	_init_systems()
	performance_diagnostics = PerformanceDiagnosticsScript.new()
	performance_diagnostics.call("setup", self)
	add_child(performance_diagnostics)
	_apply_visual_layer_defaults()
	_ensure_global_background_backdrop()
	_setup_aim_line()
	_setup_projection_line()
	_init_tutorial_guide()

	if ui_bridge != null:
		ui_bridge.setup_ui()

	if ui != null and ui.has_signal("campaign_upgrade_selected") and not ui.campaign_upgrade_selected.is_connected(_on_campaign_upgrade_selected):
		ui.campaign_upgrade_selected.connect(_on_campaign_upgrade_selected)
	if ui != null and ui.has_signal("province_history_requested") and not ui.province_history_requested.is_connected(_on_province_history_requested):
		ui.province_history_requested.connect(_on_province_history_requested)
	if ui != null and ui.has_signal("save_game_requested"):
		ui.save_game_requested.connect(_download_browser_save)
	if ui != null and ui.has_signal("load_game_requested"):
		ui.load_game_requested.connect(_choose_browser_save_file)

	self.process_mode = Node.PROCESS_MODE_ALWAYS

	if camera_controller != null:
		var viewport_resize_callable: Callable = Callable(camera_controller, "on_viewport_size_changed")
		if not get_viewport().size_changed.is_connected(viewport_resize_callable):
			get_viewport().size_changed.connect(viewport_resize_callable)

	_apply_menu_run_config()
	_grand_map_auto_engagement_visuals_enabled = RunConfig.show_auto_battle_visuals
	# A previous testing session must not leave modified balancing in a normal run.
	if not RunConfig.developer_tools_enabled:
		LevelConfig.set_runtime_debug_balancing(
			LevelConfig.INITIAL_PROVINCE_FRIENDLY_TROOPS,
			LevelConfig.BOSS_HEAD_HIT_POINTS,
			LevelConfig.CONQUERED_PROVINCE_FRIENDLY_TROOPS,
			LevelConfig.CAMPAIGN_ENEMY_TROOP_INCREASE_PER_LEVEL,
			0,
			LevelConfig.BOSS_SHOW_UP_ON_TURN,
			LevelConfig.ENEMY_FACTION_COUNT
		)
		campaign_debug_bonus_gold_per_turn = 0
	_new_run_seed()
	_reset_campaign_progression_state()
	_reset_march_thresholds_to_defaults()
	if boss_system != null and boss_system.has_method("reset_all_boss_progress"):
		boss_system.reset_all_boss_progress()

	if level_flow != null:
		level_flow.ensure_spawn_roots()

	if not RunConfig.pending_loaded_game_payload.is_empty():
		var menu_loaded_payload: Dictionary = RunConfig.pending_loaded_game_payload
		RunConfig.pending_loaded_game_payload = {}
		call_deferred("_restore_browser_saved_game", menu_loaded_payload)
	elif RunConfig.consume_boss_debug_start():
		call_deferred("_begin_boss_debug_direct_assault")
	else:
		call_deferred("_begin_opening_game_flow")

	if camera_controller != null:
		camera_controller.call_deferred("apply_camera_fit")
		get_tree().create_timer(0.12).timeout.connect(Callable(camera_controller, "apply_camera_fit"))


func _store_current_grand_map_camera_state() -> void:
	if _current_phase != LevelConfig.PHASE_GRAND_MAP and state != GameState.GRAND_MAP and state != GameState.BALL_IN_FLIGHT:
		return

	var zoom_value: float = current_camera_zoom
	if camera_2d != null and camera_2d.zoom.x > 0.0001:
		zoom_value = camera_2d.zoom.x

	var min_zoom: float = _grand_map_fit_zoom if _grand_map_fit_zoom > 0.0001 else 0.0001
	_saved_grand_map_zoom = clampf(zoom_value, min_zoom, LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM)
	_saved_grand_map_pan_offset = camera_pan_offset
	_has_saved_grand_map_camera = true


func _restore_saved_grand_map_camera_state() -> void:
	if not _has_saved_grand_map_camera:
		return

	var min_zoom: float = _grand_map_fit_zoom if _grand_map_fit_zoom > 0.0001 else 0.0001
	current_camera_zoom = clampf(_saved_grand_map_zoom, min_zoom, LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM)
	camera_pan_offset = _saved_grand_map_pan_offset


func _clear_saved_grand_map_camera_state() -> void:
	_has_saved_grand_map_camera = false
	_saved_grand_map_pan_offset = Vector2.ZERO
	_saved_grand_map_zoom = 1.0


func _restore_player_camera_view_after_follow(refresh_now: bool = true) -> void:
	_camera_follow_active = false

	if _current_phase == LevelConfig.PHASE_GRAND_MAP and _has_saved_grand_map_camera:
		_restore_saved_grand_map_camera_state()

	if camera_controller != null and refresh_now:
		camera_controller.apply_camera_fit()
	elif camera_2d != null:
		var bar_h: float = 0.0
		if ui and ui.has_method("get_bottom_bar_height"):
			bar_h = float(ui.call("get_bottom_bar_height"))

		var world_offset_y: float = 0.0
		if camera_controller != null and camera_controller.has_method("get_bottom_bar_world_offset"):
			world_offset_y = float(camera_controller.get_bottom_bar_world_offset(bar_h))

		camera_2d.position = camera_pan_offset + Vector2(0.0, world_offset_y)


func _process(_delta: float) -> void:
	_maybe_finalize_opening_gameplay_tutorial()
	if level_flow != null and level_flow.has_method("maybe_show_opening_tutorial_instruction"):
		level_flow.call("maybe_show_opening_tutorial_instruction")
	if province_system != null and province_system.has_method("update_launch_province_pulse"):
		province_system.call("update_launch_province_pulse", Time.get_ticks_msec() / 1000.0)
	var idle_grand_map: bool = _is_idle_grand_map_state()
	_apply_ui_low_motion_mode(idle_grand_map)
	var allow_noncritical_tick: bool = not idle_grand_map or _consume_idle_map_throttle_tick(_delta)
	if input_controller != null and allow_noncritical_tick:
		input_controller.process_drag_preview()


func _is_idle_grand_map_state() -> bool:
	if _current_phase != LevelConfig.PHASE_GRAND_MAP:
		return false
	if state != GameState.GRAND_MAP:
		return false
	if dragging or pan_dragging or _right_mouse_pan_active:
		return false
	if _camera_follow_active:
		return false
	if _drag_pending or _is_auto_charging:
		return false
	if _total_active_touches > 0:
		return false
	return true


func _consume_idle_map_throttle_tick(delta: float) -> bool:
	_idle_map_throttle_accum += maxf(0.0, delta)
	if _idle_map_throttle_accum < IDLE_MAP_THROTTLE_INTERVAL_SECONDS:
		return false
	_idle_map_throttle_accum = 0.0
	return true


func _apply_ui_low_motion_mode(enable_low_motion: bool) -> void:
	if _ui_low_motion_applied == enable_low_motion:
		return
	_ui_low_motion_applied = enable_low_motion
	if ui != null and ui.has_method("set_low_motion_mode"):
		ui.call("set_low_motion_mode", enable_low_motion)


func _physics_process(delta: float) -> void:
	if ui != null and ui.has_method("set_grand_map_clean_view_available"):
		ui.call("set_grand_map_clean_view_available", _current_phase == LevelConfig.PHASE_GRAND_MAP)
	if is_paused:
		return

	# Always run smooth ball follow during flight
	if _camera_follow_active and camera_controller != null and state == GameState.BALL_IN_FLIGHT:
		camera_controller.update_ball_follow(delta)

	# Settlement detection MUST run every frame during BALL_IN_FLIGHT
	if state == GameState.BALL_IN_FLIGHT:
		# The clean-map view is an inspection aid, never an invisible battle.
		if _current_phase != LevelConfig.PHASE_GRAND_MAP and pins_root != null and not pins_root.visible:
			pins_root.visible = true
			if ui != null and ui.has_method("reset_engagement_clean_map"):
				ui.call("reset_engagement_clean_map")
		if ball == null or not is_instance_valid(ball):
			if level_flow != null:
				level_flow.finalize_ball_flight_now()
			_update_screen_shake(delta)
			return

		if ball.has_method("is_sunk_in_water") and bool(ball.call("is_sunk_in_water")):
			if level_flow != null:
				level_flow.on_ball_sunk_in_water()
			_update_screen_shake(delta)
			return

		_record_live_poison_contacts()
		if level_flow != null and level_flow.has_method("poll_visual_building_hits"):
			level_flow.poll_visual_building_hits()

		var now: float = Time.get_ticks_msec() / 1000.0
		if now < _wall_grace_end_time:
			ball.collision_mask = LevelConfig.MASK_PINS | LevelConfig.MASK_ZONES
		else:
			ball.collision_mask = LevelConfig.MASK_PINS | LevelConfig.MASK_WALLS | LevelConfig.MASK_ZONES

		flight_timer += delta
		_pins_ui_accum += delta

		if _pins_ui_accum >= PINS_UI_REFRESH_INTERVAL:
			_pins_ui_accum = 0.0
			var live_standing: int = 0
			if level_flow != null:
				live_standing = level_flow.count_standing_pins()
			var live_downed: int = _initial_pin_count - live_standing
			if ui_bridge != null:
				ui_bridge.ui_set_pins_counts(_initial_pin_count, live_downed)
			if level_flow != null:
				level_flow.refresh_engagement_live_counter()

		var speed: float = ball.linear_velocity.length()

		# GRAND MAP SETTLEMENT — DIRECT ROBUST PATH (this fixes the issue)
		if _current_phase == "grand_map":
			if speed <= float(LevelConfig.BALL_REST_SPEED_EPS):
				rest_timer += delta
				if rest_timer >= float(LevelConfig.BALL_REST_DWELL_SECONDS):
					settle_timer += delta
					if settle_timer >= SETTLE_DELAY_SECONDS:
						_last_ball_end_reason = "rest"
						_finalize_ball_flight()
						return
			else:
				rest_timer = 0.0
				settle_timer = 0.0
		else:
			if speed <= float(LevelConfig.BALL_REST_SPEED_EPS):
				rest_timer += delta
				if rest_timer >= float(LevelConfig.BALL_REST_DWELL_SECONDS):
					settle_timer += delta
					if settle_timer >= SETTLE_DELAY_SECONDS:
						_last_ball_end_reason = "rest"
						if level_flow != null:
							level_flow.finalize_ball_flight_now()
						return
			else:
				rest_timer = 0.0
				settle_timer = 0.0

		if flight_timer > 20.0:
			_last_ball_end_reason = "rest"
			if level_flow != null:
				level_flow.finalize_ball_flight_now()
			return

		_update_screen_shake(delta)
		return

	if _camera_follow_active and camera_controller != null:
		camera_controller.update_ball_follow(delta)

	if state != GameState.BALL_IN_FLIGHT:
		_update_screen_shake(delta)
		return
# Versioned binary Variant state preserves PackedVector2Array and other map data.
# Loading is only permitted at a stable grand-map turn boundary.
func _browser_save_is_available() -> bool:
	return state == GameState.GRAND_MAP and not _skip_to_end_running and _automated_turn_resolution_depth <= 0 and not _province_persistence.is_empty()


func _build_browser_save_payload() -> Dictionary:
	var payload: Dictionary = {
		"format": "SunnySlopesGame",
		"version": 3,
		"wind_control_decrease": wind_control_decrease_mode,
		"map_seed": map_seed,
		"level_index": level_index,
		"map_generation_level": _grand_map_generation_level,
		"turn_number": turn_number,
		"gold": gold_balance,
		"provinces": _province_persistence.duplicate(true),
		"capital_id": _capital_province_id,
		"held_since": _player_province_held_since.duplicate(true),
		"locked_province_id": _locked_province_id_after_win,
		"troop_arrival_locks": _troop_arrival_locks.duplicate(true),
		"economy_initialized_turn": _economy_initialized_turn,
		"boss_state": get_meta("boss_runtime_state", {}).duplicate(true),
		"boss_rolls": get_meta("boss_rolls_completed", 0),
		"boss_spawned_once": get_meta("boss_has_spawned_once", false),
		"boss_spawn_committed": _campaign_level_boss_spawn_committed,
		"campaign": {
			"progress": campaign_level_progress,
			"selected_mode": campaign_selected_level_mode,
			"last_mode": campaign_last_completed_level_mode,
			"cleared": campaign_total_cleared_levels,
			"easy_clears": campaign_total_easy_clears,
			"hard_clears": campaign_total_hard_clears,
			"boss_steps": campaign_total_boss_progress_steps,
			"enemy_bonus": campaign_enemy_troop_level_bonus_total,
			"debug_gold": campaign_debug_bonus_gold_per_turn,
			"defensive_bonuses": campaign_boss_defensive_bonus_map.duplicate(true),
			"offensive_bonuses": campaign_boss_offensive_bonus_map.duplicate(true),
			"upgrade_points": campaign_permanent_upgrade_points_unspent,
			"upgrade_discounts": campaign_permanent_upgrade_discount_map.duplicate(true),
			"enemy_factions": LevelConfig.get_runtime_enemy_faction_count()
		},
		"upgrades": [bigger_count, heavier_count, poison_count, forcefield_count, magnet_count],
		"permanent_upgrades": [permanent_bigger_count, permanent_heavier_count, permanent_poison_count, permanent_forcefield_count, permanent_magnet_count]
	}

	if freeplay_enabled:
		payload["version"] = 4
		payload["freeplay"] = true
		payload["freeplay_regions"] = freeplay_regions.duplicate(true)
	return payload


func _download_browser_save() -> void:
	if not _browser_save_is_available():
		if ui_bridge != null:
			ui_bridge.ui_set_status("Save is available only between battles on the grand map.")
		return
	if not OS.has_feature("web"):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Browser download requires the Web edition.")
		return
	var buffer: PackedByteArray = var_to_bytes(_build_browser_save_payload())
	JavaScriptBridge.download_buffer(buffer, ("sunnyslopes-freeplay-turn-%d.ssave" % turn_number) if freeplay_enabled else ("sunnyslopes-level-%d-turn-%d.ssave" % [campaign_level_progress, turn_number]))
	if ui_bridge != null:
		ui_bridge.ui_set_status("Saved game sent to browser downloads.")


func _choose_browser_save_file() -> void:
	if not _browser_save_is_available():
		if ui_bridge != null:
			ui_bridge.ui_set_status("Load is available only between battles on the grand map.")
		return
	if not OS.has_feature("web"):
		return
	_browser_save_load_callback = JavaScriptBridge.create_callback(_on_browser_save_file_loaded)
	var window: JavaScriptObject = JavaScriptBridge.get_interface("window")
	window.sunnyslopesGameImport = _browser_save_load_callback
	JavaScriptBridge.eval("""
		(() => {
			const input = document.createElement('input');
			input.type = 'file';
			input.accept = '.ssave,application/octet-stream';
			input.style.display = 'none';
			document.body.appendChild(input);
			input.onchange = () => {
				const file = input.files && input.files[0];
				if (!file) { input.remove(); return; }
				const reader = new FileReader();
				reader.onload = () => {
					const payload = String(reader.result).split(',').pop();
					window.sunnyslopesGameImport(payload);
					input.remove();
				};
				reader.onerror = () => input.remove();
				reader.readAsDataURL(file);
			};
			input.click();
		})()
	""", true)


func _on_browser_save_file_loaded(args: Array) -> void:
	if args.is_empty() or not _browser_save_is_available():
		return
	var buffer: PackedByteArray = Marshalls.base64_to_raw(String(args[0]))
	if buffer.is_empty() or buffer.size() > 134217728:
		if ui_bridge != null:
			ui_bridge.ui_set_status("Invalid saved game file.")
		return
	var payload_any: Variant = bytes_to_var(buffer)
	if not (payload_any is Dictionary):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Saved game could not be read.")
		return
	var payload: Dictionary = payload_any
	if String(payload.get("format", "")) != "SunnySlopesGame" or not (payload.get("provinces", null) is Array):
		if ui_bridge != null:
			ui_bridge.ui_set_status("Incompatible saved game version.")
		return
	_restore_browser_saved_game(payload)


func _restore_browser_saved_game(payload: Dictionary) -> void:
	var restored_provinces: Array = payload.get("provinces", [])
	if restored_provinces.is_empty() or (not bool(payload.get("freeplay", false)) and restored_provinces.size() > 1000):
		return
	var campaign: Dictionary = payload.get("campaign", {})
	var upgrades: Array = payload.get("upgrades", [])
	var permanent_upgrades: Array = payload.get("permanent_upgrades", [])
	var loading_freeplay: bool = bool(payload.get("freeplay", false))
	if loading_freeplay:
		var raw_regions: Variant = payload.get("freeplay_regions", [])
		if not (raw_regions is Array) or not FreeplayWorld.validate_regions(raw_regions, restored_provinces):
			if ui_bridge != null:
				ui_bridge.ui_set_status("Invalid Freeplay geography in saved game.")
			return
	# A save may have different expansion geography even with the same seed.
	if freeplay_enabled or loading_freeplay:
		_clear_global_background_backdrop()
	freeplay_enabled = loading_freeplay
	_freeplay_anchor_cache.clear()
	_freeplay_pending_expansions.clear()
	freeplay_regions.clear()
	if freeplay_enabled:
		for region_any in payload.get("freeplay_regions", []):
			if region_any is Dictionary:
				freeplay_regions.append(region_any.duplicate(true))
	_freeplay_half_extents = FreeplayWorld.world_half_extents(freeplay_regions)
	RunConfig.set_mode(RunConfig.MODE_FREEPLAY if freeplay_enabled else RunConfig.MODE_NORMAL)
	# Generate exactly the original geography before overlaying authoritative state.
	_prepare_for_campaign_transition()
	map_seed = int(payload.get("map_seed", map_seed))
	_grand_map_generation_level = int(payload.get("map_generation_level", _grand_map_generation_level))
	level_index = int(payload.get("level_index", level_index))
	turn_number = maxi(1, int(payload.get("turn_number", turn_number)))
	_economy_initialized_turn = turn_number
	_campaign_level_boss_spawn_committed = true
	LevelConfig.set_runtime_enemy_faction_count(int(campaign.get("enemy_factions", LevelConfig.get_runtime_enemy_faction_count())))
	if freeplay_enabled:
		# Do not run victory, economy or boss spawning on partial restore state.
		_freeplay_loading = true
		_province_persistence.clear()
		for province_any in restored_provinces:
			_province_persistence.append(province_any.duplicate(true))
		province_system.invalidate_persistence_index_cache()
		set_meta("boss_runtime_state", (payload.get("boss_state", {}) as Dictionary).duplicate(true))
	if level_flow != null:
		level_flow._invalidate_grand_map_snapshot()
		level_flow.generate_grand_map()
	_freeplay_loading = false
	_province_persistence.clear()
	for province_any in restored_provinces:
		if province_any is Dictionary:
			_province_persistence.append((province_any as Dictionary).duplicate(true))
	gold_balance = maxi(0, int(payload.get("gold", 0)))
	campaign_level_progress = int(campaign.get("progress", campaign_level_progress))
	campaign_selected_level_mode = String(campaign.get("selected_mode", campaign_selected_level_mode))
	campaign_last_completed_level_mode = String(campaign.get("last_mode", campaign_last_completed_level_mode))
	campaign_total_cleared_levels = int(campaign.get("cleared", 0))
	campaign_total_easy_clears = int(campaign.get("easy_clears", 0))
	campaign_total_hard_clears = int(campaign.get("hard_clears", 0))
	campaign_total_boss_progress_steps = int(campaign.get("boss_steps", 0))
	campaign_enemy_troop_level_bonus_total = int(campaign.get("enemy_bonus", 0))
	campaign_debug_bonus_gold_per_turn = int(campaign.get("debug_gold", 0))
	campaign_boss_defensive_bonus_map = (campaign.get("defensive_bonuses", {}) as Dictionary).duplicate(true)
	campaign_boss_offensive_bonus_map = (campaign.get("offensive_bonuses", {}) as Dictionary).duplicate(true)
	campaign_permanent_upgrade_points_unspent = int(campaign.get("upgrade_points", 0))
	campaign_permanent_upgrade_discount_map = (campaign.get("upgrade_discounts", {}) as Dictionary).duplicate(true)
	_rebuild_campaign_runtime_scalars()
	if upgrades.size() >= 5:
		bigger_count = int(upgrades[0])
		heavier_count = int(upgrades[1])
		poison_count = int(upgrades[2])
		forcefield_count = int(upgrades[3])
		magnet_count = int(upgrades[4])
	if permanent_upgrades.size() >= 5:
		permanent_bigger_count = int(permanent_upgrades[0])
		permanent_heavier_count = int(permanent_upgrades[1])
		permanent_poison_count = int(permanent_upgrades[2])
		permanent_forcefield_count = int(permanent_upgrades[3])
		permanent_magnet_count = int(permanent_upgrades[4])
	_capital_province_id = int(payload.get("capital_id", -1))
	_player_province_held_since = (payload.get("held_since", {}) as Dictionary).duplicate(true)
	_locked_province_id_after_win = int(payload.get("locked_province_id", -1))
	_troop_arrival_locks = (payload.get("troop_arrival_locks", {}) as Dictionary).duplicate(true)
	_economy_initialized_turn = int(payload.get("economy_initialized_turn", turn_number))
	_campaign_level_boss_spawn_committed = bool(payload.get("boss_spawn_committed", false))
	set_meta("boss_runtime_state", (payload.get("boss_state", {}) as Dictionary).duplicate(true))
	wind_control_decrease_mode = bool(payload.get("wind_control_decrease", false))
	# Version 1 persisted the enemy boss HP-linked army as remaining_troops;
	# it did not have an independent ordinary home garrison.
	if int(payload.get("version", 1)) < 2 and boss_system != null:
		for old_home in _province_persistence:
			var old_home_id: int = int(old_home.get("id", -1))
			var old_boss_id: int = int(boss_system.get_boss_id_for_home_province_id(old_home_id))
			if old_boss_id >= 0 and not boss_system.is_friendly_boss(old_boss_id):
				old_home["remaining_troops"] = 0
				old_home["boss_defeated_home_pending_capture"] = false
	# Pre-v3 saves kept enemy bosses in separate factions. Reassign all of
	# their territory and any in-flight attacks before the map is redrawn.
	if int(payload.get("version", 1)) < 3 and boss_system != null and boss_system.has_method("unify_enemy_boss_factions_in_loaded_game"):
		boss_system.unify_enemy_boss_factions_in_loaded_game(_province_persistence)
	set_meta("boss_rolls_completed", int(payload.get("boss_rolls", 0)))
	set_meta("boss_has_spawned_once", bool(payload.get("boss_spawned_once", false)))
	if level_flow != null and level_flow.has_method("sync_active_boss_home_province_stats"):
		level_flow.call("sync_active_boss_home_province_stats")
	if province_system != null:
		province_system.invalidate_persistence_index_cache()
		province_system.apply_persistence_to_province_visuals()
	if level_flow != null:
		level_flow.refresh_live_boss_map_presentation()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	state = GameState.GRAND_MAP
	_refresh_gold_and_upgrades_ui()
	if ui_bridge != null:
		ui_bridge.ui_refresh_header()
		ui_bridge.ui_set_status("Saved game restored: turn %d." % turn_number)
		ui_bridge.sync_ui_button_states()


func _input(event: InputEvent) -> void:
	if input_controller != null:
		input_controller.handle_input(event)


func _init_tutorial_guide() -> void:
	tutorial_guide = null
	if not LevelConfig.is_tutorial_and_field_guide_enabled():
		return

	tutorial_guide = TutorialGuideScript.new()
	if tutorial_guide != null and tutorial_guide.has_method("setup"):
		tutorial_guide.call("setup")

	if ui_bridge != null and ui_bridge.has_method("ui_set_tutorial_guide"):
		ui_bridge.call("ui_set_tutorial_guide", tutorial_guide)


func _start_first_run_tutorial_if_needed() -> void:
	if not LevelConfig.should_auto_start_first_run_tutorial():
		return
	if tutorial_guide == null or not tutorial_guide.has_method("should_auto_start_first_run"):
		return
	if not bool(tutorial_guide.call("should_auto_start_first_run")):
		return
	if ui_bridge != null and ui_bridge.has_method("ui_show_first_run_tutorial"):
		ui_bridge.call("ui_show_first_run_tutorial")


func _begin_opening_game_flow() -> void:
	if RunConfig.selected_mode == RunConfig.MODE_FREEPLAY:
		_begin_freeplay()
		return
	# A direct level-testing request must bypass the optional first-run tutorial.
	var requested_level: int = clampi(int(RunConfig.starting_campaign_level), 1, 10)
	if requested_level <= 1 and _try_start_opening_gameplay_tutorial():
		return
	# Direct level selection gets numbered-level boss HP and prices but no earned protections.
	RunConfig.starting_campaign_level = 1
	if requested_level > 1:
		campaign_level_progress = requested_level
		campaign_total_cleared_levels = requested_level - 1
		_rebuild_campaign_runtime_scalars()
	_show_campaign_level_mode_prompt("", true)


var freeplay_enabled: bool = false
var freeplay_regions: Array[Dictionary] = []
var _freeplay_anchor_cache: Dictionary = {}
var _freeplay_pending_expansions: Array[int] = []
var _freeplay_half_extents: Vector2 = LevelConfig.GRAND_MAP_HALF_EXTENTS
var _freeplay_loading: bool = false


func _begin_freeplay() -> void:
	freeplay_enabled = true
	freeplay_regions.clear()
	RunConfig.starting_campaign_level = 1
	campaign_level_progress = 2
	campaign_total_cleared_levels = 1
	_rebuild_campaign_runtime_scalars()
	LevelConfig.set_runtime_debug_balancing(LevelConfig.get_runtime_initial_province_friendly_troops_for_level(2, false), LevelConfig.get_runtime_boss_head_hit_points(), LevelConfig.get_runtime_conquered_province_friendly_troops_for_level(2, false), LevelConfig.get_runtime_campaign_enemy_troop_increase_per_level(), 0, 11, LevelConfig.get_runtime_enemy_faction_count())
	_freeplay_anchor_cache.clear()
	_freeplay_pending_expansions.clear()
	_freeplay_half_extents = LevelConfig.GRAND_MAP_HALF_EXTENTS
	_clear_global_background_backdrop()
	_begin_current_campaign_level()
	if ui_bridge != null:
		ui_bridge.ui_refresh_header()
		ui_bridge.ui_set_status("Freeplay — Turn 1. Two bosses arrive on Turn 11.")


func freeplay_world_half_extents() -> Vector2:
	return _freeplay_half_extents


func initialize_freeplay_region() -> bool:
	if not freeplay_regions.is_empty():
		return true
	var generated: Dictionary = generator.build_freeplay_candidate(map_seed, _grand_map_generation_level)
	if not bool(generated.get("accepted", false)):
		return false
	var initial: Dictionary = FreeplayWorld.pack_region(generated["layout"], generator, 0, 1)
	freeplay_regions.append(initial)
	_freeplay_half_extents = FreeplayWorld.world_half_extents(freeplay_regions)
	return true


func freeplay_can_expand(province_id: int) -> bool:
	if not freeplay_enabled or _freeplay_pending_expansions.has(province_id):
		return false
	if not _freeplay_anchor_cache.has(province_id):
		_freeplay_anchor_cache[province_id] = FreeplayWorld.anchors(freeplay_regions, province_id)
	return not _freeplay_anchor_cache[province_id].is_empty()


func queue_freeplay_expansion(province_id: int) -> void:
	if freeplay_enabled and not _freeplay_pending_expansions.has(province_id):
		_freeplay_pending_expansions.append(province_id)


var _freeplay_expansion_diagnostics: Dictionary = {}


func _generate_freeplay_expansion(source_id: int) -> Dictionary:
	var first_id: int = 0
	for province in _province_persistence:
		first_id = maxi(first_id, int(province["id"]) + 1)
	_freeplay_expansion_diagnostics.clear()
	return FreeplayWorld.find_placement(generator, freeplay_regions, source_id, map_seed, _grand_map_generation_level, turn_number, first_id, _freeplay_expansion_diagnostics)


# Called after the economy loop, never while the province array is being iterated.
func commit_freeplay_expansions() -> Array[String]:
	var lines: Array[String] = []
	if not freeplay_enabled or _freeplay_pending_expansions.is_empty():
		return lines
	_freeplay_pending_expansions.sort()
	var pending: Array[int] = _freeplay_pending_expansions.duplicate()
	_freeplay_pending_expansions.clear()
	for source_id in pending:
		var index: int = province_system.find_persistence_index_by_id(source_id)
		if index < 0:
			continue
		var source: Dictionary = _province_persistence[index]
		var region: Dictionary = {}
		_freeplay_expansion_diagnostics.clear()
		if province_system.get_relation_to_player_for_province_state(source) == ProvinceSystemScript.RELATION_SELF:
			region = _generate_freeplay_expansion(source_id)
		if region.is_empty():
			# No valid placement: do not mutate existing geometry or lose the
			# player's gold. Construction can be attempted at a different site.
			province_system.remove_typed_building(source, ProvinceSystemScript.BUILDING_EXPANSION, 1)
			gold_balance += province_system.get_construction_gold_cost({"request_type": "build", "building_type": ProvinceSystemScript.BUILDING_EXPANSION, "tier": 1})
			if _freeplay_expansion_diagnostics.is_empty():
				_freeplay_expansion_diagnostics["source_not_owned"] = 1
			lines.append("Expansion at %s could not find a valid passage; gold refunded. Rejections: %s" % [province_system.get_province_display_name(source_id, source), JSON.stringify(_freeplay_expansion_diagnostics)])
			continue
		var entry_id: int = int(region["entry_id"])
		var source_neighbors: Array[int] = province_system.normalize_neighbor_ids(source.get("neighbors", []))
		if not source_neighbors.has(entry_id):
			source_neighbors.append(entry_id)
			source_neighbors.sort()
		source["neighbors"] = source_neighbors
		var source_geometry: Dictionary = FreeplayWorld.find_province(freeplay_regions, source_id)
		source_geometry["neighbors"] = source_neighbors.duplicate()
		for definition in region["provinces"]:
			_province_persistence.append(province_system.make_freeplay_initial_state(definition, int(region["created_turn"])))
		freeplay_regions.append(region)
		_freeplay_anchor_cache.clear()
		_freeplay_half_extents = FreeplayWorld.world_half_extents(freeplay_regions)
		province_system.invalidate_persistence_index_cache()
		level_flow._invalidate_grand_map_snapshot()
		lines.append("Map %d created at %s; two bosses arrive on turn %d." % [freeplay_regions.size(), province_system.get_province_display_name(source_id, source), turn_number + 10])
	# The cached backdrop updates only when Freeplay geography changes.
	_ensure_global_background_backdrop()
	return lines


func _resolve_freeplay_boss_arrivals() -> Array[String]:
	var lines: Array[String] = []
	if level_flow == null or boss_system == null:
		return lines
	for region in freeplay_regions:
		if bool(region.get("bosses_spawned", false)) or turn_number < int(region.get("created_turn", 1)) + 10:
			continue
		var ids: Array = region.get("province_ids", [])
		var result: Dictionary = level_flow._spawn_live_boss_on_current_map(ids, int(region.get("created_turn", 1)))
		if bool(result.get("spawned", false)) and int(result.get("boss_count", 0)) == 2:
			region["bosses_spawned"] = true
			lines.append(level_flow._build_boss_spawn_status_text(result))
	return lines


func _try_start_opening_gameplay_tutorial() -> bool:
	if level_flow == null:
		return false
	if not level_flow.has_method("should_start_opening_gameplay_tutorial"):
		return false
	if not bool(level_flow.call("should_start_opening_gameplay_tutorial")):
		return false

	_opening_gameplay_tutorial_session_started = true
	_opening_gameplay_tutorial_session_consumed = false

	if ui_bridge != null and ui_bridge.has_method("ui_hide_campaign_level_mode_choice"):
		ui_bridge.ui_hide_campaign_level_mode_choice()
		if ui_bridge.has_method("ui_hide_pre_level_debug_config_choice"):
			ui_bridge.ui_hide_pre_level_debug_config_choice()

	if level_flow.has_method("start_opening_gameplay_tutorial"):
		level_flow.call("start_opening_gameplay_tutorial")
		return true
	return false


func is_opening_gameplay_tutorial_active() -> bool:
	if level_flow != null and level_flow.has_method("is_opening_gameplay_tutorial_active"):
		return bool(level_flow.call("is_opening_gameplay_tutorial_active"))
	return false


func get_opening_gameplay_tutorial_skip_label() -> String:
	if level_flow != null and level_flow.has_method("get_opening_gameplay_tutorial_skip_label"):
		return String(level_flow.call("get_opening_gameplay_tutorial_skip_label"))
	return "Skip Tutorial"


func request_skip_opening_gameplay_tutorial() -> void:
	if not is_opening_gameplay_tutorial_active():
		return
	if level_flow != null and level_flow.has_method("skip_opening_gameplay_tutorial"):
		level_flow.call("skip_opening_gameplay_tutorial")
	_finish_opening_gameplay_tutorial_and_return_to_campaign_start()


func _maybe_finalize_opening_gameplay_tutorial() -> void:
	if not _opening_gameplay_tutorial_session_started or _opening_gameplay_tutorial_session_consumed:
		return
	if level_flow == null:
		return
	if is_opening_gameplay_tutorial_active():
		return
	if not level_flow.has_method("has_opening_gameplay_tutorial_completed"):
		return
	if not bool(level_flow.call("has_opening_gameplay_tutorial_completed")):
		return
	_finish_opening_gameplay_tutorial_and_return_to_campaign_start()


func _finish_opening_gameplay_tutorial_and_return_to_campaign_start() -> void:
	if _opening_gameplay_tutorial_session_consumed:
		return

	_opening_gameplay_tutorial_session_started = false
	_opening_gameplay_tutorial_session_consumed = true

	if tutorial_guide != null and tutorial_guide.has_method("mark_first_run_complete"):
		tutorial_guide.call("mark_first_run_complete")

	_clear_engagement_summary_wait_state()
	_prepare_for_campaign_transition()
	_clear_saved_grand_map_camera_state()
	_clear_boss_home_assault_runtime_state()
	_set_magnet_placement_armed(false)
	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	state = GameState.GRAND_MAP
	turn_number = 1
	_troop_arrival_locks.clear()
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1
	_province_persistence.clear()
	if province_system != null:
		province_system.invalidate_persistence_index_cache()
	_camera_follow_active = false

	if ui_bridge != null and ui_bridge.has_method("ui_hide_campaign_level_mode_choice"):
		ui_bridge.ui_hide_campaign_level_mode_choice()
		if ui_bridge.has_method("ui_hide_pre_level_debug_config_choice"):
			ui_bridge.ui_hide_pre_level_debug_config_choice()

	_apply_menu_run_config()
	_new_run_seed()
	_reset_campaign_progression_state()
	_reset_march_thresholds_to_defaults()

	if boss_system != null and boss_system.has_method("reset_all_boss_progress"):
		boss_system.reset_all_boss_progress()

	if province_system != null:
		province_system.clear_cached_ball_end_world_pos()

	if get_campaign_current_level_progress() <= 1:
		call_deferred("_show_post_tutorial_cutscene_then_campaign_prompt")
		return

	call_deferred("_show_post_tutorial_cutscene_then_campaign_prompt")


func _show_post_tutorial_cutscene_then_campaign_prompt() -> void:
	if _post_tutorial_cutscene_has_played:
		_show_campaign_level_mode_prompt("", true)
		return
	if ui == null or not ui.has_method("show_cutscene"):
		_show_campaign_level_mode_prompt("", true)
		return
	var cutscene: Dictionary = CutsceneLibraryScript.get_cutscene_definition("post_tutorial_intro")
	if cutscene.is_empty():
		_show_campaign_level_mode_prompt("", true)
		return
	cutscene["level"] = maxi(1, int(get_campaign_current_level_progress()))
	_post_tutorial_cutscene_has_played = true
	if ui.has_signal("cutscene_finished"):
		var done_callable: Callable = Callable(self, "_on_post_tutorial_cutscene_finished")
		if not ui.cutscene_finished.is_connected(done_callable):
			ui.cutscene_finished.connect(done_callable)
	ui.call("show_cutscene", cutscene)


func _on_post_tutorial_cutscene_finished(cutscene_id: String) -> void:
	if cutscene_id != "post_tutorial_intro":
		return
	if ui != null and ui.has_signal("cutscene_finished"):
		var done_callable: Callable = Callable(self, "_on_post_tutorial_cutscene_finished")
		if ui.cutscene_finished.is_connected(done_callable):
			ui.cutscene_finished.disconnect(done_callable)
	_show_campaign_level_mode_prompt("", true)


func _unlock_tutorial_notes_for_event(event_key: String, show_toasts: bool = true) -> Array[Dictionary]:
	var unlocked_entries: Array[Dictionary] = []
	if event_key.strip_edges() == "":
		return unlocked_entries
	if not LevelConfig.is_tutorial_and_field_guide_enabled():
		return unlocked_entries

	if ui_bridge != null and ui_bridge.has_method("ui_unlock_notes_for_event"):
		var result: Variant = ui_bridge.call("ui_unlock_notes_for_event", event_key, show_toasts)
		if result is Array:
			for entry in result:
				if entry is Dictionary:
					unlocked_entries.append((entry as Dictionary).duplicate(true))
		return unlocked_entries

	if tutorial_guide != null and tutorial_guide.has_method("unlock_notes_for_event"):
		var raw_entries: Variant = tutorial_guide.call("unlock_notes_for_event", event_key)
		if raw_entries is Array:
			for entry in raw_entries:
				if entry is Dictionary:
					unlocked_entries.append((entry as Dictionary).duplicate(true))
		return unlocked_entries

	return unlocked_entries


func _init_systems() -> void:
	level_flow = _init_system(MainLevelFlowScript)
	province_system = _init_system(ProvinceSystemScript)
	enemy_turn_system = _init_system(EnemyTurnSystemScript)
	engagement_resolver = _init_system(EngagementResolverScript)
	input_controller = _init_system(InputControllerScript)
	camera_controller = _init_system(CameraControllerScript)
	boss_system = _init_system(BossSystemScript)
	ui_bridge = _init_system(MainUIBridgeScript)


func _init_system(script_ref: Variant) -> Variant:
	if script_ref == null:
		return null
	var instance: Variant = script_ref.new()
	if instance != null and instance.has_method("setup"):
		instance.call("setup", self)
	return instance


func _set_canvas_item_visual_layer(node: Variant, layer_value: int) -> void:
	if node == null:
		return
	if not (node is CanvasItem):
		return
	var item: CanvasItem = node as CanvasItem
	item.z_as_relative = false
	item.z_index = layer_value


func _apply_visual_layer_defaults() -> void:
	_set_canvas_item_visual_layer(zones_root, LevelConfig.VISUAL_LAYER_SAND)
	_set_canvas_item_visual_layer(provinces_root, LevelConfig.VISUAL_LAYER_PROVINCE_FILL)
	_set_canvas_item_visual_layer(pins_root, LevelConfig.VISUAL_LAYER_TROOPS)
	_set_canvas_item_visual_layer(obstacles_root, LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES)
	_set_canvas_item_visual_layer(bounds_root, LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES)
	_set_canvas_item_visual_layer(wall_top, LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES)
	_set_canvas_item_visual_layer(wall_bottom, LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES)
	_set_canvas_item_visual_layer(wall_left, LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES)
	_set_canvas_item_visual_layer(wall_right, LevelConfig.VISUAL_LAYER_STATIC_OBSTACLES)
	_set_canvas_item_visual_layer(ball_holder, LevelConfig.VISUAL_LAYER_SPECIAL_GAMEPLAY_ACTORS)

	if ui != null:
		if ui is CanvasLayer:
			(ui as CanvasLayer).layer = LevelConfig.UI_CANVAS_LAYER_MAIN_HUD
		elif ui is CanvasItem:
			var ui_item: CanvasItem = ui as CanvasItem
			ui_item.z_as_relative = false
			ui_item.z_index = LevelConfig.VISUAL_LAYER_DISPLAY_WINDOWS + 1000


func _get_global_background_backdrop_parent() -> Node2D:
	var world_root: Node2D = get_node_or_null("World") as Node2D
	if world_root != null and is_instance_valid(world_root):
		return world_root
	return zones_root


func _clear_global_background_backdrop() -> void:
	var parent: Node2D = _get_global_background_backdrop_parent()
	if parent == null or not is_instance_valid(parent):
		return
	var existing: Node = parent.get_node_or_null(GLOBAL_BACKGROUND_BACKDROP_NAME)
	if existing != null and is_instance_valid(existing):
		# Detach before recreating the named layer in this same frame.
		parent.remove_child(existing)
		existing.queue_free()
	_global_background_backdrop_seed = -1


func _ensure_global_background_backdrop() -> void:
	var parent: Node2D = _get_global_background_backdrop_parent()
	if parent == null or not is_instance_valid(parent):
		return
	if _global_background_backdrop_seed == map_seed and _global_background_backdrop_freeplay == freeplay_enabled:
		var existing: Node2D = parent.get_node_or_null(GLOBAL_BACKGROUND_BACKDROP_NAME) as Node2D
		if existing != null and is_instance_valid(existing):
			if freeplay_enabled:
				_refresh_freeplay_background(existing)
			return
	_clear_global_background_backdrop()

	var background_textures: Array[Texture2D] = _load_texture_list(LevelConfig.GRAND_MAP_BACKGROUND_SPRITE_PATHS)
	if background_textures.is_empty():
		return

	var layer := Node2D.new()
	layer.name = GLOBAL_BACKGROUND_BACKDROP_NAME
	layer.z_as_relative = false
	layer.z_index = LevelConfig.VISUAL_LAYER_SAND - 30
	parent.add_child(layer)
	_global_background_backdrop_seed = map_seed
	_global_background_backdrop_freeplay = freeplay_enabled

	var background_rng: RandomNumberGenerator = LevelConfig.make_resort_sand_tile_rng(map_seed, "global_background")
	var half_extents: Vector2 = LevelConfig.GRAND_MAP_HALF_EXTENTS
	var map_size: Vector2 = half_extents * 2.0
	var background_texture: Texture2D = background_textures[background_rng.randi_range(0, background_textures.size() - 1)]
	var background_scale: float = _get_cover_scale_for_texture(background_texture, map_size)
	var background_rendered_size := Vector2(
		float(background_texture.get_width()) * background_scale,
		float(background_texture.get_height()) * background_scale
	)

	if freeplay_enabled:
		# One repeated textured quad, regardless of the size of the world.
		# Anchor UVs at the original centered sprite and never change their
		# scale as maps are added. Mirrored repeat avoids hard tile seams.
		var base := Polygon2D.new()
		base.name = "BackgroundBase"
		base.texture = background_texture
		base.texture_repeat = CanvasItem.TEXTURE_REPEAT_MIRROR
		base.z_as_relative = false
		base.z_index = LevelConfig.VISUAL_LAYER_SAND - 30
		layer.add_child(base)
		layer.set_meta("freeplay_base_scale", background_scale)
		layer.set_meta("freeplay_rendered_size", background_rendered_size)
	else:
		_add_global_background_side_mattes(layer, half_extents, background_rendered_size)
		var background_sprite := Sprite2D.new()
		background_sprite.name = "BackgroundBase"
		background_sprite.texture = background_texture
		background_sprite.centered = true
		background_sprite.position = Vector2.ZERO
		background_sprite.scale = Vector2.ONE * background_scale
		background_sprite.z_as_relative = false
		background_sprite.z_index = LevelConfig.VISUAL_LAYER_SAND - 30
		layer.add_child(background_sprite)

	_add_random_background_sprite_layer(
		layer,
		"BackgroundMedium",
		_load_texture_list(LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_SPRITE_PATHS),
		background_rng,
		half_extents,
		background_rendered_size,
		LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_DENSITY_PER_MAP,
		LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_SIZE_RATIO,
		LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_SCALE_VARIATION,
		LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_OPACITY,
		LevelConfig.VISUAL_LAYER_SAND - 20
	)
	_add_random_background_sprite_layer(
		layer,
		"BackgroundAccent",
		_load_texture_list(LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_SPRITE_PATHS),
		background_rng,
		half_extents,
		background_rendered_size,
		LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_DENSITY_PER_MAP,
		LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_SIZE_RATIO,
		LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_SCALE_VARIATION,
		LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_OPACITY,
		LevelConfig.VISUAL_LAYER_SAND - 10
	)
	if freeplay_enabled:
		_refresh_freeplay_background(layer)


# Freeplay background geometry is visual only: the base spans the world
# bounds with camera padding; decorations are generated only for occupied
# map-sized grid cells. Existing art is never rescaled or randomized.
func _refresh_freeplay_background(layer: Node2D) -> void:
	var base: Polygon2D = layer.get_node_or_null("BackgroundBase") as Polygon2D
	if base == null or base.texture == null:
		return
	var world_half: Vector2 = freeplay_world_half_extents()
	var region_count: int = freeplay_regions.size()
	if layer.get_meta("freeplay_background_half", Vector2.ZERO) == world_half and int(layer.get_meta("freeplay_background_regions", -1)) == region_count:
		return
	var padding: float = maxf(LevelConfig.GRAND_MAP_WALL_SAFETY_BUFFER * 2.0, maxf(world_half.x, world_half.y) * 0.1)
	var half: Vector2 = world_half + Vector2.ONE * padding
	var scale_value: float = float(layer.get_meta("freeplay_base_scale", 1.0))
	var texture_half: Vector2 = base.texture.get_size() * 0.5
	var corners := PackedVector2Array([Vector2(-half.x,-half.y),Vector2(half.x,-half.y),Vector2(half.x,half.y),Vector2(-half.x,half.y)])
	var uv := PackedVector2Array()
	for point in corners:
		uv.append(point / scale_value + texture_half)
	base.polygon = corners
	base.uv = uv
	var original_half: Vector2 = LevelConfig.GRAND_MAP_HALF_EXTENTS
	var cell_size: Vector2 = original_half * 2.0
	var needed: Dictionary = {}
	for region in freeplay_regions:
		for coast in region.get("coasts", []):
			var rect: Rect2 = FreeplayWorld.bounds(coast)
			var first := Vector2i(floori((rect.position.x + original_half.x) / cell_size.x), floori((rect.position.y + original_half.y) / cell_size.y))
			var last := Vector2i(floori((rect.end.x + original_half.x) / cell_size.x), floori((rect.end.y + original_half.y) / cell_size.y))
			for y in range(first.y, last.y + 1):
				for x in range(first.x, last.x + 1):
					if x != 0 or y != 0:
						needed[Vector2i(x,y)] = true
	var existing_cells: Dictionary = layer.get_meta("freeplay_decor_cells", {})
	var rendered_size: Vector2 = layer.get_meta("freeplay_rendered_size", cell_size)
	var medium_textures: Array[Texture2D] = []
	var accent_textures: Array[Texture2D] = []
	for cell in needed:
		if existing_cells.has(cell):
			continue
		if medium_textures.is_empty():
			medium_textures = _load_texture_list(LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_SPRITE_PATHS)
		if accent_textures.is_empty():
			accent_textures = _load_texture_list(LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_SPRITE_PATHS)
		var decor := Node2D.new()
		decor.name = "FreeplayDecor_%d_%d" % [cell.x, cell.y]
		decor.position = Vector2(cell) * cell_size
		layer.add_child(decor)
		var rng: RandomNumberGenerator = LevelConfig.make_resort_sand_tile_rng(map_seed, "freeplay_background_%d_%d" % [cell.x,cell.y])
		_add_random_background_sprite_layer(decor, "BackgroundMedium", medium_textures, rng, original_half, rendered_size, LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_DENSITY_PER_MAP, LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_SIZE_RATIO, LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_SCALE_VARIATION, LevelConfig.GRAND_MAP_BACKGROUND_MEDIUM_OPACITY, LevelConfig.VISUAL_LAYER_SAND - 20)
		_add_random_background_sprite_layer(decor, "BackgroundAccent", accent_textures, rng, original_half, rendered_size, LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_DENSITY_PER_MAP, LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_SIZE_RATIO, LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_SCALE_VARIATION, LevelConfig.GRAND_MAP_BACKGROUND_ACCENT_OPACITY, LevelConfig.VISUAL_LAYER_SAND - 10)
		existing_cells[cell] = true
	layer.set_meta("freeplay_decor_cells", existing_cells)
	layer.set_meta("freeplay_background_half", world_half)
	layer.set_meta("freeplay_background_regions", region_count)


func _add_global_background_side_mattes(parent: Node2D, half_extents: Vector2, background_rendered_size: Vector2) -> void:
	if parent == null or not is_instance_valid(parent):
		return
	var inner_half_width: float = background_rendered_size.x * 0.5
	var matte_width: float = maxf(
		half_extents.x + LevelConfig.GRAND_MAP_WALL_SAFETY_BUFFER * 2.0,
		LevelConfig.GRAND_MAP_WALL_SAFETY_BUFFER
	)
	var matte_height: float = (
		maxf(half_extents.y * 2.0, background_rendered_size.y)
		+ LevelConfig.GRAND_MAP_WALL_SAFETY_BUFFER * 2.0
	)
	var matte_size := Vector2(matte_width, matte_height)
	_add_global_background_side_matte(
		parent,
		"BackgroundLeftMatte",
		Vector2(-inner_half_width - matte_width * 0.5, 0.0),
		matte_size
	)
	_add_global_background_side_matte(
		parent,
		"BackgroundRightMatte",
		Vector2(inner_half_width + matte_width * 0.5, 0.0),
		matte_size
	)


func _add_global_background_side_matte(parent: Node2D, name: String, center: Vector2, size: Vector2) -> void:
	var half_size: Vector2 = size * 0.5
	var matte := Polygon2D.new()
	matte.name = name
	matte.polygon = PackedVector2Array([
		Vector2(-half_size.x, -half_size.y),
		Vector2(half_size.x, -half_size.y),
		Vector2(half_size.x, half_size.y),
		Vector2(-half_size.x, half_size.y)
	])
	matte.color = ProjectSettings.get_setting("rendering/environment/defaults/default_clear_color", Color(0.96, 0.82, 0.55, 1.0))
	matte.position = center
	matte.z_as_relative = false
	matte.z_index = LevelConfig.VISUAL_LAYER_SAND - 5
	parent.add_child(matte)


func _add_random_background_sprite_layer(
	parent: Node2D,
	name_prefix: String,
	textures: Array[Texture2D],
	rng: RandomNumberGenerator,
	half_extents: Vector2,
	background_rendered_size: Vector2,
	density_per_map: int,
	size_ratio: float,
	scale_variation: Vector2,
	opacity: float,
	z_index: int
) -> void:
	var sprite_count: int = maxi(0, density_per_map)
	if parent == null or textures.is_empty() or sprite_count <= 0:
		return
	var target_size: float = maxf(1.0, maxf(background_rendered_size.x, background_rendered_size.y) * size_ratio)
	var layer_opacity: float = clampf(opacity, 0.0, 1.0)
	for index in range(sprite_count):
		var texture: Texture2D = textures[rng.randi_range(0, textures.size() - 1)]
		if texture == null:
			continue
		var source_size: float = maxf(1.0, maxf(float(texture.get_width()), float(texture.get_height())))
		var variation: float = rng.randf_range(scale_variation.x, scale_variation.y)
		var sprite := Sprite2D.new()
		sprite.name = "%s_%03d" % [name_prefix, index + 1]
		sprite.texture = texture
		sprite.centered = true
		sprite.position = Vector2(
			rng.randf_range(-half_extents.x, half_extents.x),
			rng.randf_range(-half_extents.y, half_extents.y)
		)
		sprite.rotation = rng.randf_range(-PI, PI)
		sprite.scale = Vector2.ONE * (target_size / source_size) * variation
		sprite.flip_h = rng.randf() < 0.5
		sprite.flip_v = rng.randf() < 0.18
		sprite.modulate = Color(1.0, 1.0, 1.0, layer_opacity)
		sprite.z_as_relative = false
		sprite.z_index = z_index
		parent.add_child(sprite)


func _get_cover_scale_for_texture(texture: Texture2D, target_size: Vector2) -> float:
	if texture == null:
		return 1.0
	var texture_width: float = maxf(1.0, float(texture.get_width()))
	var texture_height: float = maxf(1.0, float(texture.get_height()))
	return maxf(target_size.x / texture_width, target_size.y / texture_height)


func _load_texture_list(texture_paths: Array[String]) -> Array[Texture2D]:
	var textures: Array[Texture2D] = []
	for texture_path in texture_paths:
		var texture: Texture2D = load(String(texture_path)) as Texture2D
		if texture != null:
			textures.append(texture)
	return textures


func _ensure_global_sand_tile_backdrop() -> void:
	_ensure_global_background_backdrop()


func _load_resort_sand_tile_textures() -> Array[Texture2D]:
	return _load_texture_list(LevelConfig.RESORT_SAND_TILE_TEXTURE_PATHS)


func _setup_aim_line() -> void:
	aim_line = Line2D.new()
	aim_line.name = "AimLine"
	aim_line.width = 8.0
	aim_line.antialiased = true
	aim_line.z_as_relative = false
	aim_line.z_index = LevelConfig.VISUAL_LAYER_SPECIAL_GAMEPLAY_ACTORS
	aim_line.visible = false
	add_child(aim_line)


func _setup_projection_line() -> void:
	projection_line = Line2D.new()
	projection_line.name = "ProjectionLine"
	projection_line.width = LevelConfig.PROJECTION_LINE_WIDTH
	projection_line.default_color = LevelConfig.PROJECTION_LINE_COLOR
	projection_line.antialiased = true
	projection_line.z_as_relative = false
	projection_line.z_index = LevelConfig.VISUAL_LAYER_SPECIAL_GAMEPLAY_ACTORS
	projection_line.visible = false
	add_child(projection_line)


func _update_screen_shake(delta: float) -> void:
	if _shake_timer > 0.0:
		_shake_timer -= delta
		var shake_vec: Vector2 = Vector2(randf_range(-1, 1), randf_range(-1, 1)) * _shake_amount * (_shake_timer / LevelConfig.JUICY_WIN_SHAKE_TIME)
		camera_2d.offset = shake_vec
	else:
		camera_2d.offset = Vector2.ZERO


func _apply_screen_shake(amount: float, duration: float) -> void:
	_shake_amount = amount
	_shake_timer = duration



func _count_live_player_magnets() -> int:
	var count: int = 0
	for magnet_node in get_tree().get_nodes_in_group("player_magnets"):
		if magnet_node != null and is_instance_valid(magnet_node) and not magnet_node.is_queued_for_deletion():
			count += 1
	return count


func _get_live_player_magnet_positions() -> Array:
	var positions: Array = []
	for magnet_node in get_tree().get_nodes_in_group("player_magnets"):
		if magnet_node == null or not is_instance_valid(magnet_node) or magnet_node.is_queued_for_deletion():
			continue
		if magnet_node is Node2D:
			positions.append((magnet_node as Node2D).global_position)
	return positions


func _get_remaining_magnet_placements() -> int:
	if _current_phase == LevelConfig.PHASE_GRAND_MAP:
		return 0
	return maxi(0, magnet_count - _count_live_player_magnets())


func _can_show_magnet_place_button() -> bool:
	if _current_phase == LevelConfig.PHASE_GRAND_MAP:
		return false
	if state != GameState.ENGAGEMENT:
		return false
	if is_paused:
		return false
	return magnet_count > 0 and _get_remaining_magnet_placements() > 0


func _is_magnet_placement_mode_armed() -> bool:
	return _magnet_placement_armed and _can_show_magnet_place_button()


func _set_magnet_placement_armed(armed: bool) -> void:
	var next_armed: bool = armed and _can_show_magnet_place_button()
	_magnet_placement_armed = next_armed
	if ui_bridge != null:
		ui_bridge.ui_refresh_upgrades()
		ui_bridge.sync_ui_button_states()


func _toggle_magnet_placement_mode() -> void:
	if _is_magnet_placement_mode_armed():
		_set_magnet_placement_armed(false)
		if ui_bridge != null and _current_phase != LevelConfig.PHASE_GRAND_MAP and state == GameState.ENGAGEMENT and level_flow != null:
			level_flow.refresh_engagement_live_counter()
		return

	if not _can_show_magnet_place_button():
		return

	_set_magnet_placement_armed(true)
	if ui_bridge != null:
		ui_bridge.ui_set_status("Magnet placement armed — tap the engagement map to place a magnet.")


func _make_player_magnet_visual(world_pos: Vector2) -> Node2D:
	var root := Node2D.new()
	root.name = "PlayerMagnet"
	root.position = world_pos
	root.z_as_relative = false
	root.z_index = LevelConfig.VISUAL_LAYER_SPECIAL_GAMEPLAY_ACTORS
	root.add_to_group("player_magnets")
	root.set_meta("is_player_magnet", true)

	var outer_radius: float = float(LevelConfig.UPGRADE_MAGNET_VISUAL_RADIUS)
	var inner_radius: float = outer_radius * 0.54
	var points: PackedVector2Array = PackedVector2Array()
	var inner_points: PackedVector2Array = PackedVector2Array()
	var segments: int = 28
	for i in range(segments + 1):
		var angle: float = TAU * float(i) / float(segments)
		points.append(Vector2(cos(angle), sin(angle)) * outer_radius)
		inner_points.append(Vector2(cos(angle), sin(angle)) * inner_radius)

	var outer_ring := Line2D.new()
	outer_ring.width = 5.0
	outer_ring.default_color = Color(0.35, 0.95, 1.0, 0.95)
	outer_ring.closed = true
	outer_ring.points = points
	root.add_child(outer_ring)

	var inner_ring := Line2D.new()
	inner_ring.width = 3.0
	inner_ring.default_color = Color(1.0, 0.98, 0.78, 0.98)
	inner_ring.closed = true
	inner_ring.points = inner_points
	root.add_child(inner_ring)

	var north_arc := Line2D.new()
	north_arc.width = 6.0
	north_arc.default_color = Color(1.0, 0.26, 0.30, 0.96)
	north_arc.points = PackedVector2Array([
		Vector2(-outer_radius * 0.62, -outer_radius * 0.18),
		Vector2(-outer_radius * 0.18, -outer_radius * 0.62),
		Vector2(outer_radius * 0.18, -outer_radius * 0.62),
		Vector2(outer_radius * 0.62, -outer_radius * 0.18)
	])
	root.add_child(north_arc)

	var south_arc := Line2D.new()
	south_arc.width = 6.0
	south_arc.default_color = Color(0.22, 0.72, 1.0, 0.96)
	south_arc.points = PackedVector2Array([
		Vector2(-outer_radius * 0.62, outer_radius * 0.18),
		Vector2(-outer_radius * 0.18, outer_radius * 0.62),
		Vector2(outer_radius * 0.18, outer_radius * 0.62),
		Vector2(outer_radius * 0.62, outer_radius * 0.18)
	])
	root.add_child(south_arc)

	var core := Polygon2D.new()
	var core_points: PackedVector2Array = PackedVector2Array()
	var core_segments: int = 12
	var core_radius: float = outer_radius * 0.22
	for i in range(core_segments):
		var angle: float = TAU * float(i) / float(core_segments)
		core_points.append(Vector2(cos(angle), sin(angle)) * core_radius)
	core.polygon = core_points
	core.color = Color(1.0, 1.0, 1.0, 0.92)
	root.add_child(core)

	return root


func _place_player_magnet(world_pos: Vector2) -> bool:
	if not _can_show_magnet_place_button():
		return false
	if _get_remaining_magnet_placements() <= 0:
		return false
	if obstacles_root == null or not is_instance_valid(obstacles_root):
		return false

	var magnet_node: Node2D = _make_player_magnet_visual(world_pos)
	obstacles_root.add_child(magnet_node)
	_set_magnet_placement_armed(_get_remaining_magnet_placements() > 0)

	if ui_bridge != null:
		ui_bridge.ui_refresh_upgrades()

	return true


func _is_milestone(lvl: int) -> bool:
	return lvl % LevelConfig.MILESTONE_INTERVAL == 0


func _toggle_pause() -> void:
	if _skip_to_end_running:
		return
	is_paused = not is_paused
	if ui_bridge != null:
		ui_bridge.sync_ui_button_states()
	get_tree().paused = is_paused


func _get_upgrade_level(upgrade_type: String) -> int:
	match upgrade_type:
		"bigger":
			return bigger_count
		"heavier":
			return heavier_count
		"poison":
			return poison_count
		"forcefield":
			return forcefield_count
		"magnet":
			return magnet_count
		_:
			return 0


func _get_upgrade_purchase_cost(upgrade_type: String) -> int:
	return get_discounted_upgrade_purchase_cost(upgrade_type)


func _refresh_gold_and_upgrades_ui() -> void:
	if ui_bridge != null:
		ui_bridge.ui_set_gold(gold_balance)
		ui_bridge.ui_refresh_upgrades()


func _get_current_turn_income() -> int:
	var bonus_gold: int = maxi(0, campaign_debug_bonus_gold_per_turn)
	if province_system != null and province_system.has_method("get_total_friendly_gold_income"):
		return maxi(0, int(province_system.get_total_friendly_gold_income())) + bonus_gold
	return maxi(0, _count_player_controlled_provinces()) + bonus_gold


func _reset_upgrade_counts_to_permanent_baseline() -> void:
	bigger_count = permanent_bigger_count
	heavier_count = permanent_heavier_count
	poison_count = permanent_poison_count
	forcefield_count = permanent_forcefield_count
	magnet_count = permanent_magnet_count


func _reset_turn_gold_and_upgrades_for_current_turn(force: bool = false) -> void:
	# Gold is a persistent treasury; only temporary shot upgrades reset each turn.
	# 'force' is retained for callers, but never permits double-paying the same turn.
	if _economy_initialized_turn == turn_number:
		return
	_economy_initialized_turn = turn_number
	gold_balance += _get_current_turn_income()
	_reset_upgrade_counts_to_permanent_baseline()
	_set_magnet_placement_armed(false)
	_refresh_gold_and_upgrades_ui()


func _reset_live_poison_tracking() -> void:
	_poison_live_touched_pins.clear()
	_poison_probe_ball_instance_id = -1
	_poison_probe_last_ball_pos = Vector2.ZERO
	_poison_probe_has_last_ball_pos = false
	_invalidate_active_pin_scan_cache()


func _invalidate_active_pin_scan_cache() -> void:
	_active_pin_scan_cache.clear()
	_active_pin_scan_cache_dirty = true


func _get_active_pin_scan_nodes() -> Array[Pin]:
	var live_pins: Array[Pin] = []
	if pins_root == null or not is_instance_valid(pins_root):
		return live_pins

	if _active_pin_scan_cache_dirty:
		_active_pin_scan_cache.clear()
		for child in pins_root.get_children():
			if child is Pin:
				_active_pin_scan_cache.append(weakref(child))
		_active_pin_scan_cache_dirty = false

	var stale_found: bool = false
	for entry in _active_pin_scan_cache:
		if not (entry is WeakRef):
			stale_found = true
			continue
		var ref_node: Object = (entry as WeakRef).get_ref()
		if ref_node == null or not is_instance_valid(ref_node):
			stale_found = true
			continue
		if not (ref_node is Pin):
			stale_found = true
			continue
		var pin_node: Pin = ref_node as Pin
		if pin_node.is_queued_for_deletion():
			stale_found = true
			continue
		live_pins.append(pin_node)

	if stale_found and live_pins.size() != _active_pin_scan_cache.size():
		_active_pin_scan_cache.clear()
		for pin in live_pins:
			_active_pin_scan_cache.append(weakref(pin))

	return live_pins


func _record_live_poison_contacts() -> void:
	if _current_phase == "grand_map":
		return
	if ball == null or not is_instance_valid(ball):
		return
	var current_ball_id: int = int(ball.get_instance_id())
	var current_ball_pos: Vector2 = ball.global_position
	if _poison_probe_ball_instance_id != current_ball_id:
		_reset_live_poison_tracking()
		_poison_probe_ball_instance_id = current_ball_id
		_poison_probe_last_ball_pos = current_ball_pos
		_poison_probe_has_last_ball_pos = true
	var start_pos: Vector2 = _poison_probe_last_ball_pos if _poison_probe_has_last_ball_pos else current_ball_pos
	var end_pos: Vector2 = current_ball_pos
	var ball_radius: float = 28.0
	if ball.has_method("get_radius"):
		ball_radius = float(ball.call("get_radius"))
	var pin_radius: float = maxf(float(LevelConfig.PIN_BODY_WIDTH) * 0.55 * float(LevelConfig.ENEMY_SCALE_PIN), float(LevelConfig.PIN_HEAD_RADIUS) * 1.15 * float(LevelConfig.ENEMY_SCALE_PIN))
	var touch_threshold: float = ball_radius + pin_radius + 8.0
	for pin in _get_active_pin_scan_nodes():
		var pin_pos: Vector2 = pin.global_position
		if pin_pos.distance_to(end_pos) <= touch_threshold or _distance_point_to_segment(pin_pos, start_pos, end_pos) <= touch_threshold:
			_poison_live_touched_pins[int(pin.get_instance_id())] = pin
			if pin.has_method("mark_touched_by_ball_this_shot"):
				pin.call("mark_touched_by_ball_this_shot")
	_poison_probe_last_ball_pos = current_ball_pos
	_poison_probe_has_last_ball_pos = true
func _distance_point_to_segment(point: Vector2, a: Vector2, b: Vector2) -> float:
	var ab: Vector2 = b - a
	var ab_len_sq: float = ab.length_squared()
	if ab_len_sq <= 0.0001:
		return point.distance_to(a)
	var t: float = clampf((point - a).dot(ab) / ab_len_sq, 0.0, 1.0)
	var closest: Vector2 = a + ab * t
	return point.distance_to(closest)


func _collect_touched_pins_from_ball_trail() -> Array[Pin]:
	var touched: Array[Pin] = []
	if ball == null or not is_instance_valid(ball):
		return touched
	if not ball.has_method("get_trail_points"):
		return touched

	var trail: Array = ball.call("get_trail_points")
	if trail.is_empty():
		return touched

	var sampled_points: Array[Vector2] = []
	for entry in trail:
		if entry is Vector2:
			sampled_points.append(entry)
	if sampled_points.is_empty():
		return touched
	if sampled_points[sampled_points.size() - 1].distance_to(ball.global_position) > 0.5:
		sampled_points.append(ball.global_position)

	var ball_radius: float = 28.0
	if ball.has_method("get_radius"):
		ball_radius = float(ball.call("get_radius"))
	var pin_radius: float = maxf(float(LevelConfig.PIN_BODY_WIDTH) * 0.55 * float(LevelConfig.ENEMY_SCALE_PIN), float(LevelConfig.PIN_HEAD_RADIUS) * 1.15 * float(LevelConfig.ENEMY_SCALE_PIN))
	var touch_threshold: float = ball_radius + pin_radius + 6.0

	for pin in _get_active_pin_scan_nodes():
		var pin_pos: Vector2 = pin.global_position
		var was_touched: bool = false
		for i in range(sampled_points.size()):
			if pin_pos.distance_to(sampled_points[i]) <= touch_threshold:
				was_touched = true
				break
			if i > 0 and _distance_point_to_segment(pin_pos, sampled_points[i - 1], sampled_points[i]) <= touch_threshold:
				was_touched = true
				break
		if was_touched:
			touched.append(pin)

	return touched


func _get_scaled_engagement_troop_losses(physical_downed: int) -> int:
	if _initial_pin_count <= 0:
		return 0
	return clampi(roundi(float(_engagement_actual_troops) * float(physical_downed) / float(_initial_pin_count)), 0, _engagement_actual_troops)


func _get_player_destroyed_buildings_for_resolution(player_downed_troops: int) -> int:
	if _current_phase == LevelConfig.PHASE_DEFENSIVE:
		return maxi(0, _destroyed_buildings_this_level)
	# A zero-garrison province is fully overrun, with no physics engagement.
	if _engagement_actual_troops <= 0:
		return maxi(0, _engagement_initial_buildings)
	# An offensive assault damages infrastructure in proportion to defeated
	# troops. A full clear destroys all original buildings before conquest.
	return EngagementResolverScript.calculate_proportional_building_losses(
		_engagement_actual_troops, _get_scaled_engagement_troop_losses(player_downed_troops), _engagement_initial_buildings
	)


func _apply_poison_resolution_before_engagement_result() -> Dictionary:
	return {
		"contacted_total": 0,
		"eligible_standing_contacted": 0,
		"poison_limit": 0,
		"poisoned_count": 0,
		"touch_source": "wind_resistance_upgrade"
	}

func _add_engagement_knock_and_poison_breakdown(summary_text: String, knocked_over_count: int, poison_kill_count: int) -> String:
	if summary_text.strip_edges() == "":
		return summary_text
	if summary_text.find("Died by poison:") != -1:
		return summary_text

	var lines: PackedStringArray = summary_text.split("\n", false)
	var breakdown_line: String = "Enemies knocked over: %d • Protected from wind: %d" % [maxi(0, knocked_over_count), maxi(0, poison_kill_count)]
	if lines.is_empty():
		return breakdown_line
	if lines.size() == 1:
		return "%s\n%s" % [lines[0], breakdown_line]

	var rebuilt_lines: PackedStringArray = PackedStringArray([lines[0], breakdown_line])
	for i in range(1, lines.size()):
		rebuilt_lines.append(lines[i])
	return "\n".join(rebuilt_lines)




func _add_poison_debug_breakdown(summary_text: String, poison_debug: Dictionary) -> String:
	if summary_text.strip_edges() == "":
		return summary_text
	if summary_text.find("Wind resist debug:") != -1:
		return summary_text

	var contacted_total: int = int(poison_debug.get("contacted_total", 0))
	var eligible_standing_contacted: int = int(poison_debug.get("eligible_standing_contacted", 0))
	var poison_limit: int = int(poison_debug.get("poison_limit", 0))
	var poisoned_count: int = int(poison_debug.get("poisoned_count", 0))
	var touch_source: String = String(poison_debug.get("touch_source", "none"))
	var debug_line: String = "Wind resist debug: source %s | touched %d | standing+touched %d | poison limit %d | poison kills applied %d" % [touch_source, contacted_total, eligible_standing_contacted, poison_limit, poisoned_count]

	var lines: PackedStringArray = summary_text.split("\n", false)
	if lines.is_empty():
		return debug_line
	if lines.size() == 1:
		return "%s\n%s" % [lines[0], debug_line]

	var rebuilt_lines: PackedStringArray = PackedStringArray([lines[0]])
	if lines.size() >= 2:
		rebuilt_lines.append(lines[1])
	rebuilt_lines.append(debug_line)
	for i in range(2, lines.size()):
		rebuilt_lines.append(lines[i])
	return "\n".join(rebuilt_lines)

func _on_wind_control_mode_toggled() -> void:
	if poison_count <= 0:
		return
	wind_control_decrease_mode = not wind_control_decrease_mode
	if ball != null and is_instance_valid(ball) and ball.has_method("set_wind_control_decrease_mode"):
		ball.call("set_wind_control_decrease_mode", wind_control_decrease_mode)
	_refresh_gold_and_upgrades_ui()
	if ui_bridge != null:
		ui_bridge.ui_set_status("Wind Control: %s wind power." % ("decrease" if wind_control_decrease_mode else "increase"))


func _on_upgrade_purchased(upgrade_type: String) -> void:
	if _skip_to_end_running:
		return
	var cost: int = _get_upgrade_purchase_cost(upgrade_type)
	if gold_balance < cost:
		return

	match upgrade_type:
		"bigger":
			bigger_count += 1
		"heavier":
			heavier_count += 1
		"poison":
			poison_count += 1
		"forcefield":
			forcefield_count += 1
		"magnet":
			magnet_count += 1
		_:
			return

	gold_balance -= cost
	_refresh_gold_and_upgrades_ui()
	if upgrade_type == "magnet" and ui_bridge != null and _can_show_magnet_place_button() and _get_remaining_magnet_placements() > 0:
		ui_bridge.ui_set_status("Magnet purchased — press Place Magnet, then tap the engagement map.")
	if upgrade_type == "poison" and poison_count == 1 and ui_bridge != null:
		ui_bridge.ui_set_status("Wind Control unlocked. Default: Increase; click Wind: Increase to toggle.")

	if ui and ui.has_method("trigger_upgrade_burst"):
		ui.call("trigger_upgrade_burst")

	_unlock_tutorial_notes_for_event("first_upgrade_purchased", true)
	match upgrade_type:
		"magnet":
			_unlock_tutorial_notes_for_event("first_magnet_available", true)
		"forcefield":
			_unlock_tutorial_notes_for_event("first_forcefield_purchased", true)
		"poison":
			_unlock_tutorial_notes_for_event("first_poison_purchased", true)
		_:
			pass


func _grant_free_upgrade(upgrade_type: String) -> bool:
	match upgrade_type:
		"bigger":
			permanent_bigger_count += 1
			bigger_count += 1
		"heavier":
			permanent_heavier_count += 1
			heavier_count += 1
		"poison":
			permanent_poison_count += 1
			poison_count += 1
		"forcefield":
			permanent_forcefield_count += 1
			forcefield_count += 1
		"magnet":
			permanent_magnet_count += 1
			magnet_count += 1
		_:
			return false

	_refresh_gold_and_upgrades_ui()
	if upgrade_type == "magnet" and ui_bridge != null and _can_show_magnet_place_button() and _get_remaining_magnet_placements() > 0:
		ui_bridge.ui_set_status("Permanent upgrade gained: Magnet. Press Place Magnet, then tap the engagement map.")

	if ui and ui.has_method("trigger_upgrade_burst"):
		ui.call("trigger_upgrade_burst")

	_unlock_tutorial_notes_for_event("first_upgrade_purchased", true)
	match upgrade_type:
		"magnet":
			_unlock_tutorial_notes_for_event("first_magnet_available", true)
		"forcefield":
			_unlock_tutorial_notes_for_event("first_forcefield_purchased", true)
		"poison":
			_unlock_tutorial_notes_for_event("first_poison_purchased", true)
		_:
			pass
	return true


func _get_campaign_reward_upgrade_options() -> Array[String]:
	var ordered_options: Array[String] = ["bigger", "heavier", "poison", "forcefield", "magnet"]
	var eligible_options: Array[String] = []
	for option in ordered_options:
		if _can_protect_campaign_upgrade_price(option):
			eligible_options.append(option)
	return eligible_options


func _get_campaign_upgrade_price_preview_rows() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var previous_level: int = maxi(1, _pending_campaign_upgrade_previous_level)
	var next_level: int = get_campaign_current_level_progress()
	for upgrade_type in ["bigger", "heavier", "poison", "forcefield", "magnet"]:
		var current_cost: int = get_discounted_upgrade_cost_for_level(upgrade_type, previous_level)
		var next_cost: int = get_discounted_upgrade_cost_for_level(upgrade_type, next_level)
		rows.append({
			"key": upgrade_type,
			"current_cost": current_cost,
			"next_cost": next_cost,
			"can_protect": next_cost > current_cost
		})
	return rows


func _get_campaign_boss_roll_advance_for_cycle(cycle_depth: int) -> int:
	# Boss timing should always respect LevelConfig.BOSS_SHOW_UP_ON_TURN.
	# Keep the helper in place so existing call sites stay stable, but do not
	# pre-advance the roll counter across conquered-map cycles.
	return 0


func _get_campaign_boss_show_up_turn_for_cycle(cycle_depth: int) -> int:
	var advance: int = _get_campaign_boss_roll_advance_for_cycle(cycle_depth)
	var expected_turn: int = get_campaign_expected_boss_show_up_turn()
	return maxi(1, expected_turn - advance)


func _build_campaign_reward_choice_text(_summary_text: String = "") -> String:
	return "Level %d → Level %d. Choose one upgrade to protect from its upcoming price increase. Its next-level price stays unchanged, while other prices rise normally. Upgrades with no increase are shown but cannot be selected." % [
		_pending_campaign_upgrade_previous_level, get_campaign_current_level_progress()
	]


func _begin_campaign_upgrade_choice(summary_text: String = "", completed_level: int = 1) -> void:
	_pending_campaign_upgrade_previous_level = maxi(1, completed_level)
	var eligible_options: Array[String] = _get_campaign_reward_upgrade_options()
	if eligible_options.is_empty():
		_advance_to_next_campaign_level(summary_text)
		return
	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false
	_awaiting_campaign_upgrade_choice = true
	_pending_campaign_upgrade_summary_text = summary_text.strip_edges()
	state = GameState.LEVEL_END
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	var title_text: String = "Protect one upgrade price"
	var body_text: String = _build_campaign_reward_choice_text()
	_unlock_tutorial_notes_for_event("first_campaign_upgrade_choice", true)
	if ui != null and ui.has_method("show_campaign_upgrade_choice"):
		ui.call("show_campaign_upgrade_choice", eligible_options, title_text, body_text, _get_campaign_upgrade_price_preview_rows())
		if ui_bridge != null:
			ui_bridge.sync_ui_button_states()
		return
	_on_campaign_upgrade_selected(String(eligible_options[0]))


func _advance_to_next_conquered_map_cycle(chosen_upgrade_type: String) -> void:
	if _campaign_transition_in_progress:
		return
	_campaign_transition_in_progress = true

	_campaign_loop_depth += 1
	var next_boss_turn: int = _get_campaign_boss_show_up_turn_for_cycle(_campaign_loop_depth)
	var chosen_label: String = chosen_upgrade_type.capitalize()
	_pending_campaign_completion_status_text = "Permanent upgrade gained: %s. Turn 1 — start from the highlighted friendly province. Boss arrives on turn %d." % [chosen_label, next_boss_turn]

	_clear_engagement_summary_wait_state()
	_prepare_for_campaign_transition()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	state = GameState.GRAND_MAP
	turn_number = 1
	_troop_arrival_locks.clear()
	_campaign_level_boss_spawn_committed = false
	_economy_initialized_turn = -1
	_reset_upgrade_counts_to_permanent_baseline()
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1
	_clear_boss_home_assault_runtime_state()
	_province_persistence.clear()
	if province_system != null:
		province_system.invalidate_persistence_index_cache()
	_apply_menu_run_config()
	_new_run_seed()

	if boss_system != null and boss_system.has_method("reset_all_boss_progress"):
		boss_system.reset_all_boss_progress()
		if boss_system.has_method("set_completed_grand_map_rolls"):
			boss_system.set_completed_grand_map_rolls(_get_campaign_boss_roll_advance_for_cycle(_campaign_loop_depth))

	if level_flow != null:
		level_flow.generate_grand_map()

	if _pending_campaign_completion_status_text.strip_edges() != "" and ui_bridge != null:
		ui_bridge.ui_set_status(_pending_campaign_completion_status_text)
		ui_bridge.sync_ui_button_states()
	_pending_campaign_completion_status_text = ""

	_campaign_transition_in_progress = false


func _on_campaign_upgrade_selected(upgrade_type: String) -> void:
	if not _awaiting_campaign_upgrade_choice:
		return
	if not _get_campaign_reward_upgrade_options().has(upgrade_type):
		return
	if not _protect_campaign_upgrade_price(upgrade_type):
		return
	_awaiting_campaign_upgrade_choice = false
	if ui != null and ui.has_method("hide_campaign_upgrade_choice"):
		ui.call("hide_campaign_upgrade_choice")
	var summary_text: String = _pending_campaign_upgrade_summary_text
	_pending_campaign_upgrade_summary_text = ""
	_advance_to_next_campaign_level(summary_text)


func _on_place_magnet_pressed() -> void:
	if _skip_to_end_running:
		return
	_toggle_magnet_placement_mode()


func _on_skip_to_end_pressed() -> void:
	if _skip_to_end_running:
		_cancel_skip_to_end()
		if ui_bridge != null:
			ui_bridge.ui_set_status("Stop requested — finishing the current strategic turn.")
		return
	if not _can_show_skip_to_end_button():
		return
	_reset_skip_to_end_trace_log()
	_skip_to_end_cancel_requested = false
	_skip_to_end_running = true
	_skip_to_end_suppress_terminal_resolution = false
	_set_magnet_placement_armed(false)
	if input_controller != null and input_controller.has_method("cancel_troop_target_selection"):
		input_controller.cancel_troop_target_selection()
	if camera_controller != null:
		camera_controller.apply_camera_fit()
	if ui_bridge != null:
		ui_bridge.ui_set_status("Skip to End active — showing strategic changes without battle previews. Use Stop Skipping to halt.")
		ui_bridge.sync_ui_button_states()
	call_deferred("_run_skip_to_end_loop")


func _on_grand_map_auto_engagement_visuals_toggled(enabled: bool) -> void:
	_grand_map_auto_engagement_visuals_enabled = enabled
	RunConfig.show_auto_battle_visuals = enabled
	if not _grand_map_auto_engagement_visuals_enabled:
		_auto_engagement_preview_queue.clear()
		_auto_engagement_preview_visual_baseline.clear()
		_auto_engagement_preview_visual_baseline_restored = false
		_canceled_auto_engagement_preview_province_ids.clear()


func _on_end_engagement_pressed() -> void:
	if _current_phase == LevelConfig.PHASE_GRAND_MAP:
		return
	if _skip_to_end_running:
		return
	if preview_ball and is_instance_valid(preview_ball):
		preview_ball.queue_free()
		preview_ball = null
	if aim_line:
		aim_line.visible = false
	if projection_line:
		projection_line.visible = false
	dragging = false
	_drag_pending = false
	drag_pointer_id = -1
	drag_source = DragSource.NONE
	_is_auto_charging = false
	if ball != null and is_instance_valid(ball):
		_record_live_poison_contacts()
		if level_flow != null and level_flow.has_method("poll_visual_building_hits"):
			level_flow.poll_visual_building_hits()
	_finalize_ball_flight()


func _cancel_shot() -> void:
	if _skip_to_end_running:
		return
	if ball and is_instance_valid(ball):
		ball.queue_free()
		ball = null

	dragging = false
	_drag_pending = false
	drag_pointer_id = -1
	drag_source = DragSource.NONE
	_is_auto_charging = false

	if preview_ball and is_instance_valid(preview_ball):
		preview_ball.queue_free()
		preview_ball = null

	if aim_line:
		aim_line.visible = false
	if projection_line:
		projection_line.visible = false

	_restore_player_camera_view_after_follow()
	_shake_timer = 0.0
	_shake_amount = 0.0

	state = GameState.GRAND_MAP if _current_phase == "grand_map" else GameState.ENGAGEMENT
	_total_active_touches = 0
	_right_mouse_pan_active = false

	if level_flow != null:
		level_flow.refresh_engagement_live_counter()

	if ui_bridge != null:
		ui_bridge.sync_ui_button_states()
func _on_engagement_result_continue_requested() -> void:
	# The Continue button owns the acknowledgment; the resolver enforces
	# exactly-once advancement and preserves the existing turn sequencing.
	if _awaiting_engagement_summary_ack and engagement_resolver != null:
		engagement_resolver.finalize_engagement_summary_ack()


func _clear_engagement_summary_wait_state(preserve_active_engagement: bool = false) -> void:
	_awaiting_engagement_summary_ack = false
	_pending_post_summary_status_text = ""
	_pending_post_summary_lock_province_id = -1
	_pending_post_summary_enemy_turns = 0
	_pending_post_summary_skip_province_id = -1
	_pending_post_summary_preexisting_invaded_ids.clear()
	if not preserve_active_engagement:
		_active_engagement_province_id = -1
		_clear_boss_home_assault_runtime_state()
	else:
		_pending_boss_damage_status_text = ""
	_last_ball_end_reason = ""

	if province_system != null:
		province_system.clear_cached_ball_end_world_pos()

	if ui != null and ui.has_method("hide_campaign_upgrade_choice"):
		ui.call("hide_campaign_upgrade_choice")


func _restart_run() -> void:
	if is_paused:
		return

	# Make restart identical to closing and reopening the game by rebuilding
	# the entire scene tree instead of trying to manually reset runtime state.
	# This guarantees transient UI/cache/log state is discarded.
	get_tree().reload_current_scene()



func _reset_opening_gameplay_tutorial_session_state() -> void:
	_opening_gameplay_tutorial_session_started = false
	_opening_gameplay_tutorial_session_consumed = false
	for key in [
		"opening_gameplay_tutorial_active",
		"opening_gameplay_tutorial_skipped",
		"opening_gameplay_tutorial_completed",
		"opening_gameplay_tutorial_target_province_id",
		"opening_gameplay_tutorial_origin_province_id",
		"opening_gameplay_tutorial_stage"
	]:
		if has_meta(key):
			remove_meta(key)


func _on_retry_level_pressed() -> void:
	if is_paused:
		return

	_cancel_skip_to_end()

	var retrying_engagement: bool = state != GameState.GRAND_MAP and _current_phase != "grand_map" and _active_engagement_province_id != -1
	_clear_engagement_summary_wait_state(retrying_engagement)

	if retrying_engagement:
		if level_flow != null:
			level_flow.retry_current_engagement(_active_engagement_province_id)
		return

	_begin_current_campaign_level()


func _on_load_seed_requested(new_seed: int) -> void:
	if freeplay_enabled:
		return # A single-seed reset cannot represent a growing Freeplay world.
	if is_paused:
		return

	var normalized_seed: int = maxi(1, int(new_seed))
	var current_cycle_depth: int = maxi(0, _campaign_loop_depth)
	var current_generation_level: int = maxi(1, _grand_map_generation_level)
	var reset_boss_rolls: int = _get_campaign_boss_roll_advance_for_cycle(current_cycle_depth)

	_cancel_skip_to_end()
	_clear_engagement_summary_wait_state()
	_set_magnet_placement_armed(false)
	_clear_saved_grand_map_camera_state()

	turn_number = 1
	_troop_arrival_locks.clear()
	level_index = 1
	_campaign_level_boss_spawn_committed = false
	_reset_campaign_progression_state()
	_economy_initialized_turn = -1
	gold_balance = 0
	_pending_campaign_completion_status_text = ""
	_awaiting_campaign_upgrade_choice = false
	_grand_map_generation_level = current_generation_level
	_clear_boss_home_assault_runtime_state()
	_province_persistence.clear()
	if province_system != null:
		province_system.invalidate_persistence_index_cache()
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1
	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false

	_reset_upgrade_counts_to_permanent_baseline()

	if province_system != null:
		province_system.clear_cached_ball_end_world_pos()

	if ui != null and ui.has_method("hide_campaign_upgrade_choice"):
		ui.call("hide_campaign_upgrade_choice")
		if ui.has_method("set_seed_display"):
			ui.call("set_seed_display", normalized_seed)

	map_seed = normalized_seed
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	state = GameState.GRAND_MAP

	if boss_system != null and boss_system.has_method("reset_all_boss_progress"):
		boss_system.reset_all_boss_progress()
		if boss_system.has_method("set_completed_grand_map_rolls"):
			boss_system.set_completed_grand_map_rolls(reset_boss_rolls)

	_show_campaign_level_mode_prompt("", true)


func _on_extra_ball_pressed() -> void:
	if _skip_to_end_running:
		return
	if state != GameState.LEVEL_END and state != GameState.GAME_OVER:
		return

	state = GameState.GRAND_MAP if _current_phase == "grand_map" else GameState.ENGAGEMENT

	if ui and ui.has_method("show_extra_ball_button"):
		ui.call("show_extra_ball_button", false)

	if ui_bridge != null:
		ui_bridge.ui_set_status("Extra Ball — drag to shoot again")

	if ball and is_instance_valid(ball):
		ball.queue_free()
		ball = null

	_cancel_shot()

	if ui_bridge != null:
		ui_bridge.sync_ui_button_states()


func _new_run_seed() -> void:
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.randomize()
	map_seed = int(rng.randi() & 0x7fffffff)
	if map_seed == 0:
		map_seed = 1
	_global_background_backdrop_seed = -1


func _get_boss_home_assault_troops() -> int:
	var fallback: int = 100
	if LevelConfig != null and LevelConfig is Script:
		var cfg: Object = LevelConfig.new()
		if cfg != null and cfg.has_method("get_boss_home_assault_troops"):
			return maxi(1, int(cfg.call("get_boss_home_assault_troops")))
	return fallback


func _clear_boss_home_assault_runtime_state(clear_pending_damage_log: bool = true) -> void:
	_boss_home_assault_active = false
	_boss_home_assault_province_id = -1
	_boss_home_assault_troop_count = 0
	if clear_pending_damage_log:
		_pending_boss_damage_status_text = ""
		_pending_boss_grand_map_shot_status_lines.clear()


func _resolve_and_format_pending_boss_part_hits(shot_label: String) -> Array[String]:
	var lines: Array[String] = []
	_last_boss_part_resolution_killed = false
	var clean_label: String = String(shot_label).strip_edges()
	var capture_grand_map_hit_screenshot: bool = clean_label.to_lower() == "grand map shot"
	if String(_pending_boss_part_hit).strip_edges() == "":
		return lines
	if boss_system == null or not boss_system.has_method("register_part_hit"):
		_pending_boss_part_hit = ""
		return lines
	for pending_token in String(_pending_boss_part_hit).split(",", false):
		var clean_token: String = String(pending_token).strip_edges()
		if clean_token == "":
			continue
		var hit_info: Dictionary = level_flow._parse_pending_boss_part_hit_token(clean_token) if level_flow != null else {"part_name": clean_token, "boss_id": -1}
		var hit_boss_id: int = int(hit_info.get("boss_id", -1))
		if hit_boss_id < 0 and _current_phase != LevelConfig.PHASE_GRAND_MAP:
			hit_boss_id = boss_system.get_boss_id_for_home_province_id(_active_engagement_province_id)
			if hit_boss_id < 0:
				continue
		var hit_result: Dictionary = boss_system.register_part_hit(String(hit_info.get("part_name", clean_token)), hit_boss_id)
		if bool(hit_result.get("boss_killed", false)):
			var killed_id: int = int(hit_result.get("boss_id", -1))
			if _current_phase == LevelConfig.PHASE_GRAND_MAP or (killed_id >= 0 and not boss_system.is_friendly_boss(killed_id) and boss_system.get_boss_home_province_id(killed_id) == _active_engagement_province_id):
				_last_boss_part_resolution_killed = true
			if _current_phase == LevelConfig.PHASE_GRAND_MAP and level_flow != null and level_flow.has_method("_on_boss_killed_from_grand_map"):
				level_flow.call("_on_boss_killed_from_grand_map", int(hit_result.get("boss_id", -1)))
		if not bool(hit_result.get("part_destroyed", false)) and level_flow != null and level_flow.has_method("_trigger_boss_part_hit_flash"):
			level_flow.call("_trigger_boss_part_hit_flash", String(hit_result.get("part", clean_token)), int(hit_result.get("boss_id", -1)))
		var hit_text: String = "Boss hit registered: %s" % clean_token
		if boss_system.has_method("make_hit_status_text"):
			hit_text = String(boss_system.make_hit_status_text(hit_result)).strip_edges()
		if hit_text == "":
			continue
		lines.append("%s: %s" % [clean_label, hit_text] if clean_label != "" else hit_text)
		if capture_grand_map_hit_screenshot:
			_queue_grand_map_boss_part_hit_screenshot(clean_token)
	_refresh_live_boss_map_presentation()
	_pending_boss_part_hit = ""
	return lines


func _queue_grand_map_boss_part_hit_screenshot(hit_part_token: String) -> void:
	call_deferred("_capture_grand_map_boss_part_hit_screenshot", hit_part_token)


func _queue_engagement_boss_part_hit_screenshot(hit_part_token: String) -> void:
	call_deferred("_capture_engagement_boss_part_hit_screenshot", hit_part_token)


func _queue_boss_home_blocked_shot_screenshot(blocked_shot_token: String) -> void:
	# Diagnostic only: read back the framebuffer when a blocked shot is reported.
	_capture_boss_home_blocked_shot_screenshot_immediate(blocked_shot_token)


func _capture_boss_home_blocked_shot_screenshot_immediate(blocked_shot_token: String) -> void:
	var viewport: Viewport = get_viewport()
	if viewport == null:
		return
	var texture: ViewportTexture = viewport.get_texture()
	if texture == null:
		return
	var frame_image: Image = texture.get_image()
	if frame_image == null or frame_image.is_empty():
		return
	_save_boss_home_blocked_shot_screenshot(frame_image, blocked_shot_token)


func _capture_grand_map_boss_part_hit_screenshot(hit_part_token: String) -> void:
	await RenderingServer.frame_post_draw
	var viewport: Viewport = get_viewport()
	if viewport == null:
		return
	var texture: ViewportTexture = viewport.get_texture()
	if texture == null:
		return
	var frame_image: Image = texture.get_image()
	if frame_image == null or frame_image.is_empty():
		return
	_save_grand_map_boss_part_hit_screenshot(frame_image, hit_part_token)




func _capture_engagement_boss_part_hit_screenshot(hit_part_token: String) -> void:
	# Capture on demand instead of reading pixels every rendered frame.
	await RenderingServer.frame_post_draw
	var viewport: Viewport = get_viewport()
	if viewport == null:
		return
	var texture: ViewportTexture = viewport.get_texture()
	if texture == null:
		return
	var frame_image: Image = texture.get_image()
	if frame_image == null or frame_image.is_empty():
		return
	_save_engagement_boss_part_hit_screenshot(frame_image, hit_part_token)

func _save_grand_map_boss_part_hit_screenshot(frame_image: Image, hit_part_token: String) -> void:
	var screenshot_dir: String = ProjectSettings.globalize_path("user://grand_map_hit_screenshots")
	var mkdir_error: Error = DirAccess.make_dir_recursive_absolute(screenshot_dir)
	if mkdir_error != OK and not DirAccess.dir_exists_absolute(screenshot_dir):
		var skip_dir_message: String = "Grand map boss-hit screenshot skipped: failed to create directory at %s (error %d)." % [screenshot_dir, int(mkdir_error)]
		push_warning(skip_dir_message)
		print(skip_dir_message)
		return
	var now: Dictionary = Time.get_datetime_dict_from_system()
	var timestamp: String = "%04d%02d%02d_%02d%02d%02d_%03d" % [
		int(now.get("year", 0)),
		int(now.get("month", 0)),
		int(now.get("day", 0)),
		int(now.get("hour", 0)),
		int(now.get("minute", 0)),
		int(now.get("second", 0)),
		int(Time.get_ticks_msec() % 1000)
	]
	var cleaned_token: String = hit_part_token.strip_edges().to_lower().replace(" ", "_")
	if cleaned_token == "":
		cleaned_token = "unknown_part"
	var screenshot_path: String = "%s/grand_map_boss_hit_%s_%s.png" % [screenshot_dir, cleaned_token, timestamp]
	var save_error: Error = frame_image.save_png(screenshot_path)
	if save_error != OK:
		var save_failed_message: String = "Grand map boss-hit screenshot skipped: save failed at %s (error %d)." % [screenshot_path, int(save_error)]
		push_warning(save_failed_message)
		print(save_failed_message)
		return
	print("Saved screenshot: %s" % screenshot_path)




func _save_engagement_boss_part_hit_screenshot(frame_image: Image, hit_part_token: String) -> void:
	var screenshot_dir: String = ProjectSettings.globalize_path("user://engagement_boss_part_hit_screenshots")
	var mkdir_error: Error = DirAccess.make_dir_recursive_absolute(screenshot_dir)
	if mkdir_error != OK and not DirAccess.dir_exists_absolute(screenshot_dir):
		var skip_dir_message: String = "Engagement boss-hit screenshot skipped: failed to create directory at %s (error %d)." % [screenshot_dir, int(mkdir_error)]
		push_warning(skip_dir_message)
		print(skip_dir_message)
		return
	var now: Dictionary = Time.get_datetime_dict_from_system()
	var timestamp: String = "%04d%02d%02d_%02d%02d%02d_%03d" % [
		int(now.get("year", 0)),
		int(now.get("month", 0)),
		int(now.get("day", 0)),
		int(now.get("hour", 0)),
		int(now.get("minute", 0)),
		int(now.get("second", 0)),
		int(Time.get_ticks_msec() % 1000)
	]
	var cleaned_token: String = hit_part_token.strip_edges().to_lower().replace(" ", "_")
	if cleaned_token == "":
		cleaned_token = "unknown_part"
	var screenshot_path: String = "%s/engagement_boss_hit_%s_%s.png" % [screenshot_dir, cleaned_token, timestamp]
	var save_error: Error = frame_image.save_png(screenshot_path)
	if save_error != OK:
		var save_failed_message: String = "Engagement boss-hit screenshot skipped: save failed at %s (error %d)." % [screenshot_path, int(save_error)]
		push_warning(save_failed_message)
		print(save_failed_message)
		return
	print("Saved screenshot: %s" % screenshot_path)

func _save_boss_home_blocked_shot_screenshot(frame_image: Image, blocked_shot_token: String) -> void:
	var screenshot_dir: String = ProjectSettings.globalize_path("user://boss_home_blocked_shot_screenshots")
	var mkdir_error: Error = DirAccess.make_dir_recursive_absolute(screenshot_dir)
	if mkdir_error != OK and not DirAccess.dir_exists_absolute(screenshot_dir):
		var skip_dir_message: String = "Boss home blocked-shot screenshot skipped: failed to create directory at %s (error %d)." % [screenshot_dir, int(mkdir_error)]
		push_warning(skip_dir_message)
		print(skip_dir_message)
		return
	var now: Dictionary = Time.get_datetime_dict_from_system()
	var timestamp: String = "%04d%02d%02d_%02d%02d%02d_%03d" % [
		int(now.get("year", 0)),
		int(now.get("month", 0)),
		int(now.get("day", 0)),
		int(now.get("hour", 0)),
		int(now.get("minute", 0)),
		int(now.get("second", 0)),
		int(Time.get_ticks_msec() % 1000)
	]
	var cleaned_token: String = blocked_shot_token.strip_edges().to_lower().replace(" ", "_")
	if cleaned_token == "":
		cleaned_token = "blocked_shot_attempt"
	var screenshot_path: String = "%s/boss_home_blocked_shot_%s_%s.png" % [screenshot_dir, cleaned_token, timestamp]
	var save_error: Error = frame_image.save_png(screenshot_path)
	if save_error != OK:
		var save_failed_message: String = "Boss home blocked-shot screenshot skipped: save failed at %s (error %d)." % [screenshot_path, int(save_error)]
		push_warning(save_failed_message)
		print(save_failed_message)
		return
	print("Saved screenshot: %s" % screenshot_path)


func _count_pending_boss_part_hits() -> int:
	var pending_hit_count: int = 0
	var pending_tokens: PackedStringArray = String(_pending_boss_part_hit).split(",", false)
	for token_any in pending_tokens:
		if String(token_any).strip_edges() != "":
			pending_hit_count += 1
	return pending_hit_count


func _queue_boss_home_assault(province_id: int) -> void:
	if province_id < 0:
		_clear_boss_home_assault_runtime_state(false)
		return
	_boss_home_assault_active = true
	_boss_home_assault_province_id = province_id
	_boss_home_assault_troop_count = _get_boss_home_assault_troops()
	if boss_system != null and boss_system.has_method("get_boss_home_troop_count_for_home_province_id"):
		_boss_home_assault_troop_count = maxi(1, int(boss_system.get_boss_home_troop_count_for_home_province_id(province_id)))


func _prepend_status_text(prefix_text: String, base_text: String) -> String:
	var clean_prefix: String = prefix_text.strip_edges()
	var clean_base: String = base_text.strip_edges()
	if clean_prefix == "":
		return clean_base
	if clean_base == "":
		return clean_prefix
	return "%s\n%s" % [clean_prefix, clean_base]

func _append_status_text(base_text: String, suffix_text: String) -> String:
	var clean_base: String = base_text.strip_edges()
	var clean_suffix: String = suffix_text.strip_edges()
	if clean_suffix == "":
		return clean_base
	if clean_base == "":
		return clean_suffix
	return "%s\n%s" % [clean_base, clean_suffix]

func _rewrite_concise_campaign_outcome_row(summary_text: String, conquered: bool, final_type: String) -> String:
	var lines: PackedStringArray = summary_text.split("\n", false)
	if lines.size() < 2:
		return summary_text
	var campaign_row: String = "Province Held"
	if conquered:
		campaign_row = "Conquered Province"
	elif _current_phase == LevelConfig.PHASE_DEFENSIVE and final_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		campaign_row = "Province Lost"
	lines[1] = campaign_row
	return "\n".join(lines)

func _format_concise_hit_row(pool_name: String, start_troops: int, finish_troops: int, suffix: String = "") -> String:
	var safe_start: int = maxi(0, start_troops)
	var safe_finish: int = maxi(0, finish_troops)
	var hit_pct: int = 0
	if safe_start > 0:
		hit_pct = int(round((float(maxi(0, safe_start - safe_finish)) / float(safe_start)) * 100.0))
	var row: String = "%s: Start: %d, Finish: %d, Hit: %d%%" % [pool_name, safe_start, safe_finish, hit_pct]
	if suffix != "":
		row += " %s" % suffix
	return row

func _rewrite_concise_troop_rows(summary_text: String, start_troops: int, final_troops: int, threshold_finish_troops: int, threshold_includes_boss_credit: bool) -> String:
	var lines: PackedStringArray = summary_text.split("\n", false)
	if lines.size() < 4:
		return summary_text
	var first_pool_name: String = lines[2].split(":", false, 1)[0].strip_edges()
	if first_pool_name == "":
		return summary_text
	lines[2] = _format_concise_hit_row(first_pool_name, start_troops, final_troops)
	var threshold_suffix: String = "(Player hit count + boss hitpoint credit)" if threshold_includes_boss_credit else "(Player hit count)"
	lines[3] = _format_concise_hit_row(first_pool_name, start_troops, threshold_finish_troops, threshold_suffix)
	return "\n".join(lines)

func _rewrite_concise_engagement_result_row(summary_text: String, won: bool) -> String:
	var lines: PackedStringArray = summary_text.split("\n")
	if lines.is_empty():
		return summary_text
	var first_line: String = String(lines[0]).strip_edges()
	if first_line.begins_with("WON - ") or first_line.begins_with("LOST - "):
		var context_label: String = "OFFENSIVE"
		var dash_index: int = first_line.find("-")
		if dash_index != -1:
			context_label = first_line.substr(dash_index + 1, first_line.length()).strip_edges()
		lines[0] = "%s - %s" % ["WON" if won else "LOST", context_label]
	return "\n".join(lines)

func _build_engagement_popup_summary(outcome: Dictionary, input_dict: Dictionary, is_boss_home_assault: bool, boss_home_assault_killed: bool) -> String:
	var won: bool = bool(outcome.get("won", false))
	var conquered: bool = bool(outcome.get("conquered", false))
	var phase: String = String(_current_phase)
	var start_troops: int = maxi(0, int(outcome.get("engagement_starting_troops_B", input_dict.get("troops_B", 0))))
	var finish_troops: int = maxi(0, int(outcome.get("concise_threshold_finish_troops", outcome.get("final_troops_B", 0))))
	var downed: int = maxi(0, start_troops - finish_troops)
	var pct: int = int(round((float(downed) / float(start_troops)) * 100.0)) if start_troops > 0 else 0
	var top: String = "Lose"
	if phase == LevelConfig.PHASE_DEFENSIVE:
		if won and not conquered:
			top = "Win and Hold"
		elif won and conquered:
			top = "Win but Conquered"
		elif (not won) and not conquered:
			top = "Lost but Held"
		else:
			top = "Lost and Conquered"
	elif is_boss_home_assault:
		if boss_home_assault_killed:
			top = "Boss Killed"
		elif won:
			top = "Win but Boss Survived"
		else:
			top = "Lose"
	else:
		if won and conquered:
			top = "Win and Conquer"
		elif won:
			top = "Win but don't Conquer"
		else:
			top = "Lose"
	var lines: Array[String] = [top]
	lines.append("Troops downed %d/%d, %d knocked over, %d%%" % [downed, start_troops, downed, pct])
	if phase == LevelConfig.PHASE_DEFENSIVE:
		var def_start: int = maxi(0, int(outcome.get("defender_starting_troops", 0)))
		var inv_after_player: int = maxi(0, int(outcome.get("player_result_ending_troops", finish_troops)))
		var survivors: int = maxi(0, int(outcome.get("final_resident_troops", 0)))
		var side: String = "Defending" if String(outcome.get("province_type_after", "")) == LevelConfig.PROVINCE_TYPE_FRIENDLY else "Invading"
		lines.append("Def start %d, Inv after shot %d, Surviving %d %s" % [def_start, inv_after_player, survivors, side])
	var start_buildings: int = maxi(0, int(input_dict.get("buildings_B", 0)))
	var end_buildings: int = maxi(0, int(outcome.get("engagement_summary_ending_buildings", outcome.get("final_buildings_B", 0))))
	var lost_buildings: int = maxi(0, start_buildings - end_buildings)
	lines.append("Buildings %d/%d, Lost %d" % [end_buildings, start_buildings, lost_buildings])
	return "\n".join(lines)


func _kill_boss_from_home_assault() -> void:
	if level_flow != null and level_flow.has_method("_on_boss_killed_from_grand_map"):
		level_flow.call("_on_boss_killed_from_grand_map")
		return
	if boss_system == null:
		return
	if boss_system.has_method("get_runtime_state") and boss_system.has_method("set_runtime_state"):
		var boss_state: Dictionary = boss_system.get_runtime_state()
		boss_state["active"] = false
		boss_state["dead"] = true
		boss_state["energy_generated_this_turn"] = 0
		boss_state["energy_drained_this_turn"] = 0
		boss_state["energy_available_this_turn"] = 0
		boss_system.set_runtime_state(boss_state)


func _count_player_controlled_provinces() -> int:
	var count: int = 0
	for province_state in _province_persistence:
		if _is_player_allied_province_state(province_state):
			count += 1
	return count


func _is_player_allied_province_state(province_state: Dictionary) -> bool:
	var province_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if province_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return true
	if province_type != LevelConfig.PROVINCE_TYPE_ENEMY:
		return false
	if boss_system != null and boss_system.has_method("is_friendly_boss_faction_id"):
		return bool(boss_system.is_friendly_boss_faction_id(int(province_state.get("faction_id", 0))))
	return false


func _count_total_provinces() -> int:
	return _province_persistence.size()


func _has_met_campaign_conquest_victory_condition() -> bool:
	if freeplay_enabled:
		return false
	# A fully conquered map still wins. Otherwise the player must control at
	# least 80% of provinces, and every remaining province must be a rebel.
	# This single check is shared by normal turns and Skip to End.
	var total_provinces: int = _count_total_provinces()
	if total_provinces <= 0:
		return false
	var player_controlled: int = 0
	var rebel_controlled: int = 0
	for province_state in _province_persistence:
		if _is_player_allied_province_state(province_state):
			player_controlled += 1
		elif String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) == LevelConfig.PROVINCE_TYPE_ENEMY and int(province_state.get("faction_id", -1)) == ProvinceSystemScript.REBEL_FACTION_ID:
			rebel_controlled += 1
		else:
			# Neutrals and all organized enemy factions prevent domination.
			return false
	if player_controlled == total_provinces:
		return true
	return player_controlled > 0 and rebel_controlled > 0 and player_controlled * 5 >= total_provinces * 4


func _build_campaign_completion_status_text(_reward_gold: int, _eligible_provinces: int) -> String:
	return get_campaign_between_level_summary_text()


func _update_player_capture_source_for_engagement_result(province_id: int, previous_type: String, final_type: String) -> void:
	if province_system == null or province_id < 0:
		return
	if final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and previous_type != LevelConfig.PROVINCE_TYPE_FRIENDLY:
		province_system.mark_province_captured_by_player_engagement(province_id)
	elif final_type != LevelConfig.PROVINCE_TYPE_FRIENDLY:
		province_system.clear_province_capture_source_by_id(province_id)


func _prepare_for_campaign_transition() -> void:
	if ball and is_instance_valid(ball):
		ball.queue_free()
		ball = null

	if preview_ball and is_instance_valid(preview_ball):
		preview_ball.queue_free()
		preview_ball = null

	dragging = false
	_drag_pending = false
	drag_pointer_id = -1
	drag_source = DragSource.NONE
	_is_auto_charging = false
	pan_dragging = false
	pan_drag_pointer_ids.clear()
	pan_drag_pointer_positions.clear()
	_last_touch_distance = 0.0
	_last_touch_midpoint = Vector2.ZERO
	_total_active_touches = 0
	_right_mouse_pan_active = false

	if aim_line:
		aim_line.visible = false
	if projection_line:
		projection_line.visible = false

	_restore_player_camera_view_after_follow()
	_shake_timer = 0.0
	_shake_amount = 0.0
	_clear_boss_home_assault_runtime_state()

	if province_system != null:
		province_system.clear_cached_ball_end_world_pos()


func _build_campaign_level_mode_prompt_body(summary_text: String = "") -> String:
	var lines: PackedStringArray = PackedStringArray()
	var clean_summary: String = summary_text.strip_edges()
	var level_number: int = get_campaign_current_level_progress()
	var total_levels: int = get_campaign_total_levels()
	var easy_step_gain: int = LevelConfig.get_campaign_step_advance_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_EASY)
	var hard_step_gain: int = LevelConfig.get_campaign_step_advance_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_HARD)
	var easy_boss_count: int = LevelConfig.get_campaign_boss_count_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_EASY, level_number)
	var hard_boss_count: int = LevelConfig.get_campaign_boss_count_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_HARD, level_number)
	var easy_boss_step_gain: int = LevelConfig.get_campaign_boss_progress_steps_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_EASY)
	var hard_boss_step_gain: int = LevelConfig.get_campaign_boss_progress_steps_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_HARD)
	var easy_troop_bonus_gain: int = LevelConfig.get_campaign_enemy_troop_bonus_gain_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_EASY)
	var hard_troop_bonus_gain: int = LevelConfig.get_campaign_enemy_troop_bonus_gain_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_HARD)

	if clean_summary != "":
		lines.append("Previous level summary:")
		lines.append(clean_summary)
		lines.append("")

	lines.append("Choose your challenge for Level %d of %d:" % [level_number, total_levels])
	lines.append("Easy — %d boss(es) • advance %d campaign step(s) • enemy troops +%d" % [easy_boss_count, easy_step_gain, easy_troop_bonus_gain])
	lines.append("Hard — %d boss(es) • advance %d campaign step(s) • enemy troops +%d" % [hard_boss_count, hard_step_gain, hard_troop_bonus_gain])
	lines.append("Boss progress: Easy +%d • Hard +%d" % [easy_boss_step_gain, hard_boss_step_gain])
	return "\n".join(lines)


func _build_current_campaign_level_ready_status_text() -> String:
	return "Level %d/%d ready — %s mode selected." % [
		get_campaign_current_level_progress(),
		get_campaign_total_levels(),
		get_campaign_selected_level_mode_display_name()
	]


func _show_campaign_level_mode_prompt(summary_text: String = "", is_first_prompt: bool = false) -> void:
	if LevelConfig.is_campaign_final_level(get_campaign_current_level_progress()):
		_awaiting_campaign_level_mode_choice = false
		_pending_campaign_level_choice_summary_text = summary_text.strip_edges()
		set_campaign_selected_level_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_EASY)
		_show_pre_level_debug_config_prompt(_pending_campaign_level_choice_summary_text)
		return
	_awaiting_campaign_level_mode_choice = true
	_pending_campaign_level_choice_summary_text = summary_text.strip_edges()
	_prepare_for_campaign_transition()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	state = GameState.GRAND_MAP
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1

	var title_text: String = "Choose next level"
	if is_first_prompt and campaign_total_cleared_levels <= 0 and get_campaign_current_level_progress() <= 1:
		title_text = "Choose your first level"

	var body_text: String = _build_campaign_level_mode_prompt_body(_pending_campaign_level_choice_summary_text)
	var status_text: String = "Choose Easy or Hard for Level %d/%d." % [get_campaign_current_level_progress(), get_campaign_total_levels()]

	if ui_bridge != null:
		ui_bridge.ui_refresh_header()
		ui_bridge.ui_show_campaign_level_mode_choice(
			title_text,
			body_text,
			"Easy\n1 boss • +1 step",
			"Hard\n2 bosses • +2 steps"
		)
		ui_bridge.ui_set_status(status_text)
		ui_bridge.sync_ui_button_states()


func _show_pre_level_debug_config_prompt(summary_text: String = "") -> void:
	# Preserve the existing level-start initialization; only the testing form
	# disappears from ordinary campaigns.
	if not RunConfig.developer_tools_enabled:
		_pending_campaign_level_choice_summary_text = summary_text.strip_edges()
		var campaign_level: int = get_campaign_current_level_progress()
		_on_pre_level_debug_config_confirmed(
			LevelConfig.get_runtime_initial_province_friendly_troops_for_level(campaign_level, false),
			LevelConfig.get_runtime_boss_head_hit_points(),
			LevelConfig.get_runtime_conquered_province_friendly_troops_for_level(campaign_level, false),
			LevelConfig.get_runtime_campaign_enemy_troop_increase_per_level(),
			LevelConfig.get_runtime_friendly_march_bonus_troops(),
			LevelConfig.get_runtime_boss_show_up_on_turn(),
			0,
			campaign_level,
			LevelConfig.get_runtime_enemy_faction_count()
		)
		return
	_awaiting_pre_level_debug_config_choice = true
	_pending_campaign_level_choice_summary_text = summary_text.strip_edges()
	var campaign_level: int = get_campaign_current_level_progress()
	var tutorial_active: bool = false
	var initial_friendly_troops: int = LevelConfig.get_runtime_initial_province_friendly_troops_for_level(campaign_level, tutorial_active)
	var boss_head_hit_points: int = LevelConfig.get_runtime_boss_head_hit_points()
	var conquered_friendly_troops: int = LevelConfig.get_runtime_conquered_province_friendly_troops_for_level(campaign_level, tutorial_active)
	var campaign_enemy_troop_increase_per_level: int = LevelConfig.get_runtime_campaign_enemy_troop_increase_per_level()
	var friendly_march_bonus_troops: int = LevelConfig.get_runtime_friendly_march_bonus_troops()
	var boss_show_up_on_turn: int = LevelConfig.get_runtime_boss_show_up_on_turn()
	var bonus_gold_per_turn: int = maxi(0, campaign_debug_bonus_gold_per_turn)
	var next_level_override: int = get_campaign_current_level_progress()
	var enemy_faction_count: int = LevelConfig.get_runtime_enemy_faction_count()
	var status_text: String = "Confirm debug settings for Level %d/%d before starting." % [get_campaign_current_level_progress(), get_campaign_total_levels()]

	if ui_bridge != null and ui_bridge.has_method("ui_show_pre_level_debug_config_choice"):
		ui_bridge.ui_show_pre_level_debug_config_choice(initial_friendly_troops, boss_head_hit_points, conquered_friendly_troops, campaign_enemy_troop_increase_per_level, friendly_march_bonus_troops, boss_show_up_on_turn, bonus_gold_per_turn, next_level_override, enemy_faction_count)
		ui_bridge.ui_set_status(status_text)
		ui_bridge.sync_ui_button_states()
		return

	_on_pre_level_debug_config_confirmed(initial_friendly_troops, boss_head_hit_points, conquered_friendly_troops, campaign_enemy_troop_increase_per_level, friendly_march_bonus_troops, boss_show_up_on_turn, bonus_gold_per_turn, next_level_override, enemy_faction_count)

func _apply_debug_skip_campaign_progression(target_level: int) -> void:
	var clamped_target_level: int = LevelConfig.clamp_campaign_level_progress(target_level)
	var current_level: int = get_campaign_current_level_progress()
	if clamped_target_level <= current_level:
		return
	var level_gap: int = clamped_target_level - current_level
	var hard_step_advance: int = LevelConfig.get_campaign_step_advance_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_HARD)
	var virtual_hard_clears: int = int(ceili(float(level_gap) / float(maxi(1, hard_step_advance))))
	campaign_total_cleared_levels += virtual_hard_clears
	campaign_total_hard_clears += virtual_hard_clears
	campaign_total_boss_progress_steps += LevelConfig.get_campaign_boss_progress_steps_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_HARD) * virtual_hard_clears
	campaign_enemy_troop_level_bonus_total += LevelConfig.get_campaign_enemy_troop_bonus_gain_for_mode(LevelConfig.CAMPAIGN_LEVEL_MODE_HARD) * virtual_hard_clears
	# Testing jumps do not automatically award upgrade-price protections.
	campaign_level_progress = clamped_target_level


func _on_pre_level_debug_config_confirmed(initial_friendly_troops: int, boss_head_hit_points: int, conquered_friendly_troops: int, campaign_enemy_troop_increase_per_level: int, friendly_march_bonus_troops: int, boss_show_up_on_turn: int, bonus_gold_per_turn: int, next_level_override: int, enemy_faction_count: int) -> void:
	if ui != null and ui.has_method("clear_recent_province_losses"):
		ui.call("clear_recent_province_losses")
	_awaiting_pre_level_debug_config_choice = false
	var safe_enemy_faction_count: int = clampi(enemy_faction_count, 1, LevelConfig.get_max_enemy_faction_count())
	LevelConfig.set_runtime_debug_balancing(
		maxi(1, initial_friendly_troops),
		maxi(1, boss_head_hit_points),
		maxi(1, conquered_friendly_troops),
		maxi(0, campaign_enemy_troop_increase_per_level),
		maxi(0, friendly_march_bonus_troops),
		maxi(1, boss_show_up_on_turn),
		safe_enemy_faction_count
	)
	# Apply explicitly so a dropped/mismatched signal arg cannot leave the spawn count stale.
	LevelConfig.set_runtime_enemy_faction_count(safe_enemy_faction_count)
	campaign_debug_bonus_gold_per_turn = maxi(0, bonus_gold_per_turn)
	_apply_debug_skip_campaign_progression(clampi(next_level_override, 1, 10))
	_rebuild_campaign_runtime_scalars()
	# Force a fresh grand map so cached topology cannot ignore the new faction count.
	if level_flow != null and level_flow.has_method("_invalidate_grand_map_snapshot"):
		level_flow.call("_invalidate_grand_map_snapshot")
	_begin_current_campaign_level(_pending_campaign_level_choice_summary_text)


func _spawn_bosses_for_current_campaign_level() -> String:
	if boss_system == null or level_flow == null:
		return ""
	if _campaign_level_boss_spawn_committed:
		return ""
	if _has_any_live_boss_presence_on_map_or_runtime():
		_campaign_level_boss_spawn_committed = true
		return ""
	if not level_flow.has_method("_spawn_live_boss_on_current_map"):
		return ""

	var spawn_result_variant: Variant = level_flow.call("_spawn_live_boss_on_current_map")
	if not (spawn_result_variant is Dictionary):
		return ""
	var spawn_result: Dictionary = spawn_result_variant
	if not bool(spawn_result.get("spawned", false)):
		return ""

	_campaign_level_boss_spawn_committed = true

	if level_flow.has_method("_sanitize_locked_launch_province_for_active_boss"):
		level_flow.call("_sanitize_locked_launch_province_for_active_boss")
	if province_system != null:
		province_system.apply_persistence_to_province_visuals()
	if ui_bridge != null:
		ui_bridge.sync_ui_button_states()

	if level_flow.has_method("_build_boss_spawn_status_text"):
		return String(level_flow.call("_build_boss_spawn_status_text", spawn_result)).strip_edges()
	return "Boss forces deployed."


func _should_spawn_bosses_for_current_turn(require_grand_map_state: bool = true) -> bool:
	if freeplay_enabled:
		return false # Per-region schedule is authoritative.
	if _campaign_transition_in_progress or _awaiting_campaign_level_mode_choice or _awaiting_pre_level_debug_config_choice:
		return false
	if require_grand_map_state:
		if _current_phase != LevelConfig.PHASE_GRAND_MAP:
			return false
		if state != GameState.GRAND_MAP:
			return false
	if turn_number < get_campaign_expected_boss_show_up_turn():
		return false
	if boss_system == null or level_flow == null:
		return false
	if _province_persistence.is_empty():
		return false
	if _campaign_level_boss_spawn_committed:
		return false
	if _has_any_live_boss_presence_on_map_or_runtime():
		_campaign_level_boss_spawn_committed = true
		return false
	return true


func _maybe_spawn_bosses_for_current_turn(update_status_text: bool = true) -> void:
	if not _should_spawn_bosses_for_current_turn():
		return
	var boss_status_text: String = _spawn_bosses_for_current_campaign_level().strip_edges()
	if boss_status_text == "":
		if ui_bridge != null and update_status_text:
			ui_bridge.sync_ui_button_states()
		return
	_campaign_level_boss_spawn_committed = true
	if ui_bridge != null and update_status_text:
		ui_bridge.ui_set_status(boss_status_text)
		ui_bridge.sync_ui_button_states()


func _resolve_due_boss_arrivals_at_turn_end() -> Array[String]:
	if freeplay_enabled:
		return _resolve_freeplay_boss_arrivals()
	var status_lines: Array[String] = []
	if is_opening_gameplay_tutorial_active():
		return status_lines # No bosses in the standalone teaching scenario.
	# Turn-end resolution can run while UI state is still LEVEL_END/ENGAGEMENT.
	# Do not require GRAND_MAP state here; this keeps scheduled arrivals aligned
	# for normal progression, reinforcement flows, and summary-ack flows.
	if not _should_spawn_bosses_for_current_turn(false):
		return status_lines
	var boss_status_text: String = _spawn_bosses_for_current_campaign_level().strip_edges()
	if boss_status_text == "":
		return status_lines
	status_lines.append(boss_status_text)
	_campaign_level_boss_spawn_committed = true
	return status_lines


func _begin_current_campaign_level(summary_text: String = "") -> void:
	_awaiting_campaign_level_mode_choice = false
	_awaiting_pre_level_debug_config_choice = false
	_pending_campaign_level_choice_summary_text = ""
	_campaign_transition_in_progress = true
	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false

	_clear_engagement_summary_wait_state()
	_prepare_for_campaign_transition()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	state = GameState.GRAND_MAP
	turn_number = 1
	_troop_arrival_locks.clear()
	gold_balance = 0 # Gold persists during a level, but not between levels.
	_campaign_level_boss_spawn_committed = false
	_economy_initialized_turn = -1
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1
	_clear_boss_home_assault_runtime_state()
	_province_persistence.clear()
	_capital_province_id = -1
	_player_province_held_since.clear()
	if province_system != null:
		province_system.invalidate_persistence_index_cache()

	if ui_bridge != null:
		ui_bridge.ui_hide_campaign_level_mode_choice()
		if ui_bridge.has_method("ui_hide_pre_level_debug_config_choice"):
			ui_bridge.ui_hide_pre_level_debug_config_choice()

	if boss_system != null and boss_system.has_method("reset_all_boss_progress"):
		boss_system.reset_all_boss_progress()

	# Fresh campaign levels always regenerate so debug knobs (enemy faction count, etc.) take effect.
	if level_flow != null and level_flow.has_method("_invalidate_grand_map_snapshot"):
		level_flow.call("_invalidate_grand_map_snapshot")
	if level_flow != null:
		level_flow.generate_grand_map()
	_refresh_player_capital_status()
	_apply_initial_friendly_province_troop_override_for_turn_start()

	var status_text: String = _build_current_campaign_level_ready_status_text()
	status_text = "%s\nEnemy factions: %d" % [status_text, LevelConfig.get_runtime_enemy_faction_count()]

	if ui_bridge != null:
		ui_bridge.ui_set_status(status_text)
		ui_bridge.sync_ui_button_states()

	_campaign_transition_in_progress = false
	if not freeplay_enabled:
		_maybe_show_pre_level_story_cutscene()
		_maybe_spawn_bosses_for_current_turn(true)



func _try_show_story_cutscene_once(trigger_number: int) -> void:
	var cutscene_id: String = "trigger_%d" % trigger_number
	if _seen_cutscene_ids.has(cutscene_id):
		return
	if ui == null or not ui.has_method("show_cutscene"):
		return
	var cutscene: Dictionary = CutsceneLibraryScript.get_cutscene_definition(cutscene_id)
	if cutscene.is_empty():
		return
	var boss_name: String = _get_active_cutscene_boss_name()
	if boss_name != "":
		var player_dialogue: String = String(cutscene.get("player_dialogue", ""))
		var other_dialogue: String = String(cutscene.get("other_dialogue", ""))
		cutscene["player_dialogue"] = player_dialogue.replace("[Boss Name]", boss_name).replace("[Boss name]", boss_name)
		cutscene["other_dialogue"] = other_dialogue.replace("[Boss Name]", boss_name).replace("[Boss name]", boss_name)
	cutscene["level"] = maxi(1, int(get_campaign_current_level_progress()))
	_seen_cutscene_ids[cutscene_id] = true
	ui.call("show_cutscene", cutscene)


func _get_active_cutscene_boss_name() -> String:
	if province_system == null or boss_system == null:
		return ""
	if not province_system.has_method("find_persistence_index_by_id"):
		return ""
	if not boss_system.has_method("get_boss_id_for_faction_id"):
		return ""
	if not boss_system.has_method("get_boss_faction_name"):
		return ""
	if _active_engagement_province_id < 0:
		return ""
	var province_idx: int = province_system.find_persistence_index_by_id(_active_engagement_province_id)
	if province_idx < 0 or province_idx >= _province_persistence.size():
		return ""
	var province_state_any: Variant = _province_persistence[province_idx]
	if not (province_state_any is Dictionary):
		return ""
	var province_state: Dictionary = province_state_any as Dictionary
	if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_ENEMY:
		return ""
	var faction_id: int = int(province_state.get("faction_id", 0))
	if faction_id <= 0:
		return ""
	if boss_system.has_method("is_friendly_boss_faction_id") and bool(boss_system.is_friendly_boss_faction_id(faction_id)):
		return ""
	var boss_id: int = int(boss_system.get_boss_id_for_home_province_id(_active_engagement_province_id))
	if boss_id >= 0 and boss_system.has_method("get_boss_display_name"):
		return String(boss_system.get_boss_display_name(boss_id)).strip_edges()
	# Satellite provinces belong to the common faction, not any one boss.
	return String(province_system.get_faction_display_name(faction_id)).strip_edges()

func _maybe_show_pre_level_story_cutscene() -> void:
	var level_num: int = maxi(1, int(get_campaign_current_level_progress()))
	if level_num >= 1 and level_num <= 10:
		_try_show_story_cutscene_once(level_num + 1)


func _try_show_pre_engagement_story_cutscene(province_type: String, landed_on_hostile_boss_home: bool, landed_on_friendly_boss_province: bool, friendly_boss_invasion_pending: bool, has_active_friendly_boss: bool) -> void:
	if is_opening_gameplay_tutorial_active():
		# The standalone scenario owns its teaching prompts; campaign cutscenes
		# must not interrupt the guided first engagement.
		return

	if friendly_boss_invasion_pending and has_active_friendly_boss and (landed_on_friendly_boss_province or landed_on_hostile_boss_home):
		_try_show_story_cutscene_once(31)
		return

	if province_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
		_try_show_story_cutscene_once(17)

func _apply_initial_friendly_province_troop_override_for_turn_start() -> void:
	if turn_number != 1:
		return
	if _province_persistence.is_empty():
		return
	var desired_troops: int = LevelConfig.get_runtime_initial_province_friendly_troops()
	var changed: bool = false
	for province_state_any in _province_persistence:
		if not (province_state_any is Dictionary):
			continue
		var province_state: Dictionary = province_state_any as Dictionary
		if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
			continue
		if int(province_state.get("remaining_troops", -1)) != desired_troops:
			var troops_before: int = int(province_state.get("remaining_troops", 0))
			province_state["remaining_troops"] = desired_troops
			ProvinceHistoryScript.record_troop_change(province_state, turn_number, troops_before, desired_troops, "Initial scenario troop assignment")
			changed = true
	if changed and province_system != null and province_system.has_method("apply_persistence_to_province_visuals"):
		province_system.apply_persistence_to_province_visuals()


func _on_campaign_level_mode_selected(level_mode: String) -> void:
	set_campaign_selected_level_mode(level_mode)
	_show_pre_level_debug_config_prompt(_pending_campaign_level_choice_summary_text)


func _enter_game_over_state() -> void:
	if _campaign_transition_in_progress:
		return
	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false
	_campaign_transition_in_progress = true

	_clear_engagement_summary_wait_state()
	_prepare_for_campaign_transition()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1
	state = GameState.GAME_OVER

	if ui_bridge != null:
		ui_bridge.ui_refresh_header()
		ui_bridge.ui_set_status("You Lose")
		ui_bridge.sync_ui_button_states()

	_campaign_transition_in_progress = false


func _enter_campaign_complete_state(summary_text: String = "") -> void:
	if _campaign_transition_in_progress:
		return
	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false
	_campaign_transition_in_progress = true

	_pending_campaign_completion_status_text = summary_text

	_clear_engagement_summary_wait_state()
	_prepare_for_campaign_transition()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1
	state = GameState.GAME_OVER

	if ui_bridge != null:
		ui_bridge.ui_refresh_header()
		ui_bridge.ui_set_status("You Win")
		ui_bridge.sync_ui_button_states()

	_pending_campaign_completion_status_text = ""
	_campaign_transition_in_progress = false


func _advance_to_next_campaign_level(completion_status_text: String = "") -> void:
	if _campaign_transition_in_progress:
		return
	_skip_to_end_running = false
	_skip_to_end_cancel_requested = false
	_skip_to_end_suppress_terminal_resolution = false
	_campaign_transition_in_progress = true

	_pending_campaign_completion_status_text = completion_status_text

	_clear_engagement_summary_wait_state()
	_prepare_for_campaign_transition()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	state = GameState.GRAND_MAP
	turn_number = 1
	_troop_arrival_locks.clear()
	_campaign_level_boss_spawn_committed = false
	_grand_map_generation_level += 1
	_locked_province_id_after_win = -1
	_active_engagement_province_id = -1
	_clear_boss_home_assault_runtime_state()
	_province_persistence.clear()
	if province_system != null:
		province_system.invalidate_persistence_index_cache()

	_apply_menu_run_config()
	_new_run_seed()

	if boss_system != null and boss_system.has_method("reset_all_boss_progress"):
		boss_system.reset_all_boss_progress()

	_campaign_transition_in_progress = false
	_show_campaign_level_mode_prompt(String(_pending_campaign_completion_status_text).strip_edges(), false)
	_pending_campaign_completion_status_text = ""


func _advance_to_next_random_level(completion_status_text: String = "") -> void:
	_advance_to_next_campaign_level(completion_status_text)


func _refresh_live_boss_map_presentation() -> void:
	if level_flow == null:
		return
	if level_flow.has_method("refresh_live_boss_map_presentation"):
		level_flow.refresh_live_boss_map_presentation()


func _try_finalize_live_boss_grand_map_settlement(end_world_pos: Vector2, has_live_ball: bool) -> bool:
	if level_flow == null:
		return false
	if not level_flow.has_method("try_finalize_live_boss_grand_map_settlement"):
		return false
	return bool(level_flow.try_finalize_live_boss_grand_map_settlement(end_world_pos, has_live_ball))


func _queue_free_ball_after_render_frame(target_ball: Node2D) -> void:
	await RenderingServer.frame_post_draw
	if target_ball != null and is_instance_valid(target_ball):
		target_ball.queue_free()
	if ball == target_ball:
		ball = null


func _handle_campaign_map_completion() -> bool:
	if _freeplay_loading:
		return false
	if _skip_to_end_suppress_terminal_resolution:
		return false
	var total_provinces: int = _count_total_provinces()
	if total_provinces <= 0:
		return false

	var player_controlled: int = _count_player_controlled_provinces()
	if player_controlled <= 0:
		_enter_game_over_state()
		return true

	if _has_met_campaign_conquest_victory_condition():
		if _handle_full_conquest_before_boss_arrival():
			return true
		_complete_current_campaign_level_from_conquest()
		return true

	return false


func _handle_full_conquest_before_boss_arrival() -> bool:
	if turn_number >= get_campaign_expected_boss_show_up_turn():
		return false
	if _campaign_transition_in_progress or _awaiting_campaign_level_mode_choice or _awaiting_pre_level_debug_config_choice:
		return false
	if _campaign_level_boss_spawn_committed:
		return false
	if boss_system == null or level_flow == null:
		return false
	if _has_any_live_boss_presence_on_map_or_runtime():
		_campaign_level_boss_spawn_committed = true
		return false
	var boss_status_text: String = _spawn_bosses_for_current_campaign_level().strip_edges()
	if boss_status_text == "":
		return false
	state = GameState.GRAND_MAP
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	var conquest_label: String = "All provinces captured" if _count_player_controlled_provinces() >= _count_total_provinces() else "Domination threshold reached"
	var status_text: String = "%s before boss arrival. %s" % [conquest_label, boss_status_text]
	if ui_bridge != null:
		ui_bridge.ui_set_status(status_text)
		ui_bridge.sync_ui_button_states()
	return true


# Zero-defender player captures use the same outcome as a full physical clear.
# Never skip a boss home or consume a turn for an invalid province hit.
func _capture_undefended_player_province(province_id: int) -> bool:
	if province_system == null or province_id < 0:
		return false
	var idx: int = province_system.find_persistence_index_by_id(province_id)
	if idx < 0:
		return false
	var captured: Dictionary = _province_persistence[idx]
	var previous_type: String = String(captured.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if previous_type != LevelConfig.PROVINCE_TYPE_NEUTRAL and previous_type != LevelConfig.PROVINCE_TYPE_ENEMY:
		return false
	if bool(captured.get("is_boss_home", false)) or maxi(0, int(captured.get("remaining_troops", 0))) > 0:
		return false
	var before: Dictionary = ProvinceHistoryScript.snapshot(captured)
	var conquered_counts: Dictionary = province_system.get_conquered_province_counts(LevelConfig.PROVINCE_TYPE_FRIENDLY, captured)
	if province_system.has_method("reset_construction_on_owner_change"):
		province_system.reset_construction_on_owner_change(captured, previous_type, LevelConfig.PROVINCE_TYPE_FRIENDLY)
	captured["type"] = LevelConfig.PROVINCE_TYPE_FRIENDLY
	captured["faction_id"] = 0
	captured["boss_defeated_home_pending_capture"] = false
	province_system.ensure_minimum_conquest_farm(captured)
	# Undefended personal conquest annexes the settlement intact.
	province_system.recalculate_province_derived_economy(captured)
	province_system.sync_legacy_building_count_from_typed(captured)
	captured["remaining_troops"] = int(conquered_counts.get("remaining_troops", 0))
	captured["invading_troops"] = 0
	captured["invading_source_ids"] = []
	captured["construction_progress"] = 0
	_update_player_capture_source_for_engagement_result(province_id, previous_type, LevelConfig.PROVINCE_TYPE_FRIENDLY)
	_record_province_history_event(captured, "battle", "Player conquest", "No defenders; all existing buildings retained and province captured.")
	_record_province_history_change(captured, before, "Player conquest", "Undefended province annexed with its existing buildings intact.")
	gold_balance += 3 if _is_milestone(level_index) else 1
	_refresh_gold_and_upgrades_ui()
	_current_phase = LevelConfig.PHASE_GRAND_MAP
	var status_text: String = _prepend_status_text(_pending_boss_damage_status_text, "Undefended province conquered; existing buildings preserved.")
	_pending_boss_damage_status_text = ""
	if enemy_turn_system != null:
		enemy_turn_system.advance_grand_map_turn_after_rest(status_text, province_id)
	else:
		level_index += 1
		turn_number += 1
		_locked_province_id_after_win = province_id
		if province_system.has_method("tick_all_province_economies"):
			province_system.tick_all_province_economies(province_id)
		if level_flow != null:
			level_flow.generate_grand_map()
		if ui_bridge != null:
			ui_bridge.ui_set_status(status_text)
			ui_bridge.sync_ui_button_states()
	_active_engagement_province_id = -1
	state = GameState.GRAND_MAP
	return true


# =============================================================================
# UNIFIED BALL FLIGHT FINALIZATION — GRAND MAP FIXED
# =============================================================================
func _retry_opening_tutorial_grand_map_shot(explanation: String) -> void:
	if ball != null and is_instance_valid(ball):
		call_deferred("_queue_free_ball_after_render_frame", ball)
	if province_system != null:
		province_system.clear_cached_ball_end_world_pos()
	_restore_player_camera_view_after_follow()
	_active_engagement_province_id = -1
	state = GameState.GRAND_MAP
	if ui_bridge != null:
		ui_bridge.ui_set_status(explanation)
		ui_bridge.sync_ui_button_states()
	if ui != null and ui.has_method("show_opening_gameplay_tutorial_instruction"):
		ui.call("show_opening_gameplay_tutorial_instruction", "Try that shot again", explanation)


func _finalize_ball_flight() -> void:
	var has_live_ball: bool = ball != null and is_instance_valid(ball)
	var has_end_world_pos: bool = _has_last_ball_end_world_pos or has_live_ball
	var end_world_pos: Vector2 = Vector2.ZERO

	if has_end_world_pos:
		if province_system != null:
			end_world_pos = province_system.resolve_ball_end_world_pos()
		else:
			end_world_pos = ball.global_position if has_live_ball else Vector2.ZERO

	if _current_phase == "grand_map":
		if _try_finalize_live_boss_grand_map_settlement(end_world_pos, has_live_ball):
			return
		if not has_end_world_pos:
			_restore_player_camera_view_after_follow()
			state = GameState.GRAND_MAP
			if ui_bridge != null:
				ui_bridge.sync_ui_button_states()
			return

		var data: Dictionary = {}
		if province_system != null:
			data = province_system.get_province_data(end_world_pos)
			province_system.clear_cached_ball_end_world_pos()

		_active_engagement_province_id = int(data.get("id", -1))
		if _active_engagement_province_id < 0 or province_system.find_persistence_index_by_id(_active_engagement_province_id) < 0:
			if is_opening_gameplay_tutorial_active() and level_flow != null and String(level_flow.call("get_opening_gameplay_tutorial_stage")) == "aim":
				_retry_opening_tutorial_grand_map_shot("Your ball missed the provinces. Try again and aim for the highlighted First Target.")
				return
			# A polygon lookup miss is not a zero-defender neutral province.
			if has_live_ball:
				call_deferred("_queue_free_ball_after_render_frame", ball)
			_restore_player_camera_view_after_follow()
			_active_engagement_province_id = -1
			state = GameState.GRAND_MAP
			if ui_bridge != null:
				ui_bridge.ui_set_status("No province hit. Aim at a province to continue.")
				ui_bridge.sync_ui_button_states()
			return
		if is_opening_gameplay_tutorial_active() and level_flow != null:
			var tutorial_grand_stage: String = String(level_flow.call("get_opening_gameplay_tutorial_stage"))
			if tutorial_grand_stage == "aim" and _active_engagement_province_id != 1:
				_retry_opening_tutorial_grand_map_shot("That was not the highlighted First Target. Try the same shot again, aiming for the yellow-outlined province.")
				return
			if tutorial_grand_stage == "order":
				_retry_opening_tutorial_grand_map_shot("First, right-click First Target and use the Troops panel to capture Rebel Outpost. You can resume shooting afterward.")
				return
		_friendly_boss_assist_phase_active = false
		_friendly_boss_assist_province_id = -1
		var province_type: String = String(data.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
		var invading_troops: int = int(data.get("invading_troops", 0))
		var friendly_boss_invasion_pending: bool = bool(data.get("friendly_boss_invasion_pending", false))
		var landed_on_boss_home: bool = false
		var landed_on_friendly_boss_province: bool = false
		var boss_damage_status_text: String = ""
		var existing_boss_damage_status_text: String = String(_pending_boss_damage_status_text).strip_edges()

		if boss_system != null and boss_system.has_method("is_boss_home_province_id"):
			landed_on_boss_home = bool(boss_system.is_boss_home_province_id(_active_engagement_province_id))
		if province_type == LevelConfig.PROVINCE_TYPE_ENEMY and boss_system != null and boss_system.has_method("is_friendly_boss_faction_id"):
			landed_on_friendly_boss_province = bool(boss_system.is_friendly_boss_faction_id(int(data.get("faction_id", 0))))
		if boss_system != null and boss_system.has_method("is_friendly_boss_home_province_id"):
			# An active friendly boss's original home is not an enemy boss
			# home, even when an enemy army is invading it.
			landed_on_friendly_boss_province = landed_on_friendly_boss_province or bool(boss_system.is_friendly_boss_home_province_id(_active_engagement_province_id))
		var landed_on_hostile_boss_home: bool = landed_on_boss_home and not landed_on_friendly_boss_province

		var grand_map_hit_lines: Array[String] = _resolve_and_format_pending_boss_part_hits("Grand map shot")
		# If a grand-map part hit killed the boss before this landing, the
		# ordinary garrison now owns the encounter; do not spawn a ghost boss.
		if landed_on_hostile_boss_home and boss_system != null and int(boss_system.get_boss_id_for_home_province_id(_active_engagement_province_id)) < 0:
			landed_on_hostile_boss_home = false
		# Grand-map damage may have invalidated an invasion after the landing
		# context was read. Use authoritative persistence before choosing battle.
		var landing_idx: int = province_system.find_persistence_index_by_id(_active_engagement_province_id)
		if landing_idx >= 0:
			friendly_boss_invasion_pending = bool(_province_persistence[landing_idx].get("friendly_boss_invasion_pending", false))
		if not grand_map_hit_lines.is_empty():
			boss_damage_status_text = "\n".join(grand_map_hit_lines)
			_pending_boss_grand_map_shot_status_lines.append_array(grand_map_hit_lines)
		if boss_damage_status_text.strip_edges() != "":
			_pending_boss_damage_status_text = _prepend_status_text(boss_damage_status_text, existing_boss_damage_status_text)
		else:
			_pending_boss_damage_status_text = existing_boss_damage_status_text

		if has_live_ball:
			var ball_to_cleanup: Node2D = ball
			call_deferred("_queue_free_ball_after_render_frame", ball_to_cleanup)
		_reset_live_poison_tracking()

		_restore_player_camera_view_after_follow()

		var has_active_friendly_boss: bool = false
		if boss_system != null and boss_system.has_method("get_active_boss_states"):
			var active_boss_states_any: Variant = boss_system.get_active_boss_states()
			if active_boss_states_any is Array:
				for boss_state_any in active_boss_states_any:
					if boss_state_any is Dictionary and bool((boss_state_any as Dictionary).get("is_friendly_boss", false)):
						has_active_friendly_boss = true
						break

			if landed_on_hostile_boss_home:
				_queue_boss_home_assault(_active_engagement_province_id)
				_current_phase = "offensive"
			elif friendly_boss_invasion_pending and has_active_friendly_boss:
				_friendly_boss_assist_phase_active = true
				_friendly_boss_assist_province_id = _active_engagement_province_id
				_current_phase = "offensive"
			elif province_type == LevelConfig.PROVINCE_TYPE_ENEMY and not landed_on_friendly_boss_province:
				_clear_boss_home_assault_runtime_state(false)
				var enemy_troops_on_landing: int = int(data.get("remaining_troops", data.get("troops", 0)))
				if enemy_troops_on_landing <= 0 and _capture_undefended_player_province(_active_engagement_province_id):
					return
				# Transition first: spawn_engagement chooses its layout based on
				# the guided stage. Transitioning afterward accidentally used
				# a regular enemy battlefield on the first attempt.
				if is_opening_gameplay_tutorial_active() and level_flow != null and String(level_flow.call("get_opening_gameplay_tutorial_stage")) == "aim":
					level_flow.call("on_opening_tutorial_target_entered")
				_start_enemy_province_landing_engagement(_active_engagement_province_id)
				return
			elif province_type == LevelConfig.PROVINCE_TYPE_FRIENDLY or landed_on_friendly_boss_province:
				_clear_boss_home_assault_runtime_state(false)
				if invading_troops > 0:
					_current_phase = "defensive"
				else:
					_current_phase = "grand_map"
					var fortify_status_text: String = "Province reinforced with +10 construction points."
					fortify_status_text = _prepend_status_text(_pending_boss_damage_status_text, fortify_status_text)
					_pending_boss_damage_status_text = ""
					if enemy_turn_system != null:
						enemy_turn_system.advance_grand_map_turn_after_rest(fortify_status_text, _active_engagement_province_id)
					else:
						level_index += 1
						turn_number += 1
						_locked_province_id_after_win = _active_engagement_province_id
						if province_system != null and province_system.has_method("tick_all_province_economies"):
							province_system.call("tick_all_province_economies", _active_engagement_province_id)
						if level_flow != null:
							level_flow.generate_grand_map()
						if ui_bridge != null:
							ui_bridge.ui_set_status(fortify_status_text)
							ui_bridge.sync_ui_button_states()
					_active_engagement_province_id = -1
					state = GameState.GRAND_MAP
					return
			elif province_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
				_clear_boss_home_assault_runtime_state(false)
				var neutral_troops_on_landing: int = int(data.get("remaining_troops", data.get("troops", 0)))
				if neutral_troops_on_landing <= 0 and _capture_undefended_player_province(_active_engagement_province_id):
					return
				_current_phase = "neutral"

		if level_flow != null:
			_engagement_pending_boss_hits_baseline = _count_pending_boss_part_hits()
			_engagement_boss_part_hits = 0
			_engagement_boss_killed_by_part_hit = false
			level_flow.spawn_engagement(_active_engagement_province_id)
		_try_show_pre_engagement_story_cutscene(
			province_type,
			landed_on_hostile_boss_home,
			landed_on_friendly_boss_province,
			friendly_boss_invasion_pending,
			has_active_friendly_boss
		)

		state = GameState.ENGAGEMENT
		return

	if has_live_ball and not _has_last_ball_end_world_pos and province_system != null:
		province_system.cache_ball_end_world_pos(ball.global_position)

	var poison_resolution: Dictionary = {
		"contacted_total": 0,
		"eligible_standing_contacted": 0,
		"poison_limit": maxi(0, poison_count),
		"poisoned_count": 0
	}
	var poison_kills_this_shot: int = 0
	var preserve_ball_visual_for_summary: bool = false
	if has_live_ball:
		if ball.has_method("is_sunk_in_water"):
			preserve_ball_visual_for_summary = bool(ball.call("is_sunk_in_water"))
		poison_resolution = _apply_poison_resolution_before_engagement_result()
		poison_kills_this_shot = int(poison_resolution.get("poisoned_count", 0))
		preserve_ball_visual_for_summary = true
		ball.linear_velocity = Vector2.ZERO
		ball.angular_velocity = 0.0
		ball.sleeping = true
		ball.freeze = true
		ball.collision_layer = 0
		ball.collision_mask = 0
		ball.visible = true
		ball.z_as_relative = false
		ball.z_index = max(ball.z_index, LevelConfig.VISUAL_LAYER_SPECIAL_GAMEPLAY_ACTORS)
		if ball.has_method("clear_summary_opacity"):
			ball.call("clear_summary_opacity")
	_reset_live_poison_tracking()

	_restore_player_camera_view_after_follow()

	if engagement_resolver != null:
		var province_id := _active_engagement_province_id
		if province_id == -1:
			push_warning("_finalize_ball_flight called for engagement without an active province id.")
			if province_system != null:
				province_system.clear_cached_ball_end_world_pos()
			_current_phase = "grand_map"
			state = GameState.GRAND_MAP
			if level_flow != null:
				level_flow.generate_grand_map()
			if ui_bridge != null:
				ui_bridge.ui_set_status("Engagement ended, but province context was lost.")
				ui_bridge.sync_ui_button_states()
			return

		var has_active_friendly_boss: bool = false
		if boss_system != null and boss_system.has_method("get_active_boss_states"):
			var engagement_active_boss_states_any: Variant = boss_system.get_active_boss_states()
			if engagement_active_boss_states_any is Array:
				for boss_state_any in engagement_active_boss_states_any:
					if boss_state_any is Dictionary and bool((boss_state_any as Dictionary).get("is_friendly_boss", false)):
						has_active_friendly_boss = true
						break

		var player_downed_troops: int = _initial_pin_count - (level_flow.count_standing_pins() if level_flow != null else 0)
		if is_opening_gameplay_tutorial_active() and level_flow != null and String(level_flow.call("get_opening_gameplay_tutorial_stage")) == "battle" and province_id == 1 and player_downed_troops < _initial_pin_count:
			# Do not resolve or persist a partial attempt. Regenerate the same
			# seeded encounter with all pins restored and no enemy turn consumed.
			if ball != null and is_instance_valid(ball):
				ball.queue_free()
				ball = null
			level_flow.spawn_engagement(province_id)
			state = GameState.ENGAGEMENT
			if ui_bridge != null:
				ui_bridge.ui_set_status("Tutorial: knock down 100% of the enemy pins. All pins have been reset.")
				ui_bridge.sync_ui_button_states()
			if ui != null and ui.has_method("show_opening_gameplay_tutorial_instruction"):
				ui.call("show_opening_gameplay_tutorial_instruction", "Try the battle again", "You must knock down every enemy pin (100%) to conquer the province. All pins and enemy troops have been restored to the exact same starting layout. Aim again.")
			return
		var player_destroyed_buildings: int = _get_player_destroyed_buildings_for_resolution(player_downed_troops)
		var actual_downed_troops: int = _get_scaled_engagement_troop_losses(player_downed_troops)
		var landed_on_any_boss_home_for_threshold: bool = false
		var landed_on_friendly_boss_province_for_threshold: bool = false
		if boss_system != null and boss_system.has_method("is_boss_home_province_id"):
			landed_on_any_boss_home_for_threshold = bool(boss_system.is_boss_home_province_id(province_id))
		if boss_system != null and boss_system.has_method("is_friendly_boss_home_province_id"):
			landed_on_friendly_boss_province_for_threshold = bool(boss_system.is_friendly_boss_home_province_id(province_id))
		if province_system != null and boss_system != null and boss_system.has_method("is_friendly_boss_faction_id"):
			var threshold_province_idx: int = province_system.find_persistence_index_by_id(province_id)
			if threshold_province_idx != -1:
				var threshold_province_state: Dictionary = _province_persistence[threshold_province_idx]
				if String(threshold_province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) == LevelConfig.PROVINCE_TYPE_ENEMY:
					landed_on_friendly_boss_province_for_threshold = landed_on_friendly_boss_province_for_threshold or bool(boss_system.is_friendly_boss_faction_id(int(threshold_province_state.get("faction_id", 0))))
		var boss_part_hit_troop_credit: int = 0
		if landed_on_any_boss_home_for_threshold and not landed_on_friendly_boss_province_for_threshold:
			# Count only boss-part hitpoint removals that happened during this engagement.
			# Any hits already pending before engagement spawn came from grand-map play
			# and must not contribute to the 50% engagement win threshold.
			var pending_hits_now: int = _count_pending_boss_part_hits()
			var engagement_only_hits: int = maxi(0, pending_hits_now - _engagement_pending_boss_hits_baseline)
			# Pending tokens can be resolved immediately by MainLevelFlow during engagements.
			# Include that explicit counter so thresholding still credits engagement-time body hits.
			engagement_only_hits += maxi(0, _engagement_boss_part_hits)
			# Each body-part hit removes 5 hit points and is credited toward thresholding.
			boss_part_hit_troop_credit = engagement_only_hits * 5
		var input_dict := {
			"player_participating": true,
			"troops_A": 0,
			"troops_B": _engagement_actual_troops,
			"buildings_A": 0,
			"buildings_B": _engagement_initial_buildings,
			"player_downed_troops": actual_downed_troops,
			"player_destroyed_buildings": player_destroyed_buildings,
			"player_destroyed_building_entries": _destroyed_building_entries_this_level.duplicate(true),
			"boss_part_hit_troop_credit": boss_part_hit_troop_credit,
			"province_id": province_id,
			"friendly_boss_assist_mode": _friendly_boss_assist_phase_active and province_id == _friendly_boss_assist_province_id and has_active_friendly_boss
		}

		var preexisting_invaded_province_ids: Array[int] = []
		if enemy_turn_system != null:
			preexisting_invaded_province_ids = enemy_turn_system.get_invaded_friendly_province_ids()

		# Resolver awards qualifying gold directly to the persistent treasury.
		var outcome: Dictionary = engagement_resolver.resolve_engagement(input_dict)

		var runtime_boss_home_assault: bool = _boss_home_assault_active and province_id == _boss_home_assault_province_id
		var landed_on_any_boss_home: bool = false
		var landed_on_friendly_boss_province: bool = false
		if boss_system != null and boss_system.has_method("is_boss_home_province_id"):
			landed_on_any_boss_home = bool(boss_system.is_boss_home_province_id(province_id))
		if boss_system != null and boss_system.has_method("is_friendly_boss_home_province_id"):
			landed_on_friendly_boss_province = bool(boss_system.is_friendly_boss_home_province_id(province_id))
		if province_system != null and boss_system != null and boss_system.has_method("is_friendly_boss_faction_id"):
			var province_idx_for_boss_check: int = province_system.find_persistence_index_by_id(province_id)
			if province_idx_for_boss_check != -1:
				var boss_check_state: Dictionary = _province_persistence[province_idx_for_boss_check]
				if String(boss_check_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) == LevelConfig.PROVINCE_TYPE_ENEMY:
					landed_on_friendly_boss_province = landed_on_friendly_boss_province or bool(boss_system.is_friendly_boss_faction_id(int(boss_check_state.get("faction_id", 0))))

		# Keep boss-home troop-to-hitpoint damage reliable even if runtime assault flags are reset while navigating between provinces.
		var is_boss_home_assault: bool = runtime_boss_home_assault or (landed_on_any_boss_home and not landed_on_friendly_boss_province)
		var boss_home_assault_status_text: String = ""
		var boss_home_assault_killed: bool = false
		var player_boss_capture: bool = false
		var boss_capture_visitor_id: int = -1
		if is_boss_home_assault:
			var engagement_hit_lines: Array[String] = _resolve_and_format_pending_boss_part_hits("Engagement shot")
			if _last_boss_part_resolution_killed or _engagement_boss_killed_by_part_hit:
				boss_home_assault_killed = true
			if not engagement_hit_lines.is_empty():
				var existing_engagement_text: String = String(_pending_boss_damage_status_text).strip_edges()
				_pending_boss_damage_status_text = _prepend_status_text("\n".join(engagement_hit_lines), existing_engagement_text)
			var troops_destroyed: int = maxi(0, int(input_dict.get("player_downed_troops", 0)))
			var assault_rng: RandomNumberGenerator = RandomNumberGenerator.new()
			assault_rng.seed = maxi(1, int(map_seed)) * 977 + maxi(0, int(turn_number)) * 131 + maxi(0, province_id) * 17 + troops_destroyed
			var loss_result: Dictionary = {}
			if boss_system != null and boss_system.has_method("apply_home_province_troop_losses_for_home_province_id"):
				loss_result = boss_system.apply_home_province_troop_losses_for_home_province_id(troops_destroyed, assault_rng, province_id)
			var removed_hit_points: int = maxi(0, int(loss_result.get("troop_chunks_applied", 0)))
			if province_system != null:
				var boss_history_idx: int = province_system.find_persistence_index_by_id(province_id)
				if boss_history_idx >= 0:
					var boss_history_state: Dictionary = _province_persistence[boss_history_idx]
					var boss_history_name: String = province_system.get_province_display_name(province_id, boss_history_state)
					var boss_player_detail: String = "Player knocked down %d enemy boss troop targets and removed %d body-part HP at %s. Enemy boss troops after player's shot: %d." % [
						troops_destroyed, removed_hit_points, boss_history_name, maxi(0, int(loss_result.get("remaining_troops", 0)))
					]
					_record_province_history_event(boss_history_state, "boss", "Player attacked enemy boss", boss_player_detail)
					if bool(loss_result.get("boss_killed", false)) or _engagement_boss_killed_by_part_hit:
						_record_province_history_event(boss_history_state, "boss", "Enemy boss killed by player", "Player attacks eliminated the defending boss at %s." % boss_history_name)
			# Credit the killing blow before any friendly-boss clash. The
			# friendly boss cannot defeat an opponent the player already killed.
			player_boss_capture = boss_home_assault_killed or bool(loss_result.get("boss_killed", false))
			# If the defender survives, resolve the same duel as an unattended invasion.
			var clash_result: Dictionary = {}
			var assault_province_idx: int = province_system.find_persistence_index_by_id(province_id) if province_system != null else -1
			if assault_province_idx >= 0 and enemy_turn_system != null:
				var pending_state: Dictionary = _province_persistence[assault_province_idx]
				if bool(pending_state.get("friendly_boss_invasion_pending", false)):
					if player_boss_capture:
						var candidate_id: int = int(pending_state.get("friendly_boss_invader_id", -1))
						if candidate_id >= 0 and boss_system.is_boss_active(candidate_id) and boss_system.is_friendly_boss(candidate_id) and boss_system.get_boss_current_province_id(candidate_id) == province_id:
							boss_capture_visitor_id = candidate_id
					else:
						clash_result = enemy_turn_system.resolve_friendly_boss_clash(province_id)
			var mutual_boss_losses: int = int(clash_result.get("mutual_losses", 0))
			if mutual_boss_losses > 0 and bool(clash_result.get("resolved", false)):
				await render_friendly_boss_vs_enemy_boss_preview(
					province_id, int(clash_result.get("invading_before", 0)), int(clash_result.get("defending_before", 0)),
					mutual_boss_losses, clash_result.get("enemy_hit_results", []),
					clash_result.get("friendly_hit_results", []),
					int(clash_result.get("invading_boss_id", -1)), int(clash_result.get("defending_boss_id", -1)))
			var defending_boss_troops_after: int = maxi(0, int(boss_system.get_boss_home_troop_count_for_home_province_id(province_id))) if boss_system != null else 0
			if bool(clash_result.get("resolved", false)):
				defending_boss_troops_after = int(clash_result.get("defending_after", 0))
			outcome["final_troops_B"] = defending_boss_troops_after
			outcome["concise_primary_pool_finish_troops"] = defending_boss_troops_after
			if bool(clash_result.get("resolved", false)):
				boss_home_assault_status_text = "Player destroyed %d enemy boss troops and removed %d HP. The surviving bosses then exchanged %d losses; friendly boss: %d, enemy boss: %d%s." % [
					troops_destroyed, removed_hit_points, mutual_boss_losses,
					int(clash_result.get("invading_after", 0)), defending_boss_troops_after,
					" (both bosses died)" if bool(clash_result.get("friendly_boss_died", false)) and bool(clash_result.get("enemy_boss_died", false)) else ""
				]
			else:
				boss_home_assault_status_text = "Player destroyed %d enemy boss troops and removed %d HP. Enemy boss troops remaining: %d." % [
					troops_destroyed, removed_hit_points, defending_boss_troops_after
				]
			if bool(clash_result.get("enemy_boss_died", false)):
				boss_home_assault_killed = true
			if bool(loss_result.get("boss_killed", false)):
				boss_home_assault_killed = true
			var home_state_now: Dictionary = _province_persistence[assault_province_idx] if assault_province_idx >= 0 else {}
			var friendly_boss_conquered: bool = bool(clash_result.get("conquered", false))
			outcome["conquered"] = player_boss_capture or friendly_boss_conquered
			outcome["province_type_after"] = LevelConfig.PROVINCE_TYPE_FRIENDLY if player_boss_capture else String(home_state_now.get("type", LevelConfig.PROVINCE_TYPE_ENEMY))
			outcome["faction_after"] = 0 if player_boss_capture else int(home_state_now.get("faction_id", 0))
			var settled_troops: int = int(home_state_now.get("remaining_troops", 0))
			if player_boss_capture:
				settled_troops = LevelConfig.get_runtime_conquered_province_friendly_troops_for_level(get_campaign_current_level_progress(), is_opening_gameplay_tutorial_active())
				if boss_capture_visitor_id >= 0:
					settled_troops += boss_system.get_boss_home_troop_count(boss_capture_visitor_id)
			outcome["final_troops_B"] = settled_troops
			outcome["final_resident_troops"] = settled_troops
			outcome["final_buildings_B"] = int(home_state_now.get("remaining_buildings", 0))
			outcome["engagement_summary_ending_buildings"] = int(outcome["final_buildings_B"])
			outcome["construction_progress_after"] = 0 if player_boss_capture else int(home_state_now.get("construction_progress", 0))
			if boss_home_assault_killed:
				outcome["won"] = true
				outcome["enemy_turns"] = 1
				outcome["lock_province_id"] = province_id if player_boss_capture else province_system.find_nearest_friendly_province_id(province_id)
			if player_boss_capture or friendly_boss_conquered:
				boss_home_assault_status_text += " Province conquered; ordinary enemy garrison eliminated and all buildings preserved."
			elif boss_home_assault_killed:
				boss_home_assault_status_text += " Both bosses died; ordinary defenses and ownership remain."
			# Buildings are absent from the boss battlefield but intact in the
			# province. Use the actual province count in the result display.
			input_dict["buildings_B"] = int(outcome["final_buildings_B"])
			if level_flow != null and level_flow.has_method("sync_active_boss_home_province_stats"):
				level_flow.call("sync_active_boss_home_province_stats")
			_refresh_live_boss_map_presentation()

		var summary_with_breakdown: String = String(outcome.get("summary_text", outcome.get("post_summary_status_text", "")))
		var detailed_summary_with_breakdown: String = String(outcome.get("detailed_summary_text", summary_with_breakdown))
		if is_boss_home_assault and not _pending_boss_grand_map_shot_status_lines.is_empty():
			var boss_lines := "\n".join(_pending_boss_grand_map_shot_status_lines)
			summary_with_breakdown = _append_status_text(summary_with_breakdown, boss_lines)
			detailed_summary_with_breakdown = _append_status_text(detailed_summary_with_breakdown, boss_lines)
			_pending_boss_grand_map_shot_status_lines.clear()
		if boss_home_assault_status_text.strip_edges() != "":
			summary_with_breakdown = _append_status_text(summary_with_breakdown, boss_home_assault_status_text)
			detailed_summary_with_breakdown = _append_status_text(detailed_summary_with_breakdown, boss_home_assault_status_text)
		if _pending_boss_damage_status_text.strip_edges() != "":
			summary_with_breakdown = _append_status_text(summary_with_breakdown, _pending_boss_damage_status_text)
			detailed_summary_with_breakdown = _append_status_text(detailed_summary_with_breakdown, _pending_boss_damage_status_text)
		_pending_boss_damage_status_text = ""
		if not is_boss_home_assault and bool(outcome.get("conquered", false)) and String(outcome.get("province_type_after", "")) == LevelConfig.PROVINCE_TYPE_FRIENDLY and _current_phase != LevelConfig.PHASE_DEFENSIVE:
			# Ordinary direct captures receive the standard fixed settlement.
			var direct_capture_troops: int = LevelConfig.get_runtime_conquered_province_friendly_troops_for_level(get_campaign_current_level_progress(), is_opening_gameplay_tutorial_active())
			outcome["final_troops_B"] = direct_capture_troops
			outcome["final_resident_troops"] = direct_capture_troops
			outcome["final_buildings_B"] = LevelConfig.get_conquered_province_buildings(LevelConfig.PROVINCE_TYPE_FRIENDLY)
		if boss_home_assault_killed:
			# Boss home-province kill is always a successful offensive result for UI headline consistency.
			summary_with_breakdown = _rewrite_concise_engagement_result_row(summary_with_breakdown, true)
			detailed_summary_with_breakdown = _rewrite_concise_engagement_result_row(detailed_summary_with_breakdown, true)
		summary_with_breakdown = _rewrite_concise_campaign_outcome_row(
			summary_with_breakdown,
			bool(outcome.get("conquered", false)),
			String(outcome.get("province_type_after", LevelConfig.PROVINCE_TYPE_NEUTRAL))
		)
		summary_with_breakdown = _rewrite_concise_troop_rows(
			summary_with_breakdown,
			int(outcome.get("engagement_starting_troops_B", 0)),
			int(outcome.get("concise_primary_pool_finish_troops", outcome.get("final_troops_B", 0))),
			int(outcome.get("concise_threshold_finish_troops", int(outcome.get("player_result_ending_troops", 0)) if _current_phase == LevelConfig.PHASE_DEFENSIVE else int(outcome.get("player_only_ending_troops_B", 0)))),
			bool(outcome.get("concise_threshold_includes_boss_credit", false))
		)
		var popup_summary_text: String = _build_engagement_popup_summary(outcome, input_dict, is_boss_home_assault, boss_home_assault_killed)
		outcome["summary_text"] = popup_summary_text
		outcome["post_summary_status_text"] = popup_summary_text

		if is_boss_home_assault and province_system != null and province_id != -1:
			# Boss-home combat has its own settlement. Never pass its zero
			# battlefield buildings through the normal destructive capture path.
			var boss_home_idx: int = province_system.find_persistence_index_by_id(province_id)
			if boss_home_idx >= 0 and player_boss_capture:
				var captured_home: Dictionary = _province_persistence[boss_home_idx]
				var before_capture: Dictionary = ProvinceHistoryScript.snapshot(captured_home)
				var new_garrison: int = LevelConfig.get_runtime_conquered_province_friendly_troops_for_level(get_campaign_current_level_progress(), is_opening_gameplay_tutorial_active())
				var visitor_troops: int = boss_system.get_boss_home_troop_count(boss_capture_visitor_id) if boss_capture_visitor_id >= 0 else 0
				province_system.capture_defeated_boss_home_intact(captured_home, 0, new_garrison, boss_capture_visitor_id, visitor_troops)
				var capture_detail: String = "Player killed the enemy boss; ordinary enemy garrison of %d eliminated. All %d buildings preserved." % [int(before_capture.get("remaining_troops", 0)), int(captured_home.get("remaining_buildings", 0))]
				_record_province_history_event(captured_home, "battle", "Player boss conquest", capture_detail)
				_record_province_history_change(captured_home, before_capture, "Player boss conquest", capture_detail)
		elif province_system != null and province_id != -1:
			var idx: int = province_system.find_persistence_index_by_id(province_id)
			if idx != -1:
				var province_state: Dictionary = _province_persistence[idx]
				var province_history_before: Dictionary = ProvinceHistoryScript.snapshot(province_state)
				var previous_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
				var previous_faction: int = int(province_state.get("faction_id", 0))
				var final_type: String = String(outcome.get("province_type_after", province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)))
				var final_faction: int = int(outcome.get("faction_after", previous_faction))
				# Friendly provinces store the attacking faction in faction_id while invaded.
				# A successful defense is NOT an ownership change and must retain construction.
				var owner_changed_for_construction: bool = previous_type != final_type or (previous_type == LevelConfig.PROVINCE_TYPE_ENEMY and previous_faction != final_faction)
				if owner_changed_for_construction and province_system.has_method("reset_construction_on_owner_change"):
					province_system.reset_construction_on_owner_change(province_state, previous_type, final_type)
				var building_cap: int = int(LevelConfig.PROVINCE_BUILDING_CAP)
				if province_system != null and province_system.has_method("get_province_building_capacity"):
					building_cap = int(province_system.get_province_building_capacity(province_state))
				var final_buildings: int = min(int(outcome.get("final_buildings_B", province_state.get("remaining_buildings", 0))), building_cap)
				var direct_player_capture: bool = bool(outcome.get("conquered", false)) and final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and _current_phase != LevelConfig.PHASE_DEFENSIVE
				if direct_player_capture:
					province_state["type"] = final_type
					province_state["faction_id"] = int(outcome.get("faction_after", 0))
					province_system.seed_basic_conquest_buildings(province_state)
					final_buildings = int(province_state.get("remaining_buildings", 3))
				elif province_system.has_method("set_typed_building_count_ceiling"):
					var damage_is_repairable: bool = _current_phase == "defensive" and final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and previous_type == LevelConfig.PROVINCE_TYPE_FRIENDLY
					# Remove exactly the buildings knocked over in the player's shot
					# before assigning additional invasion damage and repair tickets.
					if damage_is_repairable and province_system.has_method("apply_specific_combat_building_losses"):
						province_system.call("apply_specific_combat_building_losses", province_state, _destroyed_building_entries_this_level, true)
					final_buildings = int(province_system.call("set_typed_building_count_ceiling", province_state, final_buildings, damage_is_repairable))
				else:
					province_state["remaining_buildings"] = final_buildings
				province_state["construction_progress"] = int(outcome.get("construction_progress_after", province_state.get("construction_progress", 0)))
				var defensive_boss_accounting: Dictionary = {}

				if _current_phase == "defensive":
					# If the friendly boss is stationed here, ordinary garrison
					# troops absorb defensive losses before his linked army.
					if boss_system != null and boss_system.has_method("get_friendly_boss_id_at_province") and int(boss_system.get_friendly_boss_id_at_province(province_id)) >= 0:
						var defensive_troops_after: int = int(outcome.get("final_resident_troops", province_state.get("remaining_troops", 0)))
						var shared_result: Dictionary = boss_system.apply_friendly_boss_shared_troop_result(province_state, int(province_history_before.get("remaining_troops", 0)), 0 if final_type == LevelConfig.PROVINCE_TYPE_ENEMY else defensive_troops_after)
						defensive_boss_accounting = shared_result.duplicate(true)
						if final_type != LevelConfig.PROVINCE_TYPE_ENEMY:
							outcome["final_resident_troops"] = int(shared_result.get("remaining_troops", defensive_troops_after))
					province_state["type"] = final_type
					province_state["remaining_buildings"] = final_buildings
					province_state["remaining_troops"] = int(outcome.get("final_resident_troops", province_state.get("remaining_troops", 0)))

					if final_type == LevelConfig.PROVINCE_TYPE_ENEMY:
						if province_system.has_method("clear_typed_buildings") and final_buildings <= 0:
							province_system.call("clear_typed_buildings", province_state)
						province_state["remaining_troops"] = int(outcome.get("final_resident_troops", outcome.get("final_troops_B", province_state.get("remaining_troops", 0))))
						province_state["invading_troops"] = 0
						province_state["invading_faction_id"] = -1
						province_state["faction_id"] = int(outcome.get("faction_after", province_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT)))
						province_system.clear_province_capture_source_by_id(province_id)
					else:
						province_state["remaining_troops"] = int(outcome.get("final_resident_troops", province_state.get("remaining_troops", 0)))
						# A held allied province remains allied; clearing the
						# invaders must not transfer ownership to the player.
						province_state["invading_troops"] = 0
						province_state["invading_faction_id"] = -1
						province_state["faction_id"] = previous_faction
						province_system.clear_province_capture_source_by_id(province_id)
				else:
					province_state["remaining_troops"] = int(outcome.get("final_troops_B", province_state.get("remaining_troops", 0)))
					province_state["type"] = final_type
					province_state["faction_id"] = outcome.get("faction_after", province_state.get("faction_id", 0))
					if final_buildings <= 0 and province_system.has_method("clear_typed_buildings"):
						province_system.call("clear_typed_buildings", province_state)
					if outcome.get("conquered", false):
						province_state["invading_troops"] = 0
					_update_player_capture_source_for_engagement_result(province_id, previous_type, final_type)
				# Conquest preserves civilians; captured provinces still receive a farm.
				if owner_changed_for_construction and bool(outcome.get("conquered", false)):
					province_system.ensure_minimum_conquest_farm(province_state)
				# After a player-assisted boss-home victory, the player owns
				# the new province, while a surviving allied boss visits with
				# its own separate HP-linked army.
				if is_boss_home_assault and bool(outcome.get("conquered", false)) and boss_system != null and boss_system.has_method("get_friendly_boss_id_at_province"):
					var visiting_boss_id: int = int(boss_system.get_friendly_boss_id_at_province(province_id))
					if visiting_boss_id >= 0 and String(province_state.get("type", "")) == LevelConfig.PROVINCE_TYPE_FRIENDLY:
						var player_garrison: int = maxi(0, int(province_state.get("remaining_troops", 0)))
						province_state["friendly_boss_resident_id"] = visiting_boss_id
						province_state["friendly_boss_base_troops"] = player_garrison
						province_state["remaining_troops"] = player_garrison + maxi(0, int(boss_system.get_boss_home_troop_count(visiting_boss_id)))
				var engagement_context: String = ""
				var engagement_title: String = "Player engagement"
				if _current_phase == "defensive":
					var accounting: Dictionary = outcome.get("defensive_accounting", {})
					var defender_start: int = int(accounting.get("defenders_before", province_history_before.get("remaining_troops", 0)))
					var defender_finish: int = int(province_state.get("remaining_troops", 0))
					var original_invaders: int = int(accounting.get("invaders_before", _engagement_actual_troops))
					var player_hits: int = int(accounting.get("player_downed", player_downed_troops))
					var trap_kills: int = int(accounting.get("defensive_trap_losses", 0))
					var clash_kills: int = int(accounting.get("mutual_troop_losses", 0))
					var dispersed: int = int(accounting.get("invaders_dispersed", 0))
					var surviving_enemy: int = int(accounting.get("invaders_conquered", 0))
					var buildings_before: int = int(province_history_before.get("remaining_buildings", 0))
					var buildings_after: int = int(province_state.get("remaining_buildings", 0))
					engagement_title = "Defense won" if final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY else "Province lost in defense"
					engagement_context = "%d invaders attacked. Player knocked down %d physical targets (equivalent to %d attacking troops); defenses removed %d; garrison combat removed %d; %d attackers dispersed; %d attackers survived conquest. Friendly troops %d -> %d. Buildings %d -> %d. %s." % [
						original_invaders, player_downed_troops, player_hits, trap_kills, clash_kills, dispersed, surviving_enemy,
						defender_start, defender_finish, buildings_before, buildings_after,
						"Province held" if final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY else "Province captured"
					]
					if not defensive_boss_accounting.is_empty():
						engagement_context += " Ordinary garrison %d -> %d; friendly boss troops %d -> %d." % [
							int(defensive_boss_accounting.get("garrison_before", 0)),
							int(defensive_boss_accounting.get("garrison_after", 0)),
							int(defensive_boss_accounting.get("boss_before", 0)),
							int(defensive_boss_accounting.get("boss_after", 0))
						]
				else:
					engagement_context = "Player downed %d defenders. Buildings %d -> %d; troops %d -> %d. Final owner: %s." % [
						player_downed_troops, int(province_history_before.get("remaining_buildings", 0)),
						int(province_state.get("remaining_buildings", 0)),
						int(province_history_before.get("remaining_troops", 0)),
						int(province_state.get("remaining_troops", 0)), String(province_state.get("type", "neutral"))
					]
				_record_province_history_event(province_state, "battle", engagement_title, engagement_context)
				if bool(defensive_boss_accounting.get("boss_died", false)):
					var dead_boss_id: int = int(defensive_boss_accounting.get("boss_id", -1))
					var dead_boss_name: String = boss_system.get_boss_faction_name(dead_boss_id) if boss_system != null else ""
					if dead_boss_name == "":
						dead_boss_name = "Friendly boss"
					_record_province_history_event(province_state, "boss", "%s killed" % dead_boss_name, "%s lost the last %d boss troops defending this province. Final boss troops: %d." % [
						dead_boss_name, int(defensive_boss_accounting.get("boss_losses", 0)), int(defensive_boss_accounting.get("boss_after", 0))
					])
				_record_province_history_change(province_state, province_history_before, "Defensive engagement" if _current_phase == "defensive" else "Player engagement", engagement_context)
		if province_system != null:
			var resolved_idx: int = province_system.find_persistence_index_by_id(province_id)
			if resolved_idx >= 0:
				var resolved_state: Dictionary = _province_persistence[resolved_idx]
				# Entering an engagement with a friendly-boss pending invasion means that
				# encounter resolved this turn; never carry attack/invader overlays into
				# the next turn's map presentation.
				resolved_state["friendly_boss_invasion_pending"] = false
				resolved_state["friendly_boss_invading_troops"] = 0
				resolved_state["friendly_boss_invader_id"] = -1
				resolved_state["friendly_boss_defending_enemy_boss_id"] = -1
				resolved_state["friendly_boss_invasion_started_turn"] = -1
			if enemy_turn_system != null and enemy_turn_system.has_method("normalize_friendly_boss_invasion_state"):
				enemy_turn_system.normalize_friendly_boss_invasion_state("after player engagement")

		if not is_boss_home_assault and _friendly_boss_assist_phase_active and province_id == _friendly_boss_assist_province_id and has_active_friendly_boss and province_system != null and boss_system != null:
			var assist_idx: int = province_system.find_persistence_index_by_id(province_id)
			if assist_idx >= 0:
				var assist_state: Dictionary = _province_persistence[assist_idx]
				var defeated_enemy_boss_id: int = -1
				# A faction now has multiple bosses: identify the defender by HOME,
				# including a boss already killed by this very engagement.
				for candidate_any in boss_system.get_all_boss_states():
					var candidate: Dictionary = candidate_any
					if not bool(candidate.get("is_friendly_boss", false)) and int(candidate.get("home_province_id", -1)) == province_id:
						defeated_enemy_boss_id = int(candidate.get("boss_id", -1))
						break
				var boss_invading_troops: int = maxi(0, int(assist_state.get("friendly_boss_invading_troops", 0)))
				var enemy_boss_killed_by_player: bool = bool(outcome.get("conquered", false)) and String(outcome.get("province_type_after", assist_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))) == LevelConfig.PROVINCE_TYPE_FRIENDLY
				if enemy_boss_killed_by_player and defeated_enemy_boss_id >= 0 and level_flow != null and level_flow.has_method("_on_boss_killed_from_grand_map"):
					level_flow.call("_on_boss_killed_from_grand_map", defeated_enemy_boss_id)
				var defending_troops_after_player: int = 0 if enemy_boss_killed_by_player else maxi(0, int(assist_state.get("remaining_troops", 0)))
				var mutual_losses: int = mini(boss_invading_troops, defending_troops_after_player)
				var surviving_boss_troops: int = boss_invading_troops - mutual_losses
				var surviving_defenders: int = defending_troops_after_player - mutual_losses
				if enemy_boss_killed_by_player:
					assist_state["remaining_troops"] = maxi(0, int(assist_state.get("remaining_troops", 0)))
				else:
					assist_state["remaining_troops"] = surviving_defenders
				assist_state["friendly_boss_invasion_pending"] = false
				assist_state["friendly_boss_invading_troops"] = 0
				if not enemy_boss_killed_by_player and surviving_defenders <= 0:
					assist_state["remaining_buildings"] = 0
				if boss_system.has_method("get_active_boss_states") and boss_system.has_method("apply_home_province_troop_losses"):
					var friendly_boss_id: int = -1
					var active_states_any: Variant = boss_system.get_active_boss_states()
					if active_states_any is Array:
						for state_any in active_states_any:
							if state_any is Dictionary:
								var active_boss_state: Dictionary = state_any
								if not bool(active_boss_state.get("is_friendly_boss", false)):
									continue
								friendly_boss_id = int(active_boss_state.get("boss_id", -1))
								break
					if friendly_boss_id >= 0:
						var rng := RandomNumberGenerator.new()
						rng.seed = int(map_seed) * 3343 + int(turn_number) * 31 + province_id
						if enemy_boss_killed_by_player:
							var assist_previous_type: String = String(assist_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
							if assist_previous_type != LevelConfig.PROVINCE_TYPE_FRIENDLY or int(assist_state.get("faction_id", 0)) != 0:
								province_system.reset_construction_on_owner_change(assist_state, assist_previous_type, LevelConfig.PROVINCE_TYPE_FRIENDLY)
							assist_state["type"] = LevelConfig.PROVINCE_TYPE_FRIENDLY
							assist_state["faction_id"] = 0
							province_system.ensure_minimum_conquest_farm(assist_state)
							assist_state["friendly_boss_resident_id"] = friendly_boss_id
							assist_state["friendly_boss_base_troops"] = maxi(0, int(assist_state.get("remaining_troops", 0)))
							assist_state["friendly_boss_invader_id"] = -1
							assist_state["friendly_boss_invasion_started_turn"] = -1
							if boss_system.has_method("set_boss_current_province_id"):
								boss_system.set_boss_current_province_id(friendly_boss_id, province_id)
						if not enemy_boss_killed_by_player:
							boss_system.apply_nonlethal_home_troop_losses(mutual_losses, friendly_boss_id)
						if boss_system.has_method("get_boss_current_province_id"):
							var boss_province_id: int = int(boss_system.get_boss_current_province_id(friendly_boss_id))
							var boss_province_idx: int = province_system.find_persistence_index_by_id(boss_province_id)
							if boss_province_idx >= 0:
								var boss_province_state: Dictionary = _province_persistence[boss_province_idx]
								if enemy_boss_killed_by_player:
									boss_province_state["remaining_troops"] = int(boss_province_state.get("remaining_troops", 0)) + surviving_boss_troops
								else:
									boss_province_state["remaining_troops"] = int(boss_province_state.get("remaining_troops", 0)) - boss_invading_troops + surviving_boss_troops
								if boss_system.has_method("sync_friendly_boss_garrison_from_display"):
									boss_system.sync_friendly_boss_garrison_from_display(boss_province_state)

		if province_system != null:
			province_system.clear_cached_ball_end_world_pos()
			# Caltrops are battle-only obstacles; remove survivors as well as
			# destroyed entries once this encounter's combat result is final.
			province_system.clear_province_caltrops(province_id)
		if is_opening_gameplay_tutorial_active() and level_flow != null and String(level_flow.call("get_opening_gameplay_tutorial_stage")) == "battle" and province_id == 1 and bool(outcome.get("conquered", false)):
			level_flow.call("on_opening_tutorial_first_battle_conquered")

		_refresh_gold_and_upgrades_ui()

		if ui_bridge != null:
			var final_summary_text: String = String(outcome.get("summary_text", outcome.get("post_summary_status_text", ""))).strip_edges()
			var headline: String = String(final_summary_text.split("\n", false)[0]).strip_edges()
			var original_troops: int = maxi(0, int(outcome.get("engagement_starting_troops_B", input_dict.get("troops_B", 0))))
			var troops_remaining: int = maxi(0, int(outcome.get("concise_threshold_finish_troops", outcome.get("final_troops_B", 0))))
			var original_buildings: int = maxi(0, int(input_dict.get("buildings_B", 0)))
			var buildings_remaining: int = maxi(0, int(outcome.get("engagement_summary_ending_buildings", outcome.get("final_buildings_B", 0))))
			var phase_is_defense: bool = _current_phase == LevelConfig.PHASE_DEFENSIVE
			var province_held: bool = String(outcome.get("province_type_after", "")) == LevelConfig.PROVINCE_TYPE_FRIENDLY
			var territory_result: String = ("Held" if province_held else "Lost") if phase_is_defense else ("Captured" if bool(outcome.get("conquered", false)) else "Unchanged")
			var enemy_turns_after_battle: int = maxi(0, int(outcome.get("enemy_turns", 1)))
			var result_view: Dictionary = {
				"headline": headline,
				"subtitle": "Defense resolved" if phase_is_defense else "Attack resolved",
				"troops": "%d / %d" % [maxi(0, original_troops - troops_remaining), original_troops],
				"buildings": "%d / %d" % [maxi(0, original_buildings - buildings_remaining), original_buildings],
				"territory": territory_result,
				"next": "Next: Enemy advances %d turn%s" % [enemy_turns_after_battle, "" if enemy_turns_after_battle == 1 else "s"] if enemy_turns_after_battle > 0 else "Next: Grand Map",
				"detail": final_summary_text
			}
			ui_bridge.ui_set_reopenable_summary_text(final_summary_text)
			ui_bridge.ui_set_status("Battle complete — review your results.")
			if ui != null and ui.has_method("show_engagement_result"):
				ui.call("show_engagement_result", result_view)
			ui_bridge.sync_ui_button_states()

		if preserve_ball_visual_for_summary and ball != null and is_instance_valid(ball):
			var enemy_turns_after_result: int = int(outcome.get("enemy_turns", 1))
			var is_winner_visual: bool = enemy_turns_after_result <= 1
			if ball.has_method("clear_summary_opacity"):
				ball.call("clear_summary_opacity")
			if ball.has_method("set_result_visual"):
				ball.call("set_result_visual", is_winner_visual)

		_awaiting_engagement_summary_ack = true
		_pending_post_summary_status_text = "%s — next turn." % String(outcome.get("summary_text", "Battle complete")).split("\n", false)[0].strip_edges()
		_pending_post_summary_lock_province_id = outcome.get("lock_province_id", -1)
		_pending_post_summary_enemy_turns = outcome.get("enemy_turns", 1)
		_pending_post_summary_skip_province_id = province_id if _current_phase == "defensive" else -1
		_pending_post_summary_preexisting_invaded_ids = preexisting_invaded_province_ids.duplicate()
		if is_opening_gameplay_tutorial_active():
			pass # Tutorial instructions and retries replace unrelated story cutscenes.
		elif _current_phase == "neutral":
			if bool(outcome.get("conquered", false)):
				_try_show_story_cutscene_once(18)
			elif bool(outcome.get("won", false)):
				_try_show_story_cutscene_once(19)
			else:
				_try_show_story_cutscene_once(20)
		elif _current_phase == "offensive":
			var offensive_cutscene_base: int = 21
			var offensive_province_faction_id: int = -1
			if province_system != null:
				var offensive_province_idx: int = province_system.find_persistence_index_by_id(province_id)
				if offensive_province_idx >= 0:
					var offensive_province_state: Dictionary = _province_persistence[offensive_province_idx]
					if String(offensive_province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) == LevelConfig.PROVINCE_TYPE_ENEMY:
						offensive_province_faction_id = int(offensive_province_state.get("faction_id", 0))
			if is_boss_home_assault:
				offensive_cutscene_base = 27
			elif offensive_province_faction_id > 0 and boss_system != null:
				# A satellite province is held by the united faction; it does not
				# imply that the first boss in that faction occupies it.
				if boss_system.get_all_boss_faction_ids().has(offensive_province_faction_id):
					offensive_cutscene_base = 24
			if bool(outcome.get("conquered", false)):
				_try_show_story_cutscene_once(offensive_cutscene_base)
			elif bool(outcome.get("won", false)):
				_try_show_story_cutscene_once(offensive_cutscene_base + 1)
			else:
				_try_show_story_cutscene_once(offensive_cutscene_base + 2)
		_friendly_boss_assist_phase_active = false
		_friendly_boss_assist_province_id = -1

		state = GameState.LEVEL_END
		if RunConfig.is_boss_debug_mode() and _boss_home_assault_active:
			call_deferred("_return_to_main_menu_after_boss_debug")


# =============================================================================
# LEGACY COMPATIBILITY
# =============================================================================
func _on_body_entered_building(body: Node) -> void:
	if body.has_meta("is_building"):
		if level_flow != null:
			level_flow.on_ball_body_entered(body)


func _sink_ball_in_water() -> void:
	_last_ball_end_reason = "water"
	_finalize_ball_flight()


# Legacy wrapper
func end_level() -> void:
	_finalize_ball_flight()


func _apply_menu_run_config() -> void:
	var default_boss_turn: int = LevelConfig.get_default_boss_show_up_on_turn()
	if RunConfig.is_boss_debug_mode():
		default_boss_turn = 2
	LevelConfig.set_runtime_debug_balancing(
		LevelConfig.get_runtime_initial_province_friendly_troops(),
		LevelConfig.get_runtime_boss_head_hit_points(),
		LevelConfig.get_runtime_conquered_province_friendly_troops(),
		LevelConfig.get_runtime_campaign_enemy_troop_increase_per_level(),
		LevelConfig.get_runtime_friendly_march_bonus_troops(),
		default_boss_turn,
		LevelConfig.get_runtime_enemy_faction_count()
	)


func _begin_boss_debug_direct_assault() -> void:
	_begin_current_campaign_level("Boss Debug quick start")
	turn_number = maxi(1, get_campaign_expected_boss_show_up_turn())
	_maybe_spawn_bosses_for_current_turn(false)
	if boss_system == null:
		get_tree().change_scene_to_file("res://scenes/MainMenu.tscn")
		return
	var home_id: int = -1
	if boss_system.has_method("get_boss_home_province_id"):
		home_id = int(boss_system.get_boss_home_province_id())
	if home_id < 0:
		get_tree().change_scene_to_file("res://scenes/MainMenu.tscn")
		return
	var idx: int = province_system.find_persistence_index_by_id(home_id) if province_system != null else -1
	if idx >= 0:
		var st: Dictionary = _province_persistence[idx]
		st["remaining_troops"] = maxi(1, int(RunConfig.boss_debug_troop_count))
		st["type"] = LevelConfig.PROVINCE_TYPE_ENEMY
		_province_persistence[idx] = st
		if province_system != null:
			province_system.apply_persistence_to_province_visuals()
	_queue_boss_home_assault(home_id)
	_boss_home_assault_troop_count = maxi(1, int(RunConfig.boss_debug_troop_count))
	_active_engagement_province_id = home_id
	_current_phase = LevelConfig.PHASE_OFFENSIVE
	if level_flow != null:
		level_flow.spawn_engagement(home_id)
	state = GameState.ENGAGEMENT


func _return_to_main_menu_after_boss_debug() -> void:
	get_tree().change_scene_to_file("res://scenes/MainMenu.tscn")


func _get_boss_debug_focus_limb() -> String:
	if RunConfig.is_boss_debug_mode():
		return String(RunConfig.normalize_focus_limb(RunConfig.boss_debug_focus_limb))
	return ""


func _get_boss_debug_required_hits_override(part_name: String, boss_id: int = -1) -> int:
	if not RunConfig.is_boss_debug_mode():
		return -1
	var selected_limb: String = String(RunConfig.normalize_focus_limb(RunConfig.boss_debug_focus_limb))
	if selected_limb == "":
		return -1
	if String(part_name).strip_edges() != selected_limb:
		return -1
	return maxi(1, int(RunConfig.boss_debug_selected_limb_hit_points))


func cancel_auto_engagement_previews_for_provinces(province_ids: Array[int]) -> void:
	if province_ids.is_empty():
		return
	var canceled_lookup: Dictionary = {}
	for province_id_any in province_ids:
		var province_id: int = int(province_id_any)
		if province_id < 0:
			continue
		canceled_lookup[province_id] = true
	if canceled_lookup.is_empty():
		return
	if _auto_engagement_preview_running:
		for province_id in canceled_lookup.keys():
			_canceled_auto_engagement_preview_province_ids[int(province_id)] = true
	var retained_queue: Array[Dictionary] = []
	for request_any in _auto_engagement_preview_queue:
		var request: Dictionary = request_any
		if canceled_lookup.has(int(request.get("province_id", -1))):
			continue
		retained_queue.append(request)
	_auto_engagement_preview_queue = retained_queue


func _is_auto_engagement_preview_cancelled(province_id: int) -> bool:
	return province_id >= 0 and _canceled_auto_engagement_preview_province_ids.has(province_id)


func render_auto_engagement_preview(province_id: int, attacker_troops: int, defender_troops: int, attacker_faction_id: int, defender_faction_id: int, defender_buildings: int = 0, attacker_type: String = LevelConfig.PROVINCE_TYPE_ENEMY, defender_type: String = LevelConfig.PROVINCE_TYPE_NEUTRAL, defender_boss_hit_results: Array = [], defending_boss_id: int = -1, suppress_owner_flip: bool = false, combat_result: Dictionary = {}) -> void:
	if not is_grand_map_auto_engagement_visuals_enabled():
		return
	if _is_auto_engagement_preview_cancelled(province_id):
		return
	if _auto_engagement_preview_queue.is_empty() and not _auto_engagement_preview_running and _auto_engagement_preview_visual_baseline.is_empty():
		_capture_auto_engagement_preview_visual_baseline()
	var request: Dictionary = {
		"province_id": province_id,
		"attacker_troops": maxi(0, attacker_troops),
		"defender_troops": maxi(0, defender_troops),
		"attacker_faction_id": attacker_faction_id,
		"defender_faction_id": defender_faction_id,
		"defender_buildings": maxi(0, defender_buildings),
		"attacker_type": String(attacker_type),
		"defender_type": String(defender_type),
		"defender_boss_hit_results": defender_boss_hit_results.duplicate(true),
		"defending_boss_id": defending_boss_id,
		"suppress_owner_flip": suppress_owner_flip,
		"combat_result": combat_result.duplicate(true)
	}
	_auto_engagement_preview_queue.append(request)
	if not _auto_engagement_preview_running:
		call_deferred("_drain_auto_engagement_preview_queue")


func is_auto_engagement_preview_active() -> bool:
	return _auto_engagement_preview_running or _auto_engagement_preview_queue.size() > 0 or _boss_clash_preview_running or _boss_clash_preview_queue.size() > 0


func begin_automated_turn_visual_deferral() -> void:
	_automated_turn_resolution_depth += 1


func end_automated_turn_visual_deferral() -> void:
	_automated_turn_resolution_depth = maxi(0, _automated_turn_resolution_depth - 1)


func is_automated_turn_visual_deferral_active() -> bool:
	return _automated_turn_resolution_depth > 0


func mark_automated_turn_visual_flush_pending() -> void:
	_automated_turn_visual_flush_pending = true


func should_defer_province_visual_refresh_during_automation() -> bool:
	if not is_grand_map_auto_engagement_visuals_enabled() and is_automated_turn_visual_deferral_active():
		return true
	return false


func is_grand_map_auto_engagement_visuals_enabled() -> bool:
	return _grand_map_auto_engagement_visuals_enabled and not _skip_to_end_running


func can_use_lightweight_grand_map_turn_sync() -> bool:
	if _grand_map_auto_engagement_visuals_enabled and not _skip_to_end_running and not freeplay_enabled:
		return false
	if _campaign_transition_in_progress:
		return false
	if level_flow == null:
		return false
	if level_flow.has_method("is_opening_gameplay_tutorial_active") and bool(level_flow.call("is_opening_gameplay_tutorial_active")):
		return false
	if level_flow.has_method("is_same_run_grand_map_topology_valid"):
		return bool(level_flow.call("is_same_run_grand_map_topology_valid"))
	return false


func should_batch_skip_to_end_visual_flush() -> bool:
	return _skip_to_end_running


func flush_pending_skip_to_end_visuals() -> void:
	if not _skip_to_end_visual_flush_pending:
		return
	_skip_to_end_visual_flush_pending = false
	_perform_grand_map_turn_refresh()


func request_grand_map_refresh_after_previews() -> void:
	if should_batch_skip_to_end_visual_flush():
		_skip_to_end_visual_flush_pending = true
		return
	_grand_map_refresh_pending_after_previews = true
	if not is_auto_engagement_preview_active():
		_flush_grand_map_refresh_after_previews()


func _flush_grand_map_refresh_after_previews() -> void:
	if not _grand_map_refresh_pending_after_previews:
		return
	_grand_map_refresh_pending_after_previews = false
	_perform_grand_map_turn_refresh()


func _perform_grand_map_turn_refresh() -> void:
	if level_flow == null:
		return
	if can_use_lightweight_grand_map_turn_sync() and level_flow.has_method("sync_grand_map_after_automated_turn"):
		level_flow.sync_grand_map_after_automated_turn()
	else:
		level_flow.generate_grand_map()
	# LevelFlow already fits and recenters the camera. Scheduling a second
	# pair of recenter calls here can override a later battle's camera tween.
	_grand_map_turn_refresh_serial += 1


func _drain_auto_engagement_preview_queue() -> void:
	if _auto_engagement_preview_running:
		return
	while _boss_clash_preview_running:
		await get_tree().create_timer(0.02).timeout
	_auto_engagement_preview_running = true
	_restore_auto_engagement_preview_visual_baseline()
	while _auto_engagement_preview_queue.size() > 0:
		var request: Dictionary = _auto_engagement_preview_queue.pop_front()
		await _run_auto_engagement_preview(request)
	_auto_engagement_preview_running = false
	_canceled_auto_engagement_preview_province_ids.clear()
	_auto_engagement_preview_visual_baseline.clear()
	_auto_engagement_preview_visual_baseline_restored = false
	if not is_auto_engagement_preview_active():
		_flush_grand_map_refresh_after_previews()


func _capture_auto_engagement_preview_visual_baseline() -> void:
	_auto_engagement_preview_visual_baseline.clear()
	_auto_engagement_preview_visual_baseline_restored = false
	if province_system == null or not is_instance_valid(provinces_root):
		return
	for child_any in provinces_root.get_children():
		var province_node: Node = child_any
		if province_node == null or not is_instance_valid(province_node):
			continue
		if not province_node.has_meta("province_data"):
			continue
		var province_data: Dictionary = province_node.get_meta("province_data")
		var province_id: int = int(province_data.get("id", -1))
		if province_id < 0:
			continue
		var fill_node: Polygon2D = province_system.call("get_province_fill_node", province_node) if province_system.has_method("get_province_fill_node") else null
		if fill_node == null:
			continue
		var baseline_entry: Dictionary = {
			"fill_color": fill_node.color
		}
		var border_node: Line2D = province_system.call("get_province_border_node", province_node) if province_system.has_method("get_province_border_node") else null
		if border_node != null:
			baseline_entry["border_color"] = border_node.default_color
		_auto_engagement_preview_visual_baseline[province_id] = baseline_entry


func _restore_auto_engagement_preview_visual_baseline() -> void:
	if _auto_engagement_preview_visual_baseline_restored:
		return
	_auto_engagement_preview_visual_baseline_restored = true
	if province_system == null or _auto_engagement_preview_visual_baseline.is_empty():
		return
	for province_id_any in _auto_engagement_preview_visual_baseline.keys():
		var province_id: int = int(province_id_any)
		var baseline_entry: Dictionary = _auto_engagement_preview_visual_baseline[province_id]
		var province_node: Node = province_system.call("get_province_node_by_id", province_id) if province_system.has_method("get_province_node_by_id") else null
		if province_node == null:
			continue
		var fill_node: Polygon2D = province_system.call("get_province_fill_node", province_node) if province_system.has_method("get_province_fill_node") else null
		if fill_node != null:
			fill_node.color = baseline_entry.get("fill_color", fill_node.color)
		var border_node: Line2D = province_system.call("get_province_border_node", province_node) if province_system.has_method("get_province_border_node") else null
		if border_node != null:
			border_node.default_color = baseline_entry.get("border_color", border_node.default_color)
	if province_system.has_method("_refresh_shared_province_border_overlay"):
		province_system.call("_refresh_shared_province_border_overlay")


func _apply_preview_camera(center: Vector2, zoom_value: float) -> void:
	if camera_2d == null:
		return
	camera_pan_offset = center
	current_camera_zoom = zoom_value
	camera_2d.zoom = Vector2(zoom_value, zoom_value)
	if camera_controller != null:
		camera_controller.update_runtime_playable_extents()
		camera_controller.clamp_camera_pan()
	var bar_h: float = 0.0
	if ui and ui.has_method("get_bottom_bar_height"):
		bar_h = float(ui.call("get_bottom_bar_height"))
	var world_offset_y: float = 0.0
	if camera_controller != null and camera_controller.has_method("get_bottom_bar_world_offset"):
		world_offset_y = float(camera_controller.get_bottom_bar_world_offset(bar_h))
	camera_2d.position = camera_pan_offset + Vector2(0.0, world_offset_y)


func _tween_preview_camera(center: Vector2, zoom_value: float, duration: float) -> void:
	if camera_2d == null:
		return
	var tween_duration: float = maxf(0.01, duration)
	var start_pan: Vector2 = camera_pan_offset
	var start_zoom: float = current_camera_zoom if current_camera_zoom > 0.0001 else camera_2d.zoom.x
	_apply_preview_camera(start_pan, start_zoom)
	var tw: Tween = create_tween()
	tw.set_trans(Tween.TRANS_SINE)
	tw.set_ease(Tween.EASE_IN_OUT)
	tw.tween_method(func(t: float) -> void:
		var pan: Vector2 = start_pan.lerp(center, t)
		var zoom: float = lerpf(start_zoom, zoom_value, t)
		_apply_preview_camera(pan, zoom)
	, 0.0, 1.0, tween_duration)
	await tw.finished
	_apply_preview_camera(center, zoom_value)


func _world_to_screen_position(world_pos: Vector2) -> Vector2:
	var canvas_xform: Transform2D = get_viewport().get_canvas_transform()
	return canvas_xform * world_pos


func _get_grand_map_engagement_preview_duration(base_duration: float, left_troop_count: int, right_troop_count: int) -> float:
	var threshold: int = LevelConfig.get_grand_map_engagement_preview_fast_speed_troop_threshold()
	var speed_multiplier: float = 1.0
	if left_troop_count > threshold and right_troop_count > threshold:
		speed_multiplier = LevelConfig.get_grand_map_engagement_preview_large_engagement_speed_multiplier()
	return maxf(0.01, base_duration / speed_multiplier)


func render_friendly_boss_vs_enemy_boss_preview(province_id: int, friendly_troops: int, enemy_troops: int, mutual_losses: int, enemy_hit_results: Array, friendly_hit_results: Array = [], invading_boss_id: int = -1, defending_boss_id: int = -1) -> void:
	if _skip_to_end_running:
		return
	var request: Dictionary = {
		"province_id": province_id,
		"friendly_troops": maxi(0, friendly_troops),
		"enemy_troops": maxi(0, enemy_troops),
		"mutual_losses": maxi(0, mutual_losses),
		"enemy_hit_results": enemy_hit_results.duplicate(true),
		"friendly_hit_results": friendly_hit_results.duplicate(true),
		"invading_boss_id": invading_boss_id,
		"defending_boss_id": defending_boss_id
	}
	_boss_clash_preview_queue.append(request)
	if not _boss_clash_preview_running:
		call_deferred("_drain_boss_clash_preview_queue")


func _drain_boss_clash_preview_queue() -> void:
	if _boss_clash_preview_running:
		return
	while _auto_engagement_preview_running:
		await get_tree().create_timer(0.02).timeout
	_boss_clash_preview_running = true
	while _boss_clash_preview_queue.size() > 0:
		var request: Dictionary = _boss_clash_preview_queue.pop_front()
		await _run_boss_clash_preview(request)
	_boss_clash_preview_running = false
	if not is_auto_engagement_preview_active():
		_flush_grand_map_refresh_after_previews()


func _run_boss_clash_preview(request: Dictionary) -> void:
	if province_system == null or camera_2d == null:
		return
	var province_id: int = int(request.get("province_id", -1))
	var friendly_troops: int = maxi(0, int(request.get("friendly_troops", 0)))
	var enemy_troops: int = maxi(0, int(request.get("enemy_troops", 0)))
	var enemy_hit_results: Array = request.get("enemy_hit_results", [])
	var friendly_hit_results: Array = request.get("friendly_hit_results", [])
	var invading_boss_id: int = int(request.get("invading_boss_id", -1))
	var defending_boss_id: int = int(request.get("defending_boss_id", -1))
	if friendly_troops <= 0 and enemy_troops <= 0:
		return
	var province_node: Node = province_system.call("get_province_node_by_id", province_id) if province_system.has_method("get_province_node_by_id") else null
	if province_node == null:
		return
	var poly: PackedVector2Array = province_node.get_meta("province_polygon", PackedVector2Array())
	if poly.size() < 3:
		return
	var bounds := Rect2(poly[0], Vector2.ZERO)
	for pt in poly:
		bounds = bounds.expand(pt)
	var center: Vector2 = bounds.get_center()
	var fit_zoom: float = maxf(0.0001, _grand_map_fit_zoom)
	# Travel directly from the previous battle without resetting to full-map
	# view and waiting before each engagement.
	var vp: Vector2 = get_viewport().get_visible_rect().size
	var zoom_x: float = maxf(0.0001, vp.x / maxf(1.0, bounds.size.x * 1.35))
	var zoom_y: float = maxf(0.0001, vp.y / maxf(1.0, bounds.size.y * 1.60))
	var target_zoom: float = clampf(minf(zoom_x, zoom_y), fit_zoom, LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM)
	await _tween_preview_camera(center, target_zoom, 0.26)
	var overlay_layer := CanvasLayer.new()
	overlay_layer.layer = 10000
	add_child(overlay_layer)
	var overlay := Node2D.new()
	overlay_layer.add_child(overlay)
	var left_start: Vector2 = _world_to_screen_position(Vector2(bounds.position.x + bounds.size.x * 0.20, center.y))
	var right_start: Vector2 = _world_to_screen_position(Vector2(bounds.position.x + bounds.size.x * 0.80, center.y))
	var collide_left: Vector2 = _world_to_screen_position(Vector2(center.x - bounds.size.x * 0.08, center.y))
	var collide_right: Vector2 = _world_to_screen_position(Vector2(center.x + bounds.size.x * 0.08, center.y))
	var left_group: Array[Node2D] = []
	var right_group: Array[Node2D] = []
	for i in range(maxi(0, friendly_troops)):
		var icon = province_system._make_troop_visual_icon()
		icon.update_visual(icon.icon_size, LevelConfig.get_friendly_province_fill_color(), 1.0)
		icon.modulate = Color(1.0, 1.0, 1.0, 1.0)
		icon.self_modulate = Color(1.0, 1.0, 1.0, 1.0)
		overlay.add_child(icon)
		icon.position = left_start + Vector2((i % 5) * 8, floor(i / 5.0) * 10)
		left_group.append(icon)
	for j in range(maxi(0, enemy_troops)):
		var icon2 = province_system._make_troop_visual_icon()
		icon2.update_visual(icon2.icon_size, LevelConfig.get_enemy_faction_color(1), 1.0)
		icon2.modulate = Color(1.0, 1.0, 1.0, 1.0)
		icon2.self_modulate = Color(1.0, 1.0, 1.0, 1.0)
		overlay.add_child(icon2)
		icon2.position = right_start + Vector2(-(j % 5) * 8, floor(j / 5.0) * 10)
		right_group.append(icon2)
	var approach_duration: float = _get_grand_map_engagement_preview_duration(0.22, left_group.size(), right_group.size())
	var tw: Tween = create_tween(); tw.set_parallel(true)
	for icon3 in left_group: tw.tween_property(icon3, "position:x", collide_left.x, approach_duration)
	for icon4 in right_group: tw.tween_property(icon4, "position:x", collide_right.x, approach_duration)
	await tw.finished
	var enemy_hit_queue: Array[Dictionary] = []
	for hit_any in enemy_hit_results:
		if hit_any is Dictionary:
			enemy_hit_queue.append((hit_any as Dictionary).duplicate(true))
	var friendly_hit_queue: Array[Dictionary] = []
	for hit_any in friendly_hit_results:
		if hit_any is Dictionary:
			friendly_hit_queue.append((hit_any as Dictionary).duplicate(true))
	var exchanged_troops: int = 0
	var enemy_hit_index: int = 0
	var friendly_hit_index: int = 0
	while left_group.size() > 0 and right_group.size() > 0:
		var exchange_delay: float = _get_grand_map_engagement_preview_duration(0.045, left_group.size(), right_group.size())
		var l: Node = left_group.pop_back(); var r: Node = right_group.pop_back()
		if is_instance_valid(l): l.queue_free()
		if is_instance_valid(r): r.queue_free()
		exchanged_troops += 1
		if exchanged_troops % 5 == 0 and level_flow != null and level_flow.has_method("_trigger_boss_part_hit_flash"):
			if friendly_hit_index < friendly_hit_queue.size():
				var friendly_hit_result: Dictionary = friendly_hit_queue[friendly_hit_index]
				friendly_hit_index += 1
				var friendly_hit_part: String = String(friendly_hit_result.get("part", "")).strip_edges()
				var friendly_hit_boss_id: int = int(friendly_hit_result.get("boss_id", invading_boss_id))
				if friendly_hit_part != "" and friendly_hit_boss_id >= 0:
					level_flow.call("_trigger_boss_part_hit_flash", friendly_hit_part, friendly_hit_boss_id)
					if bool(friendly_hit_result.get("part_destroyed", false)):
						if level_flow.has_method("_hide_boss_part_visual_immediately"):
							level_flow.call("_hide_boss_part_visual_immediately", friendly_hit_part, friendly_hit_boss_id)
						if level_flow.has_method("_set_boss_part_destroyed_visual"):
							level_flow.call("_set_boss_part_destroyed_visual", friendly_hit_part, true, friendly_hit_boss_id)
			if enemy_hit_index < enemy_hit_queue.size():
				var hit_result: Dictionary = enemy_hit_queue[enemy_hit_index]
				enemy_hit_index += 1
				var hit_part: String = String(hit_result.get("part", "")).strip_edges()
				var hit_boss_id: int = int(hit_result.get("boss_id", defending_boss_id))
				if hit_part != "" and hit_boss_id >= 0:
					level_flow.call("_trigger_boss_part_hit_flash", hit_part, hit_boss_id)
					if bool(hit_result.get("part_destroyed", false)):
						if level_flow.has_method("_hide_boss_part_visual_immediately"):
							level_flow.call("_hide_boss_part_visual_immediately", hit_part, hit_boss_id)
						if level_flow.has_method("_set_boss_part_destroyed_visual"):
							level_flow.call("_set_boss_part_destroyed_visual", hit_part, true, hit_boss_id)
		await get_tree().create_timer(exchange_delay).timeout
	overlay_layer.queue_free()

func _run_auto_engagement_preview(request: Dictionary) -> void:
	if province_system == null or camera_2d == null:
		return
	var province_id: int = int(request.get("province_id", -1))
	var attacker_troops: int = maxi(0, int(request.get("attacker_troops", 0)))
	var defender_troops: int = maxi(0, int(request.get("defender_troops", 0)))
	var attacker_faction_id: int = int(request.get("attacker_faction_id", 0))
	var defender_faction_id: int = int(request.get("defender_faction_id", 0))
	var attacker_type: String = String(request.get("attacker_type", LevelConfig.PROVINCE_TYPE_ENEMY))
	var defender_type: String = String(request.get("defender_type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	var defender_buildings: int = maxi(0, int(request.get("defender_buildings", 0)))
	var defender_boss_hit_results: Array = request.get("defender_boss_hit_results", [])
	var defending_boss_id: int = int(request.get("defending_boss_id", -1))
	var suppress_owner_flip: bool = bool(request.get("suppress_owner_flip", false))
	if _is_auto_engagement_preview_cancelled(province_id):
		return
	if attacker_troops <= 0 and defender_troops <= 0:
		return
	var province_node: Node = province_system.call("get_province_node_by_id", province_id) if province_system.has_method("get_province_node_by_id") else null
	if province_node == null:
		return
	var poly: PackedVector2Array = province_node.get_meta("province_polygon", PackedVector2Array())
	if poly.size() < 3:
		return
	var bounds := Rect2(poly[0], Vector2.ZERO)
	for pt in poly:
		bounds = bounds.expand(pt)
	var center: Vector2 = bounds.get_center()
	var fit_zoom: float = maxf(0.0001, _grand_map_fit_zoom)
	# Travel directly from the previous battle without resetting to full-map
	# view and waiting before each engagement.
	if _is_auto_engagement_preview_cancelled(province_id):
		return
	var vp: Vector2 = get_viewport().get_visible_rect().size
	var zoom_x: float = maxf(0.0001, vp.x / maxf(1.0, bounds.size.x * 1.35))
	var zoom_y: float = maxf(0.0001, vp.y / maxf(1.0, bounds.size.y * 1.60))
	var target_zoom: float = clampf(minf(zoom_x, zoom_y), fit_zoom, LevelConfig.GRAND_MAP_CAMERA_MAX_ZOOM)
	await _tween_preview_camera(center, target_zoom, 0.26)
	if _is_auto_engagement_preview_cancelled(province_id):
		return
	# This preview is placed in world coordinates, so it must share the
	# main canvas rather than a screen-space CanvasLayer. No high-Z orphan
	# CanvasLayer should be created for each battle.
	var overlay := Node2D.new()
	overlay.name = "AutoEngagementPreviewOverlay"
	overlay.z_index = 0
	add_child(overlay)
	var attacker_fill_color: Color = _get_auto_engagement_preview_owner_fill_color(province_id, attacker_type, attacker_faction_id)
	var defender_fill_color: Color = _get_auto_engagement_preview_owner_fill_color(province_id, defender_type, defender_faction_id)
	var atk_color: Color = _get_auto_engagement_preview_combatant_color(attacker_type, attacker_faction_id)
	var def_color: Color = _get_auto_engagement_preview_combatant_color(defender_type, defender_faction_id)
	if suppress_owner_flip and province_system.has_method("get_province_fill_node"):
		var current_fill_node: Polygon2D = province_system.call("get_province_fill_node", province_node) as Polygon2D
		if current_fill_node != null:
			defender_fill_color = current_fill_node.color
	_set_auto_engagement_preview_owner_visual(province_id, defender_fill_color)
	var province_overlay := Polygon2D.new()
	var ownership_fill: Polygon2D = province_system.get_province_fill_node(province_node) if province_system.has_method("get_province_fill_node") else null
	if ownership_fill != null and bool(province_node.get_meta("province_canonical_geometry", false)):
		province_overlay.polygon = ownership_fill.polygon
		province_overlay.polygons = ownership_fill.polygons
	else:
		province_overlay.polygon = poly
	province_overlay.color = defender_fill_color
	# Draw over the map province and info card, but behind the animated
	# combatant and building icons so one-at-a-time losses remain visible.
	province_overlay.z_index = LevelConfig.VISUAL_LAYER_AUTO_ENGAGEMENT_PREVIEW_TROOPS - 2
	overlay.add_child(province_overlay)

	var combat_result: Dictionary = request.get("combat_result", {})
	var has_authoritative_combat: bool = not combat_result.is_empty()
	var surviving_attackers: int = 0
	var preview_defenders_after_troops: int = 0
	var buildings_after: int = defender_buildings
	var will_flip_owner: bool = false
	if has_authoritative_combat:
		# Ordinary battles animate the exact outcome persisted in the province.
		surviving_attackers = maxi(0, int(combat_result.get("attackers_remaining", 0)))
		preview_defenders_after_troops = maxi(0, int(combat_result.get("defenders_remaining", 0)))
		buildings_after = maxi(0, int(combat_result.get("buildings_remaining", defender_buildings)))
		will_flip_owner = bool(combat_result.get("conquered", false)) and not suppress_owner_flip
	else:
		# Special boss previews retain their dedicated presentation.
		var preview_attackers_after_troops: int = maxi(0, attacker_troops)
		preview_defenders_after_troops = maxi(0, defender_troops)
		var preview_defender_bonus_chunks: int = floori(float(preview_defenders_after_troops) / 10.0)
		for _preview_chunk_index in range(preview_defender_bonus_chunks):
			if preview_attackers_after_troops < 10:
				break
			preview_defenders_after_troops = maxi(0, preview_defenders_after_troops - 10)
			preview_attackers_after_troops = maxi(0, preview_attackers_after_troops - 10 - maxi(0, defender_buildings))
		if preview_attackers_after_troops > 0 and preview_defenders_after_troops > 0:
			var preview_mutual_losses: int = mini(preview_attackers_after_troops, preview_defenders_after_troops)
			preview_attackers_after_troops -= preview_mutual_losses
			preview_defenders_after_troops -= preview_mutual_losses
		surviving_attackers = preview_attackers_after_troops
		var building_damage: int = 0
		if INVASION_BUILDING_DAMAGE_TROOPS_PER_POINT > 0:
			building_damage = floori(float(surviving_attackers) / float(INVASION_BUILDING_DAMAGE_TROOPS_PER_POINT))
		buildings_after = maxi(0, defender_buildings - building_damage)
		will_flip_owner = surviving_attackers > 0 and preview_defenders_after_troops <= 0 and buildings_after <= 0 and not suppress_owner_flip
	var defender_boss_hit_queue: Array[Dictionary] = []
	for boss_hit_any in defender_boss_hit_results:
		if boss_hit_any is Dictionary:
			defender_boss_hit_queue.append((boss_hit_any as Dictionary).duplicate(true))
	var defender_boss_hit_index: int = 0
	var defender_boss_hit_interval: int = 1
	var defender_boss_defeated_by_preview_hit: bool = false
	if not defender_boss_hit_queue.is_empty():
		defender_boss_hit_interval = maxi(1, int(ceil(float(maxi(1, mini(attacker_troops, defender_troops))) / float(defender_boss_hit_queue.size()))))

	var left_start_world: Vector2 = Vector2(bounds.position.x + bounds.size.x * 0.20, center.y)
	var right_start_world: Vector2 = Vector2(bounds.position.x + bounds.size.x * 0.80, center.y)
	var collide_left_world: Vector2 = Vector2(center.x - bounds.size.x * 0.08, center.y)
	var collide_right_world: Vector2 = Vector2(center.x + bounds.size.x * 0.08, center.y)
	var left_start: Vector2 = left_start_world
	var right_start: Vector2 = right_start_world
	var collide_left: Vector2 = collide_left_world
	var collide_right: Vector2 = collide_right_world
	var left_group: Array[Node2D] = []
	var right_group: Array[Node2D] = []
	var building_group: Array[Node2D] = []
	# Fast-forward to the final exchanges, but depict the relative army sizes.
	# A separate cap of 90 icons per side hid overwhelming numeric advantages.
	var display_attackers: int = attacker_troops
	var display_defenders: int = defender_troops
	var hyper_skipped_exchanges: int = 0
	var hyper_remaining_attackers: int = 0
	var hyper_remaining_defenders: int = 0
	var hyper_sampled_preview: bool = false
	if RunConfig.hyper_auto_battle_speed and defender_boss_hit_results.is_empty():
		var attackers_after_defenses: int = maxi(0, int(combat_result.get("attackers_after_defenses", attacker_troops))) if has_authoritative_combat else attacker_troops
		hyper_skipped_exchanges = maxi(0, mini(attackers_after_defenses, defender_troops) - 50)
		# Defense-strength casualties occurred before these skipped exchanges.
		hyper_remaining_attackers = maxi(0, (attackers_after_defenses if hyper_skipped_exchanges > 0 else attacker_troops) - hyper_skipped_exchanges)
		hyper_remaining_defenders = maxi(0, defender_troops - hyper_skipped_exchanges)
		var total_remaining: int = hyper_remaining_attackers + hyper_remaining_defenders
		if total_remaining > 200:
			hyper_sampled_preview = true
			var visual_scale: float = 200.0 / float(total_remaining)
			display_attackers = maxi(1, roundi(float(hyper_remaining_attackers) * visual_scale)) if hyper_remaining_attackers > 0 else 0
			display_defenders = maxi(1, roundi(float(hyper_remaining_defenders) * visual_scale)) if hyper_remaining_defenders > 0 else 0
			while display_attackers + display_defenders > 200:
				if display_attackers >= display_defenders and display_attackers > 1:
					display_attackers -= 1
				elif display_defenders > 1:
					display_defenders -= 1
				else:
					break
		else:
			display_attackers = hyper_remaining_attackers
			display_defenders = hyper_remaining_defenders
	var preview_columns: int = 12 if maxi(display_attackers, display_defenders) > 90 else 5
	var preview_troop_size_multiplier: float = LevelConfig.get_grand_map_engagement_preview_troop_size_multiplier()
	var preview_troop_opacity: float = LevelConfig.get_grand_map_engagement_preview_troop_opacity()
	for i in range(maxi(0, display_attackers)):
		var icon = province_system._make_troop_visual_icon()
		icon.z_index = LevelConfig.VISUAL_LAYER_AUTO_ENGAGEMENT_PREVIEW_TROOPS
		icon.update_visual(icon.icon_size * preview_troop_size_multiplier, atk_color, preview_troop_opacity)
		icon.modulate = Color(1.0, 1.0, 1.0, 1.0)
		icon.self_modulate = Color(1.0, 1.0, 1.0, 1.0)
		overlay.add_child(icon)
		icon.position = left_start + Vector2((i % preview_columns) * 8, floor(float(i) / float(preview_columns)) * 10)
		left_group.append(icon)
	for j in range(maxi(0, display_defenders)):
		var icon2 = province_system._make_troop_visual_icon()
		icon2.z_index = LevelConfig.VISUAL_LAYER_AUTO_ENGAGEMENT_PREVIEW_TROOPS
		icon2.update_visual(icon2.icon_size * preview_troop_size_multiplier, def_color, preview_troop_opacity)
		icon2.modulate = Color(1.0, 1.0, 1.0, 1.0)
		icon2.self_modulate = Color(1.0, 1.0, 1.0, 1.0)
		overlay.add_child(icon2)
		icon2.position = right_start + Vector2(-(j % preview_columns) * 8, floor(float(j) / float(preview_columns)) * 10)
		right_group.append(icon2)
	var defender_rows: int = int(ceil(float(maxi(0, display_defenders)) / float(preview_columns)))
	var defender_stack_top_y: float = right_start.y
	if defender_rows > 0:
		defender_stack_top_y = right_start.y - 12.0
	var building_columns: int = 4
	var building_spacing_x: float = 18.0
	var building_spacing_y: float = 18.0
	var building_center_x: float = right_start.x - 16.0
	var building_base_y: float = defender_stack_top_y - 30.0
	for k in range(maxi(0, defender_buildings)):
		var building_icon = province_system._make_building_visual_icon()
		building_icon.z_index = LevelConfig.VISUAL_LAYER_AUTO_ENGAGEMENT_PREVIEW_TROOPS + 1
		building_icon.update_visual(building_icon.icon_size * preview_troop_size_multiplier, def_color, preview_troop_opacity)
		building_icon.modulate = Color(1.0, 1.0, 1.0, 1.0)
		building_icon.self_modulate = Color(1.0, 1.0, 1.0, 1.0)
		overlay.add_child(building_icon)
		var col: int = k % building_columns
		var row: int = int(floor(float(k) / float(building_columns)))
		var row_count: int = mini(building_columns, maxi(0, defender_buildings) - row * building_columns)
		var row_width: float = float(maxi(0, row_count - 1)) * building_spacing_x
		var x: float = building_center_x - row_width * 0.5 + float(col) * building_spacing_x
		var y: float = building_base_y - float(row) * building_spacing_y
		building_icon.position = Vector2(x, y)
		building_group.append(building_icon)
	var approach_duration: float = _get_grand_map_engagement_preview_duration(0.22, left_group.size(), right_group.size())
	var tw: Tween = create_tween()
	tw.set_parallel(true)
	for icon3 in left_group:
		tw.tween_property(icon3, "position:x", collide_left.x, approach_duration)
	for icon4 in right_group:
		tw.tween_property(icon4, "position:x", collide_right.x, approach_duration)
	await tw.finished
	var desired_visible_attackers: int = mini(left_group.size(), surviving_attackers) if has_authoritative_combat else 0
	var desired_visible_defenders: int = mini(right_group.size(), preview_defenders_after_troops) if has_authoritative_combat else 0
	if has_authoritative_combat and RunConfig.hyper_auto_battle_speed and defender_boss_hit_results.is_empty():
		# Scale visual losses to the sampled army sizes; strategic losses stay exact.
		var remaining_mutual_losses: int = maxi(0, int(combat_result.get("mutual_troop_losses", 0)) - hyper_skipped_exchanges)
		var remaining_defense_losses: int = 0 if hyper_skipped_exchanges > 0 else maxi(0, int(combat_result.get("defense_strength_losses", 0)))
		if hyper_sampled_preview:
			var actual_attackers_left: int = maxi(0, hyper_remaining_attackers - remaining_mutual_losses - remaining_defense_losses)
			var actual_defenders_left: int = maxi(0, hyper_remaining_defenders - remaining_mutual_losses)
			desired_visible_attackers = clampi(roundi(float(left_group.size()) * float(actual_attackers_left) / float(maxi(1, hyper_remaining_attackers))), 0, left_group.size())
			desired_visible_defenders = clampi(roundi(float(right_group.size()) * float(actual_defenders_left) / float(maxi(1, hyper_remaining_defenders))), 0, right_group.size())
		else:
			desired_visible_attackers = maxi(0, left_group.size() - remaining_mutual_losses - remaining_defense_losses)
			desired_visible_defenders = maxi(0, right_group.size() - remaining_mutual_losses)
	# Deduct explicit defense-strength casualties before troop exchanges if not included in the fast-forward.
	if has_authoritative_combat and hyper_skipped_exchanges == 0:
		var visible_defense_losses: int = mini(maxi(0, int(combat_result.get("defense_strength_losses", 0))), maxi(0, left_group.size() - desired_visible_attackers))
		for _defense_loss in range(visible_defense_losses):
			var blocked_attacker: Node = left_group.pop_back()
			if is_instance_valid(blocked_attacker):
				blocked_attacker.queue_free()
	var exchanged_troops: int = 0
	while left_group.size() > desired_visible_attackers and right_group.size() > desired_visible_defenders:
		var exchange_delay: float = _get_grand_map_engagement_preview_duration(0.045, left_group.size(), right_group.size())
		var l: Node = left_group.pop_back()
		var r: Node = right_group.pop_back()
		if is_instance_valid(l):
			l.queue_free()
		if is_instance_valid(r):
			r.queue_free()
		exchanged_troops += 1
		if defender_boss_hit_index < defender_boss_hit_queue.size() and exchanged_troops % defender_boss_hit_interval == 0 and level_flow != null and level_flow.has_method("replay_grand_map_boss_part_hit_visual_only"):
			var boss_hit_result: Dictionary = defender_boss_hit_queue[defender_boss_hit_index]
			defender_boss_hit_index += 1
			var boss_hit_part: String = String(boss_hit_result.get("part", "")).strip_edges()
			var boss_hit_boss_id: int = int(boss_hit_result.get("boss_id", defending_boss_id))
			if boss_hit_part != "" and boss_hit_boss_id >= 0:
				level_flow.call("replay_grand_map_boss_part_hit_visual_only", boss_hit_part, boss_hit_boss_id, boss_hit_result)
			if bool(boss_hit_result.get("boss_killed", false)):
				defender_boss_defeated_by_preview_hit = true
		await get_tree().create_timer(exchange_delay).timeout
		if defender_boss_defeated_by_preview_hit:
			break
	if has_authoritative_combat:
		# Hyper-speed and asymmetric defense casualties need their own visuals.
		while left_group.size() > desired_visible_attackers:
			var additional_attacker_loss: Node = left_group.pop_back()
			if is_instance_valid(additional_attacker_loss):
				additional_attacker_loss.queue_free()
		while right_group.size() > desired_visible_defenders:
			var additional_defender_loss: Node = right_group.pop_back()
			if is_instance_valid(additional_defender_loss):
				additional_defender_loss.queue_free()
	if defender_boss_defeated_by_preview_hit:
		while right_group.size() > 0:
			var defeated_defender: Node = right_group.pop_back()
			if is_instance_valid(defeated_defender):
				defeated_defender.queue_free()
	while not defender_boss_defeated_by_preview_hit and defender_boss_hit_index < defender_boss_hit_queue.size() and level_flow != null and level_flow.has_method("replay_grand_map_boss_part_hit_visual_only"):
		var remaining_boss_hit_result: Dictionary = defender_boss_hit_queue[defender_boss_hit_index]
		defender_boss_hit_index += 1
		var remaining_boss_hit_part: String = String(remaining_boss_hit_result.get("part", "")).strip_edges()
		var remaining_boss_hit_boss_id: int = int(remaining_boss_hit_result.get("boss_id", defending_boss_id))
		if remaining_boss_hit_part != "" and remaining_boss_hit_boss_id >= 0:
			level_flow.call("replay_grand_map_boss_part_hit_visual_only", remaining_boss_hit_part, remaining_boss_hit_boss_id, remaining_boss_hit_result)
		if bool(remaining_boss_hit_result.get("boss_killed", false)):
			defender_boss_defeated_by_preview_hit = true
			while right_group.size() > 0:
				var remaining_defeated_defender: Node = right_group.pop_back()
				if is_instance_valid(remaining_defeated_defender):
					remaining_defeated_defender.queue_free()
		await get_tree().create_timer(0.045).timeout
	if defender_boss_defeated_by_preview_hit:
		await get_tree().create_timer(0.18).timeout

	if right_group.size() <= 0 and building_group.size() > 0:
		var buildings_to_destroy: int = clampi(defender_buildings - buildings_after, 0, defender_buildings)
		for _destroy_idx in range(buildings_to_destroy):
			if building_group.size() <= 0:
				break
			var b: Node = building_group.pop_back()
			if is_instance_valid(b):
				b.queue_free()
			await get_tree().create_timer(0.055).timeout

	var invaders_cleared_after_hold: bool = false
	if not defender_boss_defeated_by_preview_hit and not will_flip_owner and left_group.size() > 0:
		while left_group.size() > 0:
			var invader: Node = left_group.pop_back()
			if is_instance_valid(invader):
				invader.queue_free()
			await get_tree().create_timer(0.045).timeout
		invaders_cleared_after_hold = true

	if invaders_cleared_after_hold and right_group.size() <= 0 and building_group.size() > 0:
		await get_tree().create_timer(0.12).timeout

	if will_flip_owner:
		_set_auto_engagement_preview_owner_visual(province_id, attacker_fill_color)
		province_overlay.color = attacker_fill_color
		await get_tree().create_timer(0.065).timeout
	overlay.queue_free()
	await get_tree().create_timer(0.04).timeout


func _set_auto_engagement_preview_owner_visual(province_id: int, fill_color: Color) -> void:
	if province_system == null:
		return
	var province_node: Node = province_system.call("get_province_node_by_id", province_id) if province_system.has_method("get_province_node_by_id") else null
	if province_node == null:
		return
	var fill_node: Polygon2D = province_system.call("get_province_fill_node", province_node) if province_system.has_method("get_province_fill_node") else null
	if fill_node != null:
		fill_node.color = fill_color
	var border_node: Line2D = province_system.call("get_province_border_node", province_node) if province_system.has_method("get_province_border_node") else null
	if border_node != null:
		var border_color: Color = province_system.call("get_province_border_line_color", fill_color) if province_system.has_method("get_province_border_line_color") else fill_color.darkened(0.25)
		border_node.default_color = border_color
	if province_system.has_method("_refresh_shared_province_border_overlay"):
		province_system.call("_refresh_shared_province_border_overlay")


func _get_auto_engagement_preview_combatant_color(owner_type: String, faction_id: int) -> Color:
	if owner_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
		return LevelConfig.get_grand_map_engagement_preview_neutral_troop_color()
	if owner_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return LevelConfig.get_friendly_province_fill_color()
	return LevelConfig.get_enemy_faction_color(faction_id)


func _get_auto_engagement_preview_owner_fill_color(province_id: int, owner_type: String, faction_id: int) -> Color:
	if owner_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
		if LevelConfig.PROVINCE_FILL_COLORS.size() > 0:
			return LevelConfig.PROVINCE_FILL_COLORS[maxi(0, province_id) % LevelConfig.PROVINCE_FILL_COLORS.size()]
		return Color(0.78, 0.84, 0.90, 0.55)
	if owner_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return LevelConfig.get_friendly_province_fill_color()
	return LevelConfig.get_enemy_faction_color(faction_id)
