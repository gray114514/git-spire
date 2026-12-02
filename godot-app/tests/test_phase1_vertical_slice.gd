# res://tests/test_phase1_vertical_slice.gd
# Run headless: /opt/homebrew/bin/godot --headless --path godot-app --script res://tests/test_phase1_vertical_slice.gd
extends SceneTree

const TEST_SIZES: Array[Vector2i] = [
	Vector2i(1600, 900),
	Vector2i(1280, 720),
]

const BRIDGE_TIMEOUT_SEC: float = 12.0

var _passed: int = 0
var _failed: int = 0

var _submitted_path: String = ""
var _submitted_content: String = ""
var _submitted_stage: bool = false
var _submitted_count: int = 0

var _live_snap_count: int = 0
var _live_state_count: int = 0
var _live_cmd_count: int = 0
var _live_last_state: Dictionary = {}
var _live_last_snap: Dictionary = {}
var _live_last_cmd: Dictionary = {}
var _live_error_msg: String = ""


func _initialize() -> void:
	await _run_all()
	print("Phase 1 Vertical Slice Tests: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _run_all() -> void:
	await process_frame
	for test_name: String in [
		"_test_screen_stack_focus_trap_and_restore",
		"_test_card_view_and_hand_sync_hover_purge",
		"_test_conflict_resolver_modal_choices_and_submit",
		"_test_pty_drawer_completions_and_macros",
		"_test_dag_canvas_phase1_helpers",
		"_test_battle_scene_layouts_card_and_pty_modes",
		"_test_live_phase1_bridge_encounter_flow",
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


func _test_screen_stack_focus_trap_and_restore() -> bool:
	var stack: Node = root.get_node_or_null("ScreenStack")
	_assert_true(stack != null, "ScreenStack autoload registered")
	if stack == null:
		return true

	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	root.add_child(vp)

	var backdrop := Control.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vp.add_child(backdrop)

	var bg_button := Button.new()
	bg_button.text = "BackgroundButton"
	backdrop.add_child(bg_button)

	await process_frame
	bg_button.grab_focus()
	_assert_eq(vp.gui_get_focus_owner(), bg_button, "background button owns focus before push_modal")

	var modal := PanelContainer.new()
	modal.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	var modal_btn := Button.new()
	modal_btn.text = "ModalPrimary"
	modal.add_child(modal_btn)

	stack.call("push_modal", modal, backdrop)
	await process_frame

	_assert_eq(stack.call("is_modal_open"), true, "ScreenStack reports modal open")
	_assert_eq(stack.call("get_depth"), 1, "ScreenStack depth == 1")
	_assert_eq(
		backdrop.focus_behavior_recursive,
		Control.FOCUS_BEHAVIOR_DISABLED,
		"backdrop focus_behavior_recursive disabled under modal"
	)
	_assert_eq(
		backdrop.mouse_behavior_recursive,
		Control.MOUSE_BEHAVIOR_DISABLED,
		"backdrop mouse_behavior_recursive disabled under modal"
	)
	_assert_eq(vp.gui_get_focus_owner(), modal_btn, "modal default button grabs focus on push")

	stack.call("pop_modal", true)
	await process_frame

	_assert_eq(stack.call("is_modal_open"), false, "ScreenStack empty after pop_modal")
	_assert_eq(
		backdrop.focus_behavior_recursive,
		Control.FOCUS_BEHAVIOR_INHERITED,
		"backdrop focus_behavior_recursive restored after pop_modal"
	)
	_assert_eq(
		backdrop.mouse_behavior_recursive,
		Control.MOUSE_BEHAVIOR_INHERITED,
		"backdrop mouse_behavior_recursive restored after pop_modal"
	)
	_assert_eq(vp.gui_get_focus_owner(), bg_button, "previous focus owner restored after pop_modal")

	vp.queue_free()
	await process_frame
	return true


func _test_card_view_and_hand_sync_hover_purge() -> bool:
	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 320)
	root.add_child(vp)

	var hand := CardHand.new()
	hand.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vp.add_child(hand)
	await process_frame

	var initial_cards: Array = [
		{
			"instance_id": 1,
			"card_id": "fetch",
			"name": "同步远端",
			"kind": "skill",
			"cost": 1,
			"command_template": "git fetch origin",
			"target_types": ["none"],
			"description": "拉取远端更新。",
			"unplayable": false,
		},
		{
			"instance_id": 2,
			"card_id": "rebase",
			"name": "时空嫁接",
			"kind": "attack",
			"cost": 2,
			"command_template": "git rebase {target}",
			"target_types": ["commit", "remote_branch"],
			"description": "线性变基。",
			"unplayable": false,
		},
		{
			"instance_id": 3,
			"card_id": "conflict_curse",
			"name": "冲突诅咒",
			"kind": "curse",
			"cost": 0,
			"command_template": "<<<<<<< HEAD",
			"target_types": ["none"],
			"description": "不可打出。",
			"unplayable": true,
			"linked_file": "auth.ts",
		},
	]

	hand.sync_hand(initial_cards, 3, false)
	await process_frame
	_assert_eq(hand.get_card_count(), 3, "CardHand synced 3 cards")

	var rebase_card: CardView = hand.get_card_by_id(2)
	var curse_card: CardView = hand.get_card_by_id(3)
	_assert_true(rebase_card != null, "rebase card exists by instance_id")
	_assert_true(curse_card != null, "curse card exists by instance_id")
	if rebase_card != null:
		_assert_eq(rebase_card.requires_commit_target(), true, "rebase card requires commit target")
		_assert_eq(rebase_card.is_affordable, true, "rebase card affordable at 3 AP")
		rebase_card.grab_focus()
		await process_frame
		_assert_eq(rebase_card.is_hovered, true, "CardView focus triggers hover state cleanly")

	# Lower AP to 1 and confirm affordability updates without node recreation
	hand.set_available_ap(1)
	if rebase_card != null:
		_assert_eq(rebase_card.is_affordable, false, "rebase card unaffordable at 1 AP")

	# Remove Curse card with animate=true to trigger play_purge_animation()
	var after_purge: Array = [initial_cards[0], initial_cards[1]]
	hand.sync_hand(after_purge, 3, true)
	_assert_eq(hand.get_card_count(), 2, "CardHand count drops to 2 after curse purge")
	_assert_true(hand.get_card_by_id(2) == rebase_card, "CardHand reuses existing CardView instance_id stably")

	# Wait for 280ms purge animation to finish freeing the curse node and releasing FrameRateGuard
	await create_timer(0.38).timeout
	_assert_true(not is_instance_valid(curse_card), "purged Curse CardView frees cleanly after shatter animation")

	vp.queue_free()
	await process_frame
	return true


func _test_conflict_resolver_modal_choices_and_submit() -> bool:
	var packed: Resource = load("res://scenes/workbench/conflict_resolver_modal.tscn")
	_assert_true(packed is PackedScene, "conflict_resolver_modal.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	var vp := SubViewport.new()
	vp.size = Vector2i(1600, 900)
	root.add_child(vp)

	var modal: ConflictResolverModal = (packed as PackedScene).instantiate() as ConflictResolverModal
	vp.add_child(modal)
	await process_frame

	_submitted_path = ""
	_submitted_content = ""
	_submitted_stage = false
	_submitted_count = 0
	modal.resolution_submitted.connect(_on_test_conflict_submitted)

	var sample_conflict: Dictionary = {
		"path": "auth.ts",
		"rerere_cached": false,
		"blocks": [
			{
				"index": 0,
				"current_label": "HEAD",
				"incoming_label": "origin/main",
				"current_lines": ["export const auth = \"oauth2\";"],
				"incoming_lines": ["export const auth = \"hotfix-patch\";"],
				"base_lines": [],
				"start_line": 1,
				"end_line": 5,
			},
			{
				"index": 1,
				"current_label": "HEAD",
				"incoming_label": "origin/main",
				"current_lines": ["export const guard = true;"],
				"incoming_lines": ["export const rateLimit = 120;"],
				"base_lines": [],
				"start_line": 7,
				"end_line": 11,
			},
		],
		"full_content": "<<<<<<< HEAD\nexport const auth = \"oauth2\";\n=======\nexport const auth = \"hotfix-patch\";\n>>>>>>> origin/main\n\n<<<<<<< HEAD\nexport const guard = true;\n=======\nexport const rateLimit = 120;\n>>>>>>> origin/main\n",
	}

	modal.load_conflict_data(sample_conflict)
	await process_frame

	_assert_eq(modal.get_block_count(), 2, "ConflictResolverModal loaded 2 conflict blocks")
	_assert_true(modal.get_remaining_marker_count() > 0, "conflict markers detected before resolution")
	_assert_true(vp.gui_get_focus_owner() != null, "ConflictResolverModal establishes initial focus")

	# Test option 1 (current), option 2 (incoming), and option 3 (both) on block 0
	modal.apply_choice("current", 0)
	_assert_true(modal.get_merged_content().contains("oauth2"), "option 1 retains CURRENT block text")

	modal.apply_choice("incoming", 0)
	_assert_true(modal.get_merged_content().contains("hotfix-patch"), "option 2 retains INCOMING block text")

	modal.apply_choice("both", 0)
	var after_b0: String = modal.get_merged_content()
	_assert_true(after_b0.contains("oauth2") and after_b0.contains("hotfix-patch"), "option 3 retains BOTH sides for block 0")
	_assert_true(modal.get_remaining_marker_count() > 0, "block 1 markers still remain before resolving block 1")

	# Navigate to block 1 and apply option 3
	modal.select_block(1)
	_assert_eq(modal.get_current_block_index(), 1, "select_block(1) updates current index")
	modal.apply_choice("both")
	_assert_eq(modal.get_remaining_marker_count(), 0, "zero conflict markers remain after resolving all blocks")

	modal.submit_resolution(true)
	await process_frame

	_assert_eq(_submitted_count, 1, "resolution_submitted emitted once")
	_assert_eq(_submitted_path, "auth.ts", "resolution_submitted path == auth.ts")
	_assert_eq(_submitted_stage, true, "resolution_submitted stage_with_git_add == true")
	_assert_true(not _submitted_content.contains("<<<<<<<"), "submitted content contains no <<<<<<< marker")
	_assert_true(not _submitted_content.contains("======="), "submitted content contains no ======= marker")
	_assert_true(not _submitted_content.contains(">>>>>>>"), "submitted content contains no >>>>>>> marker")

	vp.queue_free()
	await process_frame
	return true


func _on_test_conflict_submitted(rel_path: String, resolved_content: String, stage_with_git_add: bool) -> void:
	_submitted_path = rel_path
	_submitted_content = resolved_content
	_submitted_stage = stage_with_git_add
	_submitted_count += 1


func _test_pty_drawer_completions_and_macros() -> bool:
	var vp := SubViewport.new()
	vp.size = Vector2i(1100, 260)
	root.add_child(vp)

	var drawer := PtyDrawer.new()
	drawer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vp.add_child(drawer)
	await process_frame

	drawer.append_system_line("Phase 1 PTY test ready")
	drawer.append_command_output({"command": "git status -sb", "exit_code": 0, "screen_text": "## feat/auth"})

	drawer.show_completions([
		{"insert_text": "git rebase origin/main", "label": "origin/main", "detail": "e82f hotfix", "kind": "remote_branch"},
		{"insert_text": "git rebase main", "label": "main", "detail": "7d10 router fix", "kind": "branch"},
	])
	_assert_eq(drawer.is_completions_visible(), true, "PtyDrawer completion popover visible")
	_assert_eq(drawer.get_selected_completion_index(), 0, "default completion index == 0")

	drawer.move_selection(1)
	_assert_eq(drawer.get_selected_completion_index(), 1, "move_selection(1) advances to index 1")

	var accepted: String = drawer.accept_selected()
	_assert_eq(accepted, "git rebase main", "accept_selected returns highlighted completion insert_text")
	_assert_eq(drawer.is_completions_visible(), false, "completion popover hides after accept_selected")

	vp.queue_free()
	await process_frame
	return true


func _test_dag_canvas_phase1_helpers() -> bool:
	var vp := SubViewport.new()
	vp.size = Vector2i(1000, 460)
	root.add_child(vp)

	var canvas := DagCanvas.new()
	canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vp.add_child(canvas)
	await process_frame

	var snap: Dictionary = {
		"repo_id": "yours",
		"head": {"mode": "symbolic", "target": "refs/heads/feat/auth", "commit_oid": "a3f2"},
		"repo_state": "clean",
		"lane_labels": ["origin/main", "main", "feat/auth"],
		"commits": [
			{"oid": "1a0b", "short_oid": "1a0b", "parents": [], "summary": "init", "lane": 1, "column": 0, "x": 168.0, "y": 234.0, "is_dangling": false},
			{"oid": "e82f", "short_oid": "e82f", "parents": ["1a0b"], "summary": "hotfix", "lane": 0, "column": 1, "x": 308.0, "y": 130.0, "is_dangling": false},
			{"oid": "a3f2", "short_oid": "a3f2", "parents": ["1a0b"], "summary": "oauth", "lane": 2, "column": 1, "x": 308.0, "y": 338.0, "is_dangling": false},
		],
		"refs": [
			{"full_name": "refs/remotes/origin/main", "short_name": "origin/main", "kind": "remote_branch", "target_oid": "e82f"},
			{"full_name": "refs/heads/feat/auth", "short_name": "feat/auth", "kind": "local_branch", "target_oid": "a3f2"},
		],
		"files": [],
	}
	canvas.apply_snapshot(snap)
	await process_frame

	var pos_e82f: Vector2 = canvas.get_commit_global_pos("e82f")
	_assert_true(pos_e82f.length() > 1.0, "get_commit_global_pos returns non-zero coordinates")

	var hit: Dictionary = canvas.find_commit_at_global_pos(pos_e82f + Vector2(5.0, -4.0), 44.0)
	_assert_eq(str(hit.get("oid", "")), "e82f", "find_commit_at_global_pos hits e82f")
	_assert_eq(str(hit.get("ref_name", "")), "origin/main", "find_commit_at_global_pos resolves primary remote ref")

	canvas.set_preview_from_dict("e82f", [{"oid": "a3f2", "short_oid": "a3f2", "summary": "oauth"}], FuiThemeBuilder.ACCENT_SYSTEM)
	_assert_eq(canvas.has_active_preview(), true, "set_preview_from_dict activates preview")
	canvas.trigger_conflict_jitter("a3f2")
	await create_timer(0.18).timeout
	canvas.clear_preview()
	_assert_eq(canvas.has_active_preview(), false, "clear_preview deactivates preview")

	vp.queue_free()
	await process_frame
	return true


func _test_battle_scene_layouts_card_and_pty_modes() -> bool:
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var scene: BattleScene = (packed as PackedScene).instantiate() as BattleScene
		vp.add_child(scene)
		await process_frame
		await process_frame
		await process_frame

		# Mode A: Card Hand mode
		scene.set_pty_expanded(false)
		await process_frame
		await process_frame
		var card_overflow: int = _count_viewport_overflow(scene, vp_size)
		_assert_eq(card_overflow, 0, "BattleScene Card mode zero overflow at %s" % str(vp_size))
		_assert_true(vp.gui_get_focus_owner() != null, "BattleScene Card mode non-null focus at %s" % str(vp_size))

		# Mode B: Expanded PTY mode
		scene.set_pty_expanded(true)
		await process_frame
		await process_frame
		var pty_overflow: int = _count_viewport_overflow(scene, vp_size)
		_assert_eq(pty_overflow, 0, "BattleScene PTY mode zero overflow at %s" % str(vp_size))
		_assert_true(vp.gui_get_focus_owner() != null, "BattleScene PTY mode non-null focus at %s" % str(vp_size))

		vp.queue_free()
		await process_frame

	return true


func _count_viewport_overflow(ui: Control, vp_size: Vector2i) -> int:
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


func _test_live_phase1_bridge_encounter_flow() -> bool:
	if not ClassDB.class_exists(&"GitSpireBridge"):
		print("INFO: GitSpireBridge not loaded — skipping live Phase 1 bridge encounter test.")
		return true

	var instance: Variant = ClassDB.instantiate(&"GitSpireBridge")
	_assert_true(instance is Node, "GitSpireBridge instantiates as Node")
	if not (instance is Node):
		return true

	var bridge: Node = instance as Node
	if not bridge.has_method(&"start_encounter"):
		print("INFO: GitSpireBridge lacks Phase 1 start_encounter — skipping live Phase 1 test.")
		bridge.free()
		return true

	root.add_child(bridge)
	_live_snap_count = 0
	_live_state_count = 0
	_live_cmd_count = 0
	_live_last_state = {}
	_live_last_snap = {}
	_live_last_cmd = {}
	_live_error_msg = ""

	bridge.connect("snapshot_ready", _on_live_snap)
	bridge.connect("battle_state_changed", _on_live_state)
	bridge.connect("command_finished", _on_live_cmd)
	bridge.connect("bridge_error", _on_live_err)

	var base_dir: String = OS.get_user_data_dir().path_join("phase1_test_sandboxes")
	var data_dir: String = ProjectSettings.globalize_path("res://data")
	var repo_dir: String = str(bridge.call("start_encounter", base_dir, data_dir, "act2_hotfix_beast", 20261202, false))
	_assert_true(not repo_dir.is_empty(), "start_encounter returned valid repo directory")

	# 1. Wait for initial snapshot_ready + battle_state_changed
	var t0: int = Time.get_ticks_msec()
	while (_live_snap_count < 1 or _live_state_count < 1) and _live_error_msg.is_empty():
		if float(Time.get_ticks_msec() - t0) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame

	_assert_true(_live_error_msg.is_empty(), "no bridge_error on start_encounter: %s" % _live_error_msg)
	_assert_true(_live_snap_count >= 1, "initial snapshot_ready arrived")
	_assert_true(_live_state_count >= 1, "initial battle_state_changed arrived")

	var hand_val: Variant = _live_last_state.get("hand", [])
	var hand_arr: Array = hand_val if hand_val is Array else []
	_assert_true(hand_arr.size() >= 4, "initial encounter deals hand cards (got %d)" % hand_arr.size())

	var assertions_val: Variant = _live_last_state.get("assertions", [])
	var assertions_arr: Array = assertions_val if assertions_val is Array else []
	_assert_eq(assertions_arr.size(), 2, "encounter has 2 win condition assertions")

	# 2. Test 0ms Tab completion (`request_completions`)
	var comp_json: String = str(bridge.call("request_completions", "git re"))
	var comp_parsed: Variant = JSON.parse_string(comp_json)
	_assert_true(comp_parsed is Array and not (comp_parsed as Array).is_empty(), "request_completions returns git re* candidates")

	# 3. Play a non-targeted playable card from hand (`play_card`)
	var playable_id: int = -1
	var initial_ap: int = int(_live_last_state.get("ap", 3))
	for item: Variant in hand_arr:
		if item is Dictionary:
			var c: Dictionary = item
			var t_val: Variant = c.get("target_types", [])
			var is_no_target: bool = (t_val is Array and ((t_val as Array).is_empty() or str((t_val as Array)[0]) == "none"))
			if is_no_target and not bool(c.get("unplayable", false)) and int(c.get("cost", 99)) <= initial_ap:
				playable_id = int(c.get("instance_id", -1))
				break

	_assert_true(playable_id > 0, "found playable non-targeted card in opening hand")
	if playable_id > 0:
		var prev_cmd_count: int = _live_cmd_count
		var prev_state_count: int = _live_state_count
		bridge.call("play_card", playable_id, "")
		var t_play: int = Time.get_ticks_msec()
		while (_live_cmd_count <= prev_cmd_count or _live_state_count <= prev_state_count) and _live_error_msg.is_empty():
			if float(Time.get_ticks_msec() - t_play) / 1000.0 > BRIDGE_TIMEOUT_SEC:
				break
			await process_frame
		_assert_true(_live_error_msg.is_empty(), "no bridge_error on play_card: %s" % _live_error_msg)
		_assert_true(_live_cmd_count > prev_cmd_count, "play_card emitted command_finished")
		_assert_true(_live_state_count > prev_state_count, "play_card emitted updated battle_state_changed")
		_assert_eq(bool(_live_last_state.get("pure_cli_intact", true)), false, "playing a card clears pure_cli_intact")

	# 4. End turn (`end_turn`) and confirm turn advances + AI origin runs.
	# Wait until `turn` actually increments (avoid picking up a trailing 30ms watcher state emission).
	var turn_before: int = int(_live_last_state.get("turn", 1))
	var state_before_end: int = _live_state_count
	bridge.call("end_turn")
	var t_end: int = Time.get_ticks_msec()
	while (int(_live_last_state.get("turn", 0)) < turn_before + 1) and _live_error_msg.is_empty():
		if float(Time.get_ticks_msec() - t_end) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame

	_assert_true(_live_error_msg.is_empty(), "no bridge_error on end_turn: %s" % _live_error_msg)
	_assert_true(_live_state_count > state_before_end, "end_turn emitted battle_state_changed")
	_assert_eq(int(_live_last_state.get("turn", 0)), turn_before + 1, "turn incremented after end_turn")
	bridge.queue_free()
	await process_frame
	return true


func _on_live_snap(snapshot_json: String) -> void:
	var parsed: Variant = JSON.parse_string(snapshot_json)
	if parsed is Dictionary:
		_live_last_snap = parsed as Dictionary
		_live_snap_count += 1


func _on_live_state(state_json: String) -> void:
	var parsed: Variant = JSON.parse_string(state_json)
	if parsed is Dictionary:
		_live_last_state = parsed as Dictionary
		_live_state_count += 1


func _on_live_cmd(output_json: String) -> void:
	var parsed: Variant = JSON.parse_string(output_json)
	if parsed is Dictionary:
		_live_last_cmd = parsed as Dictionary
		_live_cmd_count += 1


func _on_live_err(message: String) -> void:
	_live_error_msg = message
