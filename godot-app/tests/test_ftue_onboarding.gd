# res://tests/test_ftue_onboarding.gd
# Run headless: /opt/homebrew/bin/godot --headless --path godot-app --script res://tests/test_ftue_onboarding.gd
extends SceneTree

const TEST_SIZES: Array[Vector2i] = [
	Vector2i(1600, 900),
	Vector2i(1280, 720),
]

const BRIDGE_TIMEOUT_SEC: float = 12.0

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	await _run_all()
	print("FTUE Onboarding Tests: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _run_all() -> void:
	await process_frame
	for test_name: String in [
		"_test_campaign_fl01_pinned_and_turn1_win_flow",
		"_test_click_to_target_and_shortcuts_and_toast",
		"_test_battle_scene_ftue_layouts_and_cheat_sheet",
	]:
		var ok: Variant = await call(test_name)
		if ok != true:
			_failed += 1
			push_error("FAIL %s: did not finish cleanly (runtime error?)" % test_name)


func _assert_true(cond: bool, label: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		push_error("FAIL %s" % label)


func _assert_eq(actual: Variant, expected: Variant, label: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		push_error("FAIL %s: expected %s, got %s" % [label, str(expected), str(actual)])


func _test_campaign_fl01_pinned_and_turn1_win_flow() -> bool:
	if not ClassDB.class_exists(&"GitSpireBridge"):
		print("INFO: GitSpireBridge not loaded — skipping live FTUE campaign bridge flow.")
		return true

	var director: Node = root.get_node_or_null("GameDirector")
	_assert_true(director != null, "GameDirector autoload registered")
	if director == null:
		return true

	var bridge: Node = director.call("ensure_bridge") as Node
	_assert_true(bridge != null, "GameDirector created GitSpireBridge")
	if bridge == null or not bridge.has_method(&"start_new_run"):
		return true

	# 1. Start a fresh Act 1 Campaign run and verify ALL FL.01 (layer 1) nodes point to act1_01_first_snapshot.
	var save_dir: String = OS.get_user_data_dir().path_join("ftue_test_saves")
	var data_dir: String = ProjectSettings.globalize_path("res://data")
	bridge.call("start_new_run", save_dir, data_dir, 1, 20261203)
	var raw_run_json: String = str(bridge.call("get_run_state_json"))
	var parsed_run: Variant = JSON.parse_string(raw_run_json)
	_assert_true(parsed_run is Dictionary, "get_run_state_json after start_new_run returns valid RunState JSON")
	if not (parsed_run is Dictionary):
		return true

	var run_state: Dictionary = parsed_run as Dictionary
	var map_val: Variant = run_state.get("map", {})
	var map_dict: Dictionary = map_val if map_val is Dictionary else {}
	var nodes_val: Variant = map_dict.get("nodes", [])
	var nodes_arr: Array = nodes_val if nodes_val is Array else []
	var fl01_count: int = 0
	var first_fl01_id: String = ""
	for item: Variant in nodes_arr:
		if item is Dictionary:
			var n: Dictionary = item
			if int(n.get("layer", 0)) == 1:
				fl01_count += 1
				var eid: String = str(n.get("encounter_id", ""))
				_assert_eq(eid, "act1_01_first_snapshot", "FL.01 node %s pinned to act1_01_first_snapshot" % str(n.get("id", "")))
				if first_fl01_id.is_empty():
					first_fl01_id = str(n.get("id", ""))
	_assert_true(fl01_count >= 1, "Act 1 map has >= 1 FL.01 node (got %d)" % fl01_count)

	# 2. Launch act1_01_first_snapshot directly into BattleScene via managed mode
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	# Start encounter via director bridge directly (without triggering root change_scene_to_file).
	director.set("_managed_mode", "practice")
	director.call("_clear_modals")
	var sandbox_dir: String = OS.get_user_data_dir().path_join("ftue_test_sandboxes")
	bridge.call("start_encounter", sandbox_dir, data_dir, "act1_01_first_snapshot", 20261203, false)

	var vp := SubViewport.new()
	vp.size = Vector2i(1600, 900)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	var battle: BattleScene = (packed as PackedScene).instantiate() as BattleScene
	vp.add_child(battle)

	await _wait_until(func() -> bool:
		var st: Dictionary = battle.get_last_battle_state()
		var sn: Dictionary = battle.get_last_snapshot()
		return str(st.get("encounter_id", "")) == "act1_01_first_snapshot" and not sn.is_empty() and battle.get_card_hand().get_card_count() >= 2
	)
	await process_frame
	await process_frame

	# Verify initial focus is non-null and NOT trapped in TerminalLineEdit
	var focus_owner: Control = vp.gui_get_focus_owner()
	_assert_true(focus_owner != null, "BattleScene FL.01 has non-null focus owner")
	_assert_true(focus_owner != battle.terminal_line_edit, "BattleScene FL.01 focus is NOT trapped in terminal_line_edit")

	# Verify no hardcoded Act 2 remote copy leaks into Act 1 FL.01
	_assert_true(not battle.intent_target_label.text.contains("origin/main -> auth.ts"), "Intent target label does NOT contain hardcoded 'origin/main -> auth.ts'")
	_assert_true(not battle.boss_sub_label.text.contains("并发修改远端分支"), "Boss subtitle does NOT claim remote branch concurrency in Act 1 FL.01")

	# Verify Step 1 guidance recommends add_all and marks CardView is_recommended == true
	var g1: Dictionary = battle.get_last_guidance()
	_assert_eq(str(g1.get("recommended_card_id", "")), "add_all", "Step 1 guidance recommends add_all")
	_assert_true(not battle.mission_headline_label.text.is_empty(), "MissionGuideBar headline populated")
	var add_card: CardView = _find_card_by_card_id(battle.get_card_hand(), "add_all")
	var commit_card: CardView = _find_card_by_card_id(battle.get_card_hand(), "commit")
	_assert_true(add_card != null, "Opening hand contains add_all card")
	_assert_true(commit_card != null, "Opening hand contains commit card")
	if add_card != null:
		_assert_eq(add_card.is_recommended, true, "add_all CardView marked is_recommended == true on Step 1")

	# Verify clicking commit while IDX is empty does NOT waste AP and shows error toast
	if commit_card != null:
		var ap_before_bad_commit: int = int(battle.get_last_battle_state().get("ap", 3))
		battle.trigger_card_click(commit_card)
		await _wait_until(func() -> bool: return battle.action_toast_panel.visible)
		await process_frame
		_assert_eq(battle.action_toast_panel.visible, true, "Empty-IDX commit triggers visible on-screen error toast")
		_assert_eq(int(battle.get_last_battle_state().get("ap", -1)), ap_before_bad_commit, "Empty-IDX commit does NOT waste AP")

	# Step 1 -> Click add_all and verify guidance advances to Step 2 recommending commit
	if add_card != null:
		battle.trigger_card_click(add_card)
		await _wait_until(func() -> bool:
			return str(battle.get_last_guidance().get("recommended_card_id", "")) == "commit"
		)
		await process_frame
		_assert_eq(str(battle.get_last_guidance().get("recommended_card_id", "")), "commit", "After add_all, guidance advances to Step 2 recommending commit")
		var commit_card_now: CardView = _find_card_by_card_id(battle.get_card_hand(), "commit")
		_assert_true(commit_card_now != null and commit_card_now.is_recommended, "commit CardView marked is_recommended == true on Step 2")

		# Step 2 -> Click commit and verify immediate Turn 1 victory!
		if commit_card_now != null:
			battle.trigger_card_click(commit_card_now)
			await _wait_until(func() -> bool:
				return str(battle.get_last_battle_state().get("outcome", "")).to_lower() == "victory"
			)
			await process_frame
			_assert_eq(str(battle.get_last_battle_state().get("outcome", "")).to_lower(), "victory", "Clicking commit after add_all wins act1_01_first_snapshot on Turn 1")
			_assert_eq(int(battle.get_last_battle_state().get("turn", 0)), 1, "act1_01_first_snapshot cleared on Turn 1")
			_assert_eq(battle.outcome_overlay.visible, true, "Victory outcome overlay shown cleanly")

	vp.queue_free()
	director.set("_managed_mode", "none")
	await process_frame
	return true


func _test_click_to_target_and_shortcuts_and_toast() -> bool:
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads for targeting test")
	if not (packed is PackedScene):
		return true

	var director: Node = root.get_node_or_null("GameDirector")
	if director != null:
		director.set("_managed_mode", "none")

	var vp := SubViewport.new()
	vp.size = Vector2i(1600, 900)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	var battle: BattleScene = (packed as PackedScene).instantiate() as BattleScene
	vp.add_child(battle)
	await process_frame
	await process_frame

	# Feed a synthetic act1_03_unstage_mistake state (with staged .env and modified auth.ts)
	battle.call("_apply_snapshot_dict", {
		"repo_id": "yours",
		"head": {"mode": "symbolic", "target": "refs/heads/main", "commit_oid": "1a0b0000"},
		"repo_state": "clean",
		"lane_labels": ["main"],
		"parse_and_layout_us": 120,
		"commits": [
			{"oid": "1a0b0000", "short_oid": "1a0b", "parents": [], "summary": "init", "author": "Dev", "timestamp": 100, "is_dangling": false, "lane": 0, "column": 0, "x": 168.0, "y": 130.0},
		],
		"refs": [
			{"full_name": "refs/heads/main", "short_name": "main", "kind": "local_branch", "target_oid": "1a0b0000"},
		],
		"files": [
			{"path": ".env", "in_head": false, "in_index": true, "in_workdir": true, "status": "staged", "added": 1, "removed": 0},
			{"path": "auth.ts", "in_head": true, "in_index": true, "in_workdir": true, "status": "staged", "added": 1, "removed": 1},
		],
	})
	battle.call("_apply_battle_state_dict", {
		"encounter_id": "act1_03_unstage_mistake",
		"title": "误入暂存 · 密钥紧急撤回",
		"act": 1,
		"floor": 2,
		"turn": 1,
		"par_turns": 3,
		"hp": 80,
		"max_hp": 80,
		"ap": 3,
		"max_ap": 3,
		"pure_cli_mode": false,
		"pure_cli_intact": true,
		"can_undo": false,
		"outcome": "ongoing",
		"enemy_name": "安全审计哨兵",
		"enemy_subtitle": "本地三区异常",
		"enemy_dialogue": "先把 .env 撤出暂存区！",
		"next_intent": {
			"turn": 1,
			"title": "密钥泄漏警报",
			"desc": "暂存区残留敏感 .env 文件",
			"damage": 8,
			"target_label": "TARGET: 暂存区 -> .env",
		},
		"hand": [
			{
				"instance_id": 501,
				"card_id": "restore_staged",
				"name": "撤出暂存",
				"kind": "skill",
				"cost": 0,
				"command_template": "git restore --staged {target}",
				"target_types": ["file"],
				"preview_mode": "none",
				"description": "0 AP 将目标文件撤出暂存区。",
				"unplayable": false,
			},
			{
				"instance_id": 502,
				"card_id": "commit",
				"name": "固化快照",
				"kind": "skill",
				"cost": 1,
				"command_template": "git commit -m \"chore: checkpoint\"",
				"target_types": ["none"],
				"preview_mode": "none",
				"description": "提交暂存区。",
				"unplayable": false,
			},
		],
		"assertions": [
			{"label": ".env 不在暂存区", "passed": false},
		],
	})
	await process_frame

	# Clicking restore_staged enters active _pending_target_card mode (does NOT silently fail or dump text into terminal)
	var unstage_card: CardView = _find_card_by_card_id(battle.get_card_hand(), "restore_staged")
	_assert_true(unstage_card != null, "restore_staged card present in hand")
	if unstage_card != null:
		_assert_eq(unstage_card.is_recommended, true, "Fallback guidance recommends restore_staged when .env is staged")
		battle.trigger_card_click(unstage_card)
		await process_frame
		_assert_eq(battle.get_pending_target_card(), unstage_card, "Clicking file-targeted card enters _pending_target_card mode")
		_assert_eq(unstage_card.is_selected, true, "Pending target card marked is_selected == true")
		_assert_eq(battle.action_toast_panel.visible, true, "Entering target mode shows guidance toast")
		_assert_true(not battle.terminal_line_edit.has_focus(), "Clicking file-targeted card does NOT steal focus into terminal_line_edit")

		# Pressing ESC cancels targeting cleanly
		var esc := InputEventKey.new()
		esc.keycode = KEY_ESCAPE
		esc.pressed = true
		battle._unhandled_key_input(esc)
		await process_frame
		_assert_eq(battle.get_pending_target_card(), null, "ESC cancels _pending_target_card cleanly")

	# Verify smart file compatibility helper accepts staged files for restore_staged and prioritizes .env
	_assert_eq(str(battle.call("_pick_best_file_for_card", "restore_staged")), ".env", "_pick_best_file_for_card selects .env for restore_staged")

	vp.queue_free()
	await process_frame
	return true


func _test_battle_scene_ftue_layouts_and_cheat_sheet() -> bool:
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads for FTUE layout check")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var battle: BattleScene = (packed as PackedScene).instantiate() as BattleScene
		vp.add_child(battle)
		await process_frame
		await process_frame
		await process_frame

		_assert_eq(_count_overflow(battle, vp_size), 0, "BattleScene with MissionGuideBar zero overflow at %s" % str(vp_size))
		_assert_true(vp.gui_get_focus_owner() != null, "BattleScene has non-null focus at %s" % str(vp_size))

		# Expand inline cheat sheet + show floating toast and verify still zero overflow
		battle.mission_guide_toggle_button.button_pressed = true
		battle.show_action_toast("✓ 已执行 $ git add .", false)
		await process_frame
		await process_frame
		_assert_eq(battle.mission_cheat_sheet_panel.visible, true, "Cheat sheet expands on toggle at %s" % str(vp_size))
		_assert_eq(_count_overflow(battle, vp_size), 0, "BattleScene with expanded CheatSheet + Toast zero overflow at %s" % str(vp_size))

		vp.queue_free()
		await process_frame

	return true


func _find_card_by_card_id(hand: CardHand, target_card_id: String) -> CardView:
	for c: CardView in hand.get_all_cards():
		if c.card_id == target_card_id:
			return c
	return null


func _count_overflow(ui: Control, vp_size: Vector2i) -> int:
	var screen := Rect2(Vector2.ZERO, Vector2(vp_size)).grow(1.5)
	var overflow_count: int = 0
	for node: Node in ui.find_children("*", "Control", true, false):
		var c: Control = node as Control
		if c == null or not c.is_visible_in_tree():
			continue
		if _is_inside_scroll_container(c, ui):
			continue
		var r: Rect2 = c.get_global_rect()
		if r.size.x <= 0.0 or r.size.y <= 0.0:
			continue
		if not screen.encloses(r):
			overflow_count += 1
			push_error("Overflow at %s: %s rect=%s screen=%s" % [str(vp_size), str(ui.get_path_to(c)), str(r), str(screen)])
	return overflow_count


func _is_inside_scroll_container(node: Node, stop_at: Node) -> bool:
	var p: Node = node.get_parent()
	while p != null and p != stop_at:
		if p is ScrollContainer:
			return true
		p = p.get_parent()
	return false


func _wait_until(pred: Callable) -> void:
	var t0: int = Time.get_ticks_msec()
	while not bool(pred.call()):
		if float(Time.get_ticks_msec() - t0) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame
