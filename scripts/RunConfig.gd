extends Node

const MODE_NORMAL: String = "normal"
const MODE_FREEPLAY: String = "freeplay"
const MODE_BOSS_DEBUG: String = "boss_debug"
const LIMB_NONE: String = ""
const LIMB_LEFT_ARM: String = "left_arm"
const LIMB_RIGHT_ARM: String = "right_arm"
const LIMB_LEFT_LEG: String = "left_leg"
const LIMB_RIGHT_LEG: String = "right_leg"

static var selected_mode: String = MODE_NORMAL
static var boss_debug_focus_limb: String = LIMB_NONE
static var boss_debug_troop_count: int = 50
static var boss_debug_selected_limb_hit_points: int = 1
static var launch_boss_debug_assault_on_start: bool = false
static var show_hit_box_visual_display: bool = false
# Presentation settings only. Development tools are opt-in, never part of the default UI.
static var developer_tools_enabled: bool = false
static var show_auto_battle_visuals: bool = true
static var hyper_auto_battle_speed: bool = true
static var seed_tools_visible: bool = false
static var tutorial_enabled: bool = false
# A one-shot request made by the Play Tutorial menu button.
static var launch_tutorial_next_run: bool = false
# One-shot menu requests consumed by Main on scene entry.
static var starting_campaign_level: int = 1
static var pending_loaded_game_payload: Dictionary = {}
const TUTORIAL_OPTIONS_PATH: String = "user://game_options.cfg"


func _ready() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(TUTORIAL_OPTIONS_PATH) == OK:
		tutorial_enabled = bool(cfg.get_value("options", "tutorial_enabled", false))


static func set_tutorial_enabled(enabled: bool) -> void:
	tutorial_enabled = enabled
	var cfg := ConfigFile.new()
	cfg.load(TUTORIAL_OPTIONS_PATH)
	cfg.set_value("options", "tutorial_enabled", enabled)
	cfg.save(TUTORIAL_OPTIONS_PATH)


static func set_mode(mode: String) -> void:
	if mode == MODE_FREEPLAY:
		selected_mode = MODE_FREEPLAY
	elif mode == MODE_BOSS_DEBUG:
		selected_mode = MODE_BOSS_DEBUG
	else:
		selected_mode = MODE_NORMAL


static func is_boss_debug_mode() -> bool:
	return selected_mode == MODE_BOSS_DEBUG


static func normalize_focus_limb(part_name: String) -> String:
	match part_name:
		LIMB_LEFT_ARM, LIMB_RIGHT_ARM, LIMB_LEFT_LEG, LIMB_RIGHT_LEG:
			return part_name
		_:
			return LIMB_NONE


static func set_boss_debug_settings(focus_limb: String, troop_count: int, selected_limb_hit_points: int = 1) -> void:
	boss_debug_focus_limb = normalize_focus_limb(focus_limb)
	boss_debug_troop_count = maxi(1, troop_count)
	boss_debug_selected_limb_hit_points = maxi(1, selected_limb_hit_points)


static func arm_boss_debug_start() -> void:
	launch_boss_debug_assault_on_start = true


static func consume_boss_debug_start() -> bool:
	var armed: bool = launch_boss_debug_assault_on_start
	launch_boss_debug_assault_on_start = false
	return armed
