# res://tests/test_puzzle_workbench.gd
# Run headless: /opt/homebrew/bin/godot --headless --path godot-app --script res://tests/test_puzzle_workbench.gd
extends SceneTree

const TEST_SIZES: Array[Vector2i] = [
	Vector2i(1600, 900),
	Vector2i(1280, 720),
]

const BRIDGE_TIMEOUT_SEC: float = 12.0

var _passed: int = 0
var _failed: int = 0

var _submitted_gitignore_pattern: String = ""
var _archive_launch_id: String = ""
var _archive_launch_cli: bool = false
var _title_archive_fired: bool = false

var _live_snap: Dictionary = {}
var _live_state: Dictionary = {}
var _live_snap_count: int = 0
var _live_state_count: int = 0
var _live_progress_count: int = 0
var _live_progress: Dictionary = {}
var _live_error: String = ""


func _initialize() -> void:
	await _run_all()
	print("Puzzle Workbench & 5-Zone Tests: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _run_all() -> void:
	await process_frame
	for test_name: String in [
		"_test_five_zone_file_buckets_and_partial_staging",
		"_test_gitignore_modal_preview_warning_and_layouts",
		"_test_battle_scene_puzzle_tool_dock_trap_and_victory",
		"_test_dag_canvas_upstream_cyan_and_octopus_merge",
		"_test_puzzle_archive_scene_4_chapters_25_cases",
		"_test_title_scene_puzzle_primary_cta",
		"_test_live_phase4_bridge_if_present",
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


func _test_five_zone_file_buckets_and_partial_staging() -> bool:
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads for 5-zone file test")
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
	_detach_live_bridge_for_synthetic_test(battle)
	await process_frame

	battle.call("_apply_snapshot_dict", {
		"repo_id": "yours",
		"head": {"mode": "symbolic", "target": "refs/heads/main", "commit_oid": "1111aaaa"},
		"repo_state": "merging",
		"lane_labels": ["main"],
		"parse_and_layout_us": 120,
		"commits": [
			{"oid": "1111aaaa", "short_oid": "1111", "parents": [], "summary": "init", "author": "Dev", "timestamp": 100, "is_dangling": false, "lane": 0, "column": 0, "x": 168.0, "y": 130.0},
		],
		"refs": [
			{"full_name": "refs/heads/main", "short_name": "main", "kind": "local_branch", "target_oid": "1111aaaa"},
		],
		"files": [
			{"path": "conflict.ts", "in_head": true, "in_index": true, "in_workdir": true, "status": "conflicted", "ignored_rule": "", "added": 2, "removed": 2},
			{"path": "new.ts", "in_head": false, "in_index": false, "in_workdir": true, "status": "untracked", "ignored_rule": "", "added": 3, "removed": 0},
			{"path": "partial.ts", "in_head": true, "in_index": true, "in_workdir": true, "status": "staged_and_modified", "ignored_rule": "", "added": 4, "removed": 1},
			{"path": "ready.ts", "in_head": true, "in_index": true, "in_workdir": true, "status": "staged", "ignored_rule": "", "added": 1, "removed": 0},
			{"path": "clean.ts", "in_head": true, "in_index": false, "in_workdir": true, "status": "clean", "ignored_rule": "", "added": 0, "removed": 0},
			{"path": "debug.log", "in_head": false, "in_index": false, "in_workdir": true, "status": "ignored", "ignored_rule": "*.log", "added": 0, "removed": 0},
		],
	})
	await process_frame
	await process_frame

	var counts: Dictionary = battle.get_file_bucket_counts()
	_assert_eq(int(counts.get("conflict", -1)), 1, "Conflict bucket has 1 conflicted file")
	_assert_eq(int(counts.get("wd", -1)), 2, "Working Tree (WD) bucket has untracked + staged_and_modified (2)")
	_assert_eq(int(counts.get("idx", -1)), 2, "Staging Index (IDX) bucket has staged + staged_and_modified (2)")
	_assert_eq(int(counts.get("head", -1)), 1, "HEAD bucket has 1 clean committed file")
	_assert_eq(int(counts.get("ignored", -1)), 1, "Ignored bucket has 1 ignored file")

	# Verify partial.ts appears physically in BOTH WD and IDX buckets
	var partial_in_wd: bool = false
	var partial_in_idx: bool = false
	var ignored_rule_rendered: bool = false
	for entry: Dictionary in battle.get_file_bucket_rows():
		var p: String = str(entry.get("path", ""))
		var b: String = str(entry.get("bucket", ""))
		if p == "partial.ts" and b == "wd":
			partial_in_wd = true
		if p == "partial.ts" and b == "idx":
			partial_in_idx = true
	for lbl_node: Node in battle.file_matrix_rows.find_children("*", "Label", true, false):
		var lbl: Label = lbl_node as Label
		if lbl != null and lbl.text.contains("*.log"):
			ignored_rule_rendered = true
			break
	_assert_true(partial_in_wd, "staged_and_modified file rendered inside Orange WD bucket")
	_assert_true(partial_in_idx, "staged_and_modified file ALSO rendered inside Cyan IDX bucket")
	_assert_true(ignored_rule_rendered, "Ignored bucket row renders matched ignored_rule '*.log'")

	# Verify header split counter pills render 冲突 / 未add / 已暂存
	var counter_texts: Array[String] = []
	for lbl_node: Node in battle.file_counter_strip.find_children("*", "Label", true, false):
		counter_texts.append((lbl_node as Label).text)
	var joined_counters: String = " | ".join(counter_texts)
	_assert_true(joined_counters.contains("冲突 1"), "Counter strip shows '冲突 1' (got: %s)" % joined_counters)
	_assert_true(joined_counters.contains("未add 2"), "Counter strip shows '未add 2' (got: %s)" % joined_counters)
	_assert_true(joined_counters.contains("已暂存 2"), "Counter strip shows '已暂存 2' (got: %s)" % joined_counters)

	# Verify clean state shows '全部已提交 ✓' and hides Conflict bucket
	battle.call("_apply_snapshot_dict", {
		"repo_id": "yours",
		"head": {"mode": "symbolic", "target": "refs/heads/main", "commit_oid": "1111aaaa"},
		"repo_state": "clean",
		"lane_labels": ["main"],
		"parse_and_layout_us": 90,
		"commits": [
			{"oid": "1111aaaa", "short_oid": "1111", "parents": [], "summary": "init", "author": "Dev", "timestamp": 100, "is_dangling": false, "lane": 0, "column": 0, "x": 168.0, "y": 130.0},
		],
		"refs": [{"full_name": "refs/heads/main", "short_name": "main", "kind": "local_branch", "target_oid": "1111aaaa"}],
		"files": [
			{"path": "clean.ts", "in_head": true, "in_index": false, "in_workdir": true, "status": "clean", "ignored_rule": ""},
		],
	})
	await process_frame
	_assert_eq(int(battle.get_file_bucket_counts().get("conflict", -1)), 0, "Conflict bucket count == 0 when clean")
	_assert_true(battle.file_matrix_rows.get_node_or_null("Bucket_conflict") == null, "Conflict bucket hidden when 0 conflicts")
	var clean_counters: Array[String] = []
	for lbl_node: Node in battle.file_counter_strip.find_children("*", "Label", true, false):
		clean_counters.append((lbl_node as Label).text)
	_assert_true(" ".join(clean_counters).contains("全部已提交"), "Clean counter strip shows '全部已提交 ✓'")

	vp.queue_free()
	await process_frame
	return true


func _test_gitignore_modal_preview_warning_and_layouts() -> bool:
	var packed: Resource = load("res://scenes/workbench/gitignore_modal.tscn")
	_assert_true(packed is PackedScene, "gitignore_modal.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	var sample_files: Array = [
		{"path": "debug.log", "in_head": false, "in_index": false, "in_workdir": true, "status": "untracked"},
		{"path": ".env", "in_head": true, "in_index": true, "in_workdir": true, "status": "clean"},
		{"path": "dist/bundle.js", "in_head": false, "in_index": false, "in_workdir": true, "status": "untracked"},
	]

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var modal: GitignoreModal = (packed as PackedScene).instantiate() as GitignoreModal
		modal.load_context(["node_modules/"], sample_files)
		vp.add_child(modal)
		await process_frame
		await process_frame

		_assert_true(vp.gui_get_focus_owner() != null, "GitignoreModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(modal, vp_size), 0, "GitignoreModal zero overflow at %s" % str(vp_size))

		# Pattern matching untracked debug.log -> live preview matches untracked, no tracked warning
		modal.set_pattern("*.log")
		await process_frame
		_assert_eq(modal.get_matched_untracked_files().size(), 1, "GitignoreModal matches untracked debug.log for *.log")
		_assert_eq(modal.is_tracked_warning_visible(), false, "No tracked warning for untracked *.log")

		# Pattern matching ALREADY tracked .env -> flashes tracked warning banner!
		modal.set_pattern(".env")
		await process_frame
		_assert_eq(modal.is_tracked_warning_visible(), true, "Tracked warning flashes when pattern matches tracked .env")
		_assert_true(modal.tracked_warning_label.text.contains("git rm --cached"), "Tracked warning explains git rm --cached")
		_assert_eq(_count_overflow(modal, vp_size), 0, "GitignoreModal with warning banner zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			_submitted_gitignore_pattern = ""
			modal.rule_submitted.connect(func(p: String) -> void: _submitted_gitignore_pattern = p)
			modal.set_pattern("*.log")
			modal.submit_current_pattern()
			await process_frame
			_assert_eq(_submitted_gitignore_pattern, "*.log", "GitignoreModal emits rule_submitted('*.log')")

		vp.queue_free()
		await process_frame
	return true


func _test_battle_scene_puzzle_tool_dock_trap_and_victory() -> bool:
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads for puzzle tool dock test")
	if not (packed is PackedScene):
		return true

	var director: Node = root.get_node_or_null("GameDirector")
	if director != null:
		director.set("_managed_mode", "none")

	var ten_tools: Array = []
	for i: int in range(10):
		ten_tools.append({
			"instance_id": 900 + i,
			"card_id": "gitignore_add" if i == 0 else ("merge_octopus" if i == 1 else "add_all"),
			"name": "工具 %d" % (i + 1),
			"kind": "skill" if i % 2 == 0 else "attack",
			"cost": 1,
			"command_template": "git status" if i >= 2 else ("git check-ignore" if i == 0 else "git merge --no-edit b1 b2 b3"),
			"target_types": ["none"],
			"ui_interceptor": "gitignore_modal" if i == 0 else "",
			"description": "工具箱常驻工具",
			"unplayable": false,
		})

	var puzzle_state: Dictionary = {
		"encounter_id": "ch1_04_gitignore_trap",
		"title": "1-4 · .gitignore 陷阱与 git rm --cached",
		"act": 1,
		"floor": 4,
		"turn": 1,
		"par_turns": 5,
		"hp": 80,
		"max_hp": 80,
		"ap": 3,
		"max_ap": 3,
		"pure_cli_mode": false,
		"pure_cli_intact": true,
		"can_undo": true,
		"outcome": "ongoing",
		"enemy_name": "经典陷阱 · 已追踪密钥",
		"enemy_dialogue": "试试将已追踪的 .env 写入 .gitignore。",
		"is_tool_dock_mode": true,
		"steps_taken": 2,
		"par_steps": 5,
		"star_rating": 3,
		"gitignore_rules": ["*.log"],
		"puzzle": {
			"chapter": 1,
			"order_in_chapter": 4,
			"next_case_id": "ch1_05_branch_parallel",
			"par_steps": 5,
			"tool_mode": true,
			"open_source_origin": "StackOverflow 最高赞 Git 问答 Top 5",
			"real_world_story": ".gitignore 仅拦截未追踪文件，已追踪文件需先 git rm --cached。",
			"source_url": "https://git-scm.com/docs/gitignore",
			"branch_protections": [
				"debug.log 必须进入灰色忽略区",
				".env 必须从追踪索引剥离",
			],
			"trap_rules": ["gitignore_tracked_trap"],
		},
		"active_trap_alert": {
			"id": "gitignore_tracked_trap",
			"title": ".gitignore 对已追踪文件无效！",
			"explanation": ".env 早已被提交至 HEAD 索引，只写 .gitignore 无法停止追踪。",
			"suggested_fix": "执行 git rm --cached .env 仅从索引剥离，保留本地磁盘文件。",
		},
		"hand": ten_tools,
		"assertions": [
			{"label": "debug.log 已忽略", "passed": true},
			{"label": ".env 已剥离追踪", "passed": false},
		],
	}

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var battle: BattleScene = (packed as PackedScene).instantiate() as BattleScene
		vp.add_child(battle)
		await process_frame
		_detach_live_bridge_for_synthetic_test(battle)
		battle.call("_apply_battle_state_dict", puzzle_state)
		await process_frame
		await process_frame

		_assert_eq(battle.is_tool_dock_mode(), true, "BattleScene enters tool_dock_mode at %s" % str(vp_size))
		_assert_eq(battle.puzzle_telemetry_vbox.visible, true, "PuzzleTelemetryVBox visible in tool_dock_mode at %s" % str(vp_size))
		_assert_eq(battle.ap_vbox.visible, false, "ApVBox hidden in tool_dock_mode at %s" % str(vp_size))
		_assert_eq(battle.end_turn_button.visible, false, "EndTurnButton hidden in tool_dock_mode at %s" % str(vp_size))
		_assert_eq(battle.puzzle_actions_vbox.visible, true, "PuzzleActionsVBox visible in tool_dock_mode at %s" % str(vp_size))
		_assert_eq(battle.puzzle_origin_panel.visible, true, "Open-source origin badge shown at %s" % str(vp_size))
		_assert_eq(battle.branch_protection_panel.visible, true, "BranchProtectionPanel shown at %s" % str(vp_size))
		_assert_eq(battle.trap_alert_panel.visible, true, "TrapAlertPanel visible when active_trap_alert present at %s" % str(vp_size))
		_assert_eq(battle.get_card_hand().get_card_count(), 10, "Persistent tool dock renders all 10 tools at %s" % str(vp_size))
		_assert_true(vp.gui_get_focus_owner() != null, "Puzzle BattleScene focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(battle, vp_size), 0, "Puzzle BattleScene (10 tools + trap alert) zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			# Clicking gitignore_add card opens GitignoreModal via ScreenStack
			var gi_card: CardView = battle.get_card_hand().get_card_at_index(0)
			_assert_true(gi_card != null and gi_card.card_id == "gitignore_add", "First tool card is gitignore_add")
			battle.trigger_card_click(gi_card)
			await process_frame
			var opened_gi: GitignoreModal = battle.get_active_gitignore_modal()
			_assert_true(opened_gi != null, "Clicking gitignore_add card opens GitignoreModal")
			var stack: Node = root.get_node_or_null("ScreenStack")
			if stack != null and stack.has_method(&"clear_all"):
				stack.call("clear_all")
			await process_frame

			# Victory overlay displays stars + open-source dossier + 进入下一关 + 返回章节目录
			var win_state: Dictionary = puzzle_state.duplicate(true)
			win_state["outcome"] = "victory"
			battle.call("_apply_battle_state_dict", win_state)
			await process_frame
			_assert_eq(battle.outcome_overlay.visible, true, "Puzzle Victory overlay visible")
			_assert_eq(battle.outcome_stars_label.visible, true, "Puzzle Victory displays star rating")
			_assert_eq(battle.outcome_stars_label.text, "★★★", "Par steps earns ★★★ rating")
			_assert_eq(battle.outcome_case_story_panel.visible, true, "Puzzle Victory shows real-world open-source story box")
			_assert_eq(battle.outcome_archive_button.visible, true, "Puzzle Victory shows 返回章节目录 button")
			_assert_true(battle.restart_encounter_button.text.contains("进入下一关"), "Puzzle Victory primary CTA says 进入下一关")
			_assert_eq(_count_overflow(battle, vp_size), 0, "Puzzle Victory overlay zero overflow")

		vp.queue_free()
		await process_frame
	return true


func _test_dag_canvas_upstream_cyan_and_octopus_merge() -> bool:
	var vp := SubViewport.new()
	vp.size = Vector2i(1000, 500)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	var canvas := DagCanvas.new()
	canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vp.add_child(canvas)
	await process_frame

	canvas.apply_snapshot({
		"repo_id": "yours",
		"head": {"mode": "symbolic", "target": "refs/heads/main", "commit_oid": "octo0000"},
		"repo_state": "clean",
		"lane_labels": ["upstream/main", "origin/main", "main", "topic-audio", "topic-net", "topic-fs"],
		"parse_and_layout_us": 220,
		"commits": [
			{"oid": "base0000", "short_oid": "base", "parents": [], "summary": "base", "lane": 2, "column": 0, "x": 168.0, "y": 338.0, "is_dangling": false},
			{"oid": "up000000", "short_oid": "up01", "parents": ["base0000"], "summary": "upstream", "lane": 0, "column": 1, "x": 308.0, "y": 130.0, "is_dangling": false},
			{"oid": "or000000", "short_oid": "or01", "parents": ["base0000"], "summary": "origin", "lane": 1, "column": 1, "x": 308.0, "y": 234.0, "is_dangling": false},
			{"oid": "t1000000", "short_oid": "t100", "parents": ["base0000"], "summary": "audio", "lane": 3, "column": 1, "x": 308.0, "y": 442.0, "is_dangling": false},
			{"oid": "t2000000", "short_oid": "t200", "parents": ["base0000"], "summary": "net", "lane": 4, "column": 1, "x": 308.0, "y": 546.0, "is_dangling": false},
			{"oid": "t3000000", "short_oid": "t300", "parents": ["base0000"], "summary": "fs", "lane": 5, "column": 1, "x": 308.0, "y": 650.0, "is_dangling": false},
			{"oid": "octo0000", "short_oid": "octo", "parents": ["base0000", "t1000000", "t2000000", "t3000000"], "summary": "Octopus merge", "lane": 2, "column": 2, "x": 448.0, "y": 338.0, "is_dangling": false},
		],
		"refs": [
			{"full_name": "refs/remotes/upstream/main", "short_name": "upstream/main", "kind": "remote_branch", "target_oid": "up000000"},
			{"full_name": "refs/remotes/origin/main", "short_name": "origin/main", "kind": "remote_branch", "target_oid": "or000000"},
			{"full_name": "refs/heads/main", "short_name": "main", "kind": "local_branch", "target_oid": "octo0000"},
		],
		"files": [],
	})
	await process_frame
	_assert_eq(canvas.get_commit_count(), 7, "DagCanvas renders upstream/origin + 4-parent Octopus commit cleanly")

	vp.queue_free()
	await process_frame
	return true


func _test_puzzle_archive_scene_4_chapters_25_cases() -> bool:
	var packed: Resource = load("res://scenes/puzzles/puzzle_archive_scene.tscn")
	_assert_true(packed is PackedScene, "puzzle_archive_scene.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var archive: PuzzleArchiveScene = (packed as PackedScene).instantiate() as PuzzleArchiveScene
		vp.add_child(archive)
		await process_frame
		await process_frame

		_assert_eq(archive.get_chapter_count(), 4, "PuzzleArchiveScene shows all 4 chapters at %s" % str(vp_size))
		_assert_eq(archive.get_total_case_count(), 25, "PuzzleArchiveScene loads all 25 puzzle cases at %s" % str(vp_size))
		_assert_eq(archive.get_visible_case_count(), 5, "Chapter 1 shows 5 cases at %s" % str(vp_size))
		_assert_true(vp.gui_get_focus_owner() != null, "PuzzleArchiveScene focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(archive, vp_size), 0, "PuzzleArchiveScene zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			archive.select_chapter(2)
			await process_frame
			_assert_eq(archive.get_visible_case_count(), 6, "Chapter 2 shows 6 cases")
			archive.select_chapter(3)
			await process_frame
			_assert_eq(archive.get_visible_case_count(), 7, "Chapter 3 shows 7 cases")
			archive.select_chapter(4)
			await process_frame
			_assert_eq(archive.get_visible_case_count(), 7, "Chapter 4 shows 7 cases")

			_archive_launch_id = ""
			_archive_launch_cli = false
			archive.case_launch_requested.connect(func(cid: String, cli: bool) -> void:
				_archive_launch_id = cid
				_archive_launch_cli = cli
			)
			archive.select_chapter(1)
			archive.select_case("ch1_04_gitignore_trap")
			archive.pure_cli_checkbox.button_pressed = true
			archive.launch_selected_case()
			await process_frame
			_assert_eq(_archive_launch_id, "ch1_04_gitignore_trap", "PuzzleArchiveScene emits selected case_id on launch")
			_assert_eq(_archive_launch_cli, true, "PuzzleArchiveScene propagates pure_cli_mode on launch")

		vp.queue_free()
		await process_frame
	return true


func _test_title_scene_puzzle_primary_cta() -> bool:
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

		_assert_eq(vp.gui_get_focus_owner(), title_ui.puzzle_archive_button, "TitleScene focuses PuzzleArchiveButton at %s" % str(vp_size))
		_assert_true(title_ui.puzzle_archive_button.text.contains("拓扑解谜档案"), "TitleScene #1 CTA displays 拓扑解谜档案")
		_assert_eq(_count_overflow(title_ui, vp_size), 0, "Updated TitleScene zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			_title_archive_fired = false
			title_ui.puzzle_archive_requested.connect(func() -> void: _title_archive_fired = true)
			title_ui.puzzle_archive_requested.emit()
			_assert_eq(_title_archive_fired, true, "TitleScene puzzle_archive_requested signal works")

		vp.queue_free()
		await process_frame
	return true


func _test_live_phase4_bridge_if_present() -> bool:
	if not ClassDB.class_exists(&"GitSpireBridge"):
		print("INFO: GitSpireBridge not loaded — skipping live Phase 4 bridge checks.")
		return true

	var inst: Variant = ClassDB.instantiate(&"GitSpireBridge")
	if not (inst is Node):
		return true
	var bridge: Node = inst as Node
	if not bridge.has_method(&"list_puzzle_chapters_json") or not bridge.has_method(&"start_puzzle_case") or not bridge.has_method(&"append_gitignore_rule"):
		print("INFO: GitSpireBridge dylib does not expose Phase 4 puzzle methods yet — skipping live Phase 4 bridge checks.")
		bridge.free()
		return true

	root.add_child(bridge)
	_live_snap = {}
	_live_state = {}
	_live_snap_count = 0
	_live_state_count = 0
	_live_progress_count = 0
	_live_progress = {}
	_live_error = ""

	if bridge.has_signal(&"snapshot_ready"):
		bridge.connect(&"snapshot_ready", _on_live_snap)
	if bridge.has_signal(&"battle_state_changed"):
		bridge.connect(&"battle_state_changed", _on_live_state)
	if bridge.has_signal(&"puzzle_progress_changed"):
		bridge.connect(&"puzzle_progress_changed", _on_live_progress)
	if bridge.has_signal(&"bridge_error"):
		bridge.connect(&"bridge_error", func(msg: String) -> void: _live_error = msg)

	var base_dir: String = OS.get_user_data_dir().path_join("phase4_test_sandboxes")
	var data_dir: String = ProjectSettings.globalize_path("res://data")
	var save_dir: String = OS.get_user_data_dir().path_join("phase4_test_saves")

	# 1. list_puzzle_chapters_json -> 4 chapters / 25 cases
	var raw_chapters: String = str(bridge.call("list_puzzle_chapters_json", data_dir, save_dir))
	var parsed_ch: Variant = JSON.parse_string(raw_chapters)
	_assert_true(parsed_ch is Dictionary, "list_puzzle_chapters_json returns valid Dictionary")
	if parsed_ch is Dictionary:
		var ch_dict: Dictionary = parsed_ch as Dictionary
		_assert_eq(int(ch_dict.get("total_cases", 0)), 25, "Live list_puzzle_chapters_json reports 25 total_cases")
		var ch_arr: Variant = ch_dict.get("chapters", [])
		_assert_true(ch_arr is Array and (ch_arr as Array).size() == 4, "Live list_puzzle_chapters_json returns 4 chapters")

	# 2. start_puzzle_case("ch1_04_gitignore_trap") + append_gitignore_rule("*.log") + tracked .env trap alert + reset
	_live_snap_count = 0
	_live_state_count = 0
	var repo_p1: String = str(bridge.call("start_puzzle_case", base_dir, data_dir, "ch1_04_gitignore_trap", false))
	_assert_true(not repo_p1.is_empty(), "start_puzzle_case(ch1_04_gitignore_trap) returned sandbox path")
	await _wait_until(func() -> bool: return _live_snap_count >= 1 and _live_state_count >= 1)
	_assert_true(_live_error.is_empty(), "No bridge_error on start_puzzle_case(ch1_04_gitignore_trap): %s" % _live_error)
	_assert_eq(bool(_live_state.get("is_tool_dock_mode", false)), true, "ch1_04_gitignore_trap activates is_tool_dock_mode")

	var prev_snap_c: int = _live_snap_count
	bridge.call("append_gitignore_rule", "*.log")
	await _wait_until(func() -> bool: return _live_snap_count > prev_snap_c)
	var debug_log_ignored: bool = false
	var debug_log_rule: String = ""
	var files_val: Variant = _live_snap.get("files", [])
	if files_val is Array:
		for f_item: Variant in files_val:
			if f_item is Dictionary and str((f_item as Dictionary).get("path", "")) == "debug.log":
				debug_log_ignored = (str((f_item as Dictionary).get("status", "")) == "ignored")
				debug_log_rule = str((f_item as Dictionary).get("ignored_rule", ""))
	_assert_eq(debug_log_ignored, true, "append_gitignore_rule('*.log') moves debug.log to ignored status")
	_assert_eq(debug_log_rule, "*.log", "debug.log reports ignored_rule == '*.log'")

	# Adding .env when already tracked triggers live gitignore_tracked_trap diagnostic!
	var prev_state_c: int = _live_state_count
	bridge.call("append_gitignore_rule", ".env")
	await _wait_until(func() -> bool:
		var tv: Variant = _live_state.get("active_trap_alert", null)
		return _live_state_count > prev_state_c and tv is Dictionary and str((tv as Dictionary).get("id", "")) == "gitignore_tracked_trap"
	)
	var trap_val: Variant = _live_state.get("active_trap_alert", null)
	_assert_true(trap_val is Dictionary and str((trap_val as Dictionary).get("id", "")) == "gitignore_tracked_trap", "append_gitignore_rule('.env') triggers live gitignore_tracked_trap alert")
	# reset_current_encounter resets steps_taken back to 0 cleanly
	if bridge.has_method(&"reset_current_encounter"):
		var prev_reset_c: int = _live_state_count
		bridge.call("reset_current_encounter")
		await _wait_until(func() -> bool: return _live_state_count > prev_reset_c and int(_live_state.get("steps_taken", -1)) == 0)
		_assert_eq(int(_live_state.get("steps_taken", -1)), 0, "reset_current_encounter resets steps_taken to 0")

	# 3. start_puzzle_case("ch2_06_linux_octopus_merge") loads cleanly
	_live_snap_count = 0
	_live_state_count = 0
	var repo_p2: String = str(bridge.call("start_puzzle_case", base_dir, data_dir, "ch2_06_linux_octopus_merge", false))
	_assert_true(not repo_p2.is_empty(), "start_puzzle_case(ch2_06_linux_octopus_merge) returned sandbox path")
	await _wait_until(func() -> bool: return _live_snap_count >= 1 and _live_state_count >= 1)
	_assert_true(_live_error.is_empty(), "No bridge_error on ch2_06_linux_octopus_merge: %s" % _live_error)
	_assert_eq(str(_live_state.get("encounter_id", "")), "ch2_06_linux_octopus_merge", "ch2_06_linux_octopus_merge loaded cleanly")

	# 4. record_puzzle_clear persists stars & pure_cli flag atomically and emits puzzle_progress_changed
	if bridge.has_method(&"record_puzzle_clear"):
		bridge.call("record_puzzle_clear", save_dir, "ch1_04_gitignore_trap", 4, 3, true)
		await process_frame
		_assert_true(_live_progress_count >= 1, "record_puzzle_clear emitted puzzle_progress_changed")
		var after_raw: String = str(bridge.call("list_puzzle_chapters_json", data_dir, save_dir))
		var after_parsed: Variant = JSON.parse_string(after_raw)
		_assert_true(after_parsed is Dictionary, "list_puzzle_chapters_json after record_puzzle_clear parses cleanly")
		if after_parsed is Dictionary:
			var ad: Dictionary = after_parsed as Dictionary
			_assert_true(int(ad.get("completed_cases", 0)) >= 1, "completed_cases >= 1 after record_puzzle_clear")
			_assert_true(int(ad.get("total_stars", 0)) >= 3, "total_stars >= 3 after 3-star record_puzzle_clear")

	bridge.queue_free()
	await process_frame
	return true


func _detach_live_bridge_for_synthetic_test(battle: BattleScene) -> void:
	var b: Node = battle.get_bridge()
	if b != null and is_instance_valid(b):
		b.queue_free()
	battle.set("_bridge", null)
	battle.set("_bridge_connected", false)
	battle.set("_phase1_bridge_active", false)


func _on_live_progress(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		_live_progress = parsed as Dictionary
		_live_progress_count += 1

func _on_live_snap(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		_live_snap = parsed as Dictionary
		_live_snap_count += 1


func _on_live_state(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		_live_state = parsed as Dictionary
		_live_state_count += 1


func _wait_until(pred: Callable) -> void:
	var t0: int = Time.get_ticks_msec()
	while not bool(pred.call()) and _live_error.is_empty():
		if float(Time.get_ticks_msec() - t0) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame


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
