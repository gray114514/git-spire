extends Node

## Central Run Coordinator & Persistent GitSpireBridge Owner for Git Spire Phase 2.
## Manages scene transitions (Title <-> SpireMap <-> Battle) and caches latest bridge payloads
## so scene changes never drop `run_state_changed`, `snapshot_ready`, or `battle_state_changed`.
## Standalone runs of `battle_scene.tscn` (e.g., Phase 0/1 tests) stay untouched when
## `is_battle_managed()` is false. Zero idle `_process()` loops.

signal run_state_updated(run_state: Dictionary)
signal battle_snapshot_updated(snapshot: Dictionary)
signal battle_state_updated(state: Dictionary)
signal bridge_command_finished(output: Dictionary)
signal bridge_conflict_ready(data: Dictionary)
signal bridge_diff_ready(data: Dictionary)
signal bridge_xray_ready(graph: Dictionary)
signal bridge_rebase_plan_ready(plan: Dictionary)
signal bridge_error_received(message: String)
signal bridge_bisect_ready(bisect: Dictionary)
signal local_repo_updated(snapshot: Dictionary, xray: Dictionary)
signal workshop_packs_updated(packs: Array)
signal puzzle_progress_updated(progress: Dictionary)

const TITLE_SCENE_PATH: String = "res://scenes/title/title_scene.tscn"
const MAP_SCENE_PATH: String = "res://scenes/map/spire_map_scene.tscn"
const BATTLE_SCENE_PATH: String = "res://scenes/battle/battle_scene.tscn"
const LOCAL_REPO_SCENE_PATH: String = "res://scenes/inspector/local_repo_scene.tscn"
const PUZZLE_ARCHIVE_SCENE_PATH: String = "res://scenes/puzzles/puzzle_archive_scene.tscn"

var _bridge: Node = null
var _managed_mode: String = "none" # "none" | "tutorial" | "puzzle" | "campaign" | "quick_drill" | "daily" | "sandbox" | "workshop" | "practice"
var active_mode: String = "none"
var current_tutorial_id: String = ""
var current_puzzle_case_id: String = ""
var current_puzzle_pure_cli: bool = false
var _cached_run_state: Dictionary = {}
var _cached_snapshot: Dictionary = {}
var _cached_battle_state: Dictionary = {}
var _cached_bisect_state: Dictionary = {}
var _pending_scene_path: String = ""


func get_save_dir() -> String:
	return OS.get_user_data_dir().path_join("saves")


func get_data_dir() -> String:
	return ProjectSettings.globalize_path("res://data")


func get_sandbox_dir() -> String:
	return OS.get_user_data_dir().path_join("sandboxes")


func is_battle_managed() -> bool:
	return _managed_mode != "none"


func is_in_campaign_run() -> bool:
	return _managed_mode == "campaign"


func is_in_tutorial_mode() -> bool:
	return _managed_mode == "tutorial"


func get_current_tutorial_id() -> String:
	return current_tutorial_id


func is_in_puzzle_mode() -> bool:
	return _managed_mode == "puzzle"


func get_current_puzzle_case_id() -> String:
	return current_puzzle_case_id

func get_bridge() -> Node:
	return _bridge


func get_cached_run_state() -> Dictionary:
	return _cached_run_state


func get_cached_snapshot() -> Dictionary:
	return _cached_snapshot


func get_cached_battle_state() -> Dictionary:
	return _cached_battle_state


func get_cached_bisect_state() -> Dictionary:
	return _cached_bisect_state


func get_workshop_dir() -> String:
	return OS.get_user_data_dir().path_join("workshop")


func ensure_bridge() -> Node:
	if _bridge != null and is_instance_valid(_bridge):
		return _bridge
	if not ClassDB.class_exists(&"GitSpireBridge"):
		return null
	var inst: Variant = ClassDB.instantiate(&"GitSpireBridge")
	if not (inst is Node):
		return null
	_bridge = inst as Node
	_bridge.name = "PersistentGitSpireBridge"
	add_child(_bridge)
	_connect_bridge_signals(_bridge)
	return _bridge


func has_saved_run() -> bool:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"has_saved_run"):
		return bool(b.call("has_saved_run", get_save_dir()))
	return FileAccess.file_exists(get_save_dir().path_join("save_v1.json"))


