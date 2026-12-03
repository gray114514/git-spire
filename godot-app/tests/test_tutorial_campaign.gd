# res://tests/test_tutorial_campaign.gd
# Run headless: /opt/homebrew/bin/godot --headless --path godot-app --script res://tests/test_tutorial_campaign.gd
extends SceneTree

const TEST_SIZES: Array[Vector2i] = [
	Vector2i(1600, 900),
	Vector2i(1280, 720),
]

const BRIDGE_TIMEOUT_SEC: float = 12.0

var _passed: int = 0
var _failed: int = 0
var _briefing_dismissed_count: int = 0
var _title_tutorial_id: String = ""


func _initialize() -> void:
	await _run_all()
	print("Act 0 Tutorial Campaign Tests: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _run_all() -> void:
	await process_frame
	for test_name: String in [
		"_test_title_scene_tutorial_primary_entry_and_layouts",
		"_test_tutorial_briefing_modal_layouts_and_dismiss",
		"_test_workshop_modal_tutorial_filter_tab",
		"_test_live_tutorial_lessons_1_through_6",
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


func _test_title_scene_tutorial_primary_entry_and_layouts() -> bool:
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

		_assert_true(title_ui.puzzle_archive_button != null, "TitleScene has PuzzleArchiveButton at %s" % str(vp_size))
		_assert_true(title_ui.tutorial_button != null, "TitleScene has TutorialButton at %s" % str(vp_size))
		_assert_eq(vp.gui_get_focus_owner(), title_ui.puzzle_archive_button, "TitleScene defaults focus to PuzzleArchiveButton at %s" % str(vp_size))
		_assert_eq(_count_overflow(title_ui, vp_size), 0, "TitleScene zero overflow with PuzzleArchiveButton + TutorialButton at %s" % str(vp_size))

		if vp_size == TEST_SIZES[0]:
			_title_tutorial_id = ""
			title_ui.tutorial_requested.connect(func(lid: String) -> void: _title_tutorial_id = lid)
			# Verify button order: PuzzleArchiveButton -> TutorialButton -> NewCampaignButton.
			_assert_true(
				title_ui.puzzle_archive_button.get_index() < title_ui.tutorial_button.get_index(),
				"PuzzleArchiveButton placed directly above TutorialButton"
			)
			_assert_true(
				title_ui.tutorial_button.get_index() < title_ui.new_campaign_button.get_index(),
				"TutorialButton placed above NewCampaignButton"
			)
			_assert_true(
				title_ui.tutorial_button.text.contains("新手学院"),
				"TutorialButton displays 新手学院 copy"
			)
		vp.queue_free()
		await process_frame
	return true


func _test_tutorial_briefing_modal_layouts_and_dismiss() -> bool:
	var packed: Resource = load("res://scenes/workbench/tutorial_briefing_modal.tscn")
	_assert_true(packed is PackedScene, "tutorial_briefing_modal.tscn loads as PackedScene")
	if not (packed is PackedScene):
		return true

	var sample_meta: Dictionary = {
		"lesson_number": 1,
		"total_lessons": 6,
		"next_encounter_id": "tut_02_git_commit",
		"concept_badge": "LESSON 01/06 // GIT ADD",
		"concept_title": "什么是「暂存区」与 git add？",
		"why_play_cards": "打出 1 张卡牌 = 执行 1 条真实 Git 命令。达成右侧全部击破条件即可获胜。",
		"command_explained": "git add . —— 把工作区(WD)里的改动放进暂存区(IDX)。",
		"watch_for": "出牌后盯着左侧文件矩阵：hello.ts 会从 WD(?) 亮起 IDX(+)。",
	}

	for vp_size: Vector2i in TEST_SIZES:
		var vp := SubViewport.new()
		vp.size = vp_size
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		root.add_child(vp)

		var modal: TutorialBriefingModal = (packed as PackedScene).instantiate() as TutorialBriefingModal
		modal.load_tutorial_data(sample_meta)
		vp.add_child(modal)
		await process_frame
		await process_frame

		_assert_eq(modal.get_loaded_lesson_number(), 1, "TutorialBriefingModal tracks lesson_number == 1")
		_assert_eq(modal.concept_badge_label.text, "LESSON 01/06 // GIT ADD", "Briefing renders concept_badge")
		_assert_eq(modal.concept_title_label.text, "什么是「暂存区」与 git add？", "Briefing renders concept_title")
		_assert_eq(vp.gui_get_focus_owner(), modal.start_lesson_button, "Briefing focuses CTA button at %s" % str(vp_size))
		_assert_eq(_count_overflow(modal, vp_size), 0, "TutorialBriefingModal zero overflow at %s" % str(vp_size))

		# Verify Enter key dismisses cleanly
		_briefing_dismissed_count = 0
		modal.dismissed.connect(func() -> void: _briefing_dismissed_count += 1)
		var enter_ev := InputEventKey.new()
		enter_ev.keycode = KEY_ENTER
		enter_ev.pressed = true
		modal._unhandled_key_input(enter_ev)
		await process_frame
		_assert_eq(_briefing_dismissed_count, 1, "Pressing Enter dismisses TutorialBriefingModal cleanly at %s" % str(vp_size))

		vp.queue_free()
		await process_frame
	return true


func _test_workshop_modal_tutorial_filter_tab() -> bool:
	var packed: Resource = load("res://scenes/workshop/workshop_modal.tscn")
	_assert_true(packed is PackedScene, "workshop_modal.tscn loads for Tutorial filter check")
	if not (packed is PackedScene):
		return true

	var vp := SubViewport.new()
	vp.size = Vector2i(1600, 900)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	var modal: WorkshopModal = (packed as PackedScene).instantiate() as WorkshopModal
	vp.add_child(modal)
	await process_frame
	await process_frame

	modal.set_filter("tutorial")
	await process_frame
	_assert_eq(modal.get_visible_entry_count(), 6, "WorkshopModal '教程 (6)' filter shows all 6 Act 0 tutorial lessons")
	_assert_eq(_count_overflow(modal, Vector2i(1600, 900)), 0, "WorkshopModal with Tutorial tab zero overflow")

	vp.queue_free()
	await process_frame
	return true


func _test_live_tutorial_lessons_1_through_6() -> bool:
	if not ClassDB.class_exists(&"GitSpireBridge"):
		print("INFO: GitSpireBridge not loaded — skipping live Act 0 tutorial bridge tests.")
		return true

	var director: Node = root.get_node_or_null("GameDirector")
	_assert_true(director != null, "GameDirector autoload registered for tutorial playthrough")
	if director == null:
		return true

	var bridge: Node = director.call("ensure_bridge") as Node
	_assert_true(bridge != null, "GameDirector created GitSpireBridge for tutorial")
	if bridge == null or not bridge.has_method(&"start_encounter"):
		return true

	var battle_packed: Resource = load("res://scenes/battle/battle_scene.tscn")
	_assert_true(battle_packed is PackedScene, "battle_scene.tscn loads for tutorial playthrough")
	if not (battle_packed is PackedScene):
		return true

	var sandbox_dir: String = OS.get_user_data_dir().path_join("tutorial_test_sandboxes")
	var data_dir: String = ProjectSettings.globalize_path("res://data")

	var vp := SubViewport.new()
	vp.size = Vector2i(1600, 900)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	# Put director in managed tutorial mode so BattleScene binds director bridge without changing root scene
	director.set("_managed_mode", "tutorial")
	director.set("active_mode", "tutorial")
	director.call("_clear_modals")

	var battle: BattleScene = (battle_packed as PackedScene).instantiate() as BattleScene
	vp.add_child(battle)
	await process_frame

	# ---------------- LESSON 1: tut_01_git_add (1 card: add_all, calm training, auto-briefing, Turn 1 win) ----------------
	_start_lesson(bridge, sandbox_dir, data_dir, "tut_01_git_add")
	await _wait_until(func() -> bool:
		return str(battle.get_last_battle_state().get("encounter_id", "")) == "tut_01_git_add" and battle.get_card_hand().get_card_count() == 1
	)
	await process_frame
	await process_frame

	var st1: Dictionary = battle.get_last_battle_state()
	var tut1: Variant = st1.get("tutorial", null)
	_assert_true(tut1 is Dictionary and int((tut1 as Dictionary).get("lesson_number", 0)) == 1, "Lesson 1 delivers tutorial metadata (lesson_number == 1)")
	_assert_eq(battle.get_card_hand().get_card_count(), 1, "Lesson 1 hand has ONLY 1 card")
	var l1_card: CardView = battle.get_card_hand().get_card_at_index(0)
	_assert_true(l1_card != null and l1_card.card_id == "add_all", "Lesson 1 sole card is add_all")
	_assert_true(battle.intent_title_label.text.contains("训练模式"), "Lesson 1 displays calm training mode header (no enemy damage)")
	_assert_eq(battle.tutorial_briefing_button.visible, true, "Lesson 1 shows [ 📖 本课讲解 ] button in MissionGuideBar")

	# Auto-opened TutorialBriefingModal should be active on ScreenStack; dismiss it cleanly
	var active_brief: TutorialBriefingModal = battle.get_active_tutorial_briefing()
	_assert_true(active_brief != null, "Lesson 1 auto-opens TutorialBriefingModal on arrival")
	if active_brief != null:
		_assert_eq(_count_overflow(active_brief, Vector2i(1600, 900)), 0, "Auto-opened TutorialBriefingModal zero overflow")
		active_brief.dismiss()
		await process_frame
		await process_frame
	_assert_eq(_count_overflow(battle, Vector2i(1600, 900)), 0, "Lesson 1 BattleScene zero overflow")

	# Play add_all -> instant Turn 1 victory with 进入下一课 CTA!
	if l1_card != null:
		battle.trigger_card_click(l1_card)
		await _wait_until(func() -> bool:
			return str(battle.get_last_battle_state().get("outcome", "")).to_lower() == "victory"
		)
		await process_frame
		_assert_eq(str(battle.get_last_battle_state().get("outcome", "")).to_lower(), "victory", "Lesson 1 won on Turn 1 after playing add_all")
		_assert_eq(battle.outcome_overlay.visible, true, "Lesson 1 victory overlay visible")
		_assert_true(battle.restart_encounter_button.text.contains("进入下一课"), "Lesson 1 victory CTA says 进入下一课 (got: %s)" % battle.restart_encounter_button.text)
		_assert_eq(_count_overflow(battle, Vector2i(1600, 900)), 0, "Lesson 1 victory overlay zero overflow")

	# Disable auto-briefing for rapid progression through Lessons 2..6 (we already verified auto-briefing on Lesson 1)
	battle.skip_auto_briefing = true

	# ---------------- LESSON 2: tut_02_git_commit (1 card: commit, calm training, Turn 1 win) ----------------
	_start_lesson(bridge, sandbox_dir, data_dir, "tut_02_git_commit")
	await _wait_until(func() -> bool:
		return str(battle.get_last_battle_state().get("encounter_id", "")) == "tut_02_git_commit" and battle.get_card_hand().get_card_count() == 1
	)
	await process_frame
	var st2: Dictionary = battle.get_last_battle_state()
	var tut2: Variant = st2.get("tutorial", null)
	_assert_true(tut2 is Dictionary and int((tut2 as Dictionary).get("lesson_number", 0)) == 2, "Lesson 2 delivers tutorial metadata (lesson_number == 2)")
	_assert_eq(battle.get_card_hand().get_card_count(), 1, "Lesson 2 hand has ONLY 1 card")
	var l2_card: CardView = battle.get_card_hand().get_card_at_index(0)
	_assert_true(l2_card != null and l2_card.card_id == "commit", "Lesson 2 sole card is commit")
	_assert_true(battle.intent_title_label.text.contains("训练模式"), "Lesson 2 displays calm training mode header")
	if l2_card != null:
		battle.trigger_card_click(l2_card)
		await _wait_until(func() -> bool:
			return str(battle.get_last_battle_state().get("outcome", "")).to_lower() == "victory"
		)
		await process_frame
		_assert_eq(str(battle.get_last_battle_state().get("outcome", "")).to_lower(), "victory", "Lesson 2 won on Turn 1 after playing commit")

	# ---------------- LESSON 3: tut_03_three_zones (2 cards: add_all + commit, calm training) ----------------
	_start_lesson(bridge, sandbox_dir, data_dir, "tut_03_three_zones")
	await _wait_until(func() -> bool:
		return str(battle.get_last_battle_state().get("encounter_id", "")) == "tut_03_three_zones" and battle.get_card_hand().get_card_count() == 2
	)
	await process_frame
	var st3: Dictionary = battle.get_last_battle_state()
	var tut3: Variant = st3.get("tutorial", null)
	_assert_true(tut3 is Dictionary and int((tut3 as Dictionary).get("lesson_number", 0)) == 3, "Lesson 3 delivers tutorial metadata (lesson_number == 3)")
	_assert_eq(battle.get_card_hand().get_card_count(), 2, "Lesson 3 hand has ONLY 2 cards (add_all + commit)")
	_assert_true(battle.intent_title_label.text.contains("训练模式"), "Lesson 3 displays calm training mode header")
	var l3_add: CardView = _find_card_by_card_id(battle.get_card_hand(), "add_all")
	_assert_true(l3_add != null, "Lesson 3 hand contains add_all")
	if l3_add != null:
		battle.trigger_card_click(l3_add)
		await _wait_until(func() -> bool:
			return battle.get_card_hand().get_card_count() == 1
		)
		var l3_commit: CardView = _find_card_by_card_id(battle.get_card_hand(), "commit")
		_assert_true(l3_commit != null, "Lesson 3 retains commit after add_all")
		if l3_commit != null:
			battle.trigger_card_click(l3_commit)
			await _wait_until(func() -> bool:
				return str(battle.get_last_battle_state().get("outcome", "")).to_lower() == "victory"
			)
			_assert_eq(str(battle.get_last_battle_state().get("outcome", "")).to_lower(), "victory", "Lesson 3 won after add_all -> commit")

	# ---------------- LESSON 4: tut_04_git_restore (1 card: restore_wd, click-to-target config.ts, Turn 1 win) ----------------
	_start_lesson(bridge, sandbox_dir, data_dir, "tut_04_git_restore")
	await _wait_until(func() -> bool:
		return str(battle.get_last_battle_state().get("encounter_id", "")) == "tut_04_git_restore" and battle.get_card_hand().get_card_count() == 1
	)
	await process_frame
	var st4: Dictionary = battle.get_last_battle_state()
	var tut4: Variant = st4.get("tutorial", null)
	_assert_true(tut4 is Dictionary and int((tut4 as Dictionary).get("lesson_number", 0)) == 4, "Lesson 4 delivers tutorial metadata (lesson_number == 4)")
	_assert_eq(battle.get_card_hand().get_card_count(), 1, "Lesson 4 hand has ONLY 1 card")
	var l4_restore: CardView = battle.get_card_hand().get_card_at_index(0)
	_assert_true(l4_restore != null and l4_restore.card_id == "restore_wd", "Lesson 4 sole card is restore_wd")
	_assert_true(battle.intent_title_label.text.contains("训练模式"), "Lesson 4 displays calm training mode header")
	if l4_restore != null:
		battle.trigger_card_click(l4_restore)
		await process_frame
		_assert_eq(battle.get_pending_target_card(), l4_restore, "Lesson 4 enters file click-to-target mode on restore_wd click")
		battle.call("_on_file_row_clicked", "config.ts")
		await _wait_until(func() -> bool:
			return str(battle.get_last_battle_state().get("outcome", "")).to_lower() == "victory"
		)
		await process_frame
		_assert_eq(str(battle.get_last_battle_state().get("outcome", "")).to_lower(), "victory", "Lesson 4 won on Turn 1 by targeting config.ts with restore_wd")
		_assert_true(battle.restart_encounter_button.text.contains("进入下一课"), "Lesson 4 victory CTA says 进入下一课")

	# ---------------- LESSON 5: tut_05_git_branch (3 cards: switch_create + add_all + commit, calm training) ----------------
	_start_lesson(bridge, sandbox_dir, data_dir, "tut_05_git_branch")
	await _wait_until(func() -> bool:
		return str(battle.get_last_battle_state().get("encounter_id", "")) == "tut_05_git_branch" and battle.get_card_hand().get_card_count() == 3
	)
	await process_frame
	var st5: Dictionary = battle.get_last_battle_state()
	var tut5: Variant = st5.get("tutorial", null)
	_assert_true(tut5 is Dictionary and int((tut5 as Dictionary).get("lesson_number", 0)) == 5, "Lesson 5 delivers tutorial metadata (lesson_number == 5)")
	_assert_eq(battle.get_card_hand().get_card_count(), 3, "Lesson 5 hand has 3 cards")
	_assert_true(battle.intent_title_label.text.contains("训练模式"), "Lesson 5 displays calm training mode header")
	var l5_sw: CardView = _find_card_by_card_id(battle.get_card_hand(), "switch_create")
	if l5_sw != null:
		battle.trigger_card_click(l5_sw)
		await _wait_until(func() -> bool: return battle.get_card_hand().get_card_count() == 2)
		var l5_add: CardView = _find_card_by_card_id(battle.get_card_hand(), "add_all")
		if l5_add != null:
			battle.trigger_card_click(l5_add)
			await _wait_until(func() -> bool: return battle.get_card_hand().get_card_count() == 1)
			var l5_commit: CardView = _find_card_by_card_id(battle.get_card_hand(), "commit")
			if l5_commit != null:
				battle.trigger_card_click(l5_commit)
				await _wait_until(func() -> bool:
					return str(battle.get_last_battle_state().get("outcome", "")).to_lower() == "victory"
				)
				_assert_eq(str(battle.get_last_battle_state().get("outcome", "")).to_lower(), "victory", "Lesson 5 won after switch_create -> add_all -> commit")

	# ---------------- LESSON 6: tut_06_first_combat (active enemy intent + Turn 1 clean win + Graduation CTA) ----------------
	_start_lesson(bridge, sandbox_dir, data_dir, "tut_06_first_combat")
	await _wait_until(func() -> bool:
		return str(battle.get_last_battle_state().get("encounter_id", "")) == "tut_06_first_combat" and battle.get_card_hand().get_card_count() >= 3
	)
	await process_frame
	var st6: Dictionary = battle.get_last_battle_state()
	var tut6: Variant = st6.get("tutorial", null)
	_assert_true(tut6 is Dictionary and int((tut6 as Dictionary).get("lesson_number", 0)) == 6, "Lesson 6 delivers tutorial metadata (lesson_number == 6)")
	_assert_true(battle.intent_damage_label.text == "-6", "Lesson 6 shows real combat Turn 1 intent damage -6 (got: %s)" % battle.intent_damage_label.text)

	var l6_restore: CardView = _find_card_by_card_id(battle.get_card_hand(), "restore_wd")
	_assert_true(l6_restore != null, "Lesson 6 hand contains restore_wd")
	if l6_restore != null:
		battle.trigger_card_click(l6_restore)
		await process_frame
		battle.call("_on_file_row_clicked", "broken.ts")
		await _wait_until(func() -> bool:
			return _find_card_by_card_id(battle.get_card_hand(), "restore_wd") == null
		)
		var l6_add: CardView = _find_card_by_card_id(battle.get_card_hand(), "add_all")
		if l6_add != null:
			var ap_before_add: int = int(battle.get_last_battle_state().get("ap", 2))
			battle.trigger_card_click(l6_add)
			await _wait_until(func() -> bool:
				return int(battle.get_last_battle_state().get("ap", ap_before_add)) < ap_before_add
			)
			var l6_commit: CardView = _find_card_by_card_id(battle.get_card_hand(), "commit")
			if l6_commit != null:
				battle.trigger_card_click(l6_commit)
				await _wait_until(func() -> bool:
					return str(battle.get_last_battle_state().get("outcome", "")).to_lower() == "victory"
				)
				await process_frame
				_assert_eq(str(battle.get_last_battle_state().get("outcome", "")).to_lower(), "victory", "Lesson 6 won cleanly on Turn 1")
				_assert_true(battle.restart_encounter_button.text.contains("毕业"), "Lesson 6 victory CTA offers graduation to Act 1 (got: %s)" % battle.restart_encounter_button.text)

	var stack: Node = root.get_node_or_null("ScreenStack")
	if stack != null and stack.has_method(&"clear_all"):
		stack.call("clear_all")
	vp.queue_free()
	director.set("_managed_mode", "none")
	director.set("active_mode", "none")
	await process_frame
	return true


func _start_lesson(bridge: Node, sandbox_dir: String, data_dir: String, lesson_id: String) -> void:
	if bridge.has_method(&"start_tutorial_lesson"):
		bridge.call("start_tutorial_lesson", sandbox_dir, data_dir, lesson_id)
	else:
		bridge.call("start_encounter", sandbox_dir, data_dir, lesson_id, 20261203, false)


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
