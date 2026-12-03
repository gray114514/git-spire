class_name PuzzleArchiveScene
extends Control

## 4-Chapter × 25-Case Real-World Open-Source Git Topology Puzzle Archive Browser.
## Strictly locked v3 Industrial Minimalist FUI (0px sharp corners, 1px hairlines, #0B0D10 carbon matte).
## Queries live `GitSpireBridge.list_puzzle_chapters_json` with clean local TOML fallback scanning
## so offline / headless tests always inspect all 4 chapters and 25 cases. Zero idle `_process()` loops.

signal case_launch_requested(case_id: String, pure_cli_mode: bool)
signal back_requested()

const CHAPTER_FALLBACK_TITLES: Dictionary[int, Array] = {
	1: ["第 1 章 · 三区、忽略与分支直觉", "Working Tree · Index · HEAD · .gitignore · Branch"],
	2: ["第 2 章 · Merge 策略大全与冲突拆弹", "Fast-Forward · --no-ff · --squash · -s ours · Octopus"],
	3: ["第 3 章 · GitHub 多人协作与同步", "Fetch/Pull · --force-with-lease · Fork Triangle · Stacked PR"],
	4: ["第 4 章 · 开源史顶级事故救援", "Revert Merge · rerere · Reflog · Bisect · Worktree · Secret Purge"],
}

@onready var top_bar_panel: PanelContainer = %TopBarPanel
@onready var header_index_label: Label = %HeaderIndexLabel
@onready var header_subtitle_label: Label = %HeaderSubtitleLabel
@onready var completed_progress_label: Label = %CompletedProgressLabel
@onready var stars_progress_label: Label = %StarsProgressLabel
@onready var back_to_title_button: Button = %BackToTitleButton

@onready var chapters_index_label: Label = %ChaptersIndexLabel
@onready var chapter_list_vbox: VBoxContainer = %ChapterListVBox

@onready var selected_chapter_code_label: Label = %SelectedChapterCodeLabel
@onready var selected_chapter_title_label: Label = %SelectedChapterTitleLabel
@onready var selected_chapter_subtitle_label: Label = %SelectedChapterSubtitleLabel
@onready var cases_list_vbox: VBoxContainer = %CasesListVBox

@onready var dossier_index_label: Label = %DossierIndexLabel
@onready var dossier_title_label: Label = %DossierTitleLabel
@onready var dossier_par_label: Label = %DossierParLabel
@onready var dossier_best_label: Label = %DossierBestLabel
@onready var dossier_origin_panel: PanelContainer = %DossierOriginPanel
@onready var dossier_origin_header: Label = %DossierOriginHeader
@onready var dossier_origin_body_label: Label = %DossierOriginBodyLabel
@onready var dossier_story_panel: PanelContainer = %DossierStoryPanel
@onready var dossier_story_header: Label = %DossierStoryHeader
@onready var dossier_story_body_label: Label = %DossierStoryBodyLabel
@onready var dossier_protections_panel: PanelContainer = %DossierProtectionsPanel
@onready var dossier_protections_header: Label = %DossierProtectionsHeader
@onready var dossier_protections_list_vbox: VBoxContainer = %DossierProtectionsListVBox
@onready var dossier_concepts_label: Label = %DossierConceptsLabel
@onready var pure_cli_checkbox: CheckBox = %PureCliCheckBox
@onready var launch_case_button: Button = %LaunchCaseButton

var _archive_data: Dictionary = {}
var _chapters: Array[Dictionary] = []
var _selected_chapter_num: int = 1
var _selected_case_id: String = ""
var _selected_case_dict: Dictionary = {}
var _case_extra_cache: Dictionary[String, Dictionary] = {} # cached story/protections from res://data/puzzles/*.toml


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_connect_signals()
	reload_archive()

	if launch_case_button != null and not launch_case_button.disabled:
		launch_case_button.grab_focus()
	else:
		back_to_title_button.grab_focus()