func start_new_run(act: int = 1, seed_val: int = 0) -> void:
	_managed_mode = "campaign"
	active_mode = "campaign"
	current_tutorial_id = ""
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	var effective_seed: int = seed_val if seed_val > 0 else int(Time.get_unix_time_from_system()) & 0x7FFFFFFF
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_new_run"):
		b.call("start_new_run", get_save_dir(), get_data_dir(), act, effective_seed)
		_sync_run_state_from_getter()
	else:
		_cached_run_state = _build_offline_run_state(act, effective_seed)
		run_state_updated.emit(_cached_run_state)
	goto_map()


func start_new_campaign(act: int = 1, seed_val: int = 0) -> void:
	start_new_run(act, seed_val)


func start_tutorial_lesson(lesson_id: String = "tut_01_git_add") -> void:
	_managed_mode = "tutorial"
	active_mode = "tutorial"
	current_tutorial_id = lesson_id
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	_cached_bisect_state.clear()
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_tutorial_lesson"):
		b.call("start_tutorial_lesson", get_sandbox_dir(), get_data_dir(), lesson_id)
	elif b != null and b.has_method(&"start_encounter"):
		b.call("start_encounter", get_sandbox_dir(), get_data_dir(), lesson_id, 20261203, false)
	goto_battle()


func advance_tutorial_or_campaign(next_lesson_id: String) -> void:
	var trimmed: String = next_lesson_id.strip_edges()
	if not trimmed.is_empty():
		start_tutorial_lesson(trimmed)
	else:
		start_new_campaign(1, 0)



func open_puzzle_archive() -> void:
	_clear_modals()
	_managed_mode = "none"
	active_mode = "puzzle_archive"
	current_tutorial_id = ""
	_change_scene_deferred(PUZZLE_ARCHIVE_SCENE_PATH)


func start_puzzle_case(case_id: String, pure_cli_mode: bool = false) -> void:
	_managed_mode = "puzzle"
	active_mode = "puzzle"
	current_tutorial_id = ""
	current_puzzle_case_id = case_id
	current_puzzle_pure_cli = pure_cli_mode
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	_cached_bisect_state.clear()
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_puzzle_case"):
		b.call("start_puzzle_case", get_sandbox_dir(), get_data_dir(), case_id, pure_cli_mode)
	elif b != null and b.has_method(&"start_encounter"):
		b.call("start_encounter", get_sandbox_dir(), get_data_dir(), case_id, 20261203, pure_cli_mode)
	goto_battle()


func advance_puzzle_case(next_case_id: String) -> void:
	var trimmed: String = next_case_id.strip_edges()
	if trimmed.is_empty():
		open_puzzle_archive()
	else:
		start_puzzle_case(trimmed, current_puzzle_pure_cli)

func continue_saved_run() -> bool:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"load_run"):
		var ok: bool = bool(b.call("load_run", get_save_dir(), get_data_dir()))
		if not ok:
			return false
		_managed_mode = "campaign"
		active_mode = "campaign"
		current_tutorial_id = ""
		_sync_run_state_from_getter()
		var phase: String = str(_cached_run_state.get("phase", "map")).to_lower()
		if phase == "battle":
			goto_battle()
		else:
			goto_map()
		return true
	return false


func start_quick_drill(encounter_id: String = "act2_hotfix_beast", seed_val: int = 20261202) -> void:
	_managed_mode = "quick_drill"
	active_mode = "quick_drill"
	current_tutorial_id = ""
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_encounter"):
		b.call("start_encounter", get_sandbox_dir(), get_data_dir(), encounter_id, seed_val, false)
	goto_battle()



func start_practice_encounter(encounter_id: String, seed_val: int = 20261203, pure_cli_mode: bool = false) -> void:
	_managed_mode = "practice"
	active_mode = "practice"
	current_tutorial_id = ""
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	_cached_bisect_state.clear()
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_encounter"):
		b.call("start_encounter", get_sandbox_dir(), get_data_dir(), encounter_id, seed_val, pure_cli_mode)
	goto_battle()


