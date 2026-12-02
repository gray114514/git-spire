# res://tests/test_phase3_modes.gd
# Run headless: /opt/homebrew/bin/godot --headless --path godot-app --script res://tests/test_phase3_modes.gd
extends SceneTree

const TEST_SIZES: Array[Vector2i] = [
	Vector2i(1600, 900),
	Vector2i(1280, 720),
]

const BRIDGE_TIMEOUT_SEC: float = 12.0

var _passed: int = 0
var _failed: int = 0

var _workshop_launch_id: String = ""
var _workshop_launch_cli: bool = false
var _workshop_toml_path: String = ""

var _title_daily_seed: int = 0
var _title_sandbox_fired: bool = false
var _title_inspector_fired: bool = false
var _title_workshop_fired: bool = false

var _live_snapshot_received: bool = false
var _live_battle_state_received: bool = false
var _live_battle_state: Dictionary = {}
var _live_local_repo_received: bool = false
var _live_local_snap: Dictionary = {}
var _live_local_xray: Dictionary = {}
var _live_bisect_received: bool = false
var _live_bisect_state: Dictionary = {}
var _live_error_msg: String = ""


func _initialize() -> void:
	await _run_all()
	print("Phase 3 Modes Tests: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _run_all() -> void:
	await process_frame
	for test_name: String in [
		"_test_dag_canvas_bisect_highlighting",
		"_test_battle_scene_bisect_action_strip",
		"_test_local_repo_scene_layouts_and_xray_toggle",
		"_test_workshop_modal_layouts_filtering_and_launch",
		"_test_title_scene_phase3_layouts_and_signals",
		"_test_live_phase3_bridge_if_present",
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


func _test_dag_canvas_bisect_highlighting() -> bool:
	var vp := SubViewport.new()
	vp.size = Vector2i(1000, 500)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	var canvas := DagCanvas.new()
	canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vp.add_child(canvas)
	await process_frame

	canvas.apply_snapshot({
		"repo_id": "bisect_demo",
		"head": {"mode": "detached", "target": "", "commit_oid": "c200"},
		"repo_state": "bisecting",
		"lane_labels": ["main"],
		"parse_and_layout_us": 200,
		"commits": [
			{"oid": "c100", "short_oid": "c100", "parents": [], "summary": "v1 good", "author": "Dev", "timestamp": 100, "is_dangling": false, "lane": 0, "column": 0, "x": 168.0, "y": 130.0},
			{"oid": "c200", "short_oid": "c200", "parents": ["c100"], "summary": "probe commit", "author": "Dev", "timestamp": 200, "is_dangling": false, "lane": 0, "column": 1, "x": 308.0, "y": 130.0},
			{"oid": "c300", "short_oid": "c300", "parents": ["c200"], "summary": "regression tip", "author": "Dev", "timestamp": 300, "is_dangling": false, "lane": 0, "column": 2, "x": 448.0, "y": 130.0},
		],
		"refs": [
			{"full_name": "refs/heads/main", "short_name": "main", "kind": "local_branch", "target_oid": "c300"},
		],
		"files": [],
	})
	await process_frame

	_assert_eq(canvas.is_bisect_active(), false, "DagCanvas bisect starts inactive")
	canvas.set_bisect_state({
		"active": true,
		"good_oids": ["c100"],
		"bad_oids": ["c300"],
		"current_oid": "c200",
		"remaining_candidates": 2,
		"culprit_oid": "",
	})
	await process_frame

	_assert_eq(canvas.is_bisect_active(), true, "DagCanvas bisect active after set_bisect_state")
	var summary: Dictionary = canvas.get_bisect_summary()
	_assert_eq(int(summary.get("good_count", 0)), 1, "DagCanvas tracks 1 GOOD oid")
	_assert_eq(int(summary.get("bad_count", 0)), 1, "DagCanvas tracks 1 BAD oid")
	_assert_eq(str(summary.get("current_oid", "")), "c200", "DagCanvas tracks current probe oid")
	_assert_eq(int(summary.get("remaining_candidates", 0)), 2, "DagCanvas tracks remaining candidates")

	canvas.clear_bisect_state()
	await process_frame
	_assert_eq(canvas.is_bisect_active(), false, "DagCanvas bisect inactive after clear_bisect_state")
	var cleared: Dictionary = canvas.get_bisect_summary()
	_assert_eq(int(cleared.get("good_count", 0)), 0, "DagCanvas cleared GOOD oids")
	_assert_eq(int(cleared.get("bad_count", 0)), 0, "DagCanvas cleared BAD oids")

	vp.queue_free()
	await process_frame
	return true


func _test_battle_scene_bisect_action_strip() -> bool:
	var packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(packed is PackedScene, "battle_scene.tscn loads for Bisect strip test")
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

		battle.apply_bisect_state_dict({
			"active": true,
			"good_oids": ["c100"],
			"bad_oids": ["c300"],
			"current_oid": "c200",
			"remaining_candidates": 4,
			"culprit_oid": "",
		})
		await process_frame

		_assert_eq(battle.bisect_action_strip.visible, true, "BisectActionStrip visible when bisect active at %s" % str(vp_size))
		_assert_true(battle.bisect_status_label.text.contains("4"), "BisectActionStrip displays remaining candidates count")
		_assert_eq(battle.get_dag_canvas().is_bisect_active(), true, "BattleScene forwards bisect state to DagCanvas")
		_assert_eq(_count_overflow(battle, vp_size), 0, "BattleScene with BisectActionStrip zero overflow at %s" % str(vp_size))

		battle.apply_bisect_state_dict({"active": false})
		await process_frame
		_assert_eq(battle.bisect_action_strip.visible, false, "BisectActionStrip hides when bisect ends")

		vp.queue_free()
		await process_frame
	return true


func _test_local_repo_scene_layouts_and_xray_toggle() -> bool:
	var packed: Resource = load("res://scenes/inspector/local_repo_scene.tscn")
	_assert_true(packed is PackedScene, "local_repo_scene.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var inspector: LocalRepoScene = (packed as PackedScene).instantiate() as LocalRepoScene
		vp.add_child(inspector)
		await process_frame
		await process_frame

		_assert_true(vp.gui_get_focus_owner() != null, "LocalRepoScene focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(inspector, vp_size), 0, "LocalRepoScene DAG mode zero overflow at %s" % str(vp_size))
		_assert_eq(inspector.is_xray_mode(), false, "LocalRepoScene starts in DAG mode")

		inspector.set_xray_mode(true)
		await process_frame
		_assert_eq(inspector.is_xray_mode(), true, "LocalRepoScene switches to X-Ray mode")
		_assert_eq(inspector.get_xray_canvas().visible, true, "LocalRepoScene XRayCanvas visible when toggled")
		_assert_eq(inspector.get_dag_canvas().visible, false, "LocalRepoScene DagCanvas hidden in X-Ray mode")
		_assert_eq(_count_overflow(inspector, vp_size), 0, "LocalRepoScene X-Ray mode zero overflow at %s" % str(vp_size))

		vp.queue_free()
		await process_frame
	return true


func _test_workshop_modal_layouts_filtering_and_launch() -> bool:
	var packed: Resource = load("res://scenes/workshop/workshop_modal.tscn")
	_assert_true(packed is PackedScene, "workshop_modal.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var modal: WorkshopModal = (packed as PackedScene).instantiate() as WorkshopModal
		vp.add_child(modal)
		await process_frame
		await process_frame

		_assert_true(modal.get_builtin_count() >= 13, "WorkshopModal discovers built-in encounters (%d)" % modal.get_builtin_count())
		_assert_true(vp.gui_get_focus_owner() != null, "WorkshopModal focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(modal, vp_size), 0, "WorkshopModal zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			modal.load_catalog_data(
				[
					{"id": "act1_demo", "act": 1, "kind": "battle", "title": "Act 1 Demo", "enemy_name": "E1", "par_turns": 3},
					{"id": "act2_demo", "act": 2, "kind": "elite", "title": "Act 2 Demo", "enemy_name": "E2", "par_turns": 4},
					{"id": "act3_demo", "act": 3, "kind": "boss", "title": "Act 3 Demo", "enemy_name": "E3", "par_turns": 5},
				],
				[
					{
						"id": "team_pack",
						"title": "Team Onboarding Pack",
						"author": "QA",
						"encounter_count": 1,
						"encounter_ids": ["custom_drill"],
						"source_path": "/tmp/team_pack",
						"encounters": [
							{"id": "custom_drill", "title": "Custom Drill", "act": 2, "kind": "battle", "enemy_name": "CI", "par_turns": 3, "toml_path": "/tmp/team_pack/custom_drill.toml"},
						],
					}
				]
			)
			await process_frame
			_assert_eq(modal.get_visible_entry_count(), 4, "WorkshopModal ALL filter renders 3 builtin + 1 custom")

			modal.set_filter("act3")
			await process_frame
			_assert_eq(modal.get_visible_entry_count(), 1, "WorkshopModal ACT 3 filter shows 1 row")
			_assert_eq(modal.get_selected_id(), "act3_demo", "WorkshopModal auto-selects act3_demo")

			_workshop_launch_id = ""
			_workshop_launch_cli = false
			modal.encounter_launch_requested.connect(func(eid: String, cli: bool) -> void:
				_workshop_launch_id = eid
				_workshop_launch_cli = cli
			)
			modal.pure_cli_checkbox.button_pressed = true
			modal.launch_selected()
			await process_frame
			_assert_eq(_workshop_launch_id, "act3_demo", "WorkshopModal emits encounter_launch_requested")
			_assert_eq(_workshop_launch_cli, true, "WorkshopModal propagates pure_cli_mode")

		vp.queue_free()
		await process_frame
	return true


func _test_title_scene_phase3_layouts_and_signals() -> bool:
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

		_assert_true(vp.gui_get_focus_owner() != null, "Phase 3 TitleScene focus non-null at %s" % str(vp_size))
		_assert_eq(_count_overflow(title_ui, vp_size), 0, "Phase 3 TitleScene zero overflow at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			_title_daily_seed = 0
			_title_sandbox_fired = false
			_title_inspector_fired = false
			_title_workshop_fired = false

			title_ui.daily_emergency_requested.connect(func(s: int) -> void: _title_daily_seed = s)
			title_ui.free_sandbox_requested.connect(func() -> void: _title_sandbox_fired = true)
			title_ui.local_repo_inspector_requested.connect(func() -> void: _title_inspector_fired = true)
			title_ui.workshop_browser_requested.connect(func() -> void: _title_workshop_fired = true)

			title_ui.seed_line_edit.text = "20261203"
			var parsed_seed: int = int(title_ui.call("_parse_seed_input"))
			_assert_eq(parsed_seed, 20261203, "TitleScene parses numeric seed cleanly")

			var modal: WorkshopModal = title_ui.open_workshop_modal()
			await process_frame
			_assert_true(modal != null, "TitleScene opens WorkshopModal cleanly")
			if modal != null:
				_assert_eq(_count_overflow(modal, vp_size), 0, "WorkshopModal inside TitleScene zero overflow")
				var stack: Node = root.get_node_or_null("ScreenStack")
				if stack != null and stack.has_method(&"clear_all"):
					stack.call("clear_all")
				elif is_instance_valid(modal):
					modal.queue_free()
				await process_frame

		vp.queue_free()
		await process_frame
	return true


func _test_live_phase3_bridge_if_present() -> bool:
	if not ClassDB.class_exists(&"GitSpireBridge"):
		print("INFO: GitSpireBridge not loaded — skipping live Phase 3 bridge checks.")
		return true

	var inst: Variant = ClassDB.instantiate(&"GitSpireBridge")
	if not (inst is Node):
		return true
	var bridge: Node = inst as Node
	if not bridge.has_method(&"start_daily_emergency") or not bridge.has_method(&"inspect_local_repo_readonly"):
		print("INFO: GitSpireBridge dylib does not expose Phase 3 symbols yet — skipping live Phase 3 bridge checks.")
		bridge.free()
		return true

	root.add_child(bridge)
	_live_error_msg = ""
	if bridge.has_signal(&"snapshot_ready"):
		bridge.connect(&"snapshot_ready", _on_live_snapshot)
	if bridge.has_signal(&"battle_state_changed"):
		bridge.connect(&"battle_state_changed", _on_live_battle_state)
	if bridge.has_signal(&"local_repo_ready"):
		bridge.connect(&"local_repo_ready", _on_live_local_repo)
	if bridge.has_signal(&"bisect_state_ready"):
		bridge.connect(&"bisect_state_ready", _on_live_bisect)
	if bridge.has_signal(&"bridge_error"):
		bridge.connect(&"bridge_error", func(msg: String) -> void: _live_error_msg = msg)

	var base_dir: String = OS.get_user_data_dir().path_join("phase3_test_sandboxes")
	var data_dir: String = ProjectSettings.globalize_path("res://data")

	# 1. Catalog query across Acts 1-3
	if bridge.has_method(&"list_all_encounters_json"):
		var raw_enc: String = str(bridge.call("list_all_encounters_json", data_dir))
		var parsed_enc: Variant = JSON.parse_string(raw_enc)
		_assert_true(parsed_enc is Array, "list_all_encounters_json returns valid JSON array")
		if parsed_enc is Array:
			var arr: Array = parsed_enc as Array
			_assert_true(arr.size() >= 36, "list_all_encounters_json lists >= 36 encounters (got %d)" % arr.size())

	# 2. Daily Production Emergency (deterministic seeded disaster)
	_live_snapshot_received = false
	_live_battle_state_received = false
	_live_battle_state = {}
	var daily_repo: String = str(bridge.call("start_daily_emergency", base_dir, data_dir, 20261203, false))
	_assert_true(not daily_repo.is_empty(), "start_daily_emergency returns sandbox repo path")
	await _wait_until(func() -> bool: return _live_snapshot_received and _live_battle_state_received)
	_assert_true(_live_error_msg.is_empty(), "no bridge_error on start_daily_emergency: %s" % _live_error_msg)
	_assert_true(_live_snapshot_received and _live_battle_state_received, "start_daily_emergency emitted snapshot + battle_state")

	# 3. Free Sandbox Mode (unlimited AP)
	_live_snapshot_received = false
	_live_battle_state_received = false
	_live_battle_state = {}
	var sandbox_repo: String = str(bridge.call("start_free_sandbox", base_dir, data_dir))
	_assert_true(not sandbox_repo.is_empty(), "start_free_sandbox returns sandbox repo path")
	await _wait_until(func() -> bool: return _live_snapshot_received and _live_battle_state_received)
	_assert_true(_live_battle_state_received, "start_free_sandbox emitted battle_state")
	_assert_true(int(_live_battle_state.get("max_ap", 0)) >= 50, "start_free_sandbox provides unlimited AP (>= 50)")

	# 4. Read-Only Local Repository Inspector (inspects git-spire repo itself with zero writes!)
	var repo_root: String = ProjectSettings.globalize_path("res://").simplify_path().get_base_dir()
	_live_local_repo_received = false
	_live_local_snap = {}
	_live_local_xray = {}
	var ok_ro: bool = bool(bridge.call("inspect_local_repo_readonly", repo_root, 20))
	_assert_eq(ok_ro, true, "inspect_local_repo_readonly accepted git-spire repo path")
	await _wait_until(func() -> bool: return _live_local_repo_received)
	_assert_true(_live_local_repo_received, "local_repo_ready emitted for git-spire repo")
	var ro_commits: Variant = _live_local_snap.get("commits", [])
	_assert_true(ro_commits is Array and not (ro_commits as Array).is_empty(), "read-only snapshot contains real git-spire commits")
	var ro_blobs: Variant = _live_local_xray.get("blobs", [])
	_assert_true(ro_blobs is Array and not (ro_blobs as Array).is_empty(), "read-only xray graph contains deduplicated blobs")

	# Feed live read-only payload directly into LocalRepoScene
	var insp_packed: PackedScene = load("res://scenes/inspector/local_repo_scene.tscn") as PackedScene
	var vp := SubViewport.new()
	vp.size = Vector2i(1600, 900)
	root.add_child(vp)
	var live_insp: LocalRepoScene = insp_packed.instantiate() as LocalRepoScene
	vp.add_child(live_insp)
	await process_frame
	live_insp.apply_local_repo_data(_live_local_snap, _live_local_xray)
	await process_frame
	_assert_eq(live_insp.get_dag_canvas().get_commit_count(), (ro_commits as Array).size(), "LocalRepoScene rendered live read-only commits")
	_assert_eq(_count_overflow(live_insp, Vector2i(1600, 900)), 0, "LocalRepoScene live data zero overflow")
	vp.queue_free()
	await process_frame

	# 5. Bisect state request check
	if bridge.has_method(&"request_bisect_state"):
		_live_bisect_received = false
		bridge.call("request_bisect_state")
		await _wait_until(func() -> bool: return _live_bisect_received)
		_assert_true(_live_bisect_received, "bisect_state_ready emitted on request_bisect_state")

	# 6. External TOML Workshop Pack scan + sandbox launch round-trip
	if bridge.has_method(&"scan_workshop_packs") and bridge.has_method(&"start_workshop_encounter"):
		var tmp_ws_dir: String = OS.get_user_data_dir().path_join("phase3_test_workshop")
		var pack_dir: String = tmp_ws_dir.path_join("ci_pack")
		DirAccess.make_dir_recursive_absolute(pack_dir)
		var manifest_f: FileAccess = FileAccess.open(pack_dir.path_join("pack.toml"), FileAccess.WRITE)
		if manifest_f != null:
			manifest_f.store_string("id = \"ci_pack\"\ntitle = \"CI Pack\"\nauthor = \"Headless\"\n")
			manifest_f.close()
		var custom_toml_path: String = pack_dir.path_join("custom_smoke.toml")
		var enc_f: FileAccess = FileAccess.open(custom_toml_path, FileAccess.WRITE)
		if enc_f != null:
			enc_f.store_string(
				"[meta]\nid = \"custom_smoke\"\nact = 1\nkind = \"battle\"\ntitle = \"Custom Smoke\"\n"
				+ "enemy_name = \"CI\"\npar_turns = 2\nstarter_deck = [\"add_all\", \"commit\"]\n"
				+ "starting_relics = [\".gitignore\"]\n\n[repos.yours]\ninit_script = '''\n"
				+ "write readme.txt \"hello\\n\"\ngit add .\ngit commit -m \"init\"\n'''\n\n"
				+ "[[win_conditions]]\nlabel = \"clean\"\n[win_conditions.check]\ntype = \"clean_worktree\"\n"
			)
			enc_f.close()

		var packs_raw: String = str(bridge.call("scan_workshop_packs", tmp_ws_dir))
		var packs_parsed: Variant = JSON.parse_string(packs_raw)
		_assert_true(packs_parsed is Array and (packs_parsed as Array).size() >= 1, "scan_workshop_packs discovered custom pack")
		if packs_parsed is Array and not (packs_parsed as Array).is_empty():
			var first_pack: Dictionary = (packs_parsed as Array)[0] as Dictionary
			_assert_eq(str(first_pack.get("id", "")), "ci_pack", "WorkshopPackSummary id matches pack.toml")
			var entries: Variant = first_pack.get("encounters", [])
			_assert_true(entries is Array and (entries as Array).size() == 1, "WorkshopPackSummary exposes 1 encounter entry")

			# Feed live packs directly into WorkshopModal to verify schema compatibility
			var ws_packed: PackedScene = load("res://scenes/workshop/workshop_modal.tscn") as PackedScene
			var ws_vp := SubViewport.new()
			ws_vp.size = Vector2i(1600, 900)
			root.add_child(ws_vp)
			var ws_modal: WorkshopModal = ws_packed.instantiate() as WorkshopModal
			ws_vp.add_child(ws_modal)
			await process_frame
			ws_modal.load_catalog_data([], packs_parsed as Array)
			ws_modal.set_filter("workshop")
			await process_frame
			_assert_eq(ws_modal.get_visible_entry_count(), 1, "WorkshopModal rendered live Rust WorkshopPackSummary entry")
			_assert_eq(_count_overflow(ws_modal, Vector2i(1600, 900)), 0, "WorkshopModal live Rust pack zero overflow")
			ws_vp.queue_free()
			await process_frame

		_live_snapshot_received = false
		_live_battle_state_received = false
		var ws_repo: String = str(bridge.call("start_workshop_encounter", base_dir, data_dir, custom_toml_path, 42, false))
		_assert_true(not ws_repo.is_empty(), "start_workshop_encounter returned isolated sandbox path")
		await _wait_until(func() -> bool: return _live_snapshot_received and _live_battle_state_received)
		_assert_true(_live_snapshot_received and _live_battle_state_received, "start_workshop_encounter emitted snapshot + battle_state")

	bridge.queue_free()
	await process_frame
	return true


func _wait_until(predicate: Callable) -> void:
	var t0: int = Time.get_ticks_msec()
	while not bool(predicate.call()) and _live_error_msg.is_empty():
		if float(Time.get_ticks_msec() - t0) / 1000.0 > BRIDGE_TIMEOUT_SEC:
			break
		await process_frame


func _on_live_snapshot(_json_str: String) -> void:
	_live_snapshot_received = true


func _on_live_battle_state(json_str: String) -> void:
	var parsed: Variant = JSON.parse_string(json_str)
	if parsed is Dictionary:
		_live_battle_state = parsed as Dictionary
		_live_battle_state_received = true


func _on_live_local_repo(snap_json: String, xray_json: String) -> void:
	var sp: Variant = JSON.parse_string(snap_json)
	var xp: Variant = JSON.parse_string(xray_json)
	if sp is Dictionary and xp is Dictionary:
		_live_local_snap = sp as Dictionary
		_live_local_xray = xp as Dictionary
		_live_local_repo_received = true


func _on_live_bisect(bisect_json: String) -> void:
	var parsed: Variant = JSON.parse_string(bisect_json)
	if parsed is Dictionary:
		_live_bisect_state = parsed as Dictionary
		_live_bisect_received = true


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
