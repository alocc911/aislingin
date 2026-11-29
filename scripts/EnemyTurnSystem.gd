extends RefCounted

const LevelConfig = preload("res://scripts/LevelConfig.gd")
const EngagementResolverScript = preload("res://scripts/EngagementResolver.gd")
const ProvinceHistoryScript = preload("res://scripts/ProvinceHistory.gd")

var _main: Node = null
var _automated_engagement_log_entries: Array[Dictionary] = []
var _pending_boss_attack_pulse_province_ids: Array[int] = []
var _march_phase_conquered_source_locks: Dictionary = {}
var _march_source_lock_turn: int = -1
var _march_diagnostic_records: Array[Dictionary] = []
var _march_diagnostic_tick_counter: int = 0

const MARCH_MIN_ACTION_SCORE: float = 75.0
const MARCH_DECISIVE_SURVIVOR_MARGIN: int = 3
const MARCH_REINFORCE_TARGET_MINIMUM: int = 18
const MARCH_SCORE_JITTER: float = 25.0
const MARCH_DIAGNOSTIC_RECORD_LIMIT: int = 512

func _is_skip_to_end_trace_enabled() -> bool:
	if _main == null:
		return false
	if _main.has_method("_is_skip_to_end_running"):
		return bool(_main.call("_is_skip_to_end_running"))
	return false


func _log_skip_to_end_damage_trace(stage: String, details: String = "") -> void:
	if not _is_skip_to_end_trace_enabled():
		return
	var detail_suffix: String = ""
	if details.strip_edges() != "":
		detail_suffix = " | %s" % details.strip_edges()
	var line: String = "[SkipToEndDamageTrace] %s%s" % [stage, detail_suffix]
	if _main != null and _main.has_method("_append_skip_to_end_trace_line"):
		_main.call("_append_skip_to_end_trace_line", line)
	else:
		print(line)


func _get_boss_system():
	if _main == null:
		return null
	return _main.get("boss_system")


func _get_boss_pending_energy_drain() -> int:
	if _main == null:
		return 0
	if _main.has_meta("boss_pending_energy_drain"):
		return int(_main.get_meta("boss_pending_energy_drain", 0))
	return 0


func _set_boss_pending_energy_drain(value: int) -> void:
	if _main == null:
		return
	_main.set_meta("boss_pending_energy_drain", maxi(0, value))


func _clear_boss_pending_energy_drain() -> void:
	_set_boss_pending_energy_drain(0)


func _add_boss_pending_energy_drain(value: int) -> void:
	if value <= 0:
		return
	_set_boss_pending_energy_drain(_get_boss_pending_energy_drain() + value)


func _is_active_boss_home_destination(destination_id: int) -> bool:
	if destination_id < 0:
		return false
	var boss_system = _get_boss_system()
	if boss_system == null:
		return false
	if boss_system.has_method("get_active_boss_states"):
		var active_states_any: Variant = boss_system.call("get_active_boss_states")
		if active_states_any is Array:
			for state_any in active_states_any:
				if not (state_any is Dictionary):
					continue
				if int((state_any as Dictionary).get("home_province_id", -1)) == destination_id:
					return true
	# Fallback for older boss-system variants that may not expose active states directly.
	# Only trust explicit per-home active checks to avoid treating generic boss-faction
	# provinces as active boss homes.
	if boss_system.has_method("get_boss_id_for_home_province_id"):
		var boss_id_for_home: int = int(boss_system.call("get_boss_id_for_home_province_id", destination_id))
		if boss_id_for_home >= 0:
			if boss_system.has_method("is_boss_active"):
				return bool(boss_system.call("is_boss_active", boss_id_for_home))
			return true
	if boss_system.has_method("is_boss_active") and not bool(boss_system.call("is_boss_active")):
		return false
	return false


func _has_friendly_boss_at(province_id: int) -> bool:
	var boss_system = _get_boss_system()
	return boss_system != null and boss_system.has_method("get_friendly_boss_id_at_province") and int(boss_system.get_friendly_boss_id_at_province(province_id)) >= 0


func _sync_friendly_boss_garrison(province_state: Dictionary) -> void:
	if _has_friendly_boss_at(int(province_state.get("id", -1))):
		_get_boss_system().sync_friendly_boss_garrison_from_display(province_state)


func _is_friendly_boss_home_destination(destination_id: int) -> bool:
	if destination_id < 0:
		return false
	var boss_system = _get_boss_system()
	if boss_system == null or not boss_system.has_method("is_friendly_boss_home_province_id"):
		return false
	return bool(boss_system.call("is_friendly_boss_home_province_id", destination_id))


func _is_friendly_boss_faction_id(faction_id: int) -> bool:
	var boss_system = _get_boss_system()
	if boss_system == null or not boss_system.has_method("is_friendly_boss_faction_id"):
		return false
	return bool(boss_system.call("is_friendly_boss_faction_id", faction_id))


func _is_friendly_boss_province_state(province_state: Dictionary) -> bool:
	if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_ENEMY:
		return false
	return _is_friendly_boss_faction_id(_get_state_faction_id(province_state))


func _get_active_friendly_boss_id() -> int:
	var boss_system = _get_boss_system()
	if boss_system == null or not boss_system.has_method("get_active_boss_states"):
		return -1
	var active_states_any: Variant = boss_system.get_active_boss_states()
	if not (active_states_any is Array):
		return -1
	var fallback_boss_id: int = -1
	var friendly_faction_id: int = -1
	if boss_system.has_method("get_friendly_boss_faction_id"):
		friendly_faction_id = int(boss_system.get_friendly_boss_faction_id())
	for state_any in active_states_any:
		if not (state_any is Dictionary):
			continue
		var boss_state: Dictionary = state_any
		if bool(boss_state.get("is_friendly_boss", false)):
			return int(boss_state.get("boss_id", -1))
		if fallback_boss_id < 0 and friendly_faction_id != -1 and int(boss_state.get("boss_faction_id", 0)) == friendly_faction_id:
			fallback_boss_id = int(boss_state.get("boss_id", -1))
	return fallback_boss_id


func _collect_active_boss_home_debug_rows() -> Array[String]:
	var rows: Array[String] = []
	var boss_system = _get_boss_system()
	if boss_system == null or not boss_system.has_method("get_active_boss_states"):
		return rows
	var active_states_any: Variant = boss_system.get_active_boss_states()
	if not (active_states_any is Array):
		return rows
	for state_any in active_states_any:
		if not (state_any is Dictionary):
			continue
		var state: Dictionary = state_any
		var boss_id: int = int(state.get("boss_id", -1))
		var is_friendly: bool = bool(state.get("is_friendly_boss", false))
		var faction_id: int = int(state.get("boss_faction_id", -1))
		var home_id: int = int(state.get("home_province_id", -1))
		var current_id: int = int(state.get("current_province_id", -1))
		rows.append("id=%d friendly=%s faction=%d home=%s current=%s alive=%s" % [
			boss_id,
			str(is_friendly),
			faction_id,
			_format_province_label(home_id),
			_format_province_label(current_id),
			str(bool(state.get("is_alive", true)))
		])
	return rows


func _is_enemy_boss_faction_province_state(province_state: Dictionary) -> bool:
	if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_ENEMY:
		return false
	if _is_friendly_boss_province_state(province_state):
		return false
	return _is_boss_faction_id(_get_state_faction_id(province_state))


func _resolve_boss_home_arrival(destination_id: int, moving_troops: int, source_type: String, source_faction: int, source_id: int, province_label: String, source_province_text: String, attacker_label: String) -> bool:
	if moving_troops <= 0:
		return false
	var boss_system = _get_boss_system()
	if boss_system == null:
		return false
	if _is_friendly_boss_home_destination(destination_id):
		var destination_index: int = -1
		if _main != null and _main.province_system != null:
			destination_index = int(_main.province_system.find_persistence_index_by_id(destination_id))
		var defender_troops: int = 0
		var defender_after: int = 0
		var attacker_after: int = moving_troops
		var mutual_losses: int = 0
		var boss_damage_result: Dictionary = {}
		var home_boss_id_for_destination: int = -1
		var boss_present_at_home: bool = false
		if boss_system.has_method("get_boss_id_for_home_province_id"):
			home_boss_id_for_destination = int(boss_system.call("get_boss_id_for_home_province_id", destination_id))
		var has_active_friendly_boss_for_home: bool = false
		if home_boss_id_for_destination >= 0:
			if boss_system.has_method("is_boss_active"):
				has_active_friendly_boss_for_home = bool(boss_system.call("is_boss_active", home_boss_id_for_destination))
			else:
				has_active_friendly_boss_for_home = true
		if not has_active_friendly_boss_for_home:
			# If no live friendly boss is currently associated with this home province,
			# do not resolve this arrival as a friendly-boss-home clash.
			# Fall back to normal province resolution so stale faction/home markers cannot
			# fabricate "Friendly Boss" mutual-loss combat.
			return false
		if home_boss_id_for_destination >= 0:
			var boss_current_province_id_for_home: int = destination_id
			if boss_system.has_method("get_boss_current_province_id"):
				boss_current_province_id_for_home = int(boss_system.call("get_boss_current_province_id", home_boss_id_for_destination))
			boss_present_at_home = boss_current_province_id_for_home == destination_id
		if destination_index >= 0:
			var destination_state: Dictionary = _main._province_persistence[destination_index]
			defender_troops = maxi(0, int(destination_state.get("remaining_troops", 0)))
			mutual_losses = mini(defender_troops, moving_troops)
			defender_after = defender_troops - mutual_losses
			if mutual_losses > 0 and boss_present_at_home and boss_system.has_method("apply_friendly_boss_shared_troop_result"):
				boss_damage_result = boss_system.apply_friendly_boss_shared_troop_result(destination_state, defender_troops, defender_after)
				defender_after = maxi(0, int(boss_damage_result.get("remaining_troops", defender_after)))
			destination_state["remaining_troops"] = defender_after
		attacker_after = moving_troops - mutual_losses
		var line: String = "%s moved %d troops from %s into %s (Friendly Boss)." % [
			attacker_label,
			moving_troops,
			source_province_text,
			province_label
		]
		if attacker_after <= 0:
			line += " Both sides lost %d troop%s and the invasion ended." % [mutual_losses, "" if mutual_losses == 1 else "s"]
		elif defender_after <= 0:
			line += " The friendly boss home province was conquered."
			if destination_index >= 0:
				var destination_state: Dictionary = _main._province_persistence[destination_index]
				var conquered_counts: Dictionary = _get_conquered_province_counts(LevelConfig.PROVINCE_TYPE_ENEMY, destination_state)
				if _main.province_system != null:
					_main.province_system.reset_construction_on_owner_change(destination_state, String(destination_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)), LevelConfig.PROVINCE_TYPE_ENEMY)
				destination_state["type"] = LevelConfig.PROVINCE_TYPE_ENEMY
				destination_state["remaining_troops"] = _get_enemy_conquest_resulting_troops(attacker_after)
				destination_state["remaining_buildings"] = _sync_typed_buildings_to_combat_count(destination_state, int(conquered_counts.get("remaining_buildings", 0)))
				destination_state["invading_troops"] = 0
				destination_state["faction_id"] = _normalize_enemy_faction_id(source_faction)
				destination_state["is_boss_home"] = false
				destination_state["is_friendly_boss_province"] = false
				if _main.province_system != null:
					_main.province_system.ensure_minimum_conquest_farm(destination_state)
				_clear_capture_source_for_province(destination_id)
			# The shared-pool accounting helper already eliminates a depleted friendly boss.
		_append_automated_engagement_log_with_priority(line, 98)
		if boss_system.has_method("append_turn_log_line"):
			boss_system.call("append_turn_log_line", line)
		return true
	var energy_drain: int = int(boss_system.call("get_energy_drain_from_arriving_troops", moving_troops))
	_add_boss_pending_energy_drain(energy_drain)
	var line_template: String = "%s moved %d troops from %s into %s (Boss). The troops struck the boss"
	if energy_drain > 0:
		line_template += ", draining %d energy." % energy_drain
	else:
		line_template += ", but did not drain any energy."
	var line: String = line_template % [
		attacker_label,
		moving_troops,
		source_province_text,
		province_label
	]
	_append_automated_engagement_log_with_priority(line, 98)
	if boss_system.has_method("append_turn_log_line"):
		boss_system.call("append_turn_log_line", line)
	return true


func _resolve_enemy_boss_home_assault_from_friendly(destination_id: int, moving_troops: int, source_id: int, province_label: String, source_province_text: String) -> bool:
	return _resolve_enemy_boss_home_assault(destination_id, moving_troops, LevelConfig.PROVINCE_TYPE_FRIENDLY, 0, source_id, province_label, source_province_text)

func _resolve_enemy_boss_home_assault_from_enemy(destination_id: int, moving_troops: int, source_faction: int, source_id: int, province_label: String, source_province_text: String) -> bool:
	return _resolve_enemy_boss_home_assault(destination_id, moving_troops, LevelConfig.PROVINCE_TYPE_ENEMY, source_faction, source_id, province_label, source_province_text)


func _resolve_enemy_boss_home_assault(destination_id: int, moving_troops: int, source_type: String, source_faction: int, source_id: int, province_label: String, source_province_text: String) -> bool:
	if moving_troops <= 0 or _main == null or _main.province_system == null:
		return false
	var boss_system = _get_boss_system()
	if boss_system == null:
		return false
	var idx: int = _main.province_system.find_persistence_index_by_id(destination_id)
	if idx < 0:
		return false
	var home_state: Dictionary = _main._province_persistence[idx]
	var boss_id: int = int(boss_system.get_boss_id_for_home_province_id(destination_id))
	if boss_id < 0:
		return false
	var before: Dictionary = ProvinceHistoryScript.snapshot(home_state)
	var original_type: String = String(home_state.get("type", LevelConfig.PROVINCE_TYPE_ENEMY))
	var original_faction: int = int(home_state.get("faction_id", 0))
	var original_garrison: int = maxi(0, int(home_state.get("remaining_troops", 0)))
	var original_buildings: int = maxi(0, int(home_state.get("remaining_buildings", 0)))
	# Capture the friendly invader before boss death removes this home's active
	# boss identity. It must remain pending if the enemy boss survives.
	var pending_friendly_boss_id: int = -1
	if bool(home_state.get("friendly_boss_invasion_pending", false)):
		var candidate_id: int = int(home_state.get("friendly_boss_invader_id", -1))
		if candidate_id >= 0 and boss_system.is_boss_active(candidate_id) and boss_system.is_friendly_boss(candidate_id) and int(boss_system.get_boss_current_province_id(candidate_id)) == destination_id:
			pending_friendly_boss_id = candidate_id
	var boss_before: int = maxi(0, int(boss_system.get_boss_home_troop_count(boss_id)))
	var boss_losses: int = mini(moving_troops, boss_before)
	var boss_loss_result: Dictionary = {}
	if boss_losses > 0:
		var rng: RandomNumberGenerator = _make_boss_turn_rng()
		rng.seed += maxi(0, destination_id) * 263 + maxi(0, source_id) * 97 + maxi(0, moving_troops) * 17
		boss_system.set_enemy_boss_conquest_callback_suppressed(true)
		boss_loss_result = boss_system.apply_home_province_troop_losses_for_home_province_id(boss_losses, rng, destination_id)
		boss_system.set_enemy_boss_conquest_callback_suppressed(false)
	var boss_after: int = maxi(0, int(boss_system.get_boss_home_troop_count(boss_id)))
	if boss_after <= 0 and boss_system.is_boss_active(boss_id):
		boss_system.set_enemy_boss_conquest_callback_suppressed(true)
		boss_system.mark_boss_dead(boss_id)
		boss_system.set_enemy_boss_conquest_callback_suppressed(false)
	var boss_killed: bool = not boss_system.is_boss_active(boss_id)
	var attackers_left: int = maxi(0, moving_troops - boss_losses)
	var troops_after: int = original_garrison
	var buildings_after: int = original_buildings
	var combat_result: Dictionary = {}
	var conquered: bool = false
	# The boss absorbs casualties first. Only survivors fight the independent
	# garrison, trap defenses and buildings through normal automated combat.
	if boss_killed and attackers_left > 0:
		var defense_strength: int = _main.province_system.get_province_defense_strength(home_state)
		combat_result = EngagementResolverScript.calculate_automated_combat(attackers_left, original_garrison, defense_strength, original_buildings, _get_march_building_damage_troops_per_point())
		troops_after = maxi(0, int(combat_result.get("defenders_remaining", original_garrison)))
		buildings_after = maxi(0, int(combat_result.get("buildings_remaining", original_buildings)))
		conquered = bool(combat_result.get("conquered", false))
	# Show the boss engagement separately from any subsequent garrison combat.
	if _main.has_method("render_auto_engagement_preview"):
		_main.call("render_auto_engagement_preview", destination_id, moving_troops, boss_before, _normalize_enemy_faction_id(source_faction) if source_type == LevelConfig.PROVINCE_TYPE_ENEMY else 0, original_faction, 0, source_type, original_type, boss_loss_result.get("hit_results", []), boss_id, true)
		if boss_killed and attackers_left > 0:
			_main.call("render_auto_engagement_preview", destination_id, attackers_left, original_garrison, _normalize_enemy_faction_id(source_faction) if source_type == LevelConfig.PROVINCE_TYPE_ENEMY else 0, original_faction, original_buildings, source_type, original_type, [], -1, true, combat_result)
	if conquered:
		var target_type: String = LevelConfig.PROVINCE_TYPE_FRIENDLY if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY or _is_friendly_boss_faction_id(source_faction) else LevelConfig.PROVINCE_TYPE_ENEMY
		var target_faction: int = source_faction if _is_friendly_boss_faction_id(source_faction) else (0 if target_type == LevelConfig.PROVINCE_TYPE_FRIENDLY else _normalize_enemy_faction_id(source_faction))
		_main.province_system.reset_construction_on_owner_change(home_state, original_type, target_type)
		home_state["type"] = target_type
		home_state["faction_id"] = target_faction
		home_state["remaining_troops"] = _get_friendly_march_conquest_resulting_troops(int(combat_result.get("attackers_remaining", 0))) if target_type == LevelConfig.PROVINCE_TYPE_FRIENDLY else _get_enemy_conquest_resulting_troops(int(combat_result.get("attackers_remaining", 0)))
		_main.province_system.clear_typed_buildings(home_state)
		_main.province_system.ensure_minimum_conquest_farm(home_state)
		home_state["is_boss_home"] = false
		home_state["boss_defeated_home_pending_capture"] = false
		home_state["is_friendly_boss_province"] = _is_friendly_boss_faction_id(target_faction)
		_clear_invading_source_ids(home_state)
		_clear_capture_source_for_province(destination_id)
		_march_phase_conquered_source_locks[destination_id] = true
		if _main.has_method("mark_province_troop_destination_locked"):
			_main.call("mark_province_troop_destination_locked", destination_id)
	else:
		home_state["remaining_troops"] = troops_after
		if buildings_after < original_buildings:
			_sync_typed_buildings_to_combat_count(home_state, buildings_after)
		home_state["is_boss_home"] = not boss_killed
		if boss_killed:
			home_state["boss_defeated_home_pending_capture"] = true
	# A troop march only advances the pending friendly boss if it killed the
	# defending boss. Player conquest makes the friendly boss a peaceful
	# resident; otherwise it immediately fights the surviving garrison.
	var friendly_followup: Dictionary = {}
	if boss_killed and pending_friendly_boss_id >= 0:
		friendly_followup = _resolve_friendly_boss_after_enemy_home_march(home_state, destination_id, pending_friendly_boss_id, conquered and (source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY or _is_friendly_boss_faction_id(source_faction)))
	var boss_hits: int = int(boss_loss_result.get("hitpoints_removed", 0))
	var final_outcome: String = "province conquered by marching troops" if conquered else "province held"
	if not friendly_followup.is_empty():
		final_outcome += "; friendly boss: %s" % String(friendly_followup.get("outcome", "unknown"))
	var battle_note: String = "Boss %d -> %d troops (HP lost %d); ordinary garrison %d -> %d; buildings %d -> %d; attackers %d -> %d; %s." % [
		boss_before, boss_after, boss_hits, original_garrison, int(home_state.get("remaining_troops", 0)), original_buildings, int(home_state.get("remaining_buildings", 0)), moving_troops, int(combat_result.get("attackers_remaining", attackers_left)), final_outcome
	]
	if _main.has_method("_record_province_history_change"):
		_main.call("_record_province_history_change", home_state, before, "Enemy boss home assault", battle_note)
	_append_automated_engagement_log_with_priority("%s: %s (from %s)" % [province_label, battle_note, source_province_text], 1)
	return true