func _unhandled_key_input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	if not (event is InputEventKey):
		return
	var key_ev: InputEventKey = event
	if not key_ev.pressed or key_ev.echo:
		return
	if key_ev.keycode == KEY_ESCAPE:
		_on_back_pressed()
		get_viewport().set_input_as_handled()
	elif key_ev.keycode == KEY_ENTER or key_ev.keycode == KEY_KP_ENTER:
		if not launch_case_button.disabled:
			launch_selected_case()
			get_viewport().set_input_as_handled()


func reload_archive() -> void:
	var loaded: Dictionary = {}
	var director: Node = _get_game_director()
	var bridge: Node = director.call("ensure_bridge") as Node if (director != null and director.has_method(&"ensure_bridge")) else null

	if bridge != null and bridge.has_method(&"list_puzzle_chapters_json"):
		var data_dir: String = director.call("get_data_dir") if director != null else ProjectSettings.globalize_path("res://data")
		var save_dir: String = director.call("get_save_dir") if director != null else OS.get_user_data_dir().path_join("saves")
		var raw: String = str(bridge.call("list_puzzle_chapters_json", data_dir, save_dir))
		var parsed: Variant = JSON.parse_string(raw)
		if parsed is Dictionary and not (parsed as Dictionary).is_empty():
			loaded = parsed as Dictionary

	if loaded.is_empty():
		loaded = _scan_puzzles_fallback()

	load_archive_data(loaded)


func load_archive_data(archive: Dictionary) -> void:
	_archive_data = archive.duplicate(true)
	_chapters.clear()
	var raw_chapters: Variant = _archive_data.get("chapters", [])
	if raw_chapters is Array:
		for item: Variant in raw_chapters:
			if item is Dictionary:
				_chapters.append((item as Dictionary).duplicate(true))

	var total_cases: int = int(_archive_data.get("total_cases", _count_total_cases()))
	var completed_cases: int = int(_archive_data.get("completed_cases", 0))
	var total_stars: int = int(_archive_data.get("total_stars", 0))
	var max_stars: int = int(_archive_data.get("max_stars", total_cases * 3))
	completed_progress_label.text = "已完成 %d / %d 关" % [completed_cases, total_cases]
	stars_progress_label.text = "★ %d / %d" % [total_stars, max_stars]

	if not _chapters.is_empty():
		var found_selected: bool = false
		for ch: Dictionary in _chapters:
			if int(ch.get("chapter", 0)) == _selected_chapter_num:
				found_selected = true
				break
		if not found_selected:
			_selected_chapter_num = int(_chapters[0].get("chapter", 1))

	_rebuild_chapter_tabs()
	_rebuild_cases_list()


func select_chapter(chapter_num: int) -> void:
	_selected_chapter_num = chapter_num
	_rebuild_chapter_tabs()
	_rebuild_cases_list()


func select_case(case_id: String) -> void:
	_selected_case_id = case_id
	_selected_case_dict = _find_case_dict(case_id)
	_rebuild_cases_list()
	_render_dossier()


func launch_selected_case() -> void:
	if _selected_case_id.is_empty():
		return
	var cli_mode: bool = pure_cli_checkbox.button_pressed
	_play_sfx(&"play_card_play")
	case_launch_requested.emit(_selected_case_id, cli_mode)
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"start_puzzle_case"):
		director.call("start_puzzle_case", _selected_case_id, cli_mode)


func get_chapter_count() -> int:
	return _chapters.size()


func get_total_case_count() -> int:
	return _count_total_cases()


func get_visible_case_count() -> int:
	return cases_list_vbox.get_child_count() if cases_list_vbox != null else 0


func get_selected_case_id() -> String:
	return _selected_case_id


func _connect_signals() -> void:
	back_to_title_button.pressed.connect(_on_back_pressed)
	launch_case_button.pressed.connect(launch_selected_case)


func _on_back_pressed() -> void:
	_play_sfx(&"play_ui_click")
	back_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"goto_title"):
		director.call("goto_title")


func _rebuild_chapter_tabs() -> void:
	for child: Node in chapter_list_vbox.get_children():
		child.queue_free()

	for ch: Dictionary in _chapters:
		var ch_num: int = int(ch.get("chapter", 1))
		var ch_title: String = str(ch.get("title", "第 %d 章" % ch_num))
		var ch_sub: String = str(ch.get("subtitle", ""))
		var cases_val: Variant = ch.get("cases", [])
		var cases_arr: Array = cases_val if cases_val is Array else []
		var done_cnt: int = 0
		var star_sum: int = 0
		for item: Variant in cases_arr:
			if item is Dictionary:
				var c: Dictionary = item
				if bool(c.get("completed", false)):
					done_cnt += 1
				star_sum += int(c.get("best_stars", 0))

		var is_active: bool = (ch_num == _selected_chapter_num)
		var btn := Button.new()
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0.0, 74.0)
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		btn.add_theme_font_size_override("font_size", 12)
		btn.text = "%s (%d 关)\n%s  ·  已完成 %d/%d  ·  ★ %d/%d" % [
			ch_title,
			cases_arr.size(),
			ch_sub,
			done_cnt,
			cases_arr.size(),
			star_sum,
			cases_arr.size() * 3,
		]

		var sb: StyleBoxFlat = FuiThemeBuilder.make_box(
			Color("161c24") if is_active else Color("0f1318"),
			FuiThemeBuilder.ACCENT_ACTION if is_active else FuiThemeBuilder.BORDER_DEFAULT,
			1,
			12,
			8
		)
		sb.border_width_left = 4 if is_active else 2
		sb.border_color = FuiThemeBuilder.ACCENT_ACTION if is_active else FuiThemeBuilder.ACCENT_SYSTEM
		btn.add_theme_stylebox_override("normal", sb)
		var hover_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("19202a"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 12, 8)
		hover_sb.border_width_left = 4
		btn.add_theme_stylebox_override("hover", hover_sb)
		btn.add_theme_color_override("font_color", Color.WHITE if is_active else Color("cfd6e0"))
		btn.pressed.connect(_on_chapter_tab_pressed.bind(ch_num))
		chapter_list_vbox.add_child(btn)


func _on_chapter_tab_pressed(ch_num: int) -> void:
	_play_sfx(&"play_ui_click")
	select_chapter(ch_num)


func _rebuild_cases_list() -> void:
	for child: Node in cases_list_vbox.get_children():
		child.queue_free()

	var active_ch: Dictionary = _get_chapter_dict(_selected_chapter_num)
	if active_ch.is_empty():
		launch_case_button.disabled = true
		return

	var ch_num: int = int(active_ch.get("chapter", 1))
	selected_chapter_code_label.text = "02 // CHAPTER %02d CASES" % ch_num
	selected_chapter_title_label.text = str(active_ch.get("title", "第 %d 章" % ch_num))
	selected_chapter_subtitle_label.text = str(active_ch.get("subtitle", ""))

	var cases_val: Variant = active_ch.get("cases", [])
	var cases_arr: Array = cases_val if cases_val is Array else []
	var first_id: String = ""
	var selection_in_chapter: bool = false

	for item: Variant in cases_arr:
		if not (item is Dictionary):
			continue
		var c: Dictionary = item
		var cid: String = str(c.get("id", ""))
		if first_id.is_empty():
			first_id = cid
		if cid == _selected_case_id:
			selection_in_chapter = true
			_selected_case_dict = c

	if not selection_in_chapter:
		_selected_case_id = first_id
		_selected_case_dict = _find_case_dict(first_id)

	for item: Variant in cases_arr:
		if not (item is Dictionary):
			continue
		var c: Dictionary = item
		cases_list_vbox.add_child(_create_case_card(c))

	launch_case_button.disabled = _selected_case_id.is_empty()
	_render_dossier()


func _create_case_card(c: Dictionary) -> PanelContainer:
	var cid: String = str(c.get("id", ""))
	var ch_num: int = int(c.get("chapter", _selected_chapter_num))
	var ord_num: int = int(c.get("order", c.get("order_in_chapter", 1)))
	var title: String = str(c.get("title", cid))
	var origin: String = str(c.get("open_source_origin", ""))
	var par_steps: int = maxi(1, int(c.get("par_steps", 2)))
	var completed: bool = bool(c.get("completed", false))
	var best_stars: int = int(c.get("best_stars", 0))
	var pure_cli_cleared: bool = bool(c.get("pure_cli_cleared", false))
	var concepts_val: Variant = c.get("concepts", [])
	var concepts_arr: Array = concepts_val if concepts_val is Array else []
	var is_selected: bool = (cid == _selected_case_id)

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var accent: Color = FuiThemeBuilder.ACCENT_ACTION if is_selected else (FuiThemeBuilder.ACCENT_SYSTEM if completed else FuiThemeBuilder.BORDER_FOCUS)
	var bg: Color = Color("181d26") if is_selected else (Color("0f171c") if completed else Color("11151b"))
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(bg, accent, 1, 10, 8)
	sb.border_width_left = 4 if is_selected else 3
	sb.border_color = accent
	panel.add_theme_stylebox_override("panel", sb)

	var hbox := HBoxContainer.new()
	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_theme_constant_override("separation", 10)
	panel.add_child(hbox)

	var code_lbl := Label.new()
	code_lbl.text = "%d-%02d" % [ch_num, ord_num]
	code_lbl.custom_minimum_size = Vector2(40.0, 0.0)
	code_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	code_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	code_lbl.add_theme_font_size_override("font_size", 13)
	code_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION if is_selected else FuiThemeBuilder.ACCENT_SYSTEM)
	hbox.add_child(code_lbl)

	var body_vbox := VBoxContainer.new()
	body_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_vbox.add_theme_constant_override("separation", 3)
	hbox.add_child(body_vbox)

	var title_btn := Button.new()
	title_btn.text = title
	title_btn.flat = true
	title_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	title_btn.clip_text = true
	title_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_btn.add_theme_font_size_override("font_size", 13)
	title_btn.add_theme_color_override("font_color", Color.WHITE if is_selected else FuiThemeBuilder.TEXT_PRIMARY)
	title_btn.add_theme_color_override("font_hover_color", Color.WHITE)
	title_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	title_btn.pressed.connect(_on_case_card_pressed.bind(cid))
	body_vbox.add_child(title_btn)

	if not origin.is_empty():
		var origin_lbl := Label.new()
		origin_lbl.text = "开源原型：%s" % origin
		origin_lbl.clip_text = true
		origin_lbl.add_theme_font_size_override("font_size", 10)
		origin_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
		body_vbox.add_child(origin_lbl)

	if not concepts_arr.is_empty():
		var tag_parts: PackedStringArray = PackedStringArray()
		for item: Variant in concepts_arr:
			tag_parts.append("[%s]" % str(item))
		var tags_lbl := Label.new()
		tags_lbl.text = " ".join(tag_parts)
		tags_lbl.clip_text = true
		tags_lbl.add_theme_font_size_override("font_size", 9)
		tags_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		body_vbox.add_child(tags_lbl)

	var right_vbox := VBoxContainer.new()
	right_vbox.custom_minimum_size = Vector2(92.0, 0.0)
	right_vbox.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	right_vbox.add_theme_constant_override("separation", 2)
	hbox.add_child(right_vbox)

	var stars_lbl := Label.new()
	stars_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	stars_lbl.add_theme_font_size_override("font_size", 13)
	if completed:
		var filled_stars: String = "★".repeat(clampi(best_stars, 1, 3))
		var empty_stars: String = "☆".repeat(maxi(0, 3 - clampi(best_stars, 1, 3)))
		stars_lbl.text = filled_stars + empty_stars
		stars_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION if best_stars >= 3 else FuiThemeBuilder.ACCENT_SYSTEM)
	else:
		stars_lbl.text = "☆☆☆"
		stars_lbl.add_theme_color_override("font_color", Color("3d4654"))
	right_vbox.add_child(stars_lbl)

	var par_lbl := Label.new()
	par_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	par_lbl.add_theme_font_size_override("font_size", 10)
	par_lbl.text = ("★ CLI · PAR %d" % par_steps) if pure_cli_cleared else ("PAR %d 步" % par_steps)
	par_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION if pure_cli_cleared else FuiThemeBuilder.TEXT_MUTED)
	right_vbox.add_child(par_lbl)

	return panel


func _on_case_card_pressed(case_id: String) -> void:
	_play_sfx(&"play_ui_click")
	select_case(case_id)


func _render_dossier() -> void:
	if _selected_case_dict.is_empty():
		dossier_title_label.text = "请选择一个案例"
		dossier_par_label.text = "PAR: --"
		dossier_best_label.text = ""
		dossier_origin_body_label.text = ""
		dossier_story_body_label.text = ""
		dossier_concepts_label.text = ""
		return

	var cid: String = str(_selected_case_dict.get("id", ""))
	var extra: Dictionary = _load_case_extra_from_toml(cid)
	var title: String = str(_selected_case_dict.get("title", cid))
	var par_steps: int = maxi(1, int(_selected_case_dict.get("par_steps", 2)))
	var completed: bool = bool(_selected_case_dict.get("completed", false))
	var best_stars: int = int(_selected_case_dict.get("best_stars", 0))
	var best_steps: int = int(_selected_case_dict.get("best_steps", 0))
	var pure_cli: bool = bool(_selected_case_dict.get("pure_cli_cleared", false))
	var origin: String = str(_selected_case_dict.get("open_source_origin", extra.get("open_source_origin", ""))).strip_edges()
	var story: String = str(_selected_case_dict.get("real_world_story", extra.get("real_world_story", ""))).strip_edges()
	if story.is_empty():
		story = str(extra.get("enemy_dialogue", "在真实本地 Git 沙盒中完成本关拓扑目标。")).strip_edges()

	dossier_title_label.text = title
	dossier_par_label.text = "PAR 标准步数：%d 步" % par_steps
	if completed:
		var stars_txt: String = "★".repeat(clampi(best_stars, 1, 3)) + "☆".repeat(maxi(0, 3 - clampi(best_stars, 1, 3)))
		dossier_best_label.text = "%s · 最佳 %d 步%s" % [stars_txt, best_steps, " · ★CLI" if pure_cli else ""]
		dossier_best_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION if best_stars >= 3 else FuiThemeBuilder.ACCENT_SYSTEM)
	else:
		dossier_best_label.text = "尚未通关"
		dossier_best_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	dossier_origin_panel.visible = not origin.is_empty()
	dossier_origin_body_label.text = origin
	dossier_story_body_label.text = story

	for child: Node in dossier_protections_list_vbox.get_children():
		child.queue_free()
	var prots_val: Variant = _selected_case_dict.get("branch_protections", extra.get("branch_protections", []))
	var prots: Array = prots_val if prots_val is Array else []
	dossier_protections_panel.visible = not prots.is_empty()
	for p_item: Variant in prots:
		var rule_txt: String = str(p_item).strip_edges()
		if rule_txt.is_empty():
			continue
		var lbl := Label.new()
		lbl.text = "▪ %s" % rule_txt
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		lbl.add_theme_font_size_override("font_size", 11)
		lbl.add_theme_color_override("font_color", Color("ffd4da"))
		dossier_protections_list_vbox.add_child(lbl)

	var concepts_val: Variant = _selected_case_dict.get("concepts", extra.get("concepts", []))
	var concepts: Array = concepts_val if concepts_val is Array else []
	if not concepts.is_empty():
		var parts: PackedStringArray = PackedStringArray()
		for item: Variant in concepts:
			parts.append("[%s]" % str(item))
		dossier_concepts_label.text = "涉及指令与概念：%s" % " ".join(parts)
		dossier_concepts_label.visible = true
	else:
		dossier_concepts_label.visible = false


