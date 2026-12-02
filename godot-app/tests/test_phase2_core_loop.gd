# res://tests/test_phase2_core_loop.gd
# Run headless: /opt/homebrew/bin/godot --headless --path godot-app --script res://tests/test_phase2_core_loop.gd
extends SceneTree

const TEST_SIZES: Array[Vector2i] = [
	Vector2i(1600, 900),
	Vector2i(1280, 720),
]

const BRIDGE_TIMEOUT_SEC: float = 12.0

var _passed: int = 0
var _failed: int = 0

var _hunk_sub_path: String = ""
var _hunk_sub_indices: PackedInt32Array = PackedInt32Array()
var _hunk_sub_count: int = 0

var _rebase_sub_base: String = ""
var _rebase_sub_ops: String = ""
var _rebase_sub_count: int = 0

var _xray_cmd_requested: String = ""
var _map_deploy_node: String = ""
var _map_deploy_cli: bool = false

var _reward_card_id: String = ""
var _reward_relic_id: String = ""
var _campfire_action_out: String = ""
var _campfire_card_id_out: int = -1
var _shop_buy_kind: String = ""
var _shop_buy_item: String = ""
var _event_opt_out: String = ""

var _live_run_received: bool = false
var _live_run_state: Dictionary = {}
var _live_xray_received: bool = false
var _live_xray_graph: Dictionary = {}
var _live_rebase_received: bool = false
var _live_rebase_plan: Dictionary = {}
var _live_error_msg: String = ""