# After a player-side march kills an enemy boss, settle the friendly invader
# against the *remaining garrison*, not the dead boss or its buildings.
# This is separate from the ordinary pending boss-vs-boss duel.
func _resolve_friendly_boss_after_enemy_home_march(province_state: Dictionary, province_id: int, friendly_boss_id: int, player_conquered: bool) -> Dictionary:
	var result: Dictionary = {"outcome": "invalid", "friendly_before": 0, "friendly_after": 0, "garrison_before": maxi(0, int(province_state.get("remaining_troops", 0))), "garrison_after": maxi(0, int(province_state.get("remaining_troops", 0)))}
	var boss_system = _get_boss_system()
	if boss_system == null or friendly_boss_id < 0:
		return result
	if not boss_system.is_boss_active(friendly_boss_id):
		_clear_friendly_boss_pending_fields(province_state)
		return result
	var friendly_before: int = maxi(0, int(boss_system.get_boss_home_troop_count(friendly_boss_id)))
	result["friendly_before"] = friendly_before
	if friendly_before <= 0:
		_clear_friendly_boss_pending_fields(province_state)
		boss_system.mark_boss_dead(friendly_boss_id)
		result["outcome"] = "friendly boss eliminated"
		return result
	_clear_friendly_boss_pending_fields(province_state)
	if player_conquered:
		# The player's march earned ownership and its normal building result.
		# Friendly boss troops are displayed here but remain a separate pool.
		var player_garrison: int = maxi(0, int(province_state.get("remaining_troops", 0)))
		province_state["friendly_boss_base_troops"] = player_garrison
		province_state["friendly_boss_resident_id"] = friendly_boss_id
		province_state["remaining_troops"] = player_garrison + friendly_before
		result["friendly_after"] = friendly_before
		result["garrison_after"] = player_garrison
		result["outcome"] = "peaceful occupation after player conquest"
	else:
		var defending_garrison: int = maxi(0, int(province_state.get("remaining_troops", 0)))
		var losses: int = mini(defending_garrison, friendly_before)
		var friendly_after: int = friendly_before
		if losses > 0:
			friendly_after = maxi(0, int(boss_system.apply_nonlethal_home_troop_losses(losses, friendly_boss_id)))
		province_state["remaining_troops"] = defending_garrison - losses
		province_state["friendly_boss_resident_id"] = -1
		province_state["friendly_boss_base_troops"] = 0
		result["garrison_before"] = defending_garrison
		result["garrison_after"] = defending_garrison - losses
		result["friendly_after"] = friendly_after
		if friendly_after <= 0:
			# Includes a tie: zero surviving boss troops cannot conquer even if
			# the ordinary garrison has also been eliminated.
			boss_system.mark_boss_dead(friendly_boss_id)
			result["outcome"] = "friendly boss died; enemy garrison held" if defending_garrison > losses else "both armies eliminated; no conquest"
		elif defending_garrison > losses:
			# Defensive safeguard: no conquest while any garrison survives.
			result["outcome"] = "enemy garrison held"
		else:
			# Friendly-boss conquest ignores all remaining buildings, destroys
			# the former province economy, and seeds the three basic buildings.
			_main.province_system.reset_construction_on_owner_change(province_state, String(province_state.get("type", LevelConfig.PROVINCE_TYPE_ENEMY)), LevelConfig.PROVINCE_TYPE_FRIENDLY)
			province_state["type"] = LevelConfig.PROVINCE_TYPE_FRIENDLY
			province_state["faction_id"] = int(boss_system.get_friendly_boss_faction_id())
			province_state["is_boss_home"] = false
			province_state["boss_defeated_home_pending_capture"] = false
			province_state["is_friendly_boss_province"] = true
			province_state["friendly_boss_resident_id"] = friendly_boss_id
			province_state["remaining_troops"] = friendly_after
			_main.province_system.seed_basic_conquest_buildings(province_state)
			_clear_invading_source_ids(province_state)
			_clear_capture_source_for_province(province_id)
			_march_phase_conquered_source_locks[province_id] = true
			if _main.has_method("mark_province_troop_destination_locked"):
				_main.call("mark_province_troop_destination_locked", province_id)
			result["outcome"] = "friendly boss conquered remaining garrison"
	_append_automated_engagement_log_with_priority("Friendly boss follow-up at %s: %s; boss %d -> %d, garrison %d -> %d, buildings=%d." % [
		_format_province_label(province_id), String(result["outcome"]), friendly_before,
		int(result["friendly_after"]), int(result["garrison_before"]), int(result["garrison_after"]),
		int(province_state.get("remaining_buildings", 0))
	], 98)
	if _main.has_method("_record_province_history_event"):
		_main.call("_record_province_history_event", province_state, "boss", "Friendly boss post-march resolution", "After the troop march killed the enemy boss: %s. Friendly troops %d -> %d; remaining garrison %d -> %d." % [
			String(result["outcome"]), friendly_before, int(result["friendly_after"]),
			int(result["garrison_before"]), int(result["garrison_after"])
		])
	return result


func _make_boss_turn_rng() -> RandomNumberGenerator:
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	var base_seed: int = 1
	if _main != null:
		base_seed = maxi(1, int(_main.get("map_seed")))
		base_seed += maxi(0, int(_main.get("turn_number"))) * 7919
		base_seed += _get_boss_pending_energy_drain() * 131
	rng.seed = int(base_seed)
	return rng

func _spawn_boss_caltrops_for_surviving_limbs(rng: RandomNumberGenerator) -> void:
	if _main == null or rng == null:
		return
	if not bool(LevelConfig.get_boss_caltrops_enabled()):
		return
	if _main.province_system == null or not _main.province_system.has_method("spawn_boss_caltrops"):
		return

	var boss_system = _get_boss_system()
	if boss_system == null or not bool(boss_system.call("is_boss_active")):
		return

	var surviving_limbs: int = int(boss_system.call("count_surviving_arms")) + int(boss_system.call("count_surviving_legs"))
	var per_limb_spawn_count: int = int(LevelConfig.get_boss_caltrops_per_surviving_limb())
	var province_spawn_count: int = maxi(0, surviving_limbs) * maxi(0, per_limb_spawn_count)
	if province_spawn_count <= 0:
		return

	var spawned_any: Variant = _main.province_system.call("spawn_boss_caltrops", province_spawn_count, rng)
	var spawned: Array = []
	if spawned_any is Array:
		spawned = spawned_any
	if spawned.is_empty():
		return

	var touched_provinces: Dictionary = {}
	for entry_any in spawned:
		if not (entry_any is Dictionary):
			continue
		var entry: Dictionary = entry_any
		touched_provinces[int(entry.get("province_id", -1))] = true

	_append_automated_engagement_log_with_priority("Boss scattered %d caltrop%s across %d province%s." % [
		spawned.size(),
		"" if spawned.size() == 1 else "s",
		touched_provinces.size(),
		"" if touched_provinces.size() == 1 else "s"
	], 98)

	if _main.province_system.has_method("apply_persistence_to_province_visuals"):
		_apply_province_visuals_if_preview_idle()


func _spawn_friendly_boss_caltrops(rng: RandomNumberGenerator) -> void:
	if _main == null or rng == null or _main.province_system == null:
		return
	if not _main.province_system.has_method("spawn_friendly_boss_caltrops"):
		return
	if _get_active_friendly_boss_id() < 0:
		return
	var spawn_count: int = int(LevelConfig.get_friendly_boss_caltrops_per_turn())
	if spawn_count <= 0:
		return
	var spawned_any: Variant = _main.province_system.call("spawn_friendly_boss_caltrops", spawn_count, rng)
	if not (spawned_any is Array):
		return
	if (spawned_any as Array).is_empty():
		return
	if _main.province_system.has_method("apply_persistence_to_province_visuals"):
		_apply_province_visuals_if_preview_idle()


func _get_boss_extra_recruit_per_province() -> int:
	var boss_system = _get_boss_system()
	if boss_system == null:
		return 0
	if not bool(boss_system.call("is_boss_active")):
		return 0
	var arms_alive: int = int(boss_system.call("count_surviving_arms"))
	var legs_alive: int = int(boss_system.call("count_surviving_legs"))
	return maxi(0, 2 * (arms_alive + legs_alive))


func _run_boss_turn_phase() -> void:
	if not LevelConfig.BOSS_SPECIAL_ATTACKS_ENABLED:
		var passive_boss_system = _get_boss_system()
		if passive_boss_system != null and passive_boss_system.has_method("clear_turn_energy"):
			passive_boss_system.call("clear_turn_energy")
		_clear_boss_pending_energy_drain()
		return
	var boss_system = _get_boss_system()
	if _main == null or boss_system == null:
		_clear_boss_pending_energy_drain()
		return
	if not bool(boss_system.call("is_boss_active")):
		_clear_boss_pending_energy_drain()
		return

	var pending_energy_drain: int = _get_boss_pending_energy_drain()
	var rng: RandomNumberGenerator = _make_boss_turn_rng()
	var plan: Dictionary = boss_system.call("build_boss_turn_plan", _main._province_persistence, rng, pending_energy_drain)
	var applied: Dictionary = boss_system.call("apply_boss_turn_plan", _main._province_persistence, plan)
	_spawn_boss_caltrops_for_surviving_limbs(rng)
	_spawn_friendly_boss_caltrops(rng)

	var energy_generated: int = int(applied.get("energy_generated", plan.get("energy_generated", 0)))
	var energy_drained: int = int(applied.get("energy_drained", plan.get("energy_drained", pending_energy_drain)))
	var energy_spent: int = int(applied.get("energy_spent", plan.get("energy_spent", 0)))
	var energy_remaining: int = int(applied.get("energy_remaining", plan.get("energy_remaining", 0)))
	_append_automated_engagement_log_with_priority("Boss generated %d energy, lost %d to incoming troops, spent %d, and ended with %d unused." % [
		energy_generated,
		energy_drained,
		energy_spent,
		energy_remaining
	], 98)

	var raw_results: Variant = applied.get("results", [])
	var attacked_province_ids: Array[int] = []
	if raw_results is Array:
		for result_any in raw_results:
			var result: Dictionary = result_any
			var province_id: int = int(result.get("province_id", -1))
			var province_label: String = _format_province_label(province_id)
			var attack_type: String = String(result.get("attack_type", ""))
			var applied_damage: int = int(result.get("applied_damage", 0))
			if province_id >= 0 and (attack_type == "punch" or attack_type == "kick") and not attacked_province_ids.has(province_id):
				attacked_province_ids.append(province_id)
			if (attack_type == "punch" or attack_type == "kick") and applied_damage > 0 and _main.has_method("_record_province_history_event") and _main.province_system != null:
				var attacked_idx: int = int(_main.province_system.find_persistence_index_by_id(province_id))
				if attacked_idx >= 0:
					_main.call("_record_province_history_event", _main._province_persistence[attacked_idx], "battle", "Boss attack", "Boss %s dealt %d %s of damage." % [attack_type, applied_damage, "troops" if attack_type == "punch" else "buildings"])
			if attack_type == "punch":
				_append_automated_engagement_log_with_priority("Boss punched %s and killed %d troop%s." % [
					province_label,
					applied_damage,
					"" if applied_damage == 1 else "s"
				], 98)
			elif attack_type == "kick":
				_append_automated_engagement_log_with_priority("Boss kicked %s and destroyed %d building%s." % [
					province_label,
					applied_damage,
					"" if applied_damage == 1 else "s"
				], 98)

	_clear_boss_pending_energy_drain()
	for province_id in attacked_province_ids:
		_record_boss_attack_pulse_province_id(province_id)
	resolve_destroyed_enemy_provinces()
	if _main.province_system != null:
		_apply_province_visuals_if_preview_idle()
		if _main.province_system.has_method("flash_province_faction_fill_if_visible"):
			for province_id in attacked_province_ids:
				_main.province_system.call("flash_province_faction_fill_if_visible", province_id)


func setup(main_node: Node) -> void:
	_main = main_node
	_pending_boss_attack_pulse_province_ids.clear()


func _record_boss_attack_pulse_province_id(province_id: int) -> void:
	if province_id < 0:
		return
	if _pending_boss_attack_pulse_province_ids.has(province_id):
		return
	_pending_boss_attack_pulse_province_ids.append(province_id)


func _consume_pending_boss_attack_pulse_province_ids() -> Array[int]:
	var out: Array[int] = _pending_boss_attack_pulse_province_ids.duplicate()
	_pending_boss_attack_pulse_province_ids.clear()
	return out


func play_pending_boss_attack_province_pulses() -> void:
	if _main == null or _main.province_system == null:
		_pending_boss_attack_pulse_province_ids.clear()
		return
	if not _main.province_system.has_method("play_boss_attack_province_opacity_pulses"):
		_pending_boss_attack_pulse_province_ids.clear()
		return
	var pending_pulse_ids: Array[int] = _consume_pending_boss_attack_pulse_province_ids()
	if pending_pulse_ids.is_empty():
		return
	_main.province_system.call("play_boss_attack_province_opacity_pulses", pending_pulse_ids)


func clear_automated_engagement_log() -> void:
	_automated_engagement_log_entries.clear()
	_pending_boss_attack_pulse_province_ids.clear()


func get_automated_engagement_log_lines() -> Array[String]:
	# Same stable priority order (0, 1, 2, 3, other), with one input scan.
	var p0: Array[String] = []
	var p1: Array[String] = []
	var p2: Array[String] = []
	var p3: Array[String] = []
	var other: Array[String] = []
	for entry in _automated_engagement_log_entries:
		var line: String = String(entry.get("line", ""))
		match int(entry.get("priority", 99)):
			0:
				p0.append(line)
			1:
				p1.append(line)
			2:
				p2.append(line)
			3:
				p3.append(line)
			_:
				other.append(line)
	var lines: Array[String] = []
	lines.append_array(p0)
	lines.append_array(p1)
	lines.append_array(p2)
	lines.append_array(p3)
	lines.append_array(other)
	return lines


func _join_lines(lines: Array[String]) -> String:
	if lines.is_empty():
		return ""
	var result: String = ""
	for i in range(lines.size()):
		if i > 0:
			result += "\n"
		result += lines[i]
	return result


func build_automated_engagement_status_text(base_status_text: String = "") -> String:
	var lines: Array[String] = []
	var trimmed_base: String = base_status_text.strip_edges()
	if trimmed_base != "":
		lines.append(trimmed_base)

	var ordered_log_lines: Array[String] = get_automated_engagement_log_lines()
	if ordered_log_lines.is_empty():
		lines.append("No automated engagements since your last shot.")
	else:
		lines.append("Automated engagements since your last shot:")
		for line in ordered_log_lines:
			lines.append(line)

	return _join_lines(lines)


func _append_automated_engagement_log(line: String) -> void:
	_append_automated_engagement_log_with_priority(line, 99)


func _append_automated_engagement_log_with_priority(line: String, priority: int) -> void:
	var trimmed: String = line.strip_edges()
	if trimmed == "":
		return
	_automated_engagement_log_entries.append({
		"priority": priority,
		"line": trimmed
	})


func get_march_diagnostic_records() -> Array[Dictionary]:
	return _march_diagnostic_records.duplicate(true)


func clear_march_diagnostic_records() -> void:
	_march_diagnostic_records.clear()
	_march_diagnostic_tick_counter = 0


func _append_march_diagnostic_record(record: Dictionary) -> void:
	_march_diagnostic_tick_counter += 1
	record["tick_id"] = _march_diagnostic_tick_counter
	if _main != null:
		record["turn"] = int(_main.get("turn_number"))
		record["phase"] = String(_main.get("_current_phase"))
	record["ts_utc"] = Time.get_datetime_string_from_system(true, true)
	_march_diagnostic_records.append(record.duplicate(true))
	if _march_diagnostic_records.size() > MARCH_DIAGNOSTIC_RECORD_LIMIT:
		_march_diagnostic_records.remove_at(0)


func _get_automated_engagement_log_priority(source_type: String, destination_type: String) -> int:
	if destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return 0
	if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and destination_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		return 1
	if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and destination_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
		return 2
	if source_type == LevelConfig.PROVINCE_TYPE_ENEMY and destination_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
		return 3
	return 99


func _normalize_enemy_faction_id(faction_id: int) -> int:
	if faction_id > 0:
		return faction_id
	return LevelConfig.ENEMY_FACTION_DEFAULT

func _get_initial_province_counts(province_type: String, province_state: Dictionary = {}) -> Dictionary:
	var province_system = _get_capture_source_province_system()
	if province_system != null and province_system.has_method("get_initial_province_counts"):
		var counts_any: Variant = province_system.call("get_initial_province_counts", province_type)
		if counts_any is Dictionary:
			var counts: Dictionary = counts_any
			if province_state != null and not province_state.is_empty():
				counts["remaining_buildings"] = _clamp_buildings_to_province_cap(province_state, int(counts.get("remaining_buildings", 0)))
			return counts
	return {
		"remaining_troops": LevelConfig.get_initial_province_troops(province_type),
		"remaining_buildings": _clamp_buildings_to_province_cap(province_state, LevelConfig.get_initial_province_buildings(province_type))
	}


func _get_conquered_province_counts(province_type: String, province_state: Dictionary = {}) -> Dictionary:
	var province_system = _get_capture_source_province_system()
	if province_system != null and province_system.has_method("get_conquered_province_counts"):
		var counts_any: Variant = province_system.call("get_conquered_province_counts", province_type, province_state)
		if counts_any is Dictionary:
			return counts_any
	return {
		"remaining_troops": LevelConfig.get_conquered_province_troops(province_type),
		"remaining_buildings": _clamp_buildings_to_province_cap(province_state, LevelConfig.get_conquered_province_buildings(province_type))
	}


func _get_enemy_conquest_resulting_troops(surviving_attackers: int) -> int:
	return maxi(0, int(surviving_attackers))

func _get_friendly_march_conquest_resulting_troops(surviving_attackers: int) -> int:
	return maxi(0, int(surviving_attackers) + LevelConfig.get_runtime_friendly_march_bonus_troops())


func _get_province_building_capacity(province_state: Dictionary) -> int:
	var province_system = _get_capture_source_province_system()
	if province_system != null and province_system.has_method("get_province_building_capacity"):
		return maxi(0, int(province_system.call("get_province_building_capacity", province_state)))
	return maxi(0, int(LevelConfig.PROVINCE_BUILDING_CAP))


func _clamp_buildings_to_province_cap(province_state: Dictionary, building_count: int) -> int:
	return clampi(int(building_count), 0, _get_province_building_capacity(province_state))


func _sync_typed_buildings_to_combat_count(province_state: Dictionary, building_count: int, record_combat_damage: bool = false) -> int:
	var province_system = _get_capture_source_province_system()
	var target_count: int = _clamp_buildings_to_province_cap(province_state, building_count)
	if province_system != null and province_system.has_method("set_typed_building_count_ceiling"):
		return int(province_system.call("set_typed_building_count_ceiling", province_state, target_count, record_combat_damage))
	province_state["remaining_buildings"] = target_count
	return target_count


func _get_capture_source_province_system():
	if _main == null:
		return null
	return _main.province_system


func _clear_capture_source_for_province(province_id: int) -> void:
	if province_id < 0:
		return
	var province_system = _get_capture_source_province_system()
	if province_system != null and province_system.has_method("clear_province_capture_source_by_id"):
		province_system.clear_province_capture_source_by_id(province_id)


func _mark_province_captured_by_friendly_march(province_id: int) -> void:
	if province_id < 0:
		return
	var province_system = _get_capture_source_province_system()
	if province_system != null and province_system.has_method("mark_province_captured_by_friendly_march"):
		province_system.mark_province_captured_by_friendly_march(province_id)


func _update_capture_source_after_owner_change(province_id: int, previous_type: String, previous_faction: int, final_type: String, final_faction: int, source_type: String) -> void:
	if province_id < 0:
		return
	if not _did_owner_change(previous_type, previous_faction, final_type, final_faction):
		return
	if final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		_mark_province_captured_by_friendly_march(province_id)
	else:
		_clear_capture_source_for_province(province_id)


func _set_enemy_control(province_state: Dictionary, troops: int, faction_id: int) -> void:
	var previous_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	var same_enemy_owner: bool = previous_type == LevelConfig.PROVINCE_TYPE_ENEMY and _normalize_enemy_faction_id(int(province_state.get("faction_id", 0))) == _normalize_enemy_faction_id(faction_id)
	if not same_enemy_owner and _main != null and _main.province_system != null and _main.province_system.has_method("reset_construction_on_owner_change"):
		_main.province_system.reset_construction_on_owner_change(province_state, previous_type, LevelConfig.PROVINCE_TYPE_ENEMY)
	province_state["type"] = LevelConfig.PROVINCE_TYPE_ENEMY
	province_state["remaining_buildings"] = _sync_typed_buildings_to_combat_count(province_state, int(_get_conquered_province_counts(LevelConfig.PROVINCE_TYPE_ENEMY, province_state).get("remaining_buildings", 0)))
	province_state["remaining_troops"] = maxi(0, troops)
	province_state["invading_troops"] = 0
	province_state["faction_id"] = _normalize_enemy_faction_id(faction_id)
	_reset_construction_progress(province_state)
	if not same_enemy_owner and _main != null and _main.province_system != null:
		_main.province_system.ensure_minimum_conquest_farm(province_state)


func _get_state_faction_id(province_state: Dictionary) -> int:
	var province_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if province_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		return _normalize_enemy_faction_id(int(province_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT)))
	return 0


func _format_owner_label(owner_type: String, owner_faction: int = 0) -> String:
	if owner_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return "Friendly"
	if owner_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		return "Enemy %d" % _normalize_enemy_faction_id(owner_faction)
	return "Neutral"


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


func _generate_fallback_province_label(province_id: int) -> String:
	if province_id < 0:
		return "Unknown Province"
	var map_seed: int = 1
	if _main != null:
		map_seed = maxi(1, int(_main.get("map_seed")))
	var generated: String = String(LevelConfig.generate_province_name(map_seed, province_id)).strip_edges()
	if not generated.is_empty():
		return generated
	return "Province %d" % province_id


func _format_province_label(province_id: int) -> String:
	if province_id < 0:
		return "Unknown Province"
	var province_state: Dictionary = _find_persistent_province_state(province_id)
	var province_name: String = String(province_state.get("province_name", "")).strip_edges()
	if not province_name.is_empty():
		return province_name
	if _main != null and _main.province_system != null and _main.province_system.has_method("get_province_display_name"):
		var resolved: String = String(_main.province_system.call("get_province_display_name", province_id, province_state)).strip_edges()
		if not resolved.is_empty():
			return resolved
	return _generate_fallback_province_label(province_id)


func _format_source_province_text(source_id: int) -> String:
	if source_id < 0:
		return "an unknown province"
	return _format_province_label(source_id)


func _get_invading_source_ids(province_state: Dictionary) -> Array[int]:
	var ids: Array[int] = []
	var raw_ids: Variant = province_state.get("invading_source_ids", [])
	if raw_ids is Array:
		for entry in raw_ids:
			var source_id: int = int(entry)
			if source_id < 0:
				continue
			if not ids.has(source_id):
				ids.append(source_id)
	ids.sort()
	return ids


func _append_invading_source_id(province_state: Dictionary, source_id: int) -> void:
	if source_id < 0:
		return
	var ids: Array[int] = _get_invading_source_ids(province_state)
	if not ids.has(source_id):
		ids.append(source_id)
		ids.sort()
	province_state["invading_source_ids"] = ids