func _get_chapter_dict(ch_num: int) -> Dictionary:
	for ch: Dictionary in _chapters:
		if int(ch.get("chapter", 0)) == ch_num:
			return ch
	return _chapters[0] if not _chapters.is_empty() else {}


func _find_case_dict(case_id: String) -> Dictionary:
	for ch: Dictionary in _chapters:
		var cases_val: Variant = ch.get("cases", [])
		if cases_val is Array:
			for item: Variant in cases_val:
				if item is Dictionary and str((item as Dictionary).get("id", "")) == case_id:
					return item as Dictionary
	return {}


func _count_total_cases() -> int:
	var n: int = 0
	for ch: Dictionary in _chapters:
		var cases_val: Variant = ch.get("cases", [])
		if cases_val is Array:
			n += (cases_val as Array).size()
	return n


func _load_case_extra_from_toml(case_id: String) -> Dictionary:
	if _case_extra_cache.has(case_id):
		return _case_extra_cache[case_id]
	var path: String = "res://data/puzzles/%s.toml" % case_id
	var info: Dictionary = _parse_puzzle_toml_summary(path)
	_case_extra_cache[case_id] = info
	return info


func _scan_puzzles_fallback() -> Dictionary:
	var buckets: Dictionary[int, Array] = {1: [], 2: [], 3: [], 4: []}
	var dir: DirAccess = DirAccess.open("res://data/puzzles")
	if dir != null:
		dir.list_dir_begin()
		var fname: String = dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir() and fname.ends_with(".toml"):
				var info: Dictionary = _parse_puzzle_toml_summary("res://data/puzzles/" + fname)
				if not info.is_empty():
					var ch_num: int = clampi(int(info.get("chapter", 1)), 1, 4)
					(buckets[ch_num] as Array).append(info)
			fname = dir.get_next()
		dir.list_dir_end()

	var chapters_out: Array = []
	var total_cases: int = 0
	for ch_num: int in [1, 2, 3, 4]:
		var arr: Array = buckets[ch_num]
		arr.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var oa: int = int(a.get("order", 99))
			var ob: int = int(b.get("order", 99))
			if oa != ob:
				return oa < ob
			return str(a.get("id", "")) < str(b.get("id", ""))
		)
		total_cases += arr.size()
		var meta_titles: Array = CHAPTER_FALLBACK_TITLES.get(ch_num, ["第 %d 章" % ch_num, ""])
		chapters_out.append({
			"chapter": ch_num,
			"title": str(meta_titles[0]),
			"subtitle": str(meta_titles[1]),
			"cases": arr,
		})

	return {
		"total_cases": total_cases,
		"completed_cases": 0,
		"total_stars": 0,
		"max_stars": total_cases * 3,
		"chapters": chapters_out,
	}