func start_daily_emergency(date_seed: int = 0, pure_cli_mode: bool = false) -> void:
	_managed_mode = "daily"
	active_mode = "daily"
	current_tutorial_id = ""
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	_cached_bisect_state.clear()
	var effective_seed: int = date_seed if date_seed > 0 else compute_today_date_seed()
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_daily_emergency"):
		b.call("start_daily_emergency", get_sandbox_dir(), get_data_dir(), effective_seed, pure_cli_mode)
	elif b != null and b.has_method(&"start_encounter"):
		b.call("start_encounter", get_sandbox_dir(), get_data_dir(), "act2_hotfix_beast", effective_seed, pure_cli_mode)
	goto_battle()


func start_free_sandbox() -> void:
	_managed_mode = "sandbox"
	active_mode = "sandbox"
	current_tutorial_id = ""
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	_cached_bisect_state.clear()
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_free_sandbox"):
		b.call("start_free_sandbox", get_sandbox_dir(), get_data_dir())
	elif b != null and b.has_method(&"init_demo_sandbox"):
		b.call("init_demo_sandbox", get_sandbox_dir())
	goto_battle()


func open_local_repo_inspector() -> void:
	_clear_modals()
	_managed_mode = "none"
	active_mode = "none"
	current_tutorial_id = ""
	_change_scene_deferred(LOCAL_REPO_SCENE_PATH)


func inspect_local_repo_readonly(repo_path: String, max_commits: int = 40) -> bool:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"inspect_local_repo_readonly"):
		return bool(b.call("inspect_local_repo_readonly", repo_path, max_commits))
	return false


func start_workshop_encounter(encounter_toml_path: String, seed_val: int = 20261203, pure_cli_mode: bool = false) -> void:
	_managed_mode = "workshop"
	active_mode = "workshop"
	current_tutorial_id = ""
	_cached_snapshot.clear()
	_cached_battle_state.clear()
	_cached_bisect_state.clear()
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"start_workshop_encounter"):
		b.call("start_workshop_encounter", get_sandbox_dir(), get_data_dir(), encounter_toml_path, seed_val, pure_cli_mode)
	goto_battle()


func compute_today_date_seed() -> int:
	var d: Dictionary = Time.get_date_dict_from_system()
	return int(d.get("year", 2026)) * 10000 + int(d.get("month", 12)) * 100 + int(d.get("day", 3))

func select_map_node(node_id: String, pure_cli_mode: bool) -> void:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"select_map_node"):
		_cached_snapshot.clear()
		_cached_battle_state.clear()
		b.call("select_map_node", node_id, pure_cli_mode)
		_sync_run_state_from_getter()
		if str(_cached_run_state.get("phase", "")).to_lower() == "battle":
			goto_battle()
		return

	# Offline fallback when Rust bridge lacks Phase 2 symbols
	var map_dict: Dictionary = _cached_run_state.get("map", {}) if _cached_run_state.get("map", {}) is Dictionary else {}
	var nodes_val: Variant = map_dict.get("nodes", [])
	if nodes_val is Array:
		for item: Variant in nodes_val:
			if item is Dictionary and str((item as Dictionary).get("id", "")) == node_id:
				var kind: String = str((item as Dictionary).get("kind", "battle")).to_lower()
				if kind == "battle" or kind == "elite" or kind == "boss":
					_cached_run_state["phase"] = "battle"
					goto_battle()
				else:
					_cached_run_state["phase"] = kind
					run_state_updated.emit(_cached_run_state)
				return


func complete_current_battle(victory: bool, remaining_hp: int, pure_cli_master: bool) -> void:
	if _managed_mode != "campaign":
		goto_title()
		return
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"complete_battle_in_run"):
		b.call("complete_battle_in_run", victory, remaining_hp, pure_cli_master)
		_sync_run_state_from_getter()
	else:
		_cached_run_state["hp"] = remaining_hp
		_cached_run_state["phase"] = "reward" if victory else "game_over"
	goto_map()


func claim_card_reward(card_id: String) -> void:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"claim_card_reward"):
		b.call("claim_card_reward", card_id)
		_sync_run_state_from_getter()
	else:
		_cached_run_state["phase"] = "map"
		run_state_updated.emit(_cached_run_state)


func claim_relic_reward(relic_id: String) -> void:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"claim_relic_reward"):
		b.call("claim_relic_reward", relic_id)
		_sync_run_state_from_getter()