func _clear_invading_source_ids(province_state: Dictionary) -> void:
	province_state["invading_source_ids"] = []


func _get_pending_invasion_started_turn(province_state: Dictionary) -> int:
	return int(province_state.get("pending_invasion_started_turn", -1))


func _set_pending_invasion_started_turn(province_state: Dictionary, started_turn: int) -> void:
	province_state["pending_invasion_started_turn"] = started_turn


func _should_resolve_pending_invasion_this_enemy_phase(province_state: Dictionary) -> bool:
	if int(province_state.get("invading_troops", 0)) <= 0:
		return false
	var started_turn: int = _get_pending_invasion_started_turn(province_state)
	if started_turn < 0:
		return true
	if _main == null:
		return true
	return started_turn < int(_main.get("turn_number"))


func _clear_pending_invasion(province_state: Dictionary) -> void:
	province_state["invading_troops"] = 0
	province_state["invading_faction_id"] = -1
	_clear_invading_source_ids(province_state)
	_set_pending_invasion_started_turn(province_state, -1)
	# Do not change the province owner's faction when an invasion ends.


# Catapult barrages can weaken a pending hostile army without touching the
# province's defending garrison. Clear all invasion metadata on the final hit.
func apply_catapult_damage_to_pending_invasion(province_state: Dictionary, damage: int) -> int:
	var before: int = maxi(0, int(province_state.get("invading_troops", 0)))
	var dealt: int = mini(maxi(0, damage), before)
	if dealt <= 0:
		return 0
	var after: int = before - dealt
	if after == 0:
		_clear_pending_invasion(province_state)
	else:
		province_state["invading_troops"] = after
	return dealt


func _start_pending_invasion(province_state: Dictionary, invading_troops: int, invading_faction: int, source_id: int = -1, preserve_started_turn: bool = false) -> void:
	var troops: int = maxi(0, invading_troops)
	if troops <= 0:
		_clear_pending_invasion(province_state)
		return
	var started_turn: int = -1
	if preserve_started_turn:
		started_turn = _get_pending_invasion_started_turn(province_state)
	if started_turn < 0 and _main != null:
		started_turn = int(_main.get("turn_number"))
	province_state["invading_troops"] = troops
	# The attacking faction is never the resident province's owner.
	province_state["invading_faction_id"] = _normalize_enemy_faction_id(invading_faction)
	_clear_invading_source_ids(province_state)
	_append_invading_source_id(province_state, source_id)
	_set_pending_invasion_started_turn(province_state, started_turn)


func _get_owner_faction_for_type(owner_type: String, province_state: Dictionary) -> int:
	if owner_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		return _get_state_faction_id(province_state)
	return 0


func _did_owner_change(previous_type: String, previous_faction: int, new_type: String, new_faction: int) -> bool:
	if previous_type != new_type:
		return true
	if new_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		return _normalize_enemy_faction_id(previous_faction) != _normalize_enemy_faction_id(new_faction)
	return false


func _reset_construction_progress(province_state: Dictionary) -> void:
	province_state["construction_progress"] = 0


func _complete_construction_from_progress(province_state: Dictionary, added_progress: int) -> int:
	province_state["construction_progress"] = 0
	return 0


func process_province_construction(include_friendly_provinces: bool = true) -> void:
	if _main == null:
		return
	for province_state in _main._province_persistence:
		province_state["construction_progress"] = 0

	if _main.province_system != null:
		_apply_province_visuals_if_preview_idle()


func _format_source_provinces_text(source_ids: Array[int]) -> String:
	if source_ids.is_empty():
		return "an unknown province"
	if source_ids.size() == 1:
		return _format_province_label(source_ids[0])
	var labels: Array[String] = []
	for source_id in source_ids:
		labels.append(_format_province_label(source_id))
	return ", ".join(labels)


func _format_province_id_list_text(province_ids: Array[int]) -> String:
	if province_ids.is_empty():
		return "[]"
	var labels: Array[String] = []
	for province_id in province_ids:
		labels.append(_format_province_label(int(province_id)))
	return "[" + ", ".join(labels) + "]"


func _format_remaining_forces_text(troops: int, buildings: int) -> String:
	var parts: Array[String] = []
	parts.append("%d troop%s" % [troops, "" if troops == 1 else "s"])
	parts.append("%d building%s" % [buildings, "" if buildings == 1 else "s"])
	return ", ".join(parts)


func _is_same_owner_state(province_state: Dictionary, owner_type: String, owner_faction: int) -> bool:
	var province_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if owner_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return province_type == LevelConfig.PROVINCE_TYPE_FRIENDLY
	if owner_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		return province_type == LevelConfig.PROVINCE_TYPE_ENEMY and _get_state_faction_id(province_state) == _normalize_enemy_faction_id(owner_faction)
	return false


func _get_boss_faction_id() -> int:
	var boss_system = _get_boss_system()
	if boss_system == null or not boss_system.has_method("get_boss_faction_id"):
		return -1
	return int(boss_system.call("get_boss_faction_id"))


func _get_all_boss_faction_ids() -> Array[int]:
	var ids: Array[int] = []
	var boss_system = _get_boss_system()
	if boss_system != null and boss_system.has_method("get_all_boss_faction_ids"):
		var raw_ids: Variant = boss_system.call("get_all_boss_faction_ids")
		if raw_ids is Array:
			for id_any in raw_ids:
				var faction_id: int = _normalize_enemy_faction_id(int(id_any))
				if faction_id >= 0 and not ids.has(faction_id):
					ids.append(faction_id)
	if ids.is_empty():
		var boss_faction_id: int = _get_boss_faction_id()
		if boss_faction_id >= 0:
			ids.append(_normalize_enemy_faction_id(boss_faction_id))
	return ids


func _is_boss_faction_id(faction_id: int) -> bool:
	var normalized_faction_id: int = _normalize_enemy_faction_id(faction_id)
	for boss_faction_id in _get_all_boss_faction_ids():
		if normalized_faction_id == boss_faction_id:
			return true
	return false


func _is_boss_faction_owner(owner_type: String, owner_faction: int) -> bool:
	if owner_type != LevelConfig.PROVINCE_TYPE_ENEMY:
		return false
	return _is_boss_faction_id(owner_faction)


func _is_rival_boss_faction_target(province_state: Dictionary, owner_type: String, owner_faction: int) -> bool:
	if owner_type != LevelConfig.PROVINCE_TYPE_ENEMY:
		return false
	if not _is_boss_faction_id(owner_faction):
		return false
	if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_ENEMY:
		return false
	var province_faction: int = _get_state_faction_id(province_state)
	return _is_boss_faction_id(province_faction) and province_faction != _normalize_enemy_faction_id(owner_faction)


func _should_ignore_boss_home_for_marching(province_id: int) -> bool:
	if province_id < 0:
		return false
	if not _is_active_boss_home_destination(province_id):
		return false
	return not _is_friendly_boss_home_destination(province_id)


func _is_enemy_boss_home_destination(province_id: int) -> bool:
	if province_id < 0:
		return false
	if not _is_active_boss_home_destination(province_id):
		return false
	# Boss-home identity should be driven by the active boss roster, not by mutable
	# province ownership fields. During deferred friendly-boss invasions we temporarily
	# stamp faction_id to the friendly-boss faction while the province remains an enemy
	# boss home; relying on faction/type here misclassifies the province and breaks
	# subsequent boss-home targeting and diagnostics.
	return not _is_friendly_boss_home_destination(province_id)


func _get_effective_march_neighbors(current_state: Dictionary, snapshot_by_id: Dictionary, _bridge_ignored_boss_homes: bool = true) -> Array[int]:
	var direct_neighbors: Array[int] = []
	if _main != null and _main.province_system != null:
		direct_neighbors = _main.province_system.normalize_neighbor_ids(current_state.get("neighbors", []))
	var out: Array[int] = []
	var seen: Dictionary = {}
	for neighbor_id in direct_neighbors:
		var normalized_neighbor_id: int = int(neighbor_id)
		if not snapshot_by_id.has(normalized_neighbor_id):
			continue
		if seen.has(normalized_neighbor_id):
			continue
		seen[normalized_neighbor_id] = true
		out.append(normalized_neighbor_id)
	out.sort()
	return out


func _append_enemy_boss_home_neighbors_for_friendly(current_state: Dictionary, snapshot_by_id: Dictionary, neighbors: Array[int]) -> Array[int]:
	if _main == null or _main.province_system == null:
		return neighbors
	var out: Array[int] = neighbors.duplicate()
	var seen: Dictionary = {}
	for neighbor_id in out:
		seen[int(neighbor_id)] = true
	var direct_neighbors: Array[int] = _main.province_system.normalize_neighbor_ids(current_state.get("neighbors", []))
	for neighbor_id in direct_neighbors:
		var normalized_neighbor_id: int = int(neighbor_id)
		if seen.has(normalized_neighbor_id):
			continue
		if not _is_enemy_boss_home_destination(normalized_neighbor_id):
			continue
		if not snapshot_by_id.has(normalized_neighbor_id):
			continue
		seen[normalized_neighbor_id] = true
		out.append(normalized_neighbor_id)
	out.sort()
	return out


func _should_ignore_boss_home_as_march_source(_province_id: int, _owner_type: String, _owner_faction: int) -> bool:
	# Enemy boss homes participate in ordinary marches using only their
	# independent garrison. Boss HP-linked troops never become marchable.
	return false

func _is_frontline_target_for_owner(province_state: Dictionary, owner_type: String, owner_faction: int, allow_rival_boss_faction_targets: bool = true, allow_friendly_boss_home_target: bool = false, allow_enemy_boss_home_target: bool = false) -> bool:
	var province_id: int = int(province_state.get("id", -1))
	var province_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	var is_enemy_boss_home_target: bool = _is_enemy_boss_home_destination(province_id)
	if owner_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		if is_enemy_boss_home_target:
			return allow_enemy_boss_home_target
		if _is_friendly_boss_province_state(province_state):
			return allow_friendly_boss_home_target
		if _is_friendly_boss_home_destination(province_id):
			return allow_friendly_boss_home_target
		return province_type != LevelConfig.PROVINCE_TYPE_FRIENDLY
	if owner_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		if province_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
			return true
		if province_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			return true
		if province_type == LevelConfig.PROVINCE_TYPE_ENEMY and _get_state_faction_id(province_state) != _normalize_enemy_faction_id(owner_faction):
			if not allow_rival_boss_faction_targets and _is_rival_boss_faction_target(province_state, owner_type, owner_faction):
				return false
			return true
	return false


func _reconstruct_path(parent: Dictionary, target_id: int) -> Array[int]:
	var path: Array[int] = [target_id]
	var walk_id: int = target_id
	while parent.has(walk_id):
		walk_id = int(parent[walk_id])
		path.push_front(walk_id)
	return path


