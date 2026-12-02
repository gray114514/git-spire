# res://tests/test_phase0_ui.gd
# Run headless: godot --headless --path godot-app --script res://tests/test_phase0_ui.gd
extends SceneTree

const TEST_SIZES: Array[Vector2i] = [
	Vector2i(1600, 900),
	Vector2i(1280, 720),
	Vector2i(2560, 1080),
]

const BRIDGE_TIMEOUT_SEC: float = 10.0

var _passed: int = 0
var _failed: int = 0

var _bridge_snapshot_received: bool = false
var _bridge_snapshot_us: int = -1
var _bridge_cmd_received: bool = false
var _bridge_cmd_exit_code: int = -1
var _bridge_error_msg: String = ""


func _initialize() -> void:
	await _run_all()
	print("Phase 0 UI Tests: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _run_all() -> void:
	await process_frame
	for test_name: String in [
		"_test_frame_rate_guard",
		"_test_battle_scene_layouts",
		"_test_dag_canvas_snapshot_and_preview",
		"_test_bridge_async_if_present",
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


func _test_frame_rate_guard() -> bool:
	var guard: Node = root.get_node_or_null("FrameRateGuard")
	_assert_true(guard != null, "FrameRateGuard autoload registered")
	if guard == null:
		return true

	_assert_eq(guard.call("is_idle"), true, "FrameRateGuard starts idle")
	_assert_eq(OS.low_processor_usage_mode, true, "low_processor_usage_mode enabled while idle")

	guard.call("begin_activity", &"test_burst")
	_assert_eq(guard.call("is_idle"), false, "FrameRateGuard active after begin_activity")
	_assert_eq(guard.call("get_active_count"), 1, "active_count == 1")
	_assert_eq(OS.low_processor_usage_mode, false, "low_processor_usage_mode disabled during activity")

	guard.call("begin_activity", &"test_burst")
	_assert_eq(guard.call("get_active_count"), 2, "active_count == 2 for nested tag")

	guard.call("end_activity", &"test_burst")
	_assert_eq(guard.call("get_active_count"), 1, "active_count == 1 after first end_activity")
	_assert_eq(OS.low_processor_usage_mode, false, "still active with count 1")

	guard.call("end_activity", &"test_burst")
	_assert_eq(guard.call("is_idle"), true, "FrameRateGuard idle after matching end_activity")
	_assert_eq(OS.low_processor_usage_mode, true, "low_processor_usage_mode restored when idle")
	return true


func _test_battle_scene_layouts() -> bool:
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true
	var scene_res: PackedScene = packed as PackedScene

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var ui: Control = scene_res.instantiate() as Control
		vp.add_child(ui)
		await process_frame
		await process_frame
		await process_frame

		var screen := Rect2(Vector2.ZERO, Vector2(vp_size)).grow(1.0)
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

		_assert_eq(overflow_count, 0, "zero visible Control overflow at %s" % str(vp_size))
		_assert_true(
			vp.gui_get_focus_owner() != null,
			"focus owner non-null at %s" % str(vp_size)
		)

		vp.queue_free()
		await process_frame

	return true


func _is_inside_scroll_container(node: Node, stop_at: Node) -> bool:
	var p: Node = node.get_parent()
	while p != null and p != stop_at:
		if p is ScrollContainer:
			return true
		p = p.get_parent()
	return false


func _test_dag_canvas_snapshot_and_preview() -> bool:
	var vp := SubViewport.new()
	vp.size = Vector2i(1000, 500)
	root.add_child(vp)

	var canvas := DagCanvas.new()
	canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vp.add_child(canvas)
	await process_frame

	var sample_snapshot: Dictionary = {
		"repo_id": "test_repo",
		"head": {
			"mode": "symbolic",
			"target": "refs/heads/feat/auth",
			"commit_oid": "a3f2",
		},
		"repo_state": "clean",
		"lane_labels": ["origin/main", "main", "feat/auth", "reflog"],
		"parse_and_layout_us": 310,
		"commits": [
			{
				"oid": "1a0b",
				"short_oid": "1a0b",
				"parents": [],
				"summary": "init",
				"author": "Test",
				"timestamp": 100,
				"is_dangling": false,
				"lane": 1,
				"column": 0,
				"x": 168.0,
				"y": 234.0,
			},
			{
				"oid": "e82f",
				"short_oid": "e82f",
				"parents": ["1a0b"],
				"summary": "hotfix",
				"author": "Origin",
				"timestamp": 200,
				"is_dangling": false,
				"lane": 0,
				"column": 1,
				"x": 308.0,
				"y": 130.0,
			},
			{
				"oid": "a3f2",
				"short_oid": "a3f2",
				"parents": ["1a0b"],
				"summary": "token guard",
				"author": "Player",
				"timestamp": 210,
				"is_dangling": false,
				"lane": 2,
				"column": 1,
				"x": 308.0,
				"y": 338.0,
			},
		],
		"refs": [
			{
				"full_name": "refs/remotes/origin/main",
				"short_name": "origin/main",
				"kind": "remote_branch",
				"target_oid": "e82f",
			},
			{
				"full_name": "refs/heads/feat/auth",
				"short_name": "feat/auth",
				"kind": "local_branch",
				"target_oid": "a3f2",
			},
		],
		"files": [],
	}

	canvas.apply_snapshot(sample_snapshot)
	_assert_eq(canvas.get_commit_count(), 3, "DagCanvas applies 3 commits")

	var preview_oids: Array[String] = ["a3f2"]
	canvas.set_rebase_preview("e82f", preview_oids)
	_assert_eq(canvas.has_active_preview(), true, "DagCanvas preview active after set_rebase_preview")
	await process_frame

	canvas.clear_preview()
	_assert_eq(canvas.has_active_preview(), false, "DagCanvas preview cleared after clear_preview")

	vp.queue_free()
	await process_frame
	return true


func _test_bridge_async_if_present() -> bool:
	if not ClassDB.class_exists(&"GitSpireBridge"):
		print("INFO: GitSpireBridge not loaded in this run — skipping live Rust GDExtension check.")
		return true

	var instance: Variant = ClassDB.instantiate(&"GitSpireBridge")
	_assert_true(instance is Node, "GitSpireBridge instantiates as Node")
	if not (instance is Node):
		return true

	var bridge: Node = instance as Node
	root.add_child(bridge)
	_bridge_snapshot_received = false
	_bridge_snapshot_us = -1
	_bridge_cmd_received = false
	_bridge_cmd_exit_code = -1
	_bridge_error_msg = ""

	bridge.connect("snapshot_ready", _on_test_snapshot_ready)
	bridge.connect("command_finished", _on_test_command_finished)
	bridge.connect("bridge_error", _on_test_bridge_error)

	var sandbox_base: String = OS.get_user_data_dir().path_join("phase0_test_sandboxes")
	var repo_dir: String = str(bridge.call("init_demo_sandbox", sandbox_base))
	_assert_true(not repo_dir.is_empty(), "init_demo_sandbox returned repo directory")

	# Wait for initial snapshot_ready with timeout guard.
	var start_ms: int = Time.get_ticks_msec()
	while not _bridge_snapshot_received and _bridge_error_msg.is_empty():
		if float(Time.get_ticks_msec() - start_ms) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame

	_assert_true(_bridge_error_msg.is_empty(), "no bridge_error during init_demo_sandbox: %s" % _bridge_error_msg)
	_assert_true(_bridge_snapshot_received, "initial snapshot_ready received")
	_assert_true(
		_bridge_snapshot_us >= 0 and _bridge_snapshot_us < 5000,
		"initial parse_and_layout_us (%d) < 5000" % _bridge_snapshot_us
	)

	# Run `git status -sb` asynchronously and wait for command_finished + fresh snapshot_ready.
	_bridge_snapshot_received = false
	_bridge_snapshot_us = -1
	bridge.call("run_command_async", "git status -sb")

	var cmd_start_ms: int = Time.get_ticks_msec()
	while not _bridge_cmd_received and _bridge_error_msg.is_empty():
		if float(Time.get_ticks_msec() - cmd_start_ms) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame

	_assert_true(_bridge_cmd_received, "command_finished received for git status -sb")
	_assert_eq(_bridge_cmd_exit_code, 0, "git status -sb exit_code == 0")

	# Trigger post-command snapshot and verify latency budget.
	bridge.call("request_snapshot")
	var snap_start_ms: int = Time.get_ticks_msec()
	while not _bridge_snapshot_received and _bridge_error_msg.is_empty():
		if float(Time.get_ticks_msec() - snap_start_ms) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame

	_assert_true(_bridge_snapshot_received, "post-command snapshot_ready received")
	_assert_true(
		_bridge_snapshot_us >= 0 and _bridge_snapshot_us < 5000,
		"post-command parse_and_layout_us (%d) < 5000" % _bridge_snapshot_us
	)

	bridge.queue_free()
	await process_frame
	return true


func _on_test_snapshot_ready(snapshot_json: String) -> void:
	var parsed: Variant = JSON.parse_string(snapshot_json)
	if parsed is Dictionary:
		var d: Dictionary = parsed
		_bridge_snapshot_us = int(d.get("parse_and_layout_us", -1))
		_bridge_snapshot_received = true


func _on_test_command_finished(output_json: String) -> void:
	var parsed: Variant = JSON.parse_string(output_json)
	if parsed is Dictionary:
		var d: Dictionary = parsed
		_bridge_cmd_exit_code = int(d.get("exit_code", -1))
		_bridge_cmd_received = true


func _on_test_bridge_error(message: String) -> void:
	_bridge_error_msg = message