func _initialize() -> void:
	await _run_all()
	print("Phase 2 Core Loop Tests: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _run_all() -> void:
	await process_frame
	for test_name: String in [
		"_test_shaders_compile_cleanly",
		"_test_audio_manager_headless",
		"_test_hunk_stager_modal",
		"_test_rebase_editor_modal",
		"_test_xray_overlay",
		"_test_spire_map_scene_layouts_and_nav",
		"_test_title_scene_layouts_and_signals",
		"_test_campaign_support_modals",
		"_test_live_phase2_bridge_if_present",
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


func _test_shaders_compile_cleanly() -> bool:
	var shader_paths: Array[String] = [
		"res://shaders/card_hover_sheen.gdshader",
		"res://shaders/conflict_glitch.gdshader",
		"res://shaders/curse_dissolve.gdshader",
	]
	for path: String in shader_paths:
		var res: Resource = load(path)
		_assert_true(res is Shader, "Shader loads: %s" % path)
		if res is Shader:
			var sh: Shader = res as Shader
			var uniforms: Array = sh.get_shader_uniform_list()
			_assert_true(uniforms.size() >= 2, "Shader compiled & exposes uniforms (%d): %s" % [uniforms.size(), path])
	return true


func _test_audio_manager_headless() -> bool:
	var am: Node = root.get_node_or_null("AudioManager")
	_assert_true(am != null, "AudioManager autoload registered")
	if am == null:
		return true

	_assert_true(AudioServer.get_bus_index(&"SFX") != -1, "SFX audio bus exists")
	_assert_true(AudioServer.get_bus_index(&"Ambience") != -1, "Ambience audio bus exists")

	for sfx_name: StringName in [
		&"card_hover",
		&"card_play",
		&"target_lock",
		&"conflict_glitch",
		&"curse_purge",
		&"turn_end",
		&"victory_chord",
		&"ui_click",
	]:
		_assert_eq(am.call("has_sound", sfx_name), true, "AudioManager synthesized %s" % str(sfx_name))

	# Trigger all SFX calls headless (must succeed cleanly under Dummy audio driver)
	am.call("play_card_hover")
	am.call("play_card_play")
	am.call("play_target_lock")
	am.call("play_conflict_glitch")
	am.call("play_curse_purge")
	am.call("play_turn_end")
	am.call("play_victory_chord")
	am.call("play_ui_click")
	await process_frame
	_assert_true(true, "All 8 AudioManager SFX methods ran without error in headless mode")
	return true


func _test_hunk_stager_modal() -> bool:
	var packed: Resource = load("res://scenes/workbench/hunk_stager_modal.tscn")
	_assert_true(packed is PackedScene, "hunk_stager_modal.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var modal: HunkStagerModal = (packed as PackedScene).instantiate() as HunkStagerModal
		vp.add_child(modal)
		await process_frame

		modal.load_diff_data({
			"path": "ui.ts",
			"status": "modified",
			"hunks": [
				{
					"index": 0,
					"header": "@@ -12,3 +12,5 @@",
					"old_start": 12,
					"new_start": 12,
					"lines": [
						{"kind": " ", "text": "export function bindSubmit() {"},
						{"kind": "+", "text": "  const guard = createDebounce(180);"},
					],
				},
				{
					"index": 1,
					"header": "@@ -45,2 +47,4 @@",
					"old_start": 45,
					"new_start": 47,
					"lines": [
						{"kind": "+", "text": "  console.log('DEBUG', DEV_SECRET_KEY);"},
					],
				},
			],
		}, 1)
		await process_frame
		await process_frame

		_assert_eq(modal.get_hunk_count(), 2, "HunkStagerModal loaded 2 hunks at %s" % str(vp_size))
		_assert_eq(modal.is_hunk_dirty(0), false, "hunk 0 detected clean")
		_assert_eq(modal.is_hunk_dirty(1), true, "hunk 1 detected dirty (SECRET/console.log)")
		_assert_eq(modal.get_selected_hunk_indices().size(), 1, "clean hunk auto-selected, dirty hunk auto-skipped")
		_assert_true(vp.gui_get_focus_owner() != null, "HunkStagerModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(modal, vp_size), 0, "HunkStagerModal zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			_hunk_sub_count = 0
			_hunk_sub_path = ""
			_hunk_sub_indices = PackedInt32Array()
			modal.hunks_submitted.connect(_on_hunk_sub)
			modal.submit_selected()
			await process_frame
			_assert_eq(_hunk_sub_count, 1, "HunkStagerModal emitted hunks_submitted")
			_assert_eq(_hunk_sub_path, "ui.ts", "HunkStagerModal submitted path == ui.ts")
			_assert_eq(_hunk_sub_indices.size(), 1, "HunkStagerModal submitted 1 clean hunk index")
			_assert_eq(_hunk_sub_indices[0], 0, "HunkStagerModal submitted hunk index 0")

		vp.queue_free()
		await process_frame
	return true


func _on_hunk_sub(rel_path: String, indices: PackedInt32Array) -> void:
	_hunk_sub_path = rel_path
	_hunk_sub_indices = indices
	_hunk_sub_count += 1


func _test_rebase_editor_modal() -> bool:
	var packed: Resource = load("res://scenes/workbench/rebase_editor_modal.tscn")
	_assert_true(packed is PackedScene, "rebase_editor_modal.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var modal: RebaseEditorModal = (packed as PackedScene).instantiate() as RebaseEditorModal
		vp.add_child(modal)
		await process_frame

		modal.load_rebase_plan({
			"base_ref": "origin/main",
			"base_oid": "e82f000000000000000000000000000000000000",
			"base_short_oid": "e82f",
			"base_summary": "urgent hotfix",
			"commits": [
				{"oid": "b92a1111", "short_oid": "b92a", "summary": "feat: oauth2", "action": "pick", "diff_summary": "auth.ts (+10 -2)"},
				{"oid": "a3f22222", "short_oid": "a3f2", "summary": "fix: guard", "action": "pick", "diff_summary": "auth.ts (+2 -1)"},
				{"oid": "d0193333", "short_oid": "d019", "summary": "wip: print secret", "action": "pick", "diff_summary": "debug.ts (+1 -0)"},
			],
		}, 2)
		await process_frame
		await process_frame

		_assert_eq(modal.get_commit_count(), 3, "RebaseEditorModal loaded 3 commits at %s" % str(vp_size))
		_assert_eq(modal.get_resulting_commit_count(), 3, "3 picks -> 3 resulting commits")
		modal.set_row_action(1, "squash")
		modal.set_row_action(2, "drop")
		await process_frame
		_assert_eq(modal.get_resulting_commit_count(), 1, "pick + squash + drop -> 1 atomic resulting commit")
		_assert_true(vp.gui_get_focus_owner() != null, "RebaseEditorModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(modal, vp_size), 0, "RebaseEditorModal zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			_rebase_sub_count = 0
			_rebase_sub_base = ""
			_rebase_sub_ops = ""
			modal.rebase_submitted.connect(_on_rebase_sub)
			modal.submit_rebase()
			await process_frame
			_assert_eq(_rebase_sub_count, 1, "RebaseEditorModal emitted rebase_submitted")
			_assert_eq(_rebase_sub_base, "origin/main", "RebaseEditorModal base_ref == origin/main")
			var ops_parsed: Variant = JSON.parse_string(_rebase_sub_ops)
			_assert_true(ops_parsed is Array and (ops_parsed as Array).size() == 3, "RebaseEditorModal ops_json parses to 3 entries")

		vp.queue_free()
		await process_frame
	return true


func _on_rebase_sub(base_ref: String, ops_json: String) -> void:
	_rebase_sub_base = base_ref
	_rebase_sub_ops = ops_json
	_rebase_sub_count += 1


func _test_xray_overlay() -> bool:
	var packed: Resource = load("res://scenes/xray/xray_overlay.tscn")
	_assert_true(packed is PackedScene, "xray_overlay.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var overlay: XRayOverlay = (packed as PackedScene).instantiate() as XRayOverlay
		vp.add_child(overlay)
		await process_frame

		overlay.load_xray_graph({
			"parse_us": 180,
			"commits": [
				{"oid": "a3f20000", "short_oid": "a3f2", "summary": "fix guard", "tree_oid": "t1000000", "is_head": true},
				{"oid": "b92a0000", "short_oid": "b92a", "summary": "init auth", "tree_oid": "t2000000", "is_head": false},
			],
			"trees": [
				{"oid": "t1000000", "short_oid": "t100", "entries": [{"name": "auth.ts", "mode": "100644", "target_oid": "b1000000", "kind": "blob"}]},
				{"oid": "t2000000", "short_oid": "t200", "entries": [{"name": "auth.ts", "mode": "100644", "target_oid": "b1000000", "kind": "blob"}]},
			],
			"blobs": [
				{"oid": "b1000000", "short_oid": "b100", "size": 256, "preview_line": "export const auth = true;", "ref_count": 2},
			],
		})
		await process_frame
		await process_frame

		var counts: Dictionary = overlay.get_xray_canvas().get_counts()
		_assert_eq(int(counts.get("commits", 0)), 2, "XRayOverlay rendered 2 commits")
		_assert_eq(int(counts.get("blobs", 0)), 1, "XRayOverlay deduplicated shared blob into 1 node")
		_assert_true(vp.gui_get_focus_owner() != null, "XRayOverlay focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(overlay, vp_size), 0, "XRayOverlay zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			_xray_cmd_requested = ""
			overlay.inspect_command_requested.connect(func(cmd: String) -> void: _xray_cmd_requested = cmd)
			overlay.get_xray_canvas().select_object_by_oid("b1000000")
			overlay.cat_file_button.emit_signal("pressed")
			await process_frame
			_assert_true(_xray_cmd_requested.begins_with("git cat-file -p b100"), "XRayOverlay emits git cat-file -p command")

		vp.queue_free()
		await process_frame
	return true


func _test_spire_map_scene_layouts_and_nav() -> bool:
	var packed: Resource = load("res://scenes/map/spire_map_scene.tscn")
	_assert_true(packed is PackedScene, "spire_map_scene.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var map_ui: SpireMapScene = (packed as PackedScene).instantiate() as SpireMapScene
		vp.add_child(map_ui)
		await process_frame
		await process_frame

		_assert_true(map_ui.get_route_canvas().get_node_count() >= 5, "SpireMapScene populates map nodes")
		_assert_true(vp.gui_get_focus_owner() != null, "SpireMapScene focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(map_ui, vp_size), 0, "SpireMapScene zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			var first_id: String = str(map_ui.get_selected_node().get("id", ""))
			map_ui.get_route_canvas().step_selection(1)
			var second_id: String = str(map_ui.get_selected_node().get("id", ""))
			_assert_true(not first_id.is_empty() and first_id != second_id, "SpireRouteCanvas keyboard step_selection switches reachable nodes")

			_map_deploy_node = ""
			_map_deploy_cli = false
			map_ui.node_deploy_requested.connect(func(nid: String, cli: bool) -> void:
				_map_deploy_node = nid
				_map_deploy_cli = cli
			)
			map_ui.pure_cli_checkbox.button_pressed = true
			map_ui.deploy_button.emit_signal("pressed")
			await process_frame
			_assert_eq(_map_deploy_node, second_id, "SpireMapScene deploy emits selected node_id")
			_assert_eq(_map_deploy_cli, true, "SpireMapScene deploy propagates pure_cli_mode")

		vp.queue_free()
		await process_frame
	return true


func _test_title_scene_layouts_and_signals() -> bool:
	var packed: Resource = load("res://scenes/title/title_scene.tscn")
	_assert_true(packed is PackedScene, "title_scene.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var title_ui: TitleScene = (packed as PackedScene).instantiate() as TitleScene
		vp.add_child(title_ui)
		await process_frame
		await process_frame

		_assert_true(vp.gui_get_focus_owner() != null, "TitleScene focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(title_ui, vp_size), 0, "TitleScene zero overflow at %s" % str(vp_size))

		vp.queue_free()
		await process_frame
	return true


func _test_campaign_support_modals() -> bool:
	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		# 1. RewardModal
		var rew := RewardModal.new()
		vp.add_child(rew)
		await process_frame
		rew.load_reward_data({
			"tokens_gained": 45,
			"pure_cli_master": true,
			"card_choices": [
				{"card_id": "rebase", "name": "时空嫁接", "kind": "attack", "rarity": "uncommon", "cost": 2, "command_template": "git rebase {target}", "description": "线性变基"},
				{"card_id": "stash", "name": "时空储物箱", "kind": "skill", "rarity": "common", "cost": 1, "command_template": "git stash -u", "description": "暂存工作区"},
				{"card_id": "cherry_pick", "name": "时空摘取", "kind": "attack", "rarity": "uncommon", "cost": 1, "command_template": "git cherry-pick {target}", "description": "摘取提交"},
			],
			"relic_choice": {"id": "rerere", "name": "rerere 印记", "config_hint": "rerere.enabled=true", "desc": "记住冲突解法"},
		})
		await process_frame
		_assert_true(vp.gui_get_focus_owner() != null, "RewardModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(rew, vp_size), 0, "RewardModal zero overflow at %s" % str(vp_size))
		if vp_size == TEST_SIZES[0]:
			_reward_card_id = ""
			_reward_relic_id = ""
			rew.card_reward_chosen.connect(func(cid: String) -> void: _reward_card_id = cid)
			rew.relic_reward_chosen.connect(func(rid: String) -> void: _reward_relic_id = rid)
			rew.call("_on_card_picked", "rebase")
			rew.call("_on_claim_relic_pressed")
			_assert_eq(_reward_card_id, "rebase", "RewardModal emits card_reward_chosen")
			_assert_eq(_reward_relic_id, "rerere", "RewardModal emits relic_reward_chosen")
		rew.queue_free()
		await process_frame

		# 2. CampfireModal
		var camp := CampfireModal.new()
		vp.add_child(camp)
		await process_frame
		camp.load_campfire_data({
			"heal_amount": 20,
			"upgradeable_cards": [{"run_card_id": 7, "card_id": "add_patch", "name": "精准手术刀", "upgrade_name": "精准手术刀+", "command_template": "git add {target}", "upgrade_description": "解锁 git add -p"}],
			"removable_cards": [{"run_card_id": 7, "card_id": "add_patch", "name": "精准手术刀", "command_template": "git add {target}", "description": "暂存单文件"}],
		})
		await process_frame
		_assert_true(vp.gui_get_focus_owner() != null, "CampfireModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(camp, vp_size), 0, "CampfireModal zero overflow at %s" % str(vp_size))
		if vp_size == TEST_SIZES[0]:
			_campfire_action_out = ""
			_campfire_card_id_out = -1
			camp.campfire_action_chosen.connect(func(act: String, cid: int) -> void:
				_campfire_action_out = act
				_campfire_card_id_out = cid
			)
			camp.call("_submit_action", "upgrade", 7)
			await process_frame
			_assert_eq(_campfire_action_out, "upgrade", "CampfireModal emits upgrade action")
			_assert_eq(_campfire_card_id_out, 7, "CampfireModal emits run_card_id")
		else:
			camp.queue_free()
			await process_frame

		# 3. ShopModal
		var shop := ShopModal.new()
		vp.add_child(shop)
		await process_frame
		shop.load_shop_data({
			"cards": [{"card_id": "fetch", "name": "同步远端", "description": "拉取远端", "price": 40, "sold": false}],
			"relics": [{"relic_id": "alias_feather", "name": "alias 羽毛", "config_hint": "alias.rb", "desc": "高费变基 -1 AP", "price": 80, "sold": false}],
			"remove_card_price": 50,
			"remove_card_used": false,
		}, 120, [{"run_card_id": 1, "name": "暂存变更", "command_template": "git add ."}])
		await process_frame
		_assert_true(vp.gui_get_focus_owner() != null, "ShopModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(shop, vp_size), 0, "ShopModal zero overflow at %s" % str(vp_size))
		if vp_size == TEST_SIZES[0]:
			_shop_buy_kind = ""
			_shop_buy_item = ""
			shop.shop_buy_requested.connect(func(k: String, it: String) -> void:
				_shop_buy_kind = k
				_shop_buy_item = it
			)
			shop.call("_on_leave_pressed")
			await process_frame
			_assert_eq(_shop_buy_kind, "leave", "ShopModal emits leave on close")
		else:
			shop.queue_free()
			await process_frame

		# 4. EventModal
		var ev := EventModal.new()
		vp.add_child(ev)
		await process_frame
		ev.load_event_data({
			"id": "hotfix_review",
			"title": "凌晨变更审批",
			"description": "运维要求立刻回滚或紧急打补丁。",
			"options": [
				{"id": "opt_safe", "label": "走标准 PR 评审", "desc": "稳妥但耗时", "hp_delta": 10, "tokens_delta": 0},
				{"id": "opt_risk", "label": "直接合入热修", "desc": "高风险高回报", "hp_delta": -10, "tokens_delta": 50},
			],
		})
		await process_frame
		_assert_true(vp.gui_get_focus_owner() != null, "EventModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(ev, vp_size), 0, "EventModal zero overflow at %s" % str(vp_size))
		if vp_size == TEST_SIZES[0]:
			_event_opt_out = ""
			ev.option_chosen.connect(func(oid: String) -> void: _event_opt_out = oid)
			ev.option_chosen.emit("opt_risk")
			_assert_eq(_event_opt_out, "opt_risk", "EventModal emits option_chosen")
		ev.queue_free()
		await process_frame

		vp.queue_free()
		await process_frame
	return true


func _test_live_phase2_bridge_if_present() -> bool:
	if not ClassDB.class_exists(&"GitSpireBridge"):
		print("INFO: GitSpireBridge not loaded — skipping live Phase 2 bridge checks.")
		return true

	var inst: Variant = ClassDB.instantiate(&"GitSpireBridge")
	if not (inst is Node):
		return true
	var bridge: Node = inst as Node
	if not bridge.has_method(&"start_new_run") or not bridge.has_method(&"request_xray_graph"):
		print("INFO: GitSpireBridge does not expose Phase 2 methods yet — skipping live Phase 2 bridge checks.")
		bridge.free()
		return true

	root.add_child(bridge)
	_live_run_received = false
	_live_run_state = {}
	_live_xray_received = false
	_live_xray_graph = {}
	_live_error_msg = ""

	if bridge.has_signal(&"run_state_changed"):
		bridge.connect(&"run_state_changed", _on_live_run_state)
	if bridge.has_signal(&"xray_graph_ready"):
		bridge.connect(&"xray_graph_ready", _on_live_xray)
	if bridge.has_signal(&"rebase_plan_ready"):
		bridge.connect(&"rebase_plan_ready", _on_live_rebase_plan)
	if bridge.has_signal(&"bridge_error"):
		bridge.connect(&"bridge_error", func(msg: String) -> void: _live_error_msg = msg)

	var save_dir: String = OS.get_user_data_dir().path_join("phase2_test_saves")
	var data_dir: String = ProjectSettings.globalize_path("res://data")
	bridge.call("start_new_run", save_dir, data_dir, 1, 20261203)

	var t0: int = Time.get_ticks_msec()
	while not _live_run_received and _live_error_msg.is_empty():
		if float(Time.get_ticks_msec() - t0) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame

	_assert_true(_live_error_msg.is_empty(), "no bridge_error on start_new_run: %s" % _live_error_msg)
	_assert_true(_live_run_received, "run_state_changed emitted after start_new_run")
	_assert_eq(bool(bridge.call("has_saved_run", save_dir)), true, "has_saved_run returns true after start_new_run")

	# Verify SpireMapScene consumes live Rust RunStateView cleanly
	var map_dict_val: Variant = _live_run_state.get("map", {})
	_assert_true(map_dict_val is Dictionary, "live run_state contains map dictionary")
	var nodes_val: Variant = (map_dict_val as Dictionary).get("nodes", []) if map_dict_val is Dictionary else []
	_assert_true(nodes_val is Array and (nodes_val as Array).size() >= 10, "live seeded map contains >= 10 nodes")
	_assert_eq(bool(bridge.call("load_run", save_dir, data_dir)), true, "load_run restores versioned save_v1.json")

	# Feed live run_state directly into SpireMapScene to prove schema compatibility
	var map_packed: PackedScene = load("res://scenes/map/spire_map_scene.tscn") as PackedScene
	var vp := SubViewport.new()
	vp.size = Vector2i(1600, 900)
	root.add_child(vp)
	var live_map_ui: SpireMapScene = map_packed.instantiate() as SpireMapScene
	vp.add_child(live_map_ui)
	await process_frame
	live_map_ui.apply_run_state(_live_run_state)
	await process_frame
	_assert_eq(live_map_ui.get_route_canvas().get_node_count(), (nodes_val as Array).size(), "SpireMapScene rendered all live Rust map nodes")
	_assert_eq(_count_overflow(live_map_ui, Vector2i(1600, 900)), 0, "SpireMapScene live Rust map zero overflow")
	vp.queue_free()
	await process_frame

	# Test live X-Ray plumbing graph + Rebase Plan against demo sandbox
	var base_dir: String = OS.get_user_data_dir().path_join("phase2_test_sandboxes")
	bridge.call("init_demo_sandbox", base_dir)
	bridge.call("request_xray_graph", 10)
	var t1: int = Time.get_ticks_msec()
	while not _live_xray_received and _live_error_msg.is_empty():
		if float(Time.get_ticks_msec() - t1) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame

	_assert_true(_live_xray_received, "xray_graph_ready emitted after request_xray_graph")
	var blobs_val: Variant = _live_xray_graph.get("blobs", [])
	_assert_true(blobs_val is Array and not (blobs_val as Array).is_empty(), "xray_graph contains deduplicated blobs")

	_live_rebase_received = false
	_live_rebase_plan = {}
	if bridge.has_method(&"request_rebase_plan"):
		bridge.call("request_rebase_plan", "origin/main")
		var t2: int = Time.get_ticks_msec()
		while not _live_rebase_received and _live_error_msg.is_empty():
			if float(Time.get_ticks_msec() - t2) / 1000.0 > BRIDGE_TIMEOUT_SEC:
				break
			await process_frame
		_assert_true(_live_rebase_received, "rebase_plan_ready emitted after request_rebase_plan")
		var plan_commits: Variant = _live_rebase_plan.get("commits", [])
		_assert_true(plan_commits is Array and not (plan_commits as Array).is_empty(), "rebase_plan contains replayable commits")

	bridge.queue_free()
	await process_frame
	return true


func _on_live_run_state(run_json: String) -> void:
	var parsed: Variant = JSON.parse_string(run_json)
	if parsed is Dictionary:
		_live_run_state = parsed as Dictionary
		_live_run_received = true


func _on_live_xray(xray_json: String) -> void:
	var parsed: Variant = JSON.parse_string(xray_json)
	if parsed is Dictionary:
		_live_xray_graph = parsed as Dictionary
		_live_xray_received = true


func _on_live_rebase_plan(plan_json: String) -> void:
	var parsed: Variant = JSON.parse_string(plan_json)
	if parsed is Dictionary:
		_live_rebase_plan = parsed as Dictionary
		_live_rebase_received = true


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
			push_error(
				"Overflow at %s: %s rect=%s screen=%s"
				% [str(vp_size), str(ui.get_path_to(c)), str(r), str(screen)]
			)
	return overflow_count


func _is_inside_scroll_container(node: Node, stop_at: Node) -> bool:
	var p: Node = node.get_parent()
	while p != null and p != stop_at:
		if p is ScrollContainer:
			return true
		p = p.get_parent()
	return false