func _find_frontline_path_for_policy(source_id: int, snapshot_by_id: Dictionary, allow_rival_boss_faction_targets: bool, allow_friendly_boss_home_target: bool = false, allow_enemy_boss_home_target: bool = false) -> Array[int]:
	if not snapshot_by_id.has(source_id):
		return []

	var source_state: Dictionary = snapshot_by_id.get(source_id, {})
	var source_type: String = String(source_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if source_type != LevelConfig.PROVINCE_TYPE_ENEMY and source_type != LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return []

	var source_faction: int = 0
	if source_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		source_faction = _get_state_faction_id(source_state)

	if _should_ignore_boss_home_as_march_source(source_id, source_type, source_faction):
		return []

	var visited: Dictionary = {}
	var parent: Dictionary = {}
	var queue: Array[int] = [source_id]
	visited[source_id] = true

	var queue_index: int = 0
	while queue_index < queue.size():
		var current_id: int = int(queue[queue_index])
		queue_index += 1

		var current_state: Dictionary = snapshot_by_id.get(current_id, {})
		if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and current_id != source_id and _is_friendly_boss_province_state(current_state) and not allow_friendly_boss_home_target:
			continue
		if current_id != source_id and _is_frontline_target_for_owner(current_state, source_type, source_faction, allow_rival_boss_faction_targets, allow_friendly_boss_home_target, allow_enemy_boss_home_target):
			return _reconstruct_path(parent, current_id)

		# Hostile provinces may be attacked, never used as transit shortcuts.
		if current_id != source_id and not _is_same_owner_state(current_state, source_type, source_faction):
			continue
		var neighbors: Array[int] = _get_effective_march_neighbors(current_state, snapshot_by_id, false)
		if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and allow_enemy_boss_home_target:
			neighbors = _append_enemy_boss_home_neighbors_for_friendly(current_state, snapshot_by_id, neighbors)

		for neighbor_id in neighbors:
			if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
				var neighbor_state: Dictionary = snapshot_by_id.get(neighbor_id, {})
				if _is_friendly_boss_province_state(neighbor_state) and not allow_friendly_boss_home_target:
					continue
			if visited.has(neighbor_id):
				continue
			visited[neighbor_id] = true
			parent[neighbor_id] = current_id
			queue.append(neighbor_id)

	return []


func _find_frontline_path(source_id: int, snapshot_by_id: Dictionary) -> Array[int]:
	if not snapshot_by_id.has(source_id):
		return []
	var source_state: Dictionary = snapshot_by_id.get(source_id, {})
	var source_type: String = String(source_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if source_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		var source_faction: int = _get_state_faction_id(source_state)
		if _is_boss_faction_id(source_faction):
			var cooperative_path: Array[int] = _find_frontline_path_for_policy(source_id, snapshot_by_id, false)
			if not cooperative_path.is_empty():
				return cooperative_path
	var default_path: Array[int] = _find_frontline_path_for_policy(source_id, snapshot_by_id, true)
	if not default_path.is_empty():
		return default_path
	if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		# A disconnected non-boss target elsewhere on the map must not block an
		# otherwise reachable enemy boss home near the end of a campaign.
		return _find_frontline_path_for_policy(source_id, snapshot_by_id, true, false, true)
	return default_path


func _has_non_boss_home_frontline_targets_for_friendly(snapshot_by_id: Dictionary) -> bool:
	for province_state_variant in snapshot_by_id.values():
		var province_state: Dictionary = province_state_variant
		if _is_frontline_target_for_owner(province_state, LevelConfig.PROVINCE_TYPE_FRIENDLY, 0, true, false, false):
			return true
	return false


func _find_enemy_boss_home_path_for_friendly(source_id: int, snapshot_by_id: Dictionary) -> Array[int]:
	if not snapshot_by_id.has(source_id):
		return []
	var source_state: Dictionary = snapshot_by_id.get(source_id, {})
	if String(source_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return []
	if _should_ignore_boss_home_as_march_source(source_id, LevelConfig.PROVINCE_TYPE_FRIENDLY, 0):
		return []

	var visited: Dictionary = {}
	var parent: Dictionary = {}
	var queue: Array[int] = [source_id]
	visited[source_id] = true
	var queue_index: int = 0

	while queue_index < queue.size():
		var current_id: int = int(queue[queue_index])
		queue_index += 1
		var current_state: Dictionary = snapshot_by_id.get(current_id, {})
		if current_id != source_id and _is_enemy_boss_home_destination(current_id):
			return _reconstruct_path(parent, current_id)

		var neighbors: Array[int] = _get_effective_march_neighbors(current_state, snapshot_by_id, false)
		neighbors = _append_enemy_boss_home_neighbors_for_friendly(current_state, snapshot_by_id, neighbors)
		for neighbor_id in neighbors:
			if visited.has(neighbor_id):
				continue
			var neighbor_state: Dictionary = snapshot_by_id.get(neighbor_id, {})
			if _is_enemy_boss_home_destination(int(neighbor_id)):
				parent[neighbor_id] = current_id
				return _reconstruct_path(parent, int(neighbor_id))
			if _is_friendly_boss_province_state(neighbor_state):
				continue
			visited[neighbor_id] = true
			parent[neighbor_id] = current_id
			queue.append(neighbor_id)

	return []


func resolve_destroyed_enemy_provinces() -> Array[int]:
	var changed_ids: Array[int] = []
	if _main == null:
		return changed_ids

	var changed_any: bool = true
	while changed_any:
		changed_any = false
		for province_state in _main._province_persistence:
			if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_ENEMY:
				continue
			if _is_active_boss_home_destination(int(province_state.get("id", -1))) or bool(province_state.get("boss_defeated_home_pending_capture", false)):
				continue
			if int(province_state.get("remaining_troops", 0)) > 0:
				continue
			if int(province_state.get("remaining_buildings", 0)) > 0:
				continue

			var province_id: int = int(province_state.get("id", -1))
			var history_before: Dictionary = ProvinceHistoryScript.snapshot(province_state)
			var has_friendly_neighbor: bool = false
			if _main.province_system != null:
				has_friendly_neighbor = _main.province_system.province_has_friendly_neighbor(province_state)

			if _main.province_system != null and _main.province_system.has_method("reset_construction_on_owner_change"):
				_main.province_system.reset_construction_on_owner_change(province_state, LevelConfig.PROVINCE_TYPE_ENEMY, LevelConfig.PROVINCE_TYPE_FRIENDLY if has_friendly_neighbor else LevelConfig.PROVINCE_TYPE_NEUTRAL)
			if has_friendly_neighbor:
				var conquered_counts: Dictionary = _get_conquered_province_counts(LevelConfig.PROVINCE_TYPE_FRIENDLY, province_state)
				province_state["type"] = LevelConfig.PROVINCE_TYPE_FRIENDLY
				province_state["remaining_troops"] = int(conquered_counts.get("remaining_troops", 0))
				province_state["remaining_buildings"] = _sync_typed_buildings_to_combat_count(province_state, int(conquered_counts.get("remaining_buildings", 0)))
				province_state["invading_troops"] = 0
				province_state["faction_id"] = 0
				_clear_invading_source_ids(province_state)
				_reset_construction_progress(province_state)
				_clear_capture_source_for_province(province_id)
			else:
				province_state["type"] = LevelConfig.PROVINCE_TYPE_NEUTRAL
				province_state["remaining_troops"] = 0
				province_state["remaining_buildings"] = _sync_typed_buildings_to_combat_count(province_state, 0)
				province_state["invading_troops"] = 0
				province_state["faction_id"] = 0
				_clear_invading_source_ids(province_state)
				_reset_construction_progress(province_state)
				_clear_capture_source_for_province(province_id)

			if has_friendly_neighbor and _main.province_system != null:
				_main.province_system.ensure_minimum_conquest_farm(province_state)
			if _main.has_method("_record_province_history_change"):
				_main.call("_record_province_history_change", province_state, history_before, "Garrison collapse", "The defending army and buildings were eliminated; control passed to the adjacent player faction or to neutral.")
			if not changed_ids.has(province_id):
				changed_ids.append(province_id)
			changed_any = true

	if not changed_ids.is_empty():
		changed_ids.sort()
		if _main.province_system != null:
			_apply_province_visuals_if_preview_idle()

	return changed_ids


# =============================================================================
# UNIFIED NON-PLAYER ENGAGEMENTS (all now route through resolver)
# =============================================================================
func resolve_march_arrival(destination_id: int, moving_troops: int, source_type: String = LevelConfig.PROVINCE_TYPE_ENEMY, source_faction: int = LevelConfig.ENEMY_FACTION_DEFAULT, source_id: int = -1) -> bool:
	if _main == null or moving_troops <= 0:
		return false

	if source_type != LevelConfig.PROVINCE_TYPE_FRIENDLY:
		source_type = LevelConfig.PROVINCE_TYPE_ENEMY
		source_faction = _normalize_enemy_faction_id(source_faction)
	else:
		source_faction = 0

	if _should_ignore_boss_home_as_march_source(source_id, source_type, source_faction):
		return false
	if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and _is_friendly_boss_home_destination(destination_id) and _has_friendly_boss_at(destination_id):
		return false
	var destination_index: int = -1
	if _main.province_system != null:
		destination_index = int(_main.province_system.find_persistence_index_by_id(destination_id))
	if destination_index == -1:
		return false

	var destination_state: Dictionary = _main._province_persistence[destination_index]
	var source_state_for_arrival: Dictionary = {}
	if source_id >= 0 and _main.province_system != null:
		var source_index_for_arrival: int = int(_main.province_system.find_persistence_index_by_id(source_id))
		if source_index_for_arrival >= 0:
			source_state_for_arrival = _main._province_persistence[source_index_for_arrival]
	var is_friendly_boss_support_march: bool = source_type == LevelConfig.PROVINCE_TYPE_ENEMY and _is_friendly_boss_province_state(source_state_for_arrival)
	var destination_type: String = String(destination_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	var destination_faction: int = _get_state_faction_id(destination_state)
	var destination_owner_faction_before: int = _get_owner_faction_for_type(destination_type, destination_state)
	var destination_troops_before: int = int(destination_state.get("remaining_troops", 0))
	var destination_buildings_before: int = int(destination_state.get("remaining_buildings", 0))
	var attacker_label: String = _format_owner_label(source_type, source_faction)
	var province_label: String = _format_province_label(destination_id)
	var source_province_text: String = _format_source_province_text(source_id)
	var destination_owner_before: String = _format_owner_label(destination_type, destination_faction)
	var history_before: Dictionary = ProvinceHistoryScript.snapshot(destination_state)

	if _is_enemy_boss_home_destination(destination_id) and not _is_same_owner_state(destination_state, source_type, source_faction):
		if _main.has_method("_record_province_history_event"):
			_main.call("_record_province_history_event", destination_state, "troop_arrival", "Troops attacked enemy boss", "%s sent %d troops from %s against this enemy boss home (defending troops: %d)." % [attacker_label, moving_troops, source_province_text, destination_troops_before])
		if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			return _resolve_enemy_boss_home_assault_from_friendly(destination_id, moving_troops, source_id, province_label, source_province_text)
		return _resolve_enemy_boss_home_assault_from_enemy(destination_id, moving_troops, source_faction, source_id, province_label, source_province_text)

	if source_type == LevelConfig.PROVINCE_TYPE_ENEMY and destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and _is_friendly_boss_faction_id(source_faction):
		return false

	if _is_same_owner_state(destination_state, source_type, source_faction):
		destination_state["remaining_troops"] = int(destination_state.get("remaining_troops", 0)) + moving_troops
		_sync_friendly_boss_garrison(destination_state)
		_march_phase_conquered_source_locks[destination_id] = true
		if _main.has_method("mark_province_troop_destination_locked"):
			_main.call("mark_province_troop_destination_locked", destination_id)
		if _main.has_method("_record_province_history_event"):
			_main.call("_record_province_history_event", destination_state, "troop_arrival", "Reinforcements arrived", "%d troops arrived from %s. Garrison: %d -> %d." % [moving_troops, source_province_text, destination_troops_before, int(destination_state.get("remaining_troops", 0))])
		return true

	if _main.has_method("_record_province_history_event"):
		_main.call("_record_province_history_event", destination_state, "invasion_attempt", "Hostile troops arrived", "%s brought %d attacking troops from %s against %s (%d defending troops, %d buildings). These attackers are separate from the garrison until the invasion resolves." % [
			attacker_label, moving_troops, source_province_text, destination_owner_before, destination_troops_before, destination_buildings_before
		])

	if source_type == LevelConfig.PROVINCE_TYPE_ENEMY and destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		var existing_invading_troops: int = int(destination_state.get("invading_troops", 0))
		if existing_invading_troops <= 0:
			# Empty troop garrisons do not waive building defenses. All enemy arrivals
			# use the same pending invasion and building-damage resolution.
			_start_pending_invasion(destination_state, moving_troops, source_faction, source_id)
			if _main.has_method("_record_province_history_event"):
				_main.call("_record_province_history_event", destination_state, "invasion_pending", "Invasion pending", "%s: %d attackers pending from %s. Defending garrison: %d; battle deferred until a later turn." % [
					attacker_label, moving_troops, source_province_text, destination_troops_before
				])
			_append_automated_engagement_log_with_priority("%s moved %d troops from %s into %s (%s-owned). The invasion is pending." % [
				attacker_label,
				moving_troops,
				source_province_text,
				province_label,
				destination_owner_before
			], _get_automated_engagement_log_priority(source_type, destination_type))
			return true

		var existing_invading_faction: int = _normalize_enemy_faction_id(int(destination_state.get("invading_faction_id", destination_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT))))
		if existing_invading_faction == source_faction:
			destination_state["invading_troops"] = existing_invading_troops + moving_troops
			_append_invading_source_id(destination_state, source_id)
			if _main.has_method("_record_province_history_event"):
				_main.call("_record_province_history_event", destination_state, "invasion_pending", "Pending invasion reinforced", "%s added %d attackers from %s. Pending army: %d -> %d troops, originating in %s; defenders still %d." % [
					attacker_label, moving_troops, source_province_text, existing_invading_troops, existing_invading_troops + moving_troops,
					_format_source_provinces_text(_get_invading_source_ids(destination_state)), destination_troops_before
				])
			_append_automated_engagement_log_with_priority("%s moved %d troops from %s into %s (%s-owned). The pending invasion was reinforced to %d troops." % [
				attacker_label,
				moving_troops,
				source_province_text,
				province_label,
				destination_owner_before,
				int(destination_state.get("invading_troops", 0))
			], _get_automated_engagement_log_priority(source_type, destination_type))
			return true

		var existing_attacker_label: String = _format_owner_label(LevelConfig.PROVINCE_TYPE_ENEMY, existing_invading_faction)
		var existing_source_ids: Array[int] = _get_invading_source_ids(destination_state)
		var existing_source_text: String = _format_source_provinces_text(existing_source_ids)
		var mutual_losses: int = mini(existing_invading_troops, moving_troops)
		var remaining_existing: int = existing_invading_troops - mutual_losses
		var remaining_new: int = moving_troops - mutual_losses
		if remaining_existing > 0:
			destination_state["invading_troops"] = remaining_existing
			destination_state["invading_faction_id"] = existing_invading_faction
			_append_automated_engagement_log_with_priority("%s moved %d troops from %s into %s (%s-owned), where %s already had a pending invasion from %s. The invading armies fought each other, and %s kept the invasion with %d troop%s remaining." % [
				attacker_label,
				moving_troops,
				source_province_text,
				province_label,
				destination_owner_before,
				existing_attacker_label,
				existing_source_text,
				existing_attacker_label,
				remaining_existing,
				"" if remaining_existing == 1 else "s"
			], _get_automated_engagement_log_priority(source_type, destination_type))
			return true
		if remaining_new > 0:
			_start_pending_invasion(destination_state, remaining_new, source_faction, source_id, true)
			_append_automated_engagement_log_with_priority("%s moved %d troops from %s into %s (%s-owned), where %s already had a pending invasion from %s. The invading armies fought each other, and %s took over the invasion with %d troop%s remaining." % [
				attacker_label,
				moving_troops,
				source_province_text,
				province_label,
				destination_owner_before,
				existing_attacker_label,
				existing_source_text,
				attacker_label,
				remaining_new,
				"" if remaining_new == 1 else "s"
			], _get_automated_engagement_log_priority(source_type, destination_type))
			return true

		_clear_pending_invasion(destination_state)
		_append_automated_engagement_log_with_priority("%s moved %d troops from %s into %s (%s-owned), where %s already had a pending invasion from %s. The invading armies destroyed each other, so the province is no longer under invasion." % [
			attacker_label,
			moving_troops,
			source_province_text,
			province_label,
			destination_owner_before,
			existing_attacker_label,
			existing_source_text
		], _get_automated_engagement_log_priority(source_type, destination_type))
		return true

	var input_dict := {
		"player_participating": false,
		"troops_A": moving_troops,
		"troops_B": destination_troops_before,
		"buildings_A": 0,
		"buildings_B": destination_buildings_before,
		"player_downed_troops": 0,
		"player_destroyed_buildings": 0,
		"province_id": destination_id,
		"attacker_type": source_type,
		"attacker_faction_id": source_faction
	}

	var outcome: Dictionary = {}
	if _main.engagement_resolver != null:
		outcome = _main.engagement_resolver.resolve_engagement(input_dict)

	_trigger_auto_engagement_preview(destination_id, moving_troops, destination_troops_before, source_faction, destination_owner_faction_before, destination_buildings_before, source_type, destination_type, outcome.get("combat_result", {}))

	var final_troops_B: int = int(outcome.get("final_troops_B", destination_troops_before))
	var final_buildings_B: int = int(outcome.get("final_buildings_B", destination_buildings_before))
	var final_type: String = String(outcome.get("province_type_after", destination_type))
	var final_faction: int = int(outcome.get("faction_after", destination_faction if destination_type == LevelConfig.PROVINCE_TYPE_ENEMY else 0))
	var conquered: bool = bool(outcome.get("conquered", false))
	var surviving_attackers: int = maxi(0, int(outcome.get("final_troops_A", moving_troops - destination_troops_before)))
	if _has_friendly_boss_at(destination_id):
		var shared_result: Dictionary = _get_boss_system().apply_friendly_boss_shared_troop_result(destination_state, destination_troops_before, 0 if conquered else final_troops_B)
		if not conquered:
			final_troops_B = int(shared_result.get("remaining_troops", final_troops_B))
	if conquered:
		_march_phase_conquered_source_locks[destination_id] = true
		var conquered_counts: Dictionary = _get_conquered_province_counts(final_type, destination_state)
		# The attacking army actually reduced defenses to zero; conquest must not
		# resurrect a fraction of the defeated buildings.
		final_buildings_B = 0
		if final_type == LevelConfig.PROVINCE_TYPE_ENEMY:
			if is_friendly_boss_support_march:
				final_troops_B = _get_friendly_march_conquest_resulting_troops(surviving_attackers)
				final_faction = _normalize_enemy_faction_id(source_faction)
			else:
				final_troops_B = _get_enemy_conquest_resulting_troops(surviving_attackers)
				final_faction = _normalize_enemy_faction_id(final_faction)
		else:
			if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
				final_troops_B = _get_friendly_march_conquest_resulting_troops(surviving_attackers)
			else:
				final_troops_B = int(conquered_counts.get("remaining_troops", final_troops_B))
			final_faction = 0

	var owner_changed_on_arrival: bool = _did_owner_change(destination_type, destination_owner_faction_before, final_type, final_faction)
	if owner_changed_on_arrival and _main.province_system != null and _main.province_system.has_method("reset_construction_on_owner_change"):
		_main.province_system.reset_construction_on_owner_change(destination_state, destination_type, final_type)
	var defended_and_held: bool = destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY
	final_buildings_B = _sync_typed_buildings_to_combat_count(destination_state, final_buildings_B, defended_and_held)
	destination_state["remaining_troops"] = final_troops_B
	destination_state["remaining_buildings"] = final_buildings_B
	destination_state["type"] = final_type
	destination_state["invading_troops"] = 0
	destination_state["faction_id"] = final_faction
	_clear_invading_source_ids(destination_state)
	if _did_owner_change(destination_type, destination_owner_faction_before, final_type, final_faction):
		_reset_construction_progress(destination_state)
	_update_capture_source_after_owner_change(destination_id, destination_type, destination_owner_faction_before, final_type, final_faction, source_type)
	if conquered and owner_changed_on_arrival and _main.province_system != null:
		_main.province_system.ensure_minimum_conquest_farm(destination_state)

	# All non-conquering marches consume their attackers, including survivors.
	# No survivors return to their source or remain in the defending province.
	if _main.has_method("_record_province_history_event"):
		var defender_result: String = "%d defenders eliminated; %d attackers survived" % [destination_troops_before, surviving_attackers] if conquered else "%d -> %d defenders; %d surviving attackers dispersed" % [destination_troops_before, final_troops_B, surviving_attackers]
		_main.call("_record_province_history_event", destination_state, "battle", "March battle resolved", "%s attacked from %s with %d troops. %s; buildings: %d -> %d. %s." % [
			attacker_label, source_province_text, moving_troops, defender_result,
			destination_buildings_before, final_buildings_B, "Province captured" if conquered else "Province held"
		])
	if _main.has_method("_record_province_history_change"):
		_main.call("_record_province_history_change", destination_state, history_before, "March invasion", "%s attacked from %s with %d troops; %d survived." % [
			attacker_label, source_province_text, moving_troops, final_troops_B if conquered else surviving_attackers
		])

	# A receiving province cannot launch another march this turn, even if
	# it was on the randomized source list before the reinforcement arrived.
	if _is_same_owner_state(destination_state, source_type, source_faction):
		_march_phase_conquered_source_locks[destination_id] = true
		if _main.has_method("mark_province_troop_destination_locked"):
			_main.call("mark_province_troop_destination_locked", destination_id)

	if conquered:
		_append_automated_engagement_log_with_priority("%s moved %d troops from %s into %s (%s-owned). %s was conquered and %d troop%s remain." % [
			attacker_label,
			moving_troops,
			source_province_text,
			province_label,
			destination_owner_before,
			province_label,
			final_troops_B,
			"" if final_troops_B == 1 else "s"
		], _get_automated_engagement_log_priority(source_type, destination_type))
	else:
		var dispersed_suffix: String = ""
		if surviving_attackers > 0:
			dispersed_suffix = " %d surviving attacking troop%s dispersed." % [surviving_attackers, "" if surviving_attackers == 1 else "s"]
		_append_automated_engagement_log_with_priority("%s moved %d troops from %s into %s (%s-owned). The province held with %s remaining.%s" % [
			attacker_label,
			moving_troops,
			source_province_text,
			province_label,
			destination_owner_before,
			_format_remaining_forces_text(final_troops_B, final_buildings_B),
			dispersed_suffix
		], _get_automated_engagement_log_priority(source_type, destination_type))
	return true


func resolve_enemy_march_arrival(destination_id: int, moving_troops: int, source_faction: int = LevelConfig.ENEMY_FACTION_DEFAULT, source_id: int = -1) -> bool:
	return resolve_march_arrival(destination_id, moving_troops, LevelConfig.PROVINCE_TYPE_ENEMY, source_faction, source_id)


func _get_enemy_march_leave_behind() -> int:
	if _main == null:
		return 0
	if _main.has_method("get_enemy_march_leave_behind"):
		return maxi(0, int(_main.call("get_enemy_march_leave_behind")))
	return maxi(0, int(_main.ENEMY_MARCH_LEAVE_BEHIND))


func _get_march_threshold_for_snapshot(snapshot_state: Dictionary) -> int:
	if _main == null:
		return 1

	var province_type: String = String(snapshot_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if province_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		if _main.has_method("get_friendly_march_threshold"):
			return maxi(1, int(_main.call("get_friendly_march_threshold")))
		return maxi(1, int(_main.FRIENDLY_MARCH_THRESHOLD))

	if province_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		var boss_system = _main.get_node_or_null("BossSystem")
		var boss_faction_id: int = -1
		if boss_system != null and boss_system.has_method("get_boss_faction_id"):
			boss_faction_id = int(boss_system.call("get_boss_faction_id"))
		var province_faction: int = _normalize_enemy_faction_id(int(snapshot_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT)))
		if boss_faction_id >= 0 and province_faction == boss_faction_id:
			if _main.has_method("get_boss_march_threshold"):
				return maxi(1, int(_main.call("get_boss_march_threshold")))
			return maxi(1, int(_main.BOSS_MARCH_THRESHOLD))

		if _main.has_method("get_enemy_march_threshold"):
			return maxi(1, int(_main.call("get_enemy_march_threshold")))
		return maxi(1, int(_main.ENEMY_MARCH_THRESHOLD))

	return maxi(1, int(_main.ENEMY_MARCH_THRESHOLD))


func _get_marchable_troops_for_source(source_id: int, source_state: Dictionary, source_type: String) -> int:
	var source_troops_before: int = maxi(0, int(source_state.get("remaining_troops", 0)))
	if source_type != LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return source_troops_before
	var boss_system = _get_boss_system()
	var friendly_boss_id: int = _get_active_friendly_boss_id()
	if friendly_boss_id < 0 or boss_system == null:
		return source_troops_before
	if not boss_system.has_method("get_boss_current_province_id") or not boss_system.has_method("get_boss_home_troop_count"):
		return source_troops_before
	var boss_province_id: int = int(boss_system.get_boss_current_province_id(friendly_boss_id))
	if boss_province_id != source_id:
		return source_troops_before
	return maxi(0, source_troops_before - int(boss_system.get_boss_home_troop_count(friendly_boss_id)))


func _is_hostile_march_state(province_state: Dictionary, source_type: String, source_faction: int) -> bool:
	var province_type: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	if province_type != LevelConfig.PROVINCE_TYPE_FRIENDLY and province_type != LevelConfig.PROVINCE_TYPE_ENEMY and province_type != LevelConfig.PROVINCE_TYPE_NEUTRAL:
		return false
	if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return province_type != LevelConfig.PROVINCE_TYPE_FRIENDLY
	if source_type == LevelConfig.PROVINCE_TYPE_ENEMY:
		if province_type == LevelConfig.PROVINCE_TYPE_NEUTRAL or province_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			return true
		return province_type == LevelConfig.PROVINCE_TYPE_ENEMY and _get_state_faction_id(province_state) != _normalize_enemy_faction_id(source_faction)
	return false


func _get_local_defense_need(source_id: int, source_state: Dictionary, snapshot_by_id: Dictionary, source_type: String, source_faction: int, base_leave_behind: int) -> int:
	# March thresholds determine when a source may depart, not its minimum
	# garrison. Keep the configured baseline (normally five) when safe.
	var defense_need: int = maxi(0, base_leave_behind)
	var source_troops: int = maxi(0, int(source_state.get("remaining_troops", 0)))
	var strongest_hostile_neighbor: int = 0
	var allied_cover: int = 0
	var neighbors: Array[int] = _get_effective_march_neighbors(source_state, snapshot_by_id)
	for neighbor_id in neighbors:
		var neighbor_state: Dictionary = snapshot_by_id.get(int(neighbor_id), {})
		if neighbor_state.is_empty():
			continue
		if _is_same_owner_state(neighbor_state, source_type, source_faction):
			allied_cover += maxi(0, int(neighbor_state.get("remaining_troops", 0)))
			continue
		if _is_hostile_march_state(neighbor_state, source_type, source_faction):
			strongest_hostile_neighbor = maxi(strongest_hostile_neighbor, maxi(0, int(neighbor_state.get("remaining_troops", 0))))
	if strongest_hostile_neighbor > source_troops and allied_cover < strongest_hostile_neighbor:
		defense_need = maxi(defense_need, mini(source_troops, ceili(float(strongest_hostile_neighbor) * 0.5)))
	# Boss homes use exactly the same ordinary garrison reserve as other provinces.
	# Their HP-linked boss army never departs through ordinary marches.
	return clampi(defense_need, 0, source_troops)


func _is_same_owner_frontline_state(province_state: Dictionary, snapshot_by_id: Dictionary, source_type: String, source_faction: int) -> bool:
	# Boss homes have independent garrisons and can act as frontline provinces.
	if not _is_same_owner_state(province_state, source_type, source_faction):
		return false
	var neighbors: Array[int] = _get_effective_march_neighbors(province_state, snapshot_by_id)
	for neighbor_id in neighbors:
		var neighbor_state: Dictionary = snapshot_by_id.get(int(neighbor_id), {})
		if neighbor_state.is_empty():
			continue
		if _is_frontline_target_for_owner(neighbor_state, source_type, source_faction, true, false, source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY):
			return true
	return false


func _append_march_candidate(candidates: Array[Dictionary], seen: Dictionary, source_id: int, destination_id: int, path: Array[int], candidate_type: String) -> void:
	# Search the full map to find the right front, but execute at most two
	# adjacent province edges. If the target is farther away, stage within
	# friendly territory instead of teleporting to it.
	if path.size() > 3:
		destination_id = int(path[2])
		path = path.slice(0, 3)
		candidate_type = "advance"
	if destination_id < 0 or destination_id == source_id:
		return
	var key: String = "%d:%s" % [destination_id, candidate_type]
	if seen.has(key):
		return
	seen[key] = true
	candidates.append({
		"destination_id": destination_id,
		"path": path.duplicate(),
		"candidate_type": candidate_type
	})


func _collect_march_candidates(source_id: int, snapshot_by_id: Dictionary, source_type: String, source_faction: int) -> Array[Dictionary]:
	var candidates: Array[Dictionary] = []
	if not snapshot_by_id.has(source_id):
		return candidates
	var seen: Dictionary = {}
	if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
		# Find the nearest reachable hostile destination across any number of
		# intervening friendly provinces, then optionally stage at its frontline.
		var nearest_path: Array[int] = _find_frontline_path(source_id, snapshot_by_id)
		if nearest_path.size() >= 2:
			var enemy_target: int = int(nearest_path[nearest_path.size() - 1])
			_append_march_candidate(candidates, seen, source_id, enemy_target, nearest_path, "attack")
			if nearest_path.size() >= 3:
				var frontline_id: int = int(nearest_path[nearest_path.size() - 2])
				var staging_path: Array[int] = nearest_path.slice(0, nearest_path.size() - 1)
				_append_march_candidate(candidates, seen, source_id, frontline_id, staging_path, "reinforce")
		return candidates

	# Enumerate all reachable hostile and friendly-frontline provinces. The
	# visited set, not an arbitrary hop limit, bounds the search. Reconstructing
	# paths on demand avoids duplicating long path arrays for every BFS step.
	var visited: Dictionary = {}
	visited[source_id] = true
	var parent: Dictionary = {}
	var queue: Array[int] = [source_id]
	var queue_index: int = 0
	while queue_index < queue.size():
		var current_id: int = queue[queue_index]
		queue_index += 1
		var current_state: Dictionary = snapshot_by_id.get(current_id, {})
		if current_state.is_empty():
			continue
		if current_id != source_id:
			var path: Array[int] = _reconstruct_path(parent, current_id)
			if _is_frontline_target_for_owner(current_state, source_type, source_faction):
				_append_march_candidate(candidates, seen, source_id, current_id, path, "attack")
				continue
			if _is_same_owner_frontline_state(current_state, snapshot_by_id, source_type, source_faction):
				_append_march_candidate(candidates, seen, source_id, current_id, path, "reinforce")
		# Only transit through the marching army's own faction. A hostile
		# province is an eligible destination, never a bridge to another attack.
		if current_id != source_id and not _is_same_owner_state(current_state, source_type, source_faction):
			continue
		for neighbor_id in _get_effective_march_neighbors(current_state, snapshot_by_id, false):
			var neighbor: int = int(neighbor_id)
			if visited.has(neighbor) or not snapshot_by_id.has(neighbor):
				continue
			visited[neighbor] = true
			parent[neighbor] = current_id
			queue.append(neighbor)

	if candidates.is_empty():
		# Preserve boss-faction target policy and other special-case fallback.
		var fallback_path: Array[int] = _find_frontline_path(source_id, snapshot_by_id)
		if fallback_path.size() >= 2:
			_append_march_candidate(candidates, seen, source_id, int(fallback_path[fallback_path.size() - 1]), fallback_path, "attack")
	return candidates

func _get_march_estimated_defense_strength(province_state: Dictionary) -> int:
	if _main != null and _main.province_system != null and _main.province_system.has_method("get_province_defense_strength"):
		return maxi(0, int(_main.province_system.call("get_province_defense_strength", province_state)))
	return 0


func _get_march_building_damage_troops_per_point() -> int:
	if _main != null:
		return maxi(1, int(_main.INVASION_BUILDING_DAMAGE_TROOPS_PER_POINT))
	return maxi(1, int(LevelConfig.INVASION_BUILDING_DAMAGE_TROOPS_PER_POINT))


func _get_same_faction_pending_invaders(destination_state: Dictionary, source_type: String, source_faction: int) -> int:
	if source_type != LevelConfig.PROVINCE_TYPE_ENEMY:
		return 0
	if String(destination_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
		return 0
	var existing_pending: int = maxi(0, int(destination_state.get("invading_troops", 0)))
	if existing_pending <= 0:
		return 0
	var pending_faction: int = _normalize_enemy_faction_id(int(destination_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT)))
	if pending_faction != _normalize_enemy_faction_id(source_faction):
		return 0
	return existing_pending


func _get_enemy_boss_home_defenders(province_state: Dictionary) -> int:
	var province_id: int = int(province_state.get("id", -1))
	if not _is_enemy_boss_home_destination(province_id):
		return 0
	var boss_system = _get_boss_system()
	if boss_system == null or not boss_system.has_method("get_boss_home_troop_count_for_home_province_id"):
		return 0
	return maxi(0, int(boss_system.get_boss_home_troop_count_for_home_province_id(province_id)))


func _predict_march_combat(destination_state: Dictionary, attacking_troops: int) -> Dictionary:
	var boss_troops: int = _get_enemy_boss_home_defenders(destination_state)
	var garrison: int = maxi(0, int(destination_state.get("remaining_troops", 0)))
	var buildings: int = maxi(0, int(destination_state.get("remaining_buildings", 0)))
	var defense_strength: int = _get_march_estimated_defense_strength(destination_state)
	if boss_troops <= 0:
		return EngagementResolverScript.calculate_automated_combat(attacking_troops, garrison, defense_strength, buildings, _get_march_building_damage_troops_per_point())
	# All damage goes to the boss-linked pool first. Ordinary defenses are not
	# consumed unless the attacker survives the boss stage.
	if attacking_troops <= boss_troops:
		return {
			"attackers_after_defenses": 0,
			"defense_strength_losses": 0,
			"mutual_troop_losses": maxi(0, attacking_troops),
			"attackers_remaining": 0,
			"defenders_remaining": boss_troops - maxi(0, attacking_troops) + garrison,
			"building_damage": 0,
			"buildings_remaining": buildings,
			"conquered": false
		}
	var remaining_attackers: int = attacking_troops - boss_troops
	return EngagementResolverScript.calculate_automated_combat(remaining_attackers, garrison, defense_strength, buildings, _get_march_building_damage_troops_per_point())


func _get_total_troops_needed_to_conquer(destination_state: Dictionary) -> int:
	var defenders: int = maxi(0, int(destination_state.get("remaining_troops", 0))) + _get_enemy_boss_home_defenders(destination_state)
	var buildings: int = maxi(0, int(destination_state.get("remaining_buildings", 0)))
	var defense_strength: int = _get_march_estimated_defense_strength(destination_state)
	var building_damage_troops: int = buildings * _get_march_building_damage_troops_per_point()
	var required_survivors_after_defenders: int = maxi(1, building_damage_troops)
	return defense_strength + defenders + required_survivors_after_defenders


func _get_march_province_diagnostic_snapshot(province_state: Dictionary) -> Dictionary:
	var province_id: int = int(province_state.get("id", -1))
	return {
		"id": province_id,
		"name": _format_province_label(province_id),
		"type": String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
		"faction_id": int(province_state.get("faction_id", 0)),
		"remaining_troops": maxi(0, int(province_state.get("remaining_troops", 0))),
		"boss_troops": _get_enemy_boss_home_defenders(province_state),
		"remaining_buildings": maxi(0, int(province_state.get("remaining_buildings", 0))),
		"invading_troops": maxi(0, int(province_state.get("invading_troops", 0))),
		"defense_strength": _get_march_estimated_defense_strength(province_state),
		"pending_invasion_started_turn": int(province_state.get("pending_invasion_started_turn", -1)),
		"is_enemy_boss_home": _is_enemy_boss_home_destination(province_id),
		"is_friendly_boss_home": _is_friendly_boss_home_destination(province_id)
	}


func _build_march_estimate_diagnostic(destination_state: Dictionary, source_type: String, source_faction: int, moving_troops: int, max_moving_troops: int, scored_prediction: Dictionary = {}) -> Dictionary:
	var same_pending: int = _get_same_faction_pending_invaders(destination_state, source_type, source_faction)
	var effective_attackers: int = moving_troops + same_pending
	var defense_strength: int = _get_march_estimated_defense_strength(destination_state)
	var defenders: int = maxi(0, int(destination_state.get("remaining_troops", 0))) + _get_enemy_boss_home_defenders(destination_state)
	var buildings: int = maxi(0, int(destination_state.get("remaining_buildings", 0)))
	var prediction: Dictionary = scored_prediction
	if prediction.is_empty():
		prediction = _predict_march_combat(destination_state, effective_attackers)
	var attackers_after_defenses: int = int(prediction["attackers_after_defenses"])
	var survivors_after_troops: int = int(prediction["attackers_remaining"])
	var building_damage: int = int(prediction["building_damage"])
	var total_needed: int = _get_total_troops_needed_to_conquer(destination_state)
	var needed_after_pending: int = maxi(1, total_needed + MARCH_DECISIVE_SURVIVOR_MARGIN - same_pending)
	return {
		"moving_troops": moving_troops,
		"max_moving_troops_available": max_moving_troops,
		"same_faction_pending_invaders": same_pending,
		"effective_attackers": effective_attackers,
		"defense_strength": defense_strength,
		"defending_troops": defenders,
		"boss_troops": _get_enemy_boss_home_defenders(destination_state),
		"defending_buildings": buildings,
		"building_damage_troops_per_point": _get_march_building_damage_troops_per_point(),
		"attackers_after_defenses": attackers_after_defenses,
		"survivors_after_troops": survivors_after_troops,
		"estimated_building_damage": building_damage,
		"estimated_will_clear_troops": int(prediction["defenders_remaining"]) == 0,
		"estimated_will_conquer": bool(prediction["conquered"]),
		"total_troops_needed_to_conquer_before_pending": total_needed,
		"troops_needed_to_conquer_after_pending_and_margin": needed_after_pending,
		"had_available_troops_for_conquest_with_margin": max_moving_troops >= needed_after_pending,
		"sent_enough_for_conquest_with_margin": moving_troops >= needed_after_pending
	}


func _get_candidate_march_amount(_candidate: Dictionary, _destination_state: Dictionary, _source_type: String, _source_faction: int, max_moving_troops: int) -> int:
	# Scoring still determines whether to move; once approved, commit the
	# entire mobile force for attacks and allied reinforcements. The source's
	# defensive reserve is already excluded from max_moving_troops.
	return maxi(0, max_moving_troops)

func _score_march_candidate(candidate: Dictionary, destination_state: Dictionary, source_state: Dictionary, snapshot_by_id: Dictionary, source_type: String, source_faction: int, moving_troops: int, reserve: int) -> Dictionary:
	var scored_prediction: Dictionary = {}
	var destination_type: String = String(destination_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	var destination_id: int = int(candidate.get("destination_id", -1))
	var score: float = 0.0
	var reason: String = "pressure"
	var defenders: int = maxi(0, int(destination_state.get("remaining_troops", 0))) + _get_enemy_boss_home_defenders(destination_state)
	var buildings: int = maxi(0, int(destination_state.get("remaining_buildings", 0)))
	# Distance across friendly territory never suppresses reinforcement or invasion.
	if _is_same_owner_state(destination_state, source_type, source_faction):
		var target_troops: int = maxi(MARCH_REINFORCE_TARGET_MINIMUM, _get_march_threshold_for_snapshot(destination_state))
		var ordinary_destination_garrison: int = maxi(0, int(destination_state.get("remaining_troops", 0)))
		var reinforcement_need: int = maxi(0, target_troops - ordinary_destination_garrison)
		score += 180.0 if reinforcement_need > 0 else 45.0
		score += minf(180.0, float(reinforcement_need * 12))
		if _is_same_owner_frontline_state(destination_state, snapshot_by_id, source_type, source_faction):
			score += 80.0
		reason = "reinforce_front"
		# Advancing along a discovered long-distance route should not stall
		# merely because this intermediate garrison is already well stocked.
		if String(candidate.get("candidate_type", "")) == "advance":
			score += 140.0
			reason = "advance_toward_front"
	else:
		var existing_pending: int = 0
		var same_pending_faction: bool = false
		var rival_pending_faction: bool = false
		if source_type == LevelConfig.PROVINCE_TYPE_ENEMY and destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			existing_pending = maxi(0, int(destination_state.get("invading_troops", 0)))
			if existing_pending > 0:
				var pending_faction: int = _normalize_enemy_faction_id(int(destination_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT)))
				same_pending_faction = pending_faction == _normalize_enemy_faction_id(source_faction)
				rival_pending_faction = not same_pending_faction
		var effective_attackers: int = moving_troops + (existing_pending if same_pending_faction else 0)
		var defense_strength: int = _get_march_estimated_defense_strength(destination_state)
		scored_prediction = _predict_march_combat(destination_state, effective_attackers)
		var prediction: Dictionary = scored_prediction
		var attackers_after_defenses: int = int(prediction["attackers_after_defenses"])
		var survivors: int = int(prediction["attackers_remaining"])
		var building_damage: int = int(prediction["building_damage"])
		var will_clear_troops: bool = int(prediction["defenders_remaining"]) == 0
		var will_conquer: bool = bool(prediction["conquered"])
		if will_conquer:
			score += 1000.0
			score += float(maxi(0, survivors) * 20)
			reason = "expected_conquest"
		elif destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and source_type == LevelConfig.PROVINCE_TYPE_ENEMY and attackers_after_defenses > defenders * 0.5:
			score += 350.0
			score += 180.0 if same_pending_faction else 0.0
			reason = "strong_pending_invasion"
		elif will_clear_troops or building_damage > 0:
			score += 180.0 + float(building_damage * 10)
			reason = "attrition_win"
		else:
			score -= 600.0
			reason = "unwinnable"
		if defenders <= 0 or buildings <= 0:
			score += 250.0
		if destination_type == LevelConfig.PROVINCE_TYPE_NEUTRAL:
			score += 120.0
		elif destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			score += 100.0
		if rival_pending_faction:
			score -= 300.0
		if effective_attackers >= maxi(1, defense_strength + defenders):
			score += 60.0
	var source_troops_after: int = maxi(0, int(source_state.get("remaining_troops", 0)) - moving_troops)
	if source_troops_after <= 0:
		score -= 300.0
	elif source_troops_after < reserve:
		score -= 150.0
	if _is_friendly_boss_home_destination(destination_id):
		score += 200.0
	score += randf_range(-MARCH_SCORE_JITTER, MARCH_SCORE_JITTER)
	return {
		"score": score,
		"reason": reason,
		"scored_prediction": scored_prediction
	}


func _choose_best_march_plan(source_id: int, snapshot_by_id: Dictionary, source_state: Dictionary, source_type: String, source_faction: int, max_moving_troops: int, reserve: int, _decisive_conquest_max_moving_troops: int = -1) -> Dictionary:
	var result: Dictionary = {}
	if max_moving_troops <= 0:
		return result
	var candidates: Array[Dictionary] = _collect_march_candidates(source_id, snapshot_by_id, source_type, source_faction)
	var best_score: float = -INF
	var best_rejected: Dictionary = {}
	var candidate_diagnostics: Array[Dictionary] = []
	for candidate in candidates:
		var destination_id: int = int(candidate.get("destination_id", -1))
		var destination_state: Dictionary = snapshot_by_id.get(destination_id, {})
		if destination_state.is_empty():
			continue
		var moving_troops: int = _get_candidate_march_amount(candidate, destination_state, source_type, source_faction, max_moving_troops)
		if moving_troops <= 0:
			continue
		var score_result: Dictionary = _score_march_candidate(candidate, destination_state, source_state, snapshot_by_id, source_type, source_faction, moving_troops, reserve)
		var candidate_score: float = float(score_result.get("score", 0.0))
		var candidate_diagnostic: Dictionary = {
			"destination": _get_march_province_diagnostic_snapshot(destination_state),
			"path": candidate.get("path", []),
			"candidate_type": String(candidate.get("candidate_type", "")),
			"score": candidate_score,
			"reason": String(score_result.get("reason", "")),
			"reserve_limited_max_moving_troops": max_moving_troops,
			"expanded_max_moving_troops": max_moving_troops,
			"reserve_relaxed_for_decisive_conquest": false,
			"estimate": _build_march_estimate_diagnostic(destination_state, source_type, source_faction, moving_troops, max_moving_troops, score_result.get("scored_prediction", {}))
		}
		candidate_diagnostics.append(candidate_diagnostic)
		# Friendly candidates are ordered: shortest-path target first, then its
		# friendly staging province. Use the first candidate that passes the
		# existing minimum action score, instead of overriding it with a
		# higher-scoring but different reinforcement destination.
		var use_candidate: bool = candidate_score > best_score
		if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			use_candidate = result.is_empty() or (best_score < MARCH_MIN_ACTION_SCORE and candidate_score >= MARCH_MIN_ACTION_SCORE)
		if use_candidate:
			best_score = candidate_score
			result = {
				"source_id": source_id,
				"destination_id": destination_id,
				"path": candidate.get("path", []),
				"moving_troops": moving_troops,
				"score": candidate_score,
				"reason": String(score_result.get("reason", "")),
				"candidate_count": candidates.size(),
				"reserve_relaxed_for_decisive_conquest": false,
				"selected_candidate_diagnostic": candidate_diagnostic
			}
		if candidate_score < MARCH_MIN_ACTION_SCORE and (best_rejected.is_empty() or candidate_score > float(best_rejected.get("score", -INF))):
			best_rejected = {
				"destination_id": destination_id,
				"score": candidate_score,
				"reason": String(score_result.get("reason", "")),
				"moving_troops": moving_troops
			}
	if result.is_empty():
		return result
	result["candidate_diagnostics"] = candidate_diagnostics
	if float(result.get("score", 0.0)) < MARCH_MIN_ACTION_SCORE:
		if not best_rejected.is_empty():
			_append_automated_engagement_log_with_priority("March hold: source=%s troops=%d reserve=%d best=%s score=%.1f reason=%s." % [
				_format_province_label(source_id),
				int(source_state.get("remaining_troops", 0)),
				reserve,
				_format_province_label(int(best_rejected.get("destination_id", -1))),
				float(best_rejected.get("score", 0.0)),
				String(best_rejected.get("reason", ""))
			], 98)
			_append_march_diagnostic_record({
				"event_type": "march_hold",
				"source": _get_march_province_diagnostic_snapshot(source_state),
				"source_owner": {
					"type": source_type,
					"faction_id": source_faction
				},
				"reserve": reserve,
				"max_moving_troops": max_moving_troops,
				"best_rejected": best_rejected,
				"candidate_diagnostics": candidate_diagnostics
			})
		return {}
	return result


func _ensure_march_locks_for_current_turn() -> void:
	if _main == null:
		return
	var current_turn: int = int(_main.turn_number)
	if _march_source_lock_turn != current_turn:
		_march_phase_conquered_source_locks.clear()
		_march_source_lock_turn = current_turn


func run_enemy_march_phase(include_friendly_sources: bool = true) -> void:
	if _main == null:
		return
	_ensure_march_locks_for_current_turn()

	var snapshot_by_id: Dictionary = {}
	if _main.province_system != null:
		snapshot_by_id = _main.province_system.make_province_snapshot_by_id()

	var source_ids: Array[int] = []
	var friendly_boss_home_march_metrics: Dictionary = {
		"sources_considered": 0,
		"sources_with_direct_enemy_boss_home_neighbor": 0,
		"planned_moves_to_enemy_boss_home": 0,
		"arrival_attempts": 0,
		"arrival_successes": 0
	}

	for p in _main._province_persistence:
		var province_id: int = int(p.get("id", -1))
		var province_type: String = String(p.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
		if province_type != LevelConfig.PROVINCE_TYPE_ENEMY and province_type != LevelConfig.PROVINCE_TYPE_FRIENDLY:
			continue

		var province_faction: int = 0
		var snapshot_state: Dictionary = snapshot_by_id.get(province_id, {})
		if province_type == LevelConfig.PROVINCE_TYPE_ENEMY:
			province_faction = _normalize_enemy_faction_id(int(snapshot_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT)))
		var is_friendly_side_source: bool = province_type == LevelConfig.PROVINCE_TYPE_FRIENDLY or (province_type == LevelConfig.PROVINCE_TYPE_ENEMY and _is_friendly_boss_faction_id(province_faction))
		if not include_friendly_sources and is_friendly_side_source:
			continue
		if _should_ignore_boss_home_as_march_source(province_id, province_type, province_faction):
			continue
		var troops: int = int(snapshot_state.get("remaining_troops", 0))
		var march_threshold: int = _get_march_threshold_for_snapshot(snapshot_state)
		if troops >= march_threshold:
			source_ids.append(province_id)

	source_ids.shuffle()

	# Attacks resolve immediately. Reinforcements are planned against a single
	# post-attack snapshot, then all departures occur before any arrivals.
	# Thus a province can send its existing troops even if it also receives
	# reinforcements, but the arriving troops cannot move again this turn.
	var marched_sources: Dictionary = {}
	var deferred_reinforcements: Array[Dictionary] = []
	var lock_skips_logged: Dictionary = {}
	for march_pass in range(2):
		var reinforcement_snapshot_by_id: Dictionary = {}
		if march_pass == 1 and _main.province_system != null:
			reinforcement_snapshot_by_id = _main.province_system.make_province_snapshot_by_id()
		for source_id in source_ids:
			if marched_sources.has(source_id):
				continue
			if _march_phase_conquered_source_locks.has(source_id):
				if not lock_skips_logged.has(source_id):
					lock_skips_logged[source_id] = true
					var locked_index: int = -1
					if _main.province_system != null:
						locked_index = int(_main.province_system.find_persistence_index_by_id(source_id))
					if locked_index >= 0:
						var locked_state: Dictionary = _main._province_persistence[locked_index]
						_append_automated_engagement_log_with_priority("March source skipped: source=%s troops=%d reason=arrival_locked pass=%s." % [
							_format_province_label(source_id),
							int(locked_state.get("remaining_troops", 0)),
							"attack" if march_pass == 0 else "reinforcement"
						], 98)
						_append_march_diagnostic_record({
							"event_type": "march_source_skipped",
							"reason": "arrival_locked",
							"pass": "attack" if march_pass == 0 else "reinforcement",
							"source": _get_march_province_diagnostic_snapshot(locked_state)
						})
				continue
			var source_index: int = -1
			if _main.province_system != null:
				source_index = int(_main.province_system.find_persistence_index_by_id(source_id))
			if source_index == -1:
				continue
			var source_state: Dictionary = _main._province_persistence[source_index]
			var source_type: String = String(source_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
			if source_type != LevelConfig.PROVINCE_TYPE_FRIENDLY and source_type != LevelConfig.PROVINCE_TYPE_ENEMY:
				continue

			var source_faction: int = 0
			if source_type == LevelConfig.PROVINCE_TYPE_ENEMY:
				source_faction = _normalize_enemy_faction_id(int(source_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT)))
			var is_friendly_side_source: bool = source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY or (source_type == LevelConfig.PROVINCE_TYPE_ENEMY and _is_friendly_boss_faction_id(source_faction))
			if not include_friendly_sources and is_friendly_side_source:
				continue
			if _should_ignore_boss_home_as_march_source(source_id, source_type, source_faction):
				continue

			var live_snapshot_by_id: Dictionary = reinforcement_snapshot_by_id if march_pass == 1 else {}
			if march_pass == 0 and _main.province_system != null:
				live_snapshot_by_id = _main.province_system.make_province_snapshot_by_id()
			var live_source_state: Dictionary = live_snapshot_by_id.get(source_id, {})
			if live_source_state.is_empty():
				continue

			var leave_behind: int = _get_enemy_march_leave_behind()
			var marchable_troops: int = _get_marchable_troops_for_source(source_id, source_state, source_type)
			var reserve: int = _get_local_defense_need(source_id, live_source_state, live_snapshot_by_id, source_type, source_faction, leave_behind)
			var max_moving_troops: int = maxi(0, marchable_troops - reserve)
			if max_moving_troops <= 0:
				continue

			if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and march_pass == 0:
				friendly_boss_home_march_metrics["sources_considered"] = int(friendly_boss_home_march_metrics.get("sources_considered", 0)) + 1
				var direct_neighbors: Array[int] = []
				if _main.province_system != null:
					direct_neighbors = _main.province_system.normalize_neighbor_ids(live_source_state.get("neighbors", []))
				var has_direct_enemy_boss_home_neighbor: bool = false
				for neighbor_id in direct_neighbors:
					if _is_enemy_boss_home_destination(int(neighbor_id)):
						has_direct_enemy_boss_home_neighbor = true
						break
				if has_direct_enemy_boss_home_neighbor:
					friendly_boss_home_march_metrics["sources_with_direct_enemy_boss_home_neighbor"] = int(friendly_boss_home_march_metrics.get("sources_with_direct_enemy_boss_home_neighbor", 0)) + 1

			var plan: Dictionary = _choose_best_march_plan(source_id, live_snapshot_by_id, live_source_state, source_type, source_faction, max_moving_troops, reserve, marchable_troops)
			if plan.is_empty():
				continue
			var path: Array[int] = []
			var raw_plan_path: Array = plan.get("path", [])
			for path_id in raw_plan_path:
				path.append(int(path_id))
			var destination_id: int = int(plan.get("destination_id", -1))
			var moving_troops: int = maxi(0, int(plan.get("moving_troops", 0)))
			if destination_id < 0 or moving_troops <= 0:
				continue
			if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and _is_enemy_boss_home_destination(destination_id):
				friendly_boss_home_march_metrics["planned_moves_to_enemy_boss_home"] = int(friendly_boss_home_march_metrics.get("planned_moves_to_enemy_boss_home", 0)) + 1

			var source_before_diagnostic: Dictionary = _get_march_province_diagnostic_snapshot(source_state)
			var destination_before_state: Dictionary = live_snapshot_by_id.get(destination_id, {})
			var destination_before_diagnostic: Dictionary = _get_march_province_diagnostic_snapshot(destination_before_state) if not destination_before_state.is_empty() else {}
			var is_reinforcement: bool = _is_same_owner_state(destination_before_state, source_type, source_faction)
			if (march_pass == 0 and is_reinforcement) or (march_pass == 1 and not is_reinforcement):
				continue

			_append_automated_engagement_log_with_priority("March plan: source=%s troops=%d reserve=%d candidates=%d chosen=%s score=%.1f reason=%s moving=%d path=%s." % [
				_format_province_label(source_id),
				int(live_source_state.get("remaining_troops", 0)),
				reserve,
				int(plan.get("candidate_count", 0)),
				_format_province_label(destination_id),
				float(plan.get("score", 0.0)),
				String(plan.get("reason", "")),
				moving_troops,
				_format_province_id_list_text(path)
			], 98)

			if march_pass == 1:
				# Deduct the already-present troops now; do not give any other
				# province its incoming troops until *all* sources have departed.
				source_state["remaining_troops"] = int(source_state.get("remaining_troops", 0)) - moving_troops
				_sync_friendly_boss_garrison(source_state)
				marched_sources[source_id] = true
				deferred_reinforcements.append({
					"source_id": source_id,
					"destination_id": destination_id,
					"source_type": source_type,
					"source_faction": source_faction,
					"moving_troops": moving_troops,
					"path": path,
					"plan": plan,
					"reserve": reserve,
					"marchable_troops": marchable_troops,
					"max_moving_troops": max_moving_troops,
					"source_before": source_before_diagnostic,
					"source_after": _get_march_province_diagnostic_snapshot(source_state)
				})
				continue

			source_state["remaining_troops"] = int(source_state.get("remaining_troops", 0)) - moving_troops
			_sync_friendly_boss_garrison(source_state)
			var arrival_applied: bool = resolve_march_arrival(destination_id, moving_troops, source_type, source_faction, source_id)
			if source_type == LevelConfig.PROVINCE_TYPE_FRIENDLY and _is_enemy_boss_home_destination(destination_id):
				friendly_boss_home_march_metrics["arrival_attempts"] = int(friendly_boss_home_march_metrics.get("arrival_attempts", 0)) + 1
				if arrival_applied:
					friendly_boss_home_march_metrics["arrival_successes"] = int(friendly_boss_home_march_metrics.get("arrival_successes", 0)) + 1
			if arrival_applied:
				marched_sources[source_id] = true
			if not arrival_applied:
				source_state["remaining_troops"] = int(source_state.get("remaining_troops", 0)) + moving_troops
				_sync_friendly_boss_garrison(source_state)
			elif _main.has_method("_record_province_history_event"):
				_main.call("_record_province_history_event", source_state, "troop_departure", "Troops departed", "%d troops marched to %s via %s. Garrison: %d -> %d (reserve)." % [
					moving_troops, _format_province_label(destination_id), _format_province_id_list_text(path),
					maxi(0, int(source_state.get("remaining_troops", 0))) + moving_troops, maxi(0, int(source_state.get("remaining_troops", 0)))
				])
			var source_after_diagnostic: Dictionary = _get_march_province_diagnostic_snapshot(source_state)
			var destination_after_diagnostic: Dictionary = {}
			if _main.province_system != null:
				var destination_after_index: int = int(_main.province_system.find_persistence_index_by_id(destination_id))
				if destination_after_index >= 0:
					destination_after_diagnostic = _get_march_province_diagnostic_snapshot(_main._province_persistence[destination_after_index])
			_append_march_diagnostic_record({
				"event_type": "march_execution",
				"source_owner": {
					"type": source_type,
					"faction_id": source_faction
				},
				"reserve": reserve,
				"marchable_troops": marchable_troops,
				"max_moving_troops": max_moving_troops,
				"moving_troops": moving_troops,
				"arrival_applied": arrival_applied,
				"plan": {
					"destination_id": destination_id,
					"path": path,
					"score": float(plan.get("score", 0.0)),
					"reason": String(plan.get("reason", "")),
					"candidate_count": int(plan.get("candidate_count", 0)),
					"reserve_relaxed_for_decisive_conquest": bool(plan.get("reserve_relaxed_for_decisive_conquest", false)),
					"selected_candidate_diagnostic": plan.get("selected_candidate_diagnostic", {})
				},
				"source_before": source_before_diagnostic,
				"destination_before": destination_before_diagnostic,
				"source_after": source_after_diagnostic,
				"destination_after": destination_after_diagnostic,
				"candidate_diagnostics": plan.get("candidate_diagnostics", [])
			})

	# Every reinforcement source has already paid for its outgoing order.
	# Applying arrivals now prevents source order from changing who can march.
	for reinforcement_order in deferred_reinforcements:
		var queued_source_id: int = int(reinforcement_order.get("source_id", -1))
		var queued_destination_id: int = int(reinforcement_order.get("destination_id", -1))
		var queued_troops: int = int(reinforcement_order.get("moving_troops", 0))
		var queued_source_type: String = String(reinforcement_order.get("source_type", ""))
		var queued_source_faction: int = int(reinforcement_order.get("source_faction", 0))
		var queued_path: Array[int] = reinforcement_order.get("path", [])
		var queued_plan: Dictionary = reinforcement_order.get("plan", {})
		var queued_source_index: int = int(_main.province_system.find_persistence_index_by_id(queued_source_id))
		if queued_source_index < 0:
			continue
		var queued_source_state: Dictionary = _main._province_persistence[queued_source_index]
		var queued_destination_before: Dictionary = {}
		var queued_destination_index: int = int(_main.province_system.find_persistence_index_by_id(queued_destination_id))
		if queued_destination_index >= 0:
			queued_destination_before = _get_march_province_diagnostic_snapshot(_main._province_persistence[queued_destination_index])
		var queued_applied: bool = resolve_march_arrival(queued_destination_id, queued_troops, queued_source_type, queued_source_faction, queued_source_id)
		var queued_source_after: Dictionary = reinforcement_order.get("source_after", {})
		if not queued_applied:
			queued_source_state["remaining_troops"] = int(queued_source_state.get("remaining_troops", 0)) + queued_troops
			_sync_friendly_boss_garrison(queued_source_state)
			queued_source_after = _get_march_province_diagnostic_snapshot(queued_source_state)
		elif _main.has_method("_record_province_history_event"):
			var original_source: Dictionary = reinforcement_order.get("source_before", {})
			_main.call("_record_province_history_event", queued_source_state, "troop_departure", "Troops departed", "%d troops marched to %s via %s. Garrison: %d -> %d (reserve)." % [
				queued_troops, _format_province_label(queued_destination_id), _format_province_id_list_text(queued_path),
				int(original_source.get("remaining_troops", 0)), int(queued_source_after.get("remaining_troops", 0))
			])
		var queued_destination_after: Dictionary = {}
		if queued_destination_index >= 0:
			queued_destination_after = _get_march_province_diagnostic_snapshot(_main._province_persistence[queued_destination_index])
		_append_march_diagnostic_record({
			"event_type": "march_execution",
			"source_owner": {
				"type": queued_source_type,
				"faction_id": queued_source_faction
			},
			"reserve": int(reinforcement_order.get("reserve", 0)),
			"marchable_troops": int(reinforcement_order.get("marchable_troops", 0)),
			"max_moving_troops": int(reinforcement_order.get("max_moving_troops", 0)),
			"moving_troops": queued_troops,
			"arrival_applied": queued_applied,
			"plan": {
				"destination_id": queued_destination_id,
				"path": queued_path,
				"score": float(queued_plan.get("score", 0.0)),
				"reason": String(queued_plan.get("reason", "")),
				"candidate_count": int(queued_plan.get("candidate_count", 0)),
				"reserve_relaxed_for_decisive_conquest": bool(queued_plan.get("reserve_relaxed_for_decisive_conquest", false)),
				"selected_candidate_diagnostic": queued_plan.get("selected_candidate_diagnostic", {})
			},
			"source_before": reinforcement_order.get("source_before", {}),
			"destination_before": queued_destination_before,
			"source_after": queued_source_after,
			"destination_after": queued_destination_after,
			"candidate_diagnostics": queued_plan.get("candidate_diagnostics", [])
		})

	var sources_considered: int = int(friendly_boss_home_march_metrics.get("sources_considered", 0))
	var direct_neighbor_sources: int = int(friendly_boss_home_march_metrics.get("sources_with_direct_enemy_boss_home_neighbor", 0))
	var planned_boss_home_moves: int = int(friendly_boss_home_march_metrics.get("planned_moves_to_enemy_boss_home", 0))
	var arrival_attempts: int = int(friendly_boss_home_march_metrics.get("arrival_attempts", 0))
	var arrival_successes: int = int(friendly_boss_home_march_metrics.get("arrival_successes", 0))
	if sources_considered > 0 or direct_neighbor_sources > 0 or planned_boss_home_moves > 0 or arrival_attempts > 0:
		_append_automated_engagement_log_with_priority("Boss-home march debug: friendly sources=%d, direct-neighbor boss homes=%d, planned boss-home marches=%d, arrivals=%d, successes=%d, blocked=%d." % [
			sources_considered,
			direct_neighbor_sources,
			planned_boss_home_moves,
			arrival_attempts,
			arrival_successes,
			maxi(0, arrival_attempts - arrival_successes)
		], 98)

	if include_friendly_sources:
		_move_friendly_boss_after_marches()
	resolve_destroyed_enemy_provinces()
	if _main.province_system != null:
		_apply_province_visuals_if_preview_idle()



func _clear_friendly_boss_pending_fields(province_state: Dictionary) -> void:
	province_state["friendly_boss_invasion_pending"] = false
	province_state["friendly_boss_invading_troops"] = 0
	province_state["friendly_boss_invader_id"] = -1
	province_state["friendly_boss_defending_enemy_boss_id"] = -1
	province_state["friendly_boss_invasion_started_turn"] = -1


func _is_valid_friendly_boss_pending_invasion(province_state: Dictionary, province_id: int, expected_boss_id: int = -1) -> bool:
	if not bool(province_state.get("friendly_boss_invasion_pending", false)):
		return false
	if province_id < 0:
		return false
	var invading_boss_id: int = int(province_state.get("friendly_boss_invader_id", -1))
	if expected_boss_id >= 0 and invading_boss_id != expected_boss_id:
		return false
	if invading_boss_id < 0:
		return false
	if maxi(0, int(province_state.get("friendly_boss_invading_troops", 0))) <= 0:
		return false
	if int(province_state.get("friendly_boss_invasion_started_turn", -1)) < 0:
		return false
	if not _is_enemy_boss_home_destination(province_id):
		return false
	var boss_system = _get_boss_system()
	if boss_system == null:
		return false
	if boss_system.has_method("is_boss_active") and not bool(boss_system.is_boss_active(invading_boss_id)):
		return false
	if boss_system.has_method("get_boss_current_province_id") and int(boss_system.get_boss_current_province_id(invading_boss_id)) != province_id:
		return false
	var defending_enemy_boss_id: int = int(province_state.get("friendly_boss_defending_enemy_boss_id", -1))
	if defending_enemy_boss_id >= 0 and boss_system.has_method("is_boss_active") and not bool(boss_system.is_boss_active(defending_enemy_boss_id)):
		return false
	return true


func normalize_friendly_boss_invasion_state(log_context: String = "") -> int:
	if _main == null:
		return 0
	var cleared_count: int = 0
	for province_state_any in _main._province_persistence:
		if not (province_state_any is Dictionary):
			continue
		var province_state: Dictionary = province_state_any
		var province_id: int = int(province_state.get("id", -1))
		if bool(province_state.get("friendly_boss_invasion_pending", false)):
			if _is_valid_friendly_boss_pending_invasion(province_state, province_id):
				continue
			_clear_friendly_boss_pending_fields(province_state)
			cleared_count += 1
			continue
		var has_orphan_invader_fields: bool = int(province_state.get("friendly_boss_invading_troops", 0)) > 0 or int(province_state.get("friendly_boss_invader_id", -1)) >= 0 or int(province_state.get("friendly_boss_defending_enemy_boss_id", -1)) >= 0 or int(province_state.get("friendly_boss_invasion_started_turn", -1)) >= 0
		if has_orphan_invader_fields:
			_clear_friendly_boss_pending_fields(province_state)
			cleared_count += 1
	if cleared_count > 0 and log_context.strip_edges() != "":
		_append_automated_engagement_log_with_priority("Friendly boss invasion cleanup: cleared %d stale pending marker%s (%s)." % [
			cleared_count,
			"" if cleared_count == 1 else "s",
			log_context.strip_edges()
		], 98)
	return cleared_count

func _move_friendly_boss_after_marches() -> void:
	if _main == null:
		return
	normalize_friendly_boss_invasion_state("before friendly boss movement")
	if _main.province_system == null:
		_append_automated_engagement_log_with_priority("Friendly boss move debug: skipped because province_system is null.", 98)
		return
	var boss_system = _get_boss_system()
	var friendly_boss_id: int = _get_active_friendly_boss_id()
	if friendly_boss_id < 0 or boss_system == null:
		_append_automated_engagement_log_with_priority("Friendly boss move debug: skipped because no active friendly boss was found.", 98)
		return
	if not boss_system.has_method("get_boss_current_province_id") or not boss_system.has_method("set_boss_current_province_id"):
		_append_automated_engagement_log_with_priority("Friendly boss move debug: skipped because boss movement methods are unavailable.", 98)
		return
	var source_id: int = int(boss_system.get_boss_current_province_id(friendly_boss_id))
	if source_id < 0:
		source_id = int(boss_system.get_boss_home_province_id(friendly_boss_id)) if boss_system.has_method("get_boss_home_province_id") else -1
	if source_id < 0:
		_append_automated_engagement_log_with_priority("Friendly boss move debug: skipped because no valid source province was found for the friendly boss.", 98)
		return
	var snapshot_by_id: Dictionary = _main.province_system.make_province_snapshot_by_id()
	var movement_plan: Dictionary = _plan_friendly_boss_move_toward_enemy_boss_home(source_id, snapshot_by_id)
	var path: Array[int] = []
	var considered_neighbors: Array[int] = []
	var candidate_enemy_boss_homes: Array[int] = []
	var existing_enemy_boss_homes_global: Array[int] = []
	var raw_path: Variant = movement_plan.get("path", [])
	if raw_path is Array:
		for entry in raw_path:
			path.append(int(entry))
	var raw_considered: Variant = movement_plan.get("considered_neighbors", [])
	if raw_considered is Array:
		for entry in raw_considered:
			considered_neighbors.append(int(entry))
	var raw_enemy_homes: Variant = movement_plan.get("candidate_enemy_boss_homes", [])
	if raw_enemy_homes is Array:
		for entry in raw_enemy_homes:
			candidate_enemy_boss_homes.append(int(entry))
	var raw_global_enemy_homes: Variant = movement_plan.get("existing_enemy_boss_homes_global", [])
	if raw_global_enemy_homes is Array:
		for entry in raw_global_enemy_homes:
			existing_enemy_boss_homes_global.append(int(entry))
	var source_state_for_log: Dictionary = snapshot_by_id.get(source_id, {})
	var active_boss_rows: Array[String] = _collect_active_boss_home_debug_rows()
	_append_automated_engagement_log_with_priority("Friendly boss move plan: boss_id=%d source=%s type=%s faction=%d troops=%d boss_troops=%d considered=%s enemy_boss_homes=%s global_enemy_boss_homes=%s path=%s reason=%s active_bosses=[%s]." % [
		friendly_boss_id,
		_format_province_label(source_id),
		String(source_state_for_log.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
		int(source_state_for_log.get("faction_id", 0)),
		int(source_state_for_log.get("remaining_troops", 0)),
		int(boss_system.get_boss_home_troop_count(friendly_boss_id)) if boss_system.has_method("get_boss_home_troop_count") else 0,
		_format_province_id_list_text(considered_neighbors),
		_format_province_id_list_text(candidate_enemy_boss_homes),
		_format_province_id_list_text(existing_enemy_boss_homes_global),
		_format_province_id_list_text(path),
		String(movement_plan.get("reason", "")),
		", ".join(active_boss_rows)
	], 98)
	if path.size() < 2:
		_append_automated_engagement_log_with_priority("Friendly boss move debug: no movement executed because the planned path has fewer than 2 provinces.", 98)
		return
	var destination_id: int = int(path[1])
	var src_idx: int = _main.province_system.find_persistence_index_by_id(source_id)
	var dst_idx: int = _main.province_system.find_persistence_index_by_id(destination_id)
	if src_idx < 0 or dst_idx < 0:
		_append_automated_engagement_log_with_priority("Friendly boss move debug: movement aborted because source/destination persistence records were missing (source_idx=%d, destination_idx=%d)." % [src_idx, dst_idx], 98)
		return
	var src_state: Dictionary = _main._province_persistence[src_idx]
	var dst_state: Dictionary = _main._province_persistence[dst_idx]
	var destination_history_before: Dictionary = ProvinceHistoryScript.snapshot(dst_state)
	if bool(src_state.get("friendly_boss_invasion_pending", false)) and int(src_state.get("friendly_boss_invader_id", -1)) == friendly_boss_id:
		var pending_started_turn: int = int(src_state.get("friendly_boss_invasion_started_turn", -1))
		var pending_invading_troops: int = maxi(0, int(src_state.get("friendly_boss_invading_troops", 0)))
		if _is_valid_friendly_boss_pending_invasion(src_state, source_id, friendly_boss_id):
			_append_automated_engagement_log_with_priority("Friendly boss move debug: waiting at %s because a boss-home invasion is still pending (started_turn=%d pending_troops=%d)." % [
				_format_province_label(source_id),
				pending_started_turn,
				pending_invading_troops
			], 98)
			return
		_clear_friendly_boss_pending_fields(src_state)
		_append_automated_engagement_log_with_priority("Friendly boss move debug: cleared stale pending-invasion marker at %s (started_turn=%d pending_troops=%d) before moving." % [
			_format_province_label(source_id),
			pending_started_turn,
			pending_invading_troops
		], 98)
	var boss_troops: int = maxi(0, int(boss_system.get_boss_home_troop_count(friendly_boss_id))) if boss_system.has_method("get_boss_home_troop_count") else 0
	if boss_troops <= 0:
		if boss_system.has_method("mark_boss_dead"):
			boss_system.mark_boss_dead(friendly_boss_id)
		for province_state_any in _main._province_persistence:
			var province_state: Dictionary = province_state_any
			if int(province_state.get("friendly_boss_resident_id", -1)) == friendly_boss_id:
				province_state["friendly_boss_resident_id"] = -1
			if int(province_state.get("friendly_boss_invader_id", -1)) == friendly_boss_id:
				province_state["friendly_boss_invasion_pending"] = false
				province_state["friendly_boss_invading_troops"] = 0
				province_state["friendly_boss_invader_id"] = -1
				province_state["friendly_boss_defending_enemy_boss_id"] = -1
				province_state["friendly_boss_invasion_started_turn"] = -1
		_append_automated_engagement_log_with_priority("Friendly boss move debug: boss removed because hp-linked core troops reached 0.", 98)
		return
	var boss_source_garrison_before: int = int(src_state.get("remaining_troops", 0))
	var boss_destination_garrison_before: int = int(dst_state.get("remaining_troops", 0))
	var boss_marching_troops: int = boss_troops
	var boss_hp_before: int = int(boss_system.get_total_remaining_hit_points(friendly_boss_id)) if boss_system.has_method("get_total_remaining_hit_points") else 0
	var source_resident_id: int = int(src_state.get("friendly_boss_resident_id", -1))
	if source_resident_id == friendly_boss_id:
		var source_base: int = maxi(0, int(src_state.get("remaining_troops", 0)) - boss_troops)
		src_state["remaining_troops"] = source_base
		src_state["friendly_boss_base_troops"] = source_base
		src_state["friendly_boss_resident_id"] = -1
		src_state["is_boss_home"] = false
	boss_system.set_boss_current_province_id(friendly_boss_id, destination_id)
	var destination_type: String = String(dst_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	var destination_faction: int = int(dst_state.get("faction_id", 0))
	var is_enemy_boss_home_destination: bool = _is_enemy_boss_home_destination(destination_id)
	var ended_in_friendly_control: bool = (destination_type == LevelConfig.PROVINCE_TYPE_FRIENDLY or _is_friendly_boss_faction_id(destination_faction)) and not is_enemy_boss_home_destination
	var surviving_boss_troops: int = boss_troops
	if ended_in_friendly_control:
		var destination_base: int = maxi(0, int(dst_state.get("remaining_troops", 0)))
		dst_state["friendly_boss_base_troops"] = destination_base
		dst_state["friendly_boss_resident_id"] = friendly_boss_id
		dst_state["remaining_troops"] = destination_base + boss_troops
		dst_state["friendly_boss_invasion_pending"] = false
		dst_state["friendly_boss_invading_troops"] = 0
		dst_state["friendly_boss_invader_id"] = -1
		dst_state["friendly_boss_defending_enemy_boss_id"] = -1
	elif is_enemy_boss_home_destination:
		var friendly_boss_faction_id_enemy_home: int = int(src_state.get("faction_id", 0))
		if boss_system.has_method("get_friendly_boss_faction_id"):
			friendly_boss_faction_id_enemy_home = int(boss_system.get_friendly_boss_faction_id())
		# Preserve the enemy boss home's actual owner and defenders. The
		# friendly boss is an invading army, not an occupying garrison.
		dst_state["friendly_boss_resident_id"] = -1
		dst_state["friendly_boss_base_troops"] = 0
		dst_state["friendly_boss_invasion_pending"] = true
		dst_state["friendly_boss_invading_troops"] = boss_troops
		dst_state["friendly_boss_invader_id"] = friendly_boss_id
		var destination_enemy_boss_id: int = -1
		if boss_system.has_method("get_boss_id_for_home_province_id"):
			destination_enemy_boss_id = int(boss_system.get_boss_id_for_home_province_id(destination_id))
		dst_state["friendly_boss_defending_enemy_boss_id"] = destination_enemy_boss_id
		dst_state["friendly_boss_invasion_started_turn"] = int(_main.get("turn_number"))
		if _main.has_method("_record_province_history_event"):
			_main.call("_record_province_history_event", dst_state, "invasion_attempt", "Friendly boss assault pending", "Friendly boss %d arrived from %s with %d troops to assault enemy boss %d. Player intervention is pending; the boss armies remain separate." % [friendly_boss_id, _format_province_label(source_id), boss_troops, destination_enemy_boss_id])
	else:
		var defenders: int = maxi(0, int(dst_state.get("remaining_troops", 0)))
		var losses: int = mini(defenders, boss_troops)
		# The boss's personal army attacks independently from the province
		# garrison. One-for-one troop losses must not damage the head hit zone.
		if losses > 0 and boss_system.has_method("apply_nonlethal_home_troop_losses"):
			boss_troops = maxi(0, int(boss_system.apply_nonlethal_home_troop_losses(losses, friendly_boss_id)))
		else:
			boss_troops = maxi(0, boss_troops - losses)
		surviving_boss_troops = boss_troops
		dst_state["remaining_troops"] = maxi(0, defenders - losses)
		if surviving_boss_troops <= 0:
			if _main.has_method("_record_province_history_event"):
				_main.call("_record_province_history_event", src_state, "troop_departure", "Friendly boss troops departed", "%d boss troops left for %s and were lost in the attack." % [boss_marching_troops, _format_province_label(destination_id)])
				_main.call("_record_province_history_event", dst_state, "battle", "Boss invasion repelled", "%d boss troops attacked from %s; %d resident defenders and %d boss troops fell. The boss army was eliminated." % [boss_marching_troops, _format_province_label(source_id), losses, boss_marching_troops])
			if _main.has_method("_record_province_history_change"):
				_main.call("_record_province_history_change", dst_state, destination_history_before, "Friendly boss invasion repelled", "Friendly boss %d attacked from %s; %d defenders fell, but the boss army was destroyed." % [friendly_boss_id, _format_province_label(source_id), losses])
			if boss_system.has_method("mark_boss_dead"):
				boss_system.mark_boss_dead(friendly_boss_id)
			_append_automated_engagement_log_with_priority("Friendly boss move debug: boss died attacking %s after 1-for-1 losses (%d vs %d)." % [_format_province_label(destination_id), boss_troops, defenders], 98)
			return
		if _main.province_system != null:
			_main.province_system.reset_construction_on_owner_change(dst_state, String(dst_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)), LevelConfig.PROVINCE_TYPE_FRIENDLY)
		dst_state["type"] = LevelConfig.PROVINCE_TYPE_FRIENDLY
		dst_state["faction_id"] = 0
		if _main.province_system != null:
			# Like a troop-march conquest, destroy the former owner's buildings.
			_main.province_system.clear_typed_buildings(dst_state)
			_main.province_system.ensure_minimum_conquest_farm(dst_state)
		var conquered_counts: Dictionary = _get_conquered_province_counts(LevelConfig.PROVINCE_TYPE_FRIENDLY, dst_state)
		var conquered_base_troops: int = maxi(0, int(conquered_counts.get("remaining_troops", 0)))
		dst_state["friendly_boss_base_troops"] = conquered_base_troops
		dst_state["friendly_boss_resident_id"] = friendly_boss_id
		dst_state["remaining_troops"] = conquered_base_troops + surviving_boss_troops
		dst_state["friendly_boss_invasion_pending"] = false
		dst_state["friendly_boss_invading_troops"] = 0
		dst_state["friendly_boss_invader_id"] = -1
		dst_state["friendly_boss_defending_enemy_boss_id"] = -1
		dst_state["friendly_boss_invasion_started_turn"] = -1
		if _main.has_method("_record_province_history_event"):
			_main.call("_record_province_history_event", dst_state, "battle", "Friendly boss conquest battle", "Friendly boss %d attacked from %s with %d troops. %d defenders and %d boss troops fell; %d boss troops survived. Boss body-part HP: %d -> %d." % [friendly_boss_id, _format_province_label(source_id), boss_marching_troops, losses, losses, surviving_boss_troops, boss_hp_before, int(boss_system.get_total_remaining_hit_points(friendly_boss_id))])
		if _main.has_method("_record_province_history_change"):
			_main.call("_record_province_history_change", dst_state, destination_history_before, "Friendly boss conquest", "Boss %d arrived from %s; %d defenders and %d boss troops fell. %d boss troops survived; prior buildings were destroyed." % [friendly_boss_id, _format_province_label(source_id), losses, losses, surviving_boss_troops])
		_append_automated_engagement_log_with_priority("Friendly boss battle accounting: boss_id=%d source=%s destination=%s defenders_before=%d defenders_lost=%d boss_troops_before=%d boss_troops_lost=%d boss_troops_after=%d boss_hp_before=%d boss_hp_after=%d owner_before=%s:%d owner_after=%s:%d garrison_before=%d garrison_after=%d." % [friendly_boss_id, _format_province_label(source_id), _format_province_label(destination_id), int(destination_history_before.get("remaining_troops", 0)), losses, boss_marching_troops, losses, surviving_boss_troops, boss_hp_before, int(boss_system.get_total_remaining_hit_points(friendly_boss_id)), String(destination_history_before.get("type", "")), int(destination_history_before.get("faction_id", 0)), String(dst_state.get("type", "")), int(dst_state.get("faction_id", 0)), boss_destination_garrison_before, int(dst_state.get("remaining_troops", 0))], 98)
		_append_automated_engagement_log_with_priority("Friendly boss move debug: immediate battle at %s removed %d troop%s each side; boss survives with %d troop%s." % [
			_format_province_label(destination_id),
			losses,
			"" if losses == 1 else "s",
			surviving_boss_troops,
			"" if surviving_boss_troops == 1 else "s"
		], 98)
	if _main.has_method("_record_province_history_event"):
		_main.call("_record_province_history_event", src_state, "troop_departure", "Friendly boss troops departed", "%d boss troops moved from %s to %s. Displayed garrison: %d -> %d (boss troops can be part of an overlay)." % [
			boss_marching_troops, _format_province_label(source_id), _format_province_label(destination_id),
			boss_source_garrison_before, int(src_state.get("remaining_troops", 0))
		])
		var boss_arrival_detail: String = "%d boss troops marched from %s to %s; %d remain after movement and any immediate combat. Displayed garrison: %d -> %d." % [
			boss_marching_troops, _format_province_label(source_id), _format_province_label(destination_id),
			surviving_boss_troops, boss_destination_garrison_before, int(dst_state.get("remaining_troops", 0))
		]
		if is_enemy_boss_home_destination:
			boss_arrival_detail += " Enemy boss-home assault is pending; no automatic boss-on-boss combat has resolved yet."
		_main.call("_record_province_history_event", dst_state, "troop_arrival", "Friendly boss troops arrived", boss_arrival_detail)
	var destination_is_enemy_boss_home: bool = _is_enemy_boss_home_destination(destination_id)
	var destination_is_friendly_boss_home: bool = _is_friendly_boss_home_destination(destination_id)
	var visual_expected_pending_invasion: bool = bool(dst_state.get("friendly_boss_invasion_pending", false)) and destination_is_enemy_boss_home
	var visual_expected_sprite_variant: String = "invading" if visual_expected_pending_invasion else "normal"
	var visual_expected_anchor_province_id: int = destination_id if visual_expected_pending_invasion else source_id
	var visual_expected_anchor_mode: String = "enemy_boss_head" if visual_expected_pending_invasion else "province_center"
	var visual_expected_over_enemy_boss_id: int = int(dst_state.get("friendly_boss_defending_enemy_boss_id", -1)) if visual_expected_pending_invasion else -1
	_append_automated_engagement_log_with_priority("Friendly boss move result: boss_id=%d source=%s destination=%s boss_troops=%d destination_type=%s destination_faction=%d destination_enemy_boss_home=%s destination_friendly_boss_home=%s invasion_pending=%s invasion_troops=%d destination_resident=%d destination_base=%d." % [
		friendly_boss_id,
		_format_province_label(source_id),
		_format_province_label(destination_id),
		boss_troops,
		String(dst_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
		int(dst_state.get("faction_id", 0)),
		str(destination_is_enemy_boss_home),
		str(destination_is_friendly_boss_home),
		str(bool(dst_state.get("friendly_boss_invasion_pending", false))),
		int(dst_state.get("friendly_boss_invading_troops", 0)),
		int(dst_state.get("friendly_boss_resident_id", -1)),
		int(dst_state.get("friendly_boss_base_troops", 0))
	], 98)
	_append_automated_engagement_log_with_priority("Friendly boss visual expectation: boss_id=%d source=%s destination=%s expected_sprite=%s expected_anchor_province=%s expected_anchor_mode=%s expected_over_enemy_boss_id=%d pending_invasion=%s." % [
		friendly_boss_id,
		_format_province_label(source_id),
		_format_province_label(destination_id),
		visual_expected_sprite_variant,
		_format_province_label(visual_expected_anchor_province_id),
		visual_expected_anchor_mode,
		visual_expected_over_enemy_boss_id,
		str(visual_expected_pending_invasion)
	], 98)


func _plan_friendly_boss_move_toward_enemy_boss_home(source_id: int, snapshot_by_id: Dictionary) -> Dictionary:
	var result: Dictionary = {
		"path": [],
		"considered_neighbors": [],
		"candidate_enemy_boss_homes": [],
		"existing_enemy_boss_homes_global": [],
		"reason": ""
	}
	if source_id < 0 or not snapshot_by_id.has(source_id):
		result["reason"] = "invalid_source"
		return result

	var source_state: Dictionary = snapshot_by_id.get(source_id, {})
	var considered_neighbors: Array[int] = _get_effective_march_neighbors(source_state, snapshot_by_id, false)
	considered_neighbors = _append_enemy_boss_home_neighbors_for_friendly(source_state, snapshot_by_id, considered_neighbors)
	result["considered_neighbors"] = considered_neighbors
	for neighbor_id in considered_neighbors:
		if _is_enemy_boss_home_destination(int(neighbor_id)):
			var enemy_boss_home_id: int = int(neighbor_id)
			if not (result["candidate_enemy_boss_homes"] as Array).has(enemy_boss_home_id):
				(result["candidate_enemy_boss_homes"] as Array).append(enemy_boss_home_id)
	for province_state_any in snapshot_by_id.values():
		var province_state: Dictionary = province_state_any
		var province_id: int = int(province_state.get("id", -1))
		if province_id < 0:
			continue
		if not _is_enemy_boss_home_destination(province_id):
			continue
		if not (result["existing_enemy_boss_homes_global"] as Array).has(province_id):
			(result["existing_enemy_boss_homes_global"] as Array).append(province_id)
	(result["existing_enemy_boss_homes_global"] as Array).sort()

	var enemy_boss_home_path: Array[int] = _find_enemy_boss_home_path_for_friendly(source_id, snapshot_by_id)
	if enemy_boss_home_path.size() >= 2:
		result["path"] = enemy_boss_home_path
		result["reason"] = "found_enemy_boss_home_target"
		return result

	var has_frontline_target: bool = false
	for province_state_any in snapshot_by_id.values():
		var province_state: Dictionary = province_state_any
		if _is_frontline_target_for_owner(province_state, LevelConfig.PROVINCE_TYPE_FRIENDLY, 0, true, false, false):
			has_frontline_target = true
			break

	var frontline_path: Array[int] = _find_frontline_path(source_id, snapshot_by_id)
	result["path"] = frontline_path
	if frontline_path.size() >= 2:
		result["reason"] = "found_frontline_target"
	elif has_frontline_target:
		result["reason"] = "no_path_to_frontline_target"
	else:
		result["reason"] = "no_frontline_targets"
	return result


func _trigger_auto_engagement_preview(province_id: int, attacker_troops: int, defender_troops: int, attacker_faction_id: int, defender_faction_id: int, defender_buildings: int = 0, attacker_type: String = LevelConfig.PROVINCE_TYPE_ENEMY, defender_type: String = LevelConfig.PROVINCE_TYPE_NEUTRAL, combat_result: Dictionary = {}) -> void:
	if _main == null or not _main.has_method("render_auto_engagement_preview"):
		return
	if attacker_troops <= 0 and defender_troops <= 0:
		return
	_main.render_auto_engagement_preview(province_id, attacker_troops, defender_troops, attacker_faction_id, defender_faction_id, defender_buildings, attacker_type, defender_type, [], -1, false, combat_result)


func _apply_province_visuals_if_preview_idle() -> void:
	if _main == null or _main.province_system == null:
		return
	if _main.province_system.has_method("apply_persistence_to_province_visuals_respecting_deferral"):
		_main.province_system.call("apply_persistence_to_province_visuals_respecting_deferral")
	elif _main.has_method("is_auto_engagement_preview_active") and bool(_main.call("is_auto_engagement_preview_active")):
		return
	else:
		_main.province_system.apply_persistence_to_province_visuals()


func apply_invasion_building_damage_and_conquest(province_state: Dictionary) -> void:
	if _main == null:
		return
	var province_id: int = int(province_state.get("id", -1))
	_log_skip_to_end_damage_trace("apply_invasion_enter", "province=%d type=%s inv=%d troops=%d bld=%d pending_turn=%d" % [
		province_id,
		String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)),
		int(province_state.get("invading_troops", 0)),
		int(province_state.get("remaining_troops", 0)),
		int(province_state.get("remaining_buildings", 0)),
		int(province_state.get("pending_invasion_started_turn", -1))
	])
	var is_active_boss_home: bool = _is_active_boss_home_destination(province_id)
	# The original home behaves as an ordinary province after the boss leaves.
	if is_active_boss_home and not _is_friendly_boss_home_destination(province_id):
		province_state["remaining_buildings"] = 0
		province_state["construction_progress"] = 0
		_clear_pending_invasion(province_state)
		_log_skip_to_end_damage_trace("apply_invasion_boss_home_block", "province=%d" % province_id)
		return

	var invading_troops: int = int(province_state.get("invading_troops", 0))
	if invading_troops <= 0:
		_log_skip_to_end_damage_trace("apply_invasion_no_invaders", "province=%d" % province_id)
		return

	var province_type_before: String = String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
	var owner_faction_before: int = _get_owner_faction_for_type(province_type_before, province_state)
	var attacking_faction: int = _normalize_enemy_faction_id(int(province_state.get("invading_faction_id", province_state.get("faction_id", LevelConfig.ENEMY_FACTION_DEFAULT))))
	var attacker_label: String = _format_owner_label(LevelConfig.PROVINCE_TYPE_ENEMY, attacking_faction)
	var province_label: String = _format_province_label(province_id)
	var invaded_owner_before: String = "Friendly"
	var invading_source_ids: Array[int] = _get_invading_source_ids(province_state)
	var source_provinces_text: String = _format_source_provinces_text(invading_source_ids)
	var defenders_before: int = int(province_state.get("remaining_troops", 0))
	var history_before: Dictionary = ProvinceHistoryScript.snapshot(province_state)
	# Non-player invasion → use unified resolver
	var input_dict := {
		"player_participating": false,
		"troops_A": invading_troops,
		"troops_B": int(province_state.get("remaining_troops", 0)),
		"buildings_A": 0,
		"buildings_B": int(province_state.get("remaining_buildings", 0)),
		"player_downed_troops": 0,
		"player_destroyed_buildings": 0,
		"province_id": province_id,
		"attacker_type": LevelConfig.PROVINCE_TYPE_ENEMY,
		"attacker_faction_id": attacking_faction
	}

	var outcome: Dictionary = {}
	if _main.engagement_resolver != null:
		outcome = _main.engagement_resolver.resolve_engagement(input_dict)

	_trigger_auto_engagement_preview(province_id, invading_troops, defenders_before, attacking_faction, owner_faction_before, int(province_state.get("remaining_buildings", 0)), LevelConfig.PROVINCE_TYPE_ENEMY, province_type_before, outcome.get("combat_result", {}))

	var final_troops_B: int = int(outcome.get("final_troops_B", 0))
	var final_buildings_B: int = int(outcome.get("final_buildings_B", 0))
	var final_type: String = String(outcome.get("province_type_after", province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)))
	var final_faction: int = int(outcome.get("faction_after", 0))
	var conquered: bool = bool(outcome.get("conquered", false))
	var surviving_attackers: int = maxi(0, int(outcome.get("final_troops_A", invading_troops - defenders_before)))
	if _has_friendly_boss_at(province_id):
		var shared_result: Dictionary = _get_boss_system().apply_friendly_boss_shared_troop_result(province_state, defenders_before, 0 if conquered else final_troops_B)
		if not conquered:
			final_troops_B = int(shared_result.get("remaining_troops", final_troops_B))
	if conquered:
		_ensure_march_locks_for_current_turn()
		_march_phase_conquered_source_locks[province_id] = true
		var conquered_counts: Dictionary = _get_conquered_province_counts(final_type, province_state)
		final_buildings_B = 0
		if final_type == LevelConfig.PROVINCE_TYPE_ENEMY:
			final_troops_B = _get_enemy_conquest_resulting_troops(surviving_attackers)
			final_faction = _normalize_enemy_faction_id(final_faction)
		else:
			final_troops_B = int(conquered_counts.get("remaining_troops", final_troops_B))
			final_faction = 0

	if _did_owner_change(province_type_before, owner_faction_before, final_type, final_faction) and _main.province_system != null and _main.province_system.has_method("reset_construction_on_owner_change"):
		_main.province_system.reset_construction_on_owner_change(province_state, province_type_before, final_type)
	var held_after_invasion: bool = not conquered and final_type == LevelConfig.PROVINCE_TYPE_FRIENDLY
	final_buildings_B = _sync_typed_buildings_to_combat_count(province_state, final_buildings_B, held_after_invasion)
	province_state["remaining_troops"] = final_troops_B
	province_state["remaining_buildings"] = final_buildings_B
	province_state["type"] = final_type
	province_state["faction_id"] = final_faction
	# A resolved invasion never carries surviving attackers to another turn.
	# If the buildings held, those attackers disperse after dealing damage.
	_clear_pending_invasion(province_state)
	_log_skip_to_end_damage_trace("apply_invasion_outcome", "province=%d conquered=%s final_type=%s final_t=%d final_b=%d final_faction=%d" % [
		province_id,
		str(conquered),
		final_type,
		final_troops_B,
		final_buildings_B,
		final_faction
	])
	if _did_owner_change(province_type_before, owner_faction_before, final_type, final_faction):
		_reset_construction_progress(province_state)
	_update_capture_source_after_owner_change(province_id, province_type_before, owner_faction_before, final_type, final_faction, LevelConfig.PROVINCE_TYPE_ENEMY)
	if conquered and _did_owner_change(province_type_before, owner_faction_before, final_type, final_faction) and _main.province_system != null:
		_main.province_system.ensure_minimum_conquest_farm(province_state)
	if _main.has_method("_record_province_history_event"):
		var defender_result: String = "%d defenders eliminated; %d attackers survived" % [defenders_before, surviving_attackers] if conquered else "%d -> %d defenders; %d surviving attackers dispersed" % [defenders_before, final_troops_B, surviving_attackers]
		_main.call("_record_province_history_event", province_state, "battle", "Enemy invasion resolved", "%s attacked from %s with %d troops. %s; buildings: %d -> %d. %s." % [
			attacker_label, source_provinces_text, invading_troops, defender_result,
			int(history_before.get("remaining_buildings", 0)), final_buildings_B,
			"Province captured" if conquered else "Province held"
		])
	if _main.has_method("_record_province_history_change"):
		_main.call("_record_province_history_change", province_state, history_before, "Enemy invasion", "%s attacked from %s with %d troops; %d survived." % [
			attacker_label, source_provinces_text, invading_troops, final_troops_B if conquered else surviving_attackers
		])

	if conquered:
		_append_automated_engagement_log_with_priority("%s's invasion from %s into %s (%s-owned) resolved. %s was conquered and %d troop%s remain." % [
			attacker_label,
			source_provinces_text,
			province_label,
			invaded_owner_before,
			province_label,
			final_troops_B,
			"" if final_troops_B == 1 else "s"
		], 0)
	else:
		var dispersed_suffix: String = ""
		if surviving_attackers > 0:
			dispersed_suffix = " %d surviving invading troop%s dispersed." % [surviving_attackers, "" if surviving_attackers == 1 else "s"]
		_append_automated_engagement_log_with_priority("%s's invasion from %s into %s (%s-owned) resolved. The province held with %s remaining.%s" % [
			attacker_label,
			source_provinces_text,
			province_label,
			invaded_owner_before,
			_format_remaining_forces_text(final_troops_B, final_buildings_B),
			dispersed_suffix
		], 0)


func get_invaded_friendly_province_ids() -> Array[int]:
	var ids: Array[int] = []
	if _main == null:
		return ids

	for province_state in _main._province_persistence:
		if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
			continue
		if int(province_state.get("invading_troops", 0)) <= 0:
			continue
		ids.append(int(province_state.get("id", -1)))

	ids.sort()
	return ids


func apply_undefended_invasion_damage(skip_province_id: int = -1, eligible_province_ids: Array[int] = [], restrict_to_eligible: bool = false) -> void:
	if _main == null:
		return

	_log_skip_to_end_damage_trace("undefended_damage_start", "skip_province=%d restrict=%s eligible=%s" % [
		skip_province_id,
		str(restrict_to_eligible),
		str(eligible_province_ids)
	])
	var eligible_lookup: Dictionary = {}
	for province_id in eligible_province_ids:
		eligible_lookup[int(province_id)] = true

	for province_state in _main._province_persistence:
		var province_id: int = int(province_state.get("id", -1))
		if province_id == skip_province_id:
			_log_skip_to_end_damage_trace("undefended_damage_skip_locked", "province=%d" % province_id)
			continue
		if restrict_to_eligible and not eligible_lookup.has(province_id):
			_log_skip_to_end_damage_trace("undefended_damage_skip_not_eligible", "province=%d" % province_id)
			continue
		if String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL)) != LevelConfig.PROVINCE_TYPE_FRIENDLY:
			continue
		if int(province_state.get("invading_troops", 0)) <= 0:
			continue
		if not _should_resolve_pending_invasion_this_enemy_phase(province_state):
			_log_skip_to_end_damage_trace("undefended_damage_skip_not_ready", "province=%d inv=%d started_turn=%d current_turn=%d" % [
				province_id,
				int(province_state.get("invading_troops", 0)),
				int(province_state.get("pending_invasion_started_turn", -1)),
				int(_main.get("turn_number"))
			])
			continue

		apply_invasion_building_damage_and_conquest(province_state)

	_resolve_pending_friendly_boss_invasions(skip_province_id, eligible_lookup, restrict_to_eligible)
	normalize_friendly_boss_invasion_state("after pending resolution")
	resolve_destroyed_enemy_provinces()
	if _main.province_system != null:
		_apply_province_visuals_if_preview_idle()
	_log_skip_to_end_damage_trace("undefended_damage_end")


# Resolve either a player-assisted or automated friendly-boss invasion using
# the same authoritative armies. This never treats the invader as a garrison.
func resolve_friendly_boss_clash(province_id: int) -> Dictionary:
	var result: Dictionary = {
		"resolved": false, "invading_boss_id": -1, "defending_boss_id": -1,
		"invading_before": 0, "defending_before": 0, "mutual_losses": 0,
		"invading_after": 0, "defending_after": 0,
		"friendly_boss_died": false, "enemy_boss_died": false, "conquered": false,
		"enemy_hit_results": [], "friendly_hit_results": []
	}
	if _main == null or _main.province_system == null:
		return result
	var idx: int = _main.province_system.find_persistence_index_by_id(province_id)
	if idx < 0:
		return result
	var province_state: Dictionary = _main._province_persistence[idx]
	if not bool(province_state.get("friendly_boss_invasion_pending", false)):
		return result
	var history_before_clash: Dictionary = ProvinceHistoryScript.snapshot(province_state)
	var boss_system = _get_boss_system()
	if boss_system == null:
		return result
	var invader_id: int = int(province_state.get("friendly_boss_invader_id", -1))
	var defender_id: int = int(province_state.get("friendly_boss_defending_enemy_boss_id", -1))
	result["invading_boss_id"] = invader_id
	result["defending_boss_id"] = defender_id
	if invader_id < 0:
		_clear_friendly_boss_pending_fields(province_state)
		return result
	var invader_active: bool = boss_system.is_boss_active(invader_id)
	var defender_active: bool = defender_id >= 0 and boss_system.is_boss_active(defender_id)
	# A dead defender from a grand-map shot (or other resolver) is not a
	# duel victory. Player engagement and march follow-ups settle separately.
	if not defender_active or not invader_active:
		_clear_friendly_boss_pending_fields(province_state)
		return result
	var invader_before: int = maxi(0, int(boss_system.get_boss_home_troop_count(invader_id))) if invader_active else 0
	var defender_before: int = maxi(0, int(boss_system.get_boss_home_troop_count(defender_id))) if defender_active else 0
	result["invading_before"] = invader_before
	result["defending_before"] = defender_before
	var mutual_losses: int = mini(invader_before, defender_before)
	result["mutual_losses"] = mutual_losses
	var enemy_hits: Array = []
	if mutual_losses > 0 and defender_active:
		var rng := _make_boss_turn_rng()
		rng.seed = int(rng.seed) + province_id * 263 + invader_id * 97 + mutual_losses * 17
		# Automatic boss-vs-boss losses must never invoke the player-capture
		# callback in the middle of the resolution.
		boss_system.set_enemy_boss_conquest_callback_suppressed(true)
		var defender_result: Dictionary = boss_system.apply_home_province_troop_losses(mutual_losses, rng, defender_id)
		boss_system.set_enemy_boss_conquest_callback_suppressed(false)
		enemy_hits = defender_result.get("hit_results", [])
	if mutual_losses > 0 and invader_active:
		result["friendly_hit_results"] = _build_nonlethal_boss_hit_preview_results(mutual_losses, invader_id)
		boss_system.apply_nonlethal_home_troop_losses(mutual_losses, invader_id)
	var invader_after: int = maxi(0, int(boss_system.get_boss_home_troop_count(invader_id))) if boss_system.is_boss_active(invader_id) else 0
	var defender_after: int = maxi(0, int(boss_system.get_boss_home_troop_count(defender_id))) if defender_active and boss_system.is_boss_active(defender_id) else 0
	var invader_died: bool = invader_after <= 0
	var defender_died: bool = defender_after <= 0
	# Ties kill both bosses; neither side is given a free survivor.
	if invader_died and boss_system.is_boss_active(invader_id):
		boss_system.mark_boss_dead(invader_id)
	if defender_died and defender_id >= 0 and boss_system.is_boss_active(defender_id):
		boss_system.set_enemy_boss_conquest_callback_suppressed(true)
		boss_system.mark_boss_dead(defender_id)
		boss_system.set_enemy_boss_conquest_callback_suppressed(false)
	_clear_friendly_boss_pending_fields(province_state)
	province_state["friendly_boss_resident_id"] = -1
	province_state["friendly_boss_base_troops"] = 0
	province_state["invading_troops"] = 0
	if defender_died and not invader_died:
		# Winning the duel eliminates the independent garrison, but all
		# existing buildings and repair tickets transfer intact.
		_main.province_system.capture_defeated_boss_home_intact(province_state, int(boss_system.get_friendly_boss_faction_id()), 0, invader_id, invader_after)
		result["conquered"] = true
		_ensure_march_locks_for_current_turn()
		_march_phase_conquered_source_locks[province_id] = true
		if _main.has_method("mark_province_troop_destination_locked"):
			_main.call("mark_province_troop_destination_locked", province_id)
	elif defender_died:
		# A tie kills both bosses, but neither conquers the ordinary garrison.
		# The original enemy faction and buildings remain in place.
		province_state["is_boss_home"] = false
		province_state["boss_defeated_home_pending_capture"] = true
	else:
		# The defending enemy boss and ordinary home defenses both survive.
		province_state["type"] = LevelConfig.PROVINCE_TYPE_ENEMY
		province_state["faction_id"] = int(boss_system.get_boss_faction_id(defender_id))
		province_state["is_boss_home"] = true
	result["resolved"] = true
	result["enemy_hit_results"] = enemy_hits
	result["invading_after"] = invader_after
	result["defending_after"] = defender_after
	result["friendly_boss_died"] = invader_died
	result["enemy_boss_died"] = defender_died
	if _main.has_method("_record_province_history_event"):
		var friendly_name: String = String(boss_system.get_boss_faction_name(invader_id))
		var enemy_name: String = String(boss_system.get_boss_faction_name(defender_id)) if defender_id >= 0 else "Enemy boss"
		if friendly_name == "":
			friendly_name = "Friendly boss"
		if enemy_name == "":
			enemy_name = "Enemy boss"
		var duel_result: String = "Both bosses died" if invader_died and defender_died else ("%s died" % friendly_name if invader_died else ("%s died" % enemy_name if defender_died else "Both bosses survived"))
		var duel_detail: String = "%s attacked %s. %s troops %d -> %d; %s troops %d -> %d. Each army lost %d in their clash. %s. Province: %s." % [
			friendly_name, enemy_name, friendly_name, invader_before, invader_after,
			enemy_name, defender_before, defender_after, mutual_losses, duel_result,
			String(province_state.get("type", LevelConfig.PROVINCE_TYPE_NEUTRAL))
		]
		if bool(result.get("conquered", false)):
			duel_detail += " Ordinary enemy garrison eliminated (%d); all %d buildings preserved." % [int(history_before_clash.get("remaining_troops", 0)), int(province_state.get("remaining_buildings", 0))]
		_main.call("_record_province_history_event", province_state, "boss", "Boss duel: " + duel_result, duel_detail)
		if _main.has_method("_record_province_history_change"):
			_main.call("_record_province_history_change", province_state, history_before_clash, "Boss attack", duel_detail)
	return result