func _parse_puzzle_toml_summary(res_path: String) -> Dictionary:
	var f: FileAccess = FileAccess.open(res_path, FileAccess.READ)
	if f == null:
		return {}
	var text: String = f.get_as_text()
	f.close()

	var section: String = ""
	var out: Dictionary = {
		"id": res_path.get_file().get_basename(),
		"chapter": 1,
		"order": 1,
		"title": res_path.get_file().get_basename(),
		"open_source_origin": "",
		"real_world_story": "",
		"enemy_dialogue": "",
		"par_steps": 2,
		"concepts": [],
		"branch_protections": [],
		"completed": false,
		"best_stars": 0,
		"best_steps": 0,
		"pure_cli_cleared": false,
	}

	var in_array_key: String = ""
	var array_buf: Array = []

	for raw_line: String in text.split("\n"):
		var line: String = raw_line.strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		if not in_array_key.is_empty():
			if line.begins_with("]"):
				out[in_array_key] = array_buf.duplicate()
				in_array_key = ""
				array_buf.clear()
			else:
				var cleaned: String = line.trim_suffix(",").strip_edges().trim_prefix("\"").trim_suffix("\"")
				if not cleaned.is_empty():
					array_buf.append(cleaned)
			continue
		if line.begins_with("["):
			section = line
			continue
		var eq: int = line.find("=")
		if eq <= 0:
			continue
		var key: String = line.left(eq).strip_edges()
		var val: String = line.substr(eq + 1).strip_edges()
		if section == "[meta]":
			if key == "id":
				out["id"] = val.trim_prefix("\"").trim_suffix("\"")
			elif key == "title":
				out["title"] = val.trim_prefix("\"").trim_suffix("\"")
			elif key == "enemy_dialogue":
				out["enemy_dialogue"] = val.trim_prefix("\"").trim_suffix("\"")
		elif section == "[puzzle]":
			if key == "chapter":
				out["chapter"] = int(val)
			elif key == "order_in_chapter":
				out["order"] = int(val)
			elif key == "par_steps":
				out["par_steps"] = int(val)
			elif key == "open_source_origin":
				out["open_source_origin"] = val.trim_prefix("\"").trim_suffix("\"")
			elif key == "real_world_story":
				out["real_world_story"] = val.trim_prefix("\"").trim_suffix("\"")
			elif key == "concepts" or key == "branch_protections":
				if val.begins_with("[") and val.ends_with("]"):
					var inner: String = val.trim_prefix("[").trim_suffix("]").strip_edges()
					var items: Array = []
					if not inner.is_empty():
						for part: String in inner.split(","):
							var p_clean: String = part.strip_edges().trim_prefix("\"").trim_suffix("\"")
							if not p_clean.is_empty():
								items.append(p_clean)
					out[key] = items
				elif val.begins_with("["):
					in_array_key = key
					array_buf.clear()

	return out


func _apply_fui_styling() -> void:
	top_bar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, Color.TRANSPARENT, 0, 16, 8))
	header_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	header_subtitle_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	completed_progress_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	stars_progress_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)

	chapters_index_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	selected_chapter_code_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	selected_chapter_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	selected_chapter_subtitle_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)

	dossier_index_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	dossier_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	dossier_par_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	dossier_concepts_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	var origin_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e161d"), Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.48), 1, 12, 8)
	origin_sb.border_width_left = 3
	origin_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	dossier_origin_panel.add_theme_stylebox_override("panel", origin_sb)
	dossier_origin_header.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	dossier_origin_body_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)

	var story_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 8)
	story_sb.border_width_left = 3
	story_sb.border_color = FuiThemeBuilder.TEXT_SECONDARY
	dossier_story_panel.add_theme_stylebox_override("panel", story_sb)
	dossier_story_header.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	dossier_story_body_label.add_theme_color_override("font_color", Color("cfd6e0"))

	var prot_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("181012"), Color(FuiThemeBuilder.ACCENT_DANGER, 0.52), 1, 12, 8)
	prot_sb.border_width_left = 3
	prot_sb.border_color = FuiThemeBuilder.ACCENT_DANGER
	dossier_protections_panel.add_theme_stylebox_override("panel", prot_sb)
	dossier_protections_header.add_theme_color_override("font_color", Color("ff808e"))

	launch_case_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	launch_case_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	launch_case_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	launch_case_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	launch_case_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	launch_case_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)


func _get_game_director() -> Node:
	return get_tree().root.get_node_or_null("GameDirector") if is_inside_tree() else null


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