func campfire_action(action: String, card_instance_id: int) -> void:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"campfire_action"):
		b.call("campfire_action", action, card_instance_id)
		_sync_run_state_from_getter()
	else:
		_cached_run_state["phase"] = "map"
		run_state_updated.emit(_cached_run_state)


func shop_buy(kind: String, item_id: String) -> void:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"shop_buy"):
		b.call("shop_buy", kind, item_id)
		_sync_run_state_from_getter()
	elif kind == "leave":
		_cached_run_state["phase"] = "map"
		run_state_updated.emit(_cached_run_state)


func choose_event_option(option_id: String) -> void:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"choose_event_option"):
		b.call("choose_event_option", option_id)
		_sync_run_state_from_getter()
	else:
		_cached_run_state["phase"] = "map"
		run_state_updated.emit(_cached_run_state)


func advance_to_next_act() -> void:
	var b: Node = ensure_bridge()
	if b != null and b.has_method(&"advance_to_next_act"):
		b.call("advance_to_next_act")
		_sync_run_state_from_getter()


func goto_title() -> void:
	_clear_modals()
	_managed_mode = "none"
	active_mode = "none"
	current_tutorial_id = ""
	_change_scene_deferred(TITLE_SCENE_PATH)


func goto_map() -> void:
	_clear_modals()
	_change_scene_deferred(MAP_SCENE_PATH)


func goto_battle() -> void:
	_clear_modals()
	_change_scene_deferred(BATTLE_SCENE_PATH)


func _change_scene_deferred(scene_path: String) -> void:
	if not is_inside_tree():
		return
	var tree: SceneTree = get_tree()
	if tree.current_scene != null and tree.current_scene.scene_file_path == scene_path:
		return
	if _pending_scene_path == scene_path:
		return
	_pending_scene_path = scene_path
	call_deferred(&"_perform_scene_change", scene_path)


func _perform_scene_change(scene_path: String) -> void:
	_pending_scene_path = ""
	if not is_inside_tree():
		return
	get_tree().change_scene_to_file(scene_path)


func _clear_modals() -> void:
	if not is_inside_tree():
		return
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack")
	if stack != null and stack.has_method(&"clear_all"):
		stack.call("clear_all")


func _sync_run_state_from_getter() -> void:
	if _bridge != null and _bridge.has_method(&"get_run_state_json"):
		var raw: String = str(_bridge.call("get_run_state_json"))
		if not raw.is_empty():
			var parsed: Variant = JSON.parse_string(raw)
			if parsed is Dictionary and not (parsed as Dictionary).is_empty():
				_cached_run_state = parsed as Dictionary
				run_state_updated.emit(_cached_run_state)


func _connect_bridge_signals(b: Node) -> void:
	if b.has_signal(&"snapshot_ready"):
		b.connect(&"snapshot_ready", _on_bridge_snapshot)
	if b.has_signal(&"battle_state_changed"):
		b.connect(&"battle_state_changed", _on_bridge_battle_state)
	if b.has_signal(&"command_finished"):
		b.connect(&"command_finished", _on_bridge_cmd)
	if b.has_signal(&"conflict_data_ready"):
		b.connect(&"conflict_data_ready", _on_bridge_conflict)
	if b.has_signal(&"diff_data_ready"):
		b.connect(&"diff_data_ready", _on_bridge_diff)
	if b.has_signal(&"xray_graph_ready"):
		b.connect(&"xray_graph_ready", _on_bridge_xray)
	if b.has_signal(&"rebase_plan_ready"):
		b.connect(&"rebase_plan_ready", _on_bridge_rebase_plan)
	if b.has_signal(&"run_state_changed"):
		b.connect(&"run_state_changed", _on_bridge_run_state)
	if b.has_signal(&"bridge_error"):
		b.connect(&"bridge_error", _on_bridge_error)
	if b.has_signal(&"bisect_state_ready"):
		b.connect(&"bisect_state_ready", _on_bridge_bisect_state)
	if b.has_signal(&"local_repo_ready"):
		b.connect(&"local_repo_ready", _on_bridge_local_repo)
	if b.has_signal(&"workshop_packs_ready"):
		b.connect(&"workshop_packs_ready", _on_bridge_workshop_packs)
	if b.has_signal(&"puzzle_progress_changed"):
		b.connect(&"puzzle_progress_changed", _on_bridge_puzzle_progress)