func _resolve_pending_friendly_boss_invasions(skip_province_id: int, _eligible_lookup: Dictionary, _restrict_to_eligible: bool) -> void:
	if _main == null:
		return
	var current_turn: int = int(_main.get("turn_number"))
	for province_state_any in _main._province_persistence:
		if not (province_state_any is Dictionary):
			continue
		var province_state: Dictionary = province_state_any
		var province_id: int = int(province_state.get("id", -1))
		if province_id == skip_province_id or not bool(province_state.get("friendly_boss_invasion_pending", false)):
			continue
		if current_turn <= int(province_state.get("friendly_boss_invasion_started_turn", -1)):
			continue
		var clash: Dictionary = resolve_friendly_boss_clash(province_id)
		if not bool(clash.get("resolved", false)):
			continue
		var exchanged: int = int(clash.get("mutual_losses", 0))
		if exchanged > 0 and _main.has_method("render_friendly_boss_vs_enemy_boss_preview"):
			await _main.call("render_friendly_boss_vs_enemy_boss_preview",
				province_id, int(clash.get("invading_before", 0)), int(clash.get("defending_before", 0)),
				exchanged, clash.get("enemy_hit_results", []), clash.get("friendly_hit_results", []),
				int(clash.get("invading_boss_id", -1)), int(clash.get("defending_boss_id", -1)))
		_append_automated_engagement_log_with_priority("Friendly boss clash at %s: both lost %d; friendly=%d enemy=%d%s." % [
			_format_province_label(province_id), exchanged, int(clash.get("invading_after", 0)),
			int(clash.get("defending_after", 0)), " (both bosses died)" if bool(clash.get("friendly_boss_died", false)) and bool(clash.get("enemy_boss_died", false)) else ""
		], 0)


