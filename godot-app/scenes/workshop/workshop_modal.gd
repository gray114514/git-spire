class_name WorkshopModal
extends Control

## Phase 3 Custom Workshop & 3-Act Practice Encounter Browser Modal.
## Displays built-in Act 1 / Act 2 / Act 3 encounters (`list_all_encounters_json`)
## alongside external user TOML encounter packs (`scan_workshop_packs`),
## with act filtering, reload, Pure CLI toggle, and direct launch into BattleScene.

signal encounter_launch_requested(encounter_id: String, pure_cli_mode: bool)
signal workshop_launch_requested(toml_path: String, pure_cli_mode: bool)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)
const COL_PANEL_BG := Color("0d1014")
const COL_HEADER_BG := Color("11151b")

@onready var backdrop_rect: ColorRect = %BackdropRect
@onready var modal_frame: PanelContainer = %ModalFrame
@onready var header_panel: PanelContainer = %HeaderPanel
@onready var header_index_label: Label = %HeaderIndexLabel
@onready var header_title_label: Label = %HeaderTitleLabel
@onready var reload_button: Button = %ReloadButton
@onready var close_button: Button = %CloseButton
@onready var filter_bar_panel: PanelContainer = %FilterBarPanel
@onready var filter_all_button: Button = %FilterAllButton
@onready var filter_tutorial_button: Button = %FilterTutorialButton
@onready var filter_act1_button: Button = %FilterAct1Button
@onready var filter_act2_button: Button = %FilterAct2Button
@onready var filter_act3_button: Button = %FilterAct3Button
@onready var filter_workshop_button: Button = %FilterWorkshopButton
@onready var count_status_label: Label = %CountStatusLabel
@onready var encounter_list_vbox: VBoxContainer = %EncounterListVBox
@onready var footer_panel: PanelContainer = %FooterPanel
@onready var workshop_path_label: Label = %WorkshopPathLabel
@onready var pure_cli_checkbox: CheckBox = %PureCliCheckBox
@onready var launch_button: Button = %LaunchButton

var _builtin_encounters: Array[Dictionary] = []
var _workshop_packs: Array[Dictionary] = []
var _active_filter: String = "all" # "all" | "tutorial" | "act1" | "act2" | "act3" | "workshop"
var _selected_kind: String = "" # "builtin" | "workshop"
var _selected_id: String = ""
var _selected_path: String = ""
var _workshop_dir: String = ""
var _is_ready: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_workshop_dir = OS.get_user_data_dir().path_join("workshop")
	_apply_fui_styling()
	_connect_signals()
	_is_ready = true

	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		backdrop_rect.color = Color.TRANSPARENT
	else:
		backdrop_rect.color = COL_BACKDROP

	workshop_path_label.text = "WORKSHOP DIR: %s" % _workshop_dir
	reload_catalog()
	focus_default()


func focus_default() -> void:
	if not _is_ready:
		return
	if launch_button != null and not launch_button.disabled and launch_button.is_visible_in_tree():
		launch_button.grab_focus()
	elif close_button != null and close_button.is_visible_in_tree():
		close_button.grab_focus()


func on_escape_pressed() -> bool:
	_close_modal()
	return true


func set_filter(filter_name: String) -> void:
	_active_filter = filter_name
	filter_all_button.set_pressed_no_signal(filter_name == "all")
	filter_tutorial_button.set_pressed_no_signal(filter_name == "tutorial")
	filter_act1_button.set_pressed_no_signal(filter_name == "act1")
	filter_act2_button.set_pressed_no_signal(filter_name == "act2")
	filter_act3_button.set_pressed_no_signal(filter_name == "act3")
	filter_workshop_button.set_pressed_no_signal(filter_name == "workshop")
	_rebuild_list()

func load_catalog_data(encounters: Array, packs: Array) -> void:
	_builtin_encounters.clear()
	for item: Variant in encounters:
		if item is Dictionary:
			_builtin_encounters.append((item as Dictionary).duplicate(true))

	_workshop_packs.clear()
	for item: Variant in packs:
		if item is Dictionary:
			_workshop_packs.append((item as Dictionary).duplicate(true))

	if _is_ready:
		_rebuild_list()


func reload_catalog() -> void:
	var loaded_builtin: Array = []
	var loaded_packs: Array = []
	var director: Node = _get_game_director()
	var bridge: Node = director.call("ensure_bridge") as Node if (director != null and director.has_method(&"ensure_bridge")) else null

	if bridge != null and bridge.has_method(&"list_all_encounters_json"):
		var data_dir: String = ProjectSettings.globalize_path("res://data")
		var raw_enc: String = str(bridge.call("list_all_encounters_json", data_dir))
		var parsed_enc: Variant = JSON.parse_string(raw_enc)
		if parsed_enc is Array:
			loaded_builtin = parsed_enc as Array

	if loaded_builtin.is_empty():
		loaded_builtin = _scan_builtin_encounters_fallback()
	else:
		# Merge any Act 0 tutorial encounters if the bridge catalog only returned Acts 1-3.
		var has_tutorial: bool = false
		for item: Variant in loaded_builtin:
			if item is Dictionary and int((item as Dictionary).get("act", 1)) == 0:
				has_tutorial = true
				break
		if not has_tutorial:
			var fallback_all: Array = _scan_builtin_encounters_fallback()
			var tuts: Array = []
			for fb: Variant in fallback_all:
				if fb is Dictionary and int((fb as Dictionary).get("act", 1)) == 0:
					tuts.append(fb)
			if not tuts.is_empty():
				loaded_builtin = tuts + loaded_builtin
	if bridge != null and bridge.has_method(&"scan_workshop_packs"):
		var raw_packs: String = str(bridge.call("scan_workshop_packs", _workshop_dir))
		var parsed_packs: Variant = JSON.parse_string(raw_packs)
		if parsed_packs is Array:
			loaded_packs = parsed_packs as Array
	else:
		loaded_packs = _scan_workshop_dir_fallback(_workshop_dir)

	load_catalog_data(loaded_builtin, loaded_packs)


func get_visible_entry_count() -> int:
	return encounter_list_vbox.get_child_count() if encounter_list_vbox != null else 0


func get_builtin_count() -> int:
	return _builtin_encounters.size()


func get_workshop_pack_count() -> int:
	return _workshop_packs.size()


func get_selected_id() -> String:
	return _selected_id


func launch_selected() -> void:
	if _selected_kind.is_empty():
		return
	var cli_mode: bool = pure_cli_checkbox.button_pressed
	var director: Node = _get_game_director()
	if _selected_kind == "workshop":
		workshop_launch_requested.emit(_selected_path, cli_mode)
		if director != null and director.has_method(&"start_workshop_encounter"):
			var seed_val: int = int(Time.get_unix_time_from_system()) & 0x7FFFFFFF
			_close_modal()
			director.call("start_workshop_encounter", _selected_path, seed_val, cli_mode)
			return
	else:
		encounter_launch_requested.emit(_selected_id, cli_mode)
		var is_tutorial_entry: bool = _selected_id.begins_with("tut_")
		if is_tutorial_entry and director != null and director.has_method(&"start_tutorial_lesson"):
			_close_modal()
			director.call("start_tutorial_lesson", _selected_id)
			return
		if director != null and director.has_method(&"start_practice_encounter"):
			var seed_val: int = int(Time.get_unix_time_from_system()) & 0x7FFFFFFF
			_close_modal()
			director.call("start_practice_encounter", _selected_id, seed_val, cli_mode)
			return
		elif director != null and director.has_method(&"start_quick_drill"):
			_close_modal()
			director.call("start_quick_drill", _selected_id, 20261203)
			return
	_close_modal()


func _connect_signals() -> void:
	reload_button.pressed.connect(_on_reload_pressed)
	close_button.pressed.connect(_close_modal)
	launch_button.pressed.connect(_on_launch_pressed)
	filter_all_button.pressed.connect(set_filter.bind("all"))
	filter_tutorial_button.pressed.connect(set_filter.bind("tutorial"))
	filter_act1_button.pressed.connect(set_filter.bind("act1"))
	filter_act2_button.pressed.connect(set_filter.bind("act2"))
	filter_act3_button.pressed.connect(set_filter.bind("act3"))
	filter_workshop_button.pressed.connect(set_filter.bind("workshop"))


func _on_reload_pressed() -> void:
	_play_sfx(&"play_ui_click")
	reload_catalog()


func _on_launch_pressed() -> void:
	_play_sfx(&"play_card_play")
	launch_selected()


func _rebuild_list() -> void:
	for child: Node in encounter_list_vbox.get_children():
		child.queue_free()

	var rows_added: int = 0
	var first_kind: String = ""
	var first_id: String = ""
	var first_path: String = ""
	var selection_still_visible: bool = false

	if _active_filter != "workshop":
		for enc: Dictionary in _builtin_encounters:
			var act_num: int = int(enc.get("act", 1))
			if _active_filter == "tutorial" and act_num != 0:
				continue
			if _active_filter == "act1" and act_num != 1:
				continue
			if _active_filter == "act2" and act_num != 2:
				continue
			if _active_filter == "act3" and act_num != 3:
				continue
			var eid: String = str(enc.get("id", ""))
			if first_id.is_empty():
				first_kind = "builtin"
				first_id = eid
				first_path = ""
			if _selected_kind == "builtin" and _selected_id == eid:
				selection_still_visible = true
			encounter_list_vbox.add_child(_create_builtin_row(enc))
			rows_added += 1

	if _active_filter == "all" or _active_filter == "workshop":
		for pack: Dictionary in _workshop_packs:
			var enc_entries_val: Variant = pack.get("encounters", [])
			if enc_entries_val is Array and not (enc_entries_val as Array).is_empty():
				var pack_title: String = str(pack.get("title", pack.get("id", "Workshop")))
				var pack_author: String = str(pack.get("author", "Community"))
				for entry_val: Variant in (enc_entries_val as Array):
					if not (entry_val is Dictionary):
						continue
					var entry: Dictionary = entry_val as Dictionary
					var tpath: String = str(entry.get("toml_path", pack.get("source_path", "")))
					var eid: String = str(entry.get("id", tpath.get_file().get_basename()))
					if first_id.is_empty():
						first_kind = "workshop"
						first_id = eid
						first_path = tpath
					if _selected_kind == "workshop" and _selected_path == tpath:
						selection_still_visible = true
					encounter_list_vbox.add_child(_create_workshop_entry_row(entry, pack_title, pack_author))
					rows_added += 1
			else:
				var spath: String = str(pack.get("source_path", ""))
				var pid: String = str(pack.get("id", spath.get_file()))
				if first_id.is_empty():
					first_kind = "workshop"
					first_id = pid
					first_path = spath
				if _selected_kind == "workshop" and _selected_path == spath:
					selection_still_visible = true
				encounter_list_vbox.add_child(_create_workshop_row(pack))
				rows_added += 1
	if rows_added == 0:
		var empty_panel := PanelContainer.new()
		empty_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		empty_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 14, 12))
		var empty_lbl := Label.new()
		if _active_filter == "workshop":
			empty_lbl.text = "尚未在 %s 发现自定义 .toml 关卡包。\n参考 docs/workshop-guide.md 放入自定义关卡后点击「重新扫描」。" % _workshop_dir
		else:
			empty_lbl.text = "当前筛选条件下暂无可用关卡。"
		empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty_lbl.add_theme_font_size_override("font_size", 12)
		empty_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
		empty_panel.add_child(empty_lbl)
		encounter_list_vbox.add_child(empty_panel)
		_selected_kind = ""
		_selected_id = ""
		_selected_path = ""
		launch_button.disabled = true
	else:
		if not selection_still_visible:
			_selected_kind = first_kind
			_selected_id = first_id
			_selected_path = first_path
		launch_button.disabled = _selected_id.is_empty()

	count_status_label.text = "%d BUILT-IN · %d CUSTOM PACKS" % [_builtin_encounters.size(), _workshop_packs.size()]
	_refresh_row_highlights()


func _create_builtin_row(enc: Dictionary) -> PanelContainer:
	var eid: String = str(enc.get("id", ""))
	var act_num: int = int(enc.get("act", 1))
	var kind: String = str(enc.get("kind", "battle")).to_upper()
	var title: String = str(enc.get("title", eid))
	var enemy_name: String = str(enc.get("enemy_name", ""))
	var par_turns: int = int(enc.get("par_turns", 4))

	var accent: Color = FuiThemeBuilder.ACCENT_SYSTEM if act_num == 0 else (
		FuiThemeBuilder.ACCENT_DANGER if kind == "BOSS" else (
			FuiThemeBuilder.ACCENT_ACTION if kind == "ELITE" else FuiThemeBuilder.ACCENT_SYSTEM
		)
	)

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.set_meta("entry_kind", "builtin")
	panel.set_meta("entry_id", eid)
	panel.set_meta("entry_path", "")
	panel.set_meta("accent", accent)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 10)
	panel.add_child(hbox)

	var tag_lbl := Label.new()
	tag_lbl.custom_minimum_size = Vector2(98, 0)
	tag_lbl.text = "TUTORIAL // %s" % kind if act_num == 0 else ("ACT.%d // %s" % [act_num, kind])
	tag_lbl.add_theme_font_size_override("font_size", 10)
	tag_lbl.add_theme_color_override("font_color", accent)
	hbox.add_child(tag_lbl)

	var title_btn := Button.new()
	title_btn.flat = true
	title_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	title_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_btn.clip_text = true
	title_btn.text = "%s   [%s]" % [title, eid]
	title_btn.add_theme_font_size_override("font_size", 12)
	title_btn.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	title_btn.pressed.connect(_select_entry.bind("builtin", eid, ""))
	hbox.add_child(title_btn)

	var meta_lbl := Label.new()
	meta_lbl.custom_minimum_size = Vector2(170, 0)
	meta_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	meta_lbl.clip_text = true
	meta_lbl.text = "%s · PAR %dT" % [enemy_name, par_turns]
	meta_lbl.add_theme_font_size_override("font_size", 11)
	meta_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	hbox.add_child(meta_lbl)

	return panel


func _create_workshop_row(pack: Dictionary) -> PanelContainer:
	var pid: String = str(pack.get("id", "custom_pack"))
	var title: String = str(pack.get("title", pid))
	var author: String = str(pack.get("author", "Community"))
	var enc_count: int = int(pack.get("encounter_count", 1))
	var source_path: String = str(pack.get("source_path", ""))

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.set_meta("entry_kind", "workshop")
	panel.set_meta("entry_id", pid)
	panel.set_meta("entry_path", source_path)
	panel.set_meta("accent", FuiThemeBuilder.ACCENT_ACTION)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 10)
	panel.add_child(hbox)

	var tag_lbl := Label.new()
	tag_lbl.custom_minimum_size = Vector2(98, 0)
	tag_lbl.text = "CUSTOM // TOML"
	tag_lbl.add_theme_font_size_override("font_size", 10)
	tag_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	hbox.add_child(tag_lbl)

	var title_btn := Button.new()
	title_btn.flat = true
	title_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	title_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_btn.clip_text = true
	title_btn.text = "%s  (%d 关)" % [title, enc_count]
	title_btn.add_theme_font_size_override("font_size", 12)
	title_btn.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	title_btn.pressed.connect(_select_entry.bind("workshop", pid, source_path))
	hbox.add_child(title_btn)

	var author_lbl := Label.new()
	author_lbl.custom_minimum_size = Vector2(170, 0)
	author_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	author_lbl.clip_text = true
	author_lbl.text = "BY %s" % author
	author_lbl.add_theme_font_size_override("font_size", 11)
	author_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	hbox.add_child(author_lbl)

	return panel


func _create_workshop_entry_row(entry: Dictionary, pack_title: String, pack_author: String) -> PanelContainer:
	var eid: String = str(entry.get("id", "custom"))
	var title: String = str(entry.get("title", eid))
	var toml_path: String = str(entry.get("toml_path", ""))
	var par_turns: int = int(entry.get("par_turns", 4))

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.set_meta("entry_kind", "workshop")
	panel.set_meta("entry_id", eid)
	panel.set_meta("entry_path", toml_path)
	panel.set_meta("accent", FuiThemeBuilder.ACCENT_ACTION)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 10)
	panel.add_child(hbox)

	var tag_lbl := Label.new()
	tag_lbl.custom_minimum_size = Vector2(98, 0)
	tag_lbl.text = "CUSTOM // TOML"
	tag_lbl.add_theme_font_size_override("font_size", 10)
	tag_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	hbox.add_child(tag_lbl)

	var title_btn := Button.new()
	title_btn.flat = true
	title_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	title_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_btn.clip_text = true
	title_btn.text = "%s  [%s]" % [title, pack_title]
	title_btn.add_theme_font_size_override("font_size", 12)
	title_btn.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	title_btn.pressed.connect(_select_entry.bind("workshop", eid, toml_path))
	hbox.add_child(title_btn)

	var author_lbl := Label.new()
	author_lbl.custom_minimum_size = Vector2(170, 0)
	author_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	author_lbl.clip_text = true
	author_lbl.text = "%s · PAR %dT" % [pack_author, par_turns]
	author_lbl.add_theme_font_size_override("font_size", 11)
	author_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	hbox.add_child(author_lbl)

	return panel

func _select_entry(kind: String, entry_id: String, source_path: String) -> void:
	_play_sfx(&"play_ui_click")
	_selected_kind = kind
	_selected_id = entry_id
	_selected_path = source_path
	launch_button.disabled = false
	_refresh_row_highlights()


func _refresh_row_highlights() -> void:
	for child: Node in encounter_list_vbox.get_children():
		if not (child is PanelContainer) or not child.has_meta("entry_id"):
			continue
		var row: PanelContainer = child as PanelContainer
		var rk: String = str(row.get_meta("entry_kind"))
		var rid: String = str(row.get_meta("entry_id"))
		var rpath: String = str(row.get_meta("entry_path"))
		var accent: Color = row.get_meta("accent") as Color
		var is_sel: bool = (
			rk == _selected_kind
			and ((rk == "workshop" and rpath == _selected_path) or (rk == "builtin" and rid == _selected_id))
		)
		var bg: Color = Color("171d26") if is_sel else FuiThemeBuilder.SURFACE_CARD
		var border: Color = FuiThemeBuilder.ACCENT_ACTION if is_sel else FuiThemeBuilder.BORDER_DEFAULT
		var sb: StyleBoxFlat = FuiThemeBuilder.make_box(bg, border, 1, 10, 6)
		sb.border_width_left = 3
		sb.border_color = FuiThemeBuilder.ACCENT_ACTION if is_sel else accent
		row.add_theme_stylebox_override("panel", sb)


func _scan_builtin_encounters_fallback() -> Array:
	var out: Array = []
	var enc_dir: String = "res://data/encounters"
	var files: PackedStringArray = DirAccess.get_files_at(enc_dir)
	var sorted_files: Array[String] = []
	for f: String in files:
		if f.ends_with(".toml"):
			sorted_files.append(f)
	sorted_files.sort()

	for fname: String in sorted_files:
		var full: String = enc_dir.path_join(fname)
		var meta: Dictionary = _parse_minimal_toml_meta(full)
		if not meta.is_empty():
			out.append(meta)
	return out


func _scan_workshop_dir_fallback(dir_path: String) -> Array:
	var out: Array = []
	if not DirAccess.dir_exists_absolute(dir_path):
		return out
	var files: PackedStringArray = DirAccess.get_files_at(dir_path)
	for f: String in files:
		if f.ends_with(".toml"):
			var full: String = dir_path.path_join(f)
			var meta: Dictionary = _parse_minimal_toml_meta(full)
			out.append({
				"id": str(meta.get("id", f.get_basename())),
				"title": str(meta.get("title", f.get_basename())),
				"author": "Local Workshop",
				"encounter_count": 1,
				"encounter_ids": [str(meta.get("id", f.get_basename()))],
				"source_path": full,
			})
	return out


func _parse_minimal_toml_meta(file_path: String) -> Dictionary:
	if not FileAccess.file_exists(file_path):
		return {}
	var text: String = FileAccess.get_file_as_string(file_path)
	var meta: Dictionary = {
		"id": file_path.get_file().get_basename(),
		"act": 1,
		"kind": "battle",
		"title": file_path.get_file().get_basename(),
		"enemy_name": "Git Anomaly",
		"par_turns": 4,
	}
	var in_meta: bool = false
	for raw_line: String in text.split("\n"):
		var line: String = raw_line.strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		if line.begins_with("["):
			in_meta = (line == "[meta]")
			continue
		if not in_meta:
			continue
		var eq: int = line.find("=")
		if eq <= 0:
			continue
		var k: String = line.left(eq).strip_edges()
		var v: String = line.substr(eq + 1).strip_edges()
		if v.begins_with("\"") and v.ends_with("\"") and v.length() >= 2:
			v = v.substr(1, v.length() - 2)
		match k:
			"id", "kind", "title", "enemy_name":
				meta[k] = v
			"act", "par_turns":
				if v.is_valid_int():
					meta[k] = int(v)
	return meta


func _close_modal() -> void:
	_play_sfx(&"play_ui_click")
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()
	closed.emit()


func _apply_fui_styling() -> void:
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_PANEL_BG, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	modal_frame.add_theme_stylebox_override("panel", frame_sb)

	header_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_HEADER_BG, Color.TRANSPARENT, 0, 16, 8))
	filter_bar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("0e1218"), Color.TRANSPARENT, 0, 16, 8))
	footer_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 16, 8))

	header_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	count_status_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	workshop_path_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	launch_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	launch_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	launch_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	launch_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	for btn: Button in [filter_all_button, filter_tutorial_button, filter_act1_button, filter_act2_button, filter_act3_button, filter_workshop_button]:
		btn.add_theme_stylebox_override("pressed", FuiThemeBuilder.make_box(Color("121e24"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 8, 4))
		btn.add_theme_color_override("font_pressed_color", FuiThemeBuilder.ACCENT_SYSTEM)


func _get_game_director() -> Node:
	return get_tree().root.get_node_or_null("GameDirector") if is_inside_tree() else null


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