func _on_bridge_snapshot(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		_cached_snapshot = parsed as Dictionary
		battle_snapshot_updated.emit(_cached_snapshot)


func _on_bridge_battle_state(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		_cached_battle_state = parsed as Dictionary
		battle_state_updated.emit(_cached_battle_state)


func _on_bridge_cmd(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		bridge_command_finished.emit(parsed as Dictionary)


func _on_bridge_conflict(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		bridge_conflict_ready.emit(parsed as Dictionary)


func _on_bridge_diff(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		bridge_diff_ready.emit(parsed as Dictionary)


func _on_bridge_xray(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		bridge_xray_ready.emit(parsed as Dictionary)


func _on_bridge_rebase_plan(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		bridge_rebase_plan_ready.emit(parsed as Dictionary)


func _on_bridge_run_state(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		_cached_run_state = parsed as Dictionary
		run_state_updated.emit(_cached_run_state)
		if _managed_mode == "campaign" and str(_cached_run_state.get("phase", "")).to_lower() == "battle":
			goto_battle()


func _on_bridge_error(message: String) -> void:
	bridge_error_received.emit(message)


func _on_bridge_bisect_state(bisect_json: String) -> void:
	var parsed: Variant = JSON.parse_string(bisect_json)
	if parsed is Dictionary:
		_cached_bisect_state = parsed as Dictionary
		bridge_bisect_ready.emit(_cached_bisect_state)


func _on_bridge_local_repo(snapshot_json: String, xray_json: String) -> void:
	var snap_parsed: Variant = JSON.parse_string(snapshot_json)
	var xray_parsed: Variant = JSON.parse_string(xray_json)
	if snap_parsed is Dictionary and xray_parsed is Dictionary:
		local_repo_updated.emit(snap_parsed as Dictionary, xray_parsed as Dictionary)


func _on_bridge_workshop_packs(packs_json: String) -> void:
	var parsed: Variant = JSON.parse_string(packs_json)
	if parsed is Array:
		workshop_packs_updated.emit(parsed as Array)



func _on_bridge_puzzle_progress(progress_json: String) -> void:
	var parsed: Variant = JSON.parse_string(progress_json)
	if parsed is Dictionary:
		puzzle_progress_updated.emit(parsed as Dictionary)

func _build_offline_run_state(act: int, seed_val: int) -> Dictionary:
	return {
		"schema_version": 1,
		"seed": seed_val,
		"seed_hex": "#%06X" % (seed_val & 0xFFFFFF),
		"act": act,
		"act_title": "单兵废墟" if act == 1 else "分叉高塔",
		"hp": 80,
		"max_hp": 80,
		"tokens": 80,
		"pure_cli_streak": 0,
		"head_node_id": "",
		"phase": "map",
		"relic_details": [
			{"id": ".gitignore", "name": ".gitignore 护符", "desc": "自动忽略构建垃圾产物"},
		],
		"deck": [
			{"run_card_id": 1, "card_id": "add_all", "name": "暂存变更", "kind": "skill", "cost": 1, "command_template": "git add .", "description": "暂存工作区全部更改", "upgraded": false},
			{"run_card_id": 2, "card_id": "commit", "name": "固化快照", "kind": "skill", "cost": 1, "command_template": "git commit -m \"feat\"", "description": "固化暂存快照", "upgraded": false},
		],
		"map": {
			"act": act,
			"total_layers": 9,
			"lanes": ["lane/safe", "lane/main", "lane/hotfix", "lane/risk"],
			"nodes": [
				{"id": "a1_l1_n1", "layer": 1, "lane": 1, "kind": "battle", "title": "首次提交 · 干净工作区", "encounter_id": "act1_first_commit", "children": ["a1_l2_n1"], "visited": false, "reachable": true},
				{"id": "a1_l2_n1", "layer": 2, "lane": 2, "kind": "campfire", "title": "篝火 · 锻造升级", "children": ["a1_l9_boss"], "visited": false, "reachable": false},
				{"id": "a1_l9_boss", "layer": 9, "lane": 1, "kind": "boss", "title": "Act 1 Boss · 历史污染总闸", "encounter_id": "act1_boss_history", "children": [], "visited": false, "reachable": false},
			],
		},
	}