func _build_nonlethal_boss_hit_preview_results(troops_lost: int, boss_id: int) -> Array[Dictionary]:
	var results: Array[Dictionary] = []
	if troops_lost <= 0 or boss_id < 0:
		return results
	var boss_system = _get_boss_system()
	if boss_system == null:
		return results
	var chunks_to_apply: int = int(maxi(0, troops_lost) / int(boss_system.BOSS_HOME_TROOPS_PER_HIT_POINT))
	if chunks_to_apply <= 0:
		return results
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.randomize()
	var remaining_hits_by_part: Dictionary = {}
	for part_name_any in boss_system.get_all_boss_part_names():
		var part_name: String = String(part_name_any)
		remaining_hits_by_part[part_name] = maxi(0, int(boss_system.get_remaining_hit_points_for_part(part_name, boss_id)))
	for _idx in range(chunks_to_apply):
		var damageable_parts: Array[String] = []
		for part_name_any in remaining_hits_by_part.keys():
			var part_name: String = String(part_name_any)
			if int(remaining_hits_by_part.get(part_name, 0)) > 0:
				damageable_parts.append(part_name)
		if damageable_parts.is_empty():
			break
		var non_head_parts: Array[String] = []
		for part_name in damageable_parts:
			if part_name != "head":
				non_head_parts.append(part_name)
		var candidate_parts: Array[String] = non_head_parts if not non_head_parts.is_empty() else damageable_parts
		var chosen_part: String = candidate_parts[rng.randi_range(0, candidate_parts.size() - 1)]
		var hits_before: int = maxi(0, int(remaining_hits_by_part.get(chosen_part, 0)))
		var hits_after: int = maxi(0, hits_before - 1)
		remaining_hits_by_part[chosen_part] = hits_after
		results.append({
			"accepted": true,
			"boss_id": boss_id,
			"part": chosen_part,
			"hits_before": hits_before,
			"hits_after": hits_after,
			"part_destroyed": hits_after <= 0,
			"boss_killed": false
		})
	return results


func _run_single_automated_cycle(include_friendly_actions: bool, skip_province_id: int = -1, eligible_province_ids: Array[int] = [], restrict_to_eligible: bool = false) -> Array[int]:
	if _main == null:
		return []
	if _main.level_flow != null and _main.level_flow.has_method("is_opening_tutorial_ai_demonstration_pending") and bool(_main.level_flow.call("is_opening_tutorial_ai_demonstration_pending")):
		# The regular march resolver and automated battle renderer perform
		# the predetermined enemy capture. Other AI actions wait until free play.
		_main.level_flow.call("run_opening_tutorial_ai_demonstration")
		return get_invaded_friendly_province_ids()

	apply_undefended_invasion_damage(skip_province_id, eligible_province_ids, restrict_to_eligible)
	run_enemy_march_phase(include_friendly_actions)
	process_province_construction(include_friendly_actions)
	recruit_enemy_provinces(include_friendly_actions)
	_run_boss_turn_phase()
	return get_invaded_friendly_province_ids()


func run_enemy_turn_cycles(turn_cycles: int, initial_skip_province_id: int = -1, initial_eligible_province_ids: Array[int] = []) -> Array[int]:
	if _main == null:
		return []

	clear_automated_engagement_log()

	var cycles: int = maxi(0, turn_cycles)
	var skip_province_id: int = initial_skip_province_id
	var eligible_province_ids: Array[int] = initial_eligible_province_ids.duplicate()

	for cycle_index in range(cycles):
		var restrict_to_eligible: bool = cycle_index == 0
		eligible_province_ids = _run_single_automated_cycle(true, skip_province_id, eligible_province_ids, restrict_to_eligible)
		skip_province_id = -1
	return eligible_province_ids


func run_post_engagement_turn_sequence(friendly_inclusive_cycles: int, enemy_total_cycles: int, initial_skip_province_id: int = -1, initial_eligible_province_ids: Array[int] = []) -> void:
	if _main == null:
		return

	clear_automated_engagement_log()

	var normal_cycles: int = maxi(0, friendly_inclusive_cycles)
	var total_enemy_cycles: int = maxi(0, enemy_total_cycles)
	var extra_enemy_only_cycles: int = maxi(0, total_enemy_cycles - normal_cycles)
	var skip_province_id: int = initial_skip_province_id
	var eligible_province_ids: Array[int] = initial_eligible_province_ids.duplicate()

	for cycle_index in range(normal_cycles):
		var restrict_to_eligible: bool = cycle_index == 0
		eligible_province_ids = _run_single_automated_cycle(true, skip_province_id, eligible_province_ids, restrict_to_eligible)
		skip_province_id = -1

	for enemy_cycle_index in range(extra_enemy_only_cycles):
		var restrict_to_eligible: bool = normal_cycles == 0 and enemy_cycle_index == 0
		eligible_province_ids = _run_single_automated_cycle(false, skip_province_id, eligible_province_ids, restrict_to_eligible)
		skip_province_id = -1


func _resolve_post_automation_start_province_id(previous_start_id: int, reference_province_id: int, choose_nearest: bool) -> int:
	if _main == null or _main.province_system == null:
		return previous_start_id
	var ps = _main.province_system
	if choose_nearest and reference_province_id >= 0:
		return int(ps.find_nearest_friendly_province_id(reference_province_id))
	var start_idx: int = int(ps.find_persistence_index_by_id(previous_start_id))
	if start_idx >= 0:
		var state: Dictionary = _main._province_persistence[start_idx]
		if String(state.get("type", "")) == LevelConfig.PROVINCE_TYPE_FRIENDLY:
			return previous_start_id
	return int(ps.find_nearest_friendly_province_id(reference_province_id if reference_province_id >= 0 else previous_start_id))


func advance_grand_map_turn_after_rest(status_text: String, lock_province_id: int = -1) -> void:
	advance_turn_and_run_automation(1, status_text, lock_province_id)


func advance_turn_and_run_automation(turns_to_advance: int, status_context: String, lock_province_id: int = -1, initial_skip_province_id: int = -1, initial_eligible_province_ids: Array[int] = [], start_reference_province_id: int = -1, reselect_start_after_automation: bool = false) -> void:
	if _main == null:
		return
	if _main.has_method("end_player_troop_order_phase"):
		_main.call("end_player_troop_order_phase")

	if _main.has_method("begin_automated_turn_visual_deferral"):
		_main.call("begin_automated_turn_visual_deferral")

	var turns_count: int = maxi(1, turns_to_advance)
	var skip_province_id: int = initial_skip_province_id
	var eligible_province_ids: Array[int] = initial_eligible_province_ids.duplicate()
	var aggregated_turn_log_lines: Array[String] = []
	clear_automated_engagement_log()

	for turn_step in range(turns_count):
		_main.level_index += 1
		_main.turn_number += 1
		# The player has finished queue edits: plan before marches, battles or construction.
		if _main.province_system != null and _main.province_system.has_method("plan_all_province_construction_queues"):
			_main.province_system.call("plan_all_province_construction_queues")
		var preexisting_invaded_province_ids: Array[int] = eligible_province_ids.duplicate()
		if preexisting_invaded_province_ids.is_empty():
			preexisting_invaded_province_ids = get_invaded_friendly_province_ids()
		eligible_province_ids = run_enemy_turn_cycles(1, skip_province_id, preexisting_invaded_province_ids)
		skip_province_id = -1

		# Activate any queued friendly boss spawn only after the turn's automated marches resolve.
		# This prevents newly spawned boss factions from marching or triggering automated engagements
		# on their arrival turn, so the next player shot sees the immediate post-spawn map state.
		var friendly_spawn_status: String = ""
		if _main.level_flow != null and _main.level_flow.has_method("maybe_activate_pending_friendly_boss_spawn"):
			friendly_spawn_status = String(_main.level_flow.call("maybe_activate_pending_friendly_boss_spawn")).strip_edges()
		if friendly_spawn_status != "":
			_append_automated_engagement_log_with_priority(friendly_spawn_status, 98)
		if _main.has_method("_resolve_due_boss_arrivals_at_turn_end"):
			var status_lines_any: Variant = _main.call("_resolve_due_boss_arrivals_at_turn_end")
			if status_lines_any is Array:
				for line_any in status_lines_any:
					var spawn_line: String = String(line_any).strip_edges()
					if spawn_line != "":
						_append_automated_engagement_log_with_priority(spawn_line, 98)
		if _main.province_system != null and _main.province_system.has_method("tick_all_province_economies"):
			var economy_results_any: Variant = _main.province_system.call("tick_all_province_economies", lock_province_id)
			if economy_results_any is Array:
				for economy_result_any in economy_results_any:
					if not (economy_result_any is Dictionary):
						continue
					var economy_result: Dictionary = economy_result_any
					if bool(economy_result.get("revolted", false)):
						var province_id: int = int(economy_result.get("province_id", -1))
						_append_automated_engagement_log_with_priority("Province %d revolted after happiness collapsed; its resident troops became rebels." % province_id, 97)
					var ai_started_building: String = String(economy_result.get("ai_started_building", "")).strip_edges()
					if ai_started_building != "":
						var ai_province_id: int = int(economy_result.get("province_id", -1))
						var ai_building_name: String = String(economy_result.get("ai_started_building_name", ai_started_building)).strip_edges()
						_append_automated_engagement_log_with_priority("Province %d started non-player construction: %s." % [ai_province_id, ai_building_name], 98)
					var player_auto_started_building: String = String(economy_result.get("player_auto_started_building", "")).strip_edges()
					if player_auto_started_building != "":
						var player_province_id: int = int(economy_result.get("province_id", -1))
						var player_building_name: String = String(economy_result.get("player_auto_started_building_name", player_auto_started_building)).strip_edges()
						_append_automated_engagement_log_with_priority("Province %d started recommended player construction: %s." % [player_province_id, player_building_name], 98)

		if _main.has_method("commit_freeplay_expansions"):
			var expansion_lines: Array = _main.commit_freeplay_expansions()
			for expansion_line in expansion_lines:
				_append_automated_engagement_log_with_priority(String(expansion_line), 98)
		var turn_log_lines: Array[String] = get_automated_engagement_log_lines()
		if turns_count > 1:
			if not aggregated_turn_log_lines.is_empty():
				aggregated_turn_log_lines.append("────────────")
			aggregated_turn_log_lines.append("Turn %d automated engagements:" % int(_main.turn_number))
		if turn_log_lines.is_empty():
			aggregated_turn_log_lines.append("No automated engagements this turn.")
		else:
			for line in turn_log_lines:
				aggregated_turn_log_lines.append(line)
		if _main != null and _main.has_method("_record_friendly_boss_turn_debug"):
			_main.call("_record_friendly_boss_turn_debug", int(_main.turn_number), turn_log_lines)

	if turns_count > 0:
		clear_automated_engagement_log()
		for line in aggregated_turn_log_lines:
			_append_automated_engagement_log_with_priority(line, 99)

	if lock_province_id != -1:
		_main._locked_province_id_after_win = _resolve_post_automation_start_province_id(lock_province_id, start_reference_province_id, reselect_start_after_automation)

	if _main.has_method("end_automated_turn_visual_deferral"):
		_main.call("end_automated_turn_visual_deferral")

	if _main.has_method("request_grand_map_refresh_after_previews"):
		_main.call("request_grand_map_refresh_after_previews")
	elif _main.level_flow != null:
		if _main.has_method("can_use_lightweight_grand_map_turn_sync") and bool(_main.call("can_use_lightweight_grand_map_turn_sync")) and _main.level_flow.has_method("sync_grand_map_after_automated_turn"):
			_main.level_flow.sync_grand_map_after_automated_turn()
		else:
			_main.level_flow.generate_grand_map()
		if _main.level_flow.has_method("center_camera_on_turn_origin_province"):
			_main.level_flow.call_deferred("center_camera_on_turn_origin_province")
			_main.get_tree().create_timer(0.12).timeout.connect(Callable(_main.level_flow, "center_camera_on_turn_origin_province"))
	play_pending_boss_attack_province_pulses()
	if _main.has_method("begin_player_troop_order_phase"):
		_main.call("begin_player_troop_order_phase")

	if _main.ui_bridge != null:
		_main.ui_bridge.ui_set_status(build_automated_engagement_status_text(status_context))

	if _main.ui_bridge != null:
		_main.ui_bridge.sync_ui_button_states()


func recruit_enemy_provinces(include_friendly_provinces: bool = true) -> void:
	if _main == null:
		return

	if _main.province_system != null:
		_apply_province_visuals_if_preview_idle()
