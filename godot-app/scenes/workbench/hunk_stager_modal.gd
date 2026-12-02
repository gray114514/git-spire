class_name HunkStagerModal
extends Control

## MODAL.02 // HUNK STAGER (`git add -p`) matching docs/git-spire-interactive-v3.svg.
## Renders 3px Instrument Cyan top bar, batch Select All / Clear controls, scrollable diff hunk cards
## with Y/N shortcuts, automatic dirty-secret/debug detection pill, live command preview, and
## Signal Cyan CTA emitting `hunks_submitted(rel_path, selected_indices)` + `closed()`.
## Zero idle _process() polling; strict GDScript 2.0 typing.

signal hunks_submitted(rel_path: String, selected_indices: PackedInt32Array)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.72)
const COL_PANEL_BG := Color("0d1014")
const COL_HEADER_BG := Color("11151b")
const COL_TOOLBAR_BG := Color("0f1319")
const COL_HUNK_SELECTED_BG := Color("0c1519")
const COL_HUNK_SELECTED_HDR := Color("0f2027")
const COL_HUNK_SKIPPED_BG := Color("101216")
const COL_HUNK_SKIPPED_HDR := Color("15181e")
const COL_ADD_LINE_BG := Color("0f252b")
const COL_DEL_LINE_BG := Color("211014")
const COL_WARN_LINE_BG := Color("1e1114")

const DIRTY_KEYWORDS: Array[String] = [
	"SECRET",
	"TOKEN",
	"API_KEY",
	"PASSWORD",
	"CONSOLE.LOG",
	"TODO",
	"FIXME",
	"DEBUG",
]

@onready var backdrop_rect: ColorRect = %BackdropRect
@onready var modal_frame: PanelContainer = %ModalFrame
@onready var header_panel: PanelContainer = %HeaderPanel
@onready var modal_index_label: Label = %ModalIndexLabel
@onready var file_name_label: Label = %FileNameLabel
@onready var hunk_summary_label: Label = %HunkSummaryLabel
@onready var close_button: Button = %CloseButton

@onready var toolbar_panel: PanelContainer = %ToolbarPanel
@onready var select_all_button: Button = %SelectAllButton
@onready var clear_all_button: Button = %ClearAllButton
@onready var hunk_list_vbox: VBoxContainer = %HunkListVBox

@onready var preview_strip_panel: PanelContainer = %PreviewStripPanel
@onready var preview_strip_label: Label = %PreviewStripLabel
@onready var footer_panel: PanelContainer = %FooterPanel
@onready var command_preview_label: Label = %CommandPreviewLabel
@onready var submit_button: Button = %SubmitButton

var _rel_path: String = ""
var _hunks: Array[Dictionary] = []
var _selected: Array[bool] = []
var _dirty_flags: Array[bool] = []
var _focused_hunk_idx: int = 0
var _ap_cost: int = 1
var _is_ready: bool = false
var _pending_diff_data: Dictionary = {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_connect_signals()
	_is_ready = true

	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		backdrop_rect.color = Color.TRANSPARENT
	else:
		backdrop_rect.color = COL_BACKDROP

	if not _pending_diff_data.is_empty():
		var data_copy: Dictionary = _pending_diff_data
		_pending_diff_data = {}
		load_diff_data(data_copy, _ap_cost)

	focus_default()


func focus_default() -> void:
	if not _is_ready:
		return
	if submit_button != null and not submit_button.disabled and submit_button.is_visible_in_tree():
		submit_button.grab_focus()
	elif select_all_button != null and select_all_button.is_visible_in_tree():
		select_all_button.grab_focus()
	elif close_button != null and close_button.is_visible_in_tree():
		close_button.grab_focus()


func on_escape_pressed() -> bool:
	_close_modal()
	return true


func _unhandled_key_input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	if not (event is InputEventKey):
		return
	var key_ev: InputEventKey = event
	if not key_ev.pressed or key_ev.echo:
		return

	match key_ev.keycode:
		KEY_ESCAPE:
			_close_modal()
			get_viewport().set_input_as_handled()
		KEY_Y:
			if not _hunks.is_empty():
				set_hunk_selected(_focused_hunk_idx, true)
				_focused_hunk_idx = mini(_hunks.size() - 1, _focused_hunk_idx + 1)
				_rebuild_hunk_cards()
				get_viewport().set_input_as_handled()
		KEY_N:
			if not _hunks.is_empty():
				set_hunk_selected(_focused_hunk_idx, false)
				_focused_hunk_idx = mini(_hunks.size() - 1, _focused_hunk_idx + 1)
				_rebuild_hunk_cards()
				get_viewport().set_input_as_handled()
		KEY_UP:
			if not _hunks.is_empty():
				_focused_hunk_idx = maxi(0, _focused_hunk_idx - 1)
				_rebuild_hunk_cards()
				get_viewport().set_input_as_handled()
		KEY_DOWN:
			if not _hunks.is_empty():
				_focused_hunk_idx = mini(_hunks.size() - 1, _focused_hunk_idx + 1)
				_rebuild_hunk_cards()
				get_viewport().set_input_as_handled()


func load_diff_data(diff_data: Dictionary, ap_cost: int = 1) -> void:
	_ap_cost = maxi(0, ap_cost)
	if not _is_ready:
		_pending_diff_data = diff_data.duplicate(true)
		return

	_rel_path = str(diff_data.get("path", "ui.ts"))
	_hunks.clear()
	_selected.clear()
	_dirty_flags.clear()
	_focused_hunk_idx = 0

	var raw_hunks_val: Variant = diff_data.get("hunks", [])
	if raw_hunks_val is Array:
		for item: Variant in raw_hunks_val:
			if item is Dictionary:
				var h: Dictionary = (item as Dictionary).duplicate(true)
				_hunks.append(h)
				var is_dirty: bool = _detect_dirty_hunk(h)
				_dirty_flags.append(is_dirty)
				# Clean hunks default selected; suspicious debug/secret hunks default skipped for safety.
				_selected.append(not is_dirty)

	file_name_label.text = _rel_path
	select_all_button.text = "全选 %d 块" % _hunks.size()
	_rebuild_hunk_cards()
	_refresh_summary()
	focus_default()


func set_hunk_selected(idx: int, selected: bool) -> void:
	if idx < 0 or idx >= _selected.size():
		return
	_selected[idx] = selected
	_focused_hunk_idx = idx
	_play_ui_click()
	_rebuild_hunk_cards()
	_refresh_summary()


func select_all() -> void:
	for i: int in range(_selected.size()):
		_selected[i] = true
	_play_ui_click()
	_rebuild_hunk_cards()
	_refresh_summary()


func clear_all() -> void:
	for i: int in range(_selected.size()):
		_selected[i] = false
	_play_ui_click()
	_rebuild_hunk_cards()
	_refresh_summary()


func get_selected_hunk_indices() -> PackedInt32Array:
	var out := PackedInt32Array()
	for i: int in range(_hunks.size()):
		if i < _selected.size() and _selected[i]:
			var hunk_idx: int = int(_hunks[i].get("index", i))
			out.append(hunk_idx)
	return out


func get_hunk_count() -> int:
	return _hunks.size()


func is_hunk_dirty(idx: int) -> bool:
	if idx < 0 or idx >= _dirty_flags.size():
		return false
	return _dirty_flags[idx]


func submit_selected() -> void:
	var indices: PackedInt32Array = get_selected_hunk_indices()
	if indices.is_empty():
		return
	_play_card_play()
	var path_out: String = _rel_path
	_pop_from_stack_or_free()
	hunks_submitted.emit(path_out, indices)


func _connect_signals() -> void:
	close_button.pressed.connect(_close_modal)
	select_all_button.pressed.connect(select_all)
	clear_all_button.pressed.connect(clear_all)
	submit_button.pressed.connect(submit_selected)


func _close_modal() -> void:
	_play_ui_click()
	_pop_from_stack_or_free()
	closed.emit()


func _pop_from_stack_or_free() -> void:
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()


func _detect_dirty_hunk(hunk: Dictionary) -> bool:
	var lines_val: Variant = hunk.get("lines", [])
	if not (lines_val is Array):
		return false
	for item: Variant in lines_val:
		if not (item is Dictionary):
			continue
		var ldict: Dictionary = item
		if str(ldict.get("kind", " ")) != "+":
			continue
		var upper: String = str(ldict.get("text", "")).to_upper()
		for kw: String in DIRTY_KEYWORDS:
			if upper.contains(kw):
				return true
	return false


func _rebuild_hunk_cards() -> void:
	for child: Node in hunk_list_vbox.get_children():
		child.queue_free()

	if _hunks.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "当前文件暂无可拆块暂存的工作区差异（可能已全部暂存或为干净文件）。"
		empty_lbl.add_theme_font_size_override("font_size", 12)
		empty_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		hunk_list_vbox.add_child(empty_lbl)
		return

	for i: int in range(_hunks.size()):
		hunk_list_vbox.add_child(_build_hunk_card(i, _hunks[i]))


func _build_hunk_card(idx: int, hunk: Dictionary) -> Control:
	var is_sel: bool = idx < _selected.size() and _selected[idx]
	var is_dirty: bool = idx < _dirty_flags.size() and _dirty_flags[idx]
	var is_focused: bool = (idx == _focused_hunk_idx)

	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var border_col: Color = FuiThemeBuilder.ACCENT_SYSTEM if is_sel else (
		FuiThemeBuilder.ACCENT_ACTION if is_focused else Color("2d3542")
	)
	var border_w: int = 2 if is_focused else 1
	var bg_col: Color = COL_HUNK_SELECTED_BG if is_sel else COL_HUNK_SKIPPED_BG
	card.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(bg_col, border_col, border_w, 0, 0))

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 0)
	card.add_child(root_vbox)

	# Header bar
	var hdr_panel := PanelContainer.new()
	hdr_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_panel.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(
			COL_HUNK_SELECTED_HDR if is_sel else COL_HUNK_SKIPPED_HDR,
			Color("1f3a44") if is_sel else Color("222832"),
			0,
			10,
			6
		)
	)
	root_vbox.add_child(hdr_panel)

	var hdr_hbox := HBoxContainer.new()
	hdr_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_hbox.add_theme_constant_override("separation", 8)
	hdr_panel.add_child(hdr_hbox)

	var check_btn := Button.new()
	check_btn.custom_minimum_size = Vector2(24, 22)
	check_btn.text = "✓" if is_sel else " "
	check_btn.add_theme_font_size_override("font_size", 12)
	if is_sel:
		check_btn.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM))
		check_btn.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("52d4e0"), Color.WHITE))
		check_btn.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
		check_btn.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	else:
		check_btn.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_CANVAS, FuiThemeBuilder.TEXT_MUTED, 1, 2, 0))
		check_btn.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	check_btn.pressed.connect(set_hunk_selected.bind(idx, not is_sel))
	hdr_hbox.add_child(check_btn)

	var header_text: String = str(hunk.get("header", "@@ HUNK #%d @@" % (idx + 1)))
	var hdr_lbl := Label.new()
	hdr_lbl.text = "%s   HUNK #%d" % [header_text, idx + 1]
	hdr_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_lbl.clip_text = true
	hdr_lbl.add_theme_font_size_override("font_size", 11)
	hdr_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM if is_sel else FuiThemeBuilder.TEXT_SECONDARY)
	hdr_hbox.add_child(hdr_lbl)

	if is_dirty:
		var warn_panel := PanelContainer.new()
		warn_panel.add_theme_stylebox_override(
			"panel",
			FuiThemeBuilder.make_box(Color("211014"), Color(FuiThemeBuilder.ACCENT_DANGER, 0.75), 1, 6, 2)
		)
		var warn_lbl := Label.new()
		warn_lbl.text = "! 含疑似密钥或调试日志"
		warn_lbl.add_theme_font_size_override("font_size", 10)
		warn_lbl.add_theme_color_override("font_color", Color("ff7381"))
		warn_panel.add_child(warn_lbl)
		hdr_hbox.add_child(warn_panel)

	var state_badge := PanelContainer.new()
	state_badge.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(
			Color("132c33") if is_sel else Color("14181f"),
			FuiThemeBuilder.ACCENT_SYSTEM if is_sel else Color("363f4d"),
			1,
			8,
			2
		)
	)
	var state_lbl := Label.new()
	state_lbl.text = "STAGED ✓" if is_sel else "SKIPPED"
	state_lbl.add_theme_font_size_override("font_size", 10)
	state_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM if is_sel else FuiThemeBuilder.TEXT_MUTED)
	state_badge.add_child(state_lbl)
	hdr_hbox.add_child(state_badge)

	var rule := ColorRect.new()
	rule.custom_minimum_size = Vector2(0, 1)
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rule.color = Color("1f3a44") if is_sel else Color("222832")
	root_vbox.add_child(rule)

	# Diff lines
	var body_margin := MarginContainer.new()
	body_margin.add_theme_constant_override("margin_left", 8)
	body_margin.add_theme_constant_override("margin_right", 8)
	body_margin.add_theme_constant_override("margin_top", 4)
	body_margin.add_theme_constant_override("margin_bottom", 6)
	root_vbox.add_child(body_margin)

	var lines_vbox := VBoxContainer.new()
	lines_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lines_vbox.add_theme_constant_override("separation", 1)
	body_margin.add_child(lines_vbox)

	var old_ln: int = int(hunk.get("old_start", 1))
	var new_ln: int = int(hunk.get("new_start", 1))
	var lines_val: Variant = hunk.get("lines", [])
	if lines_val is Array:
		for item: Variant in lines_val:
			if not (item is Dictionary):
				continue
			var ldict: Dictionary = item
			var kind: String = str(ldict.get("kind", " "))
			var text: String = str(ldict.get("text", ""))
			var display_ln: int = new_ln
			if kind == "-":
				display_ln = old_ln
				old_ln += 1
			elif kind == "+":
				display_ln = new_ln
				new_ln += 1
			else:
				display_ln = new_ln
				old_ln += 1
				new_ln += 1
			lines_vbox.add_child(_build_diff_line_row(display_ln, kind, text, is_sel, is_dirty))

	return card


func _build_diff_line_row(line_num: int, kind: String, text: String, hunk_selected: bool, is_dirty: bool) -> Control:
	var row_panel := PanelContainer.new()
	row_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var bg: Color = Color.TRANSPARENT
	var num_col: Color = Color("465060")
	var txt_col: Color = Color("6f7a8a")

	if kind == "+":
		if is_dirty and not hunk_selected:
			bg = COL_WARN_LINE_BG
			num_col = Color("ff7381")
			txt_col = Color("ff9ea8")
		else:
			bg = COL_ADD_LINE_BG if hunk_selected else Color("111b1e")
			num_col = FuiThemeBuilder.ACCENT_SYSTEM if hunk_selected else Color("4a7b82")
			txt_col = Color("8ce8f0") if hunk_selected else Color("6c8d92")
	elif kind == "-":
		bg = COL_DEL_LINE_BG if hunk_selected else Color("171012")
		num_col = Color("ff7381") if hunk_selected else Color("7d4950")
		txt_col = Color("ff9ea8") if hunk_selected else Color("855c61")

	row_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(bg, Color.TRANSPARENT, 0, 6, 1))

	var hbox := HBoxContainer.new()
	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_theme_constant_override("separation", 8)
	row_panel.add_child(hbox)

	var ln_lbl := Label.new()
	ln_lbl.custom_minimum_size = Vector2(30, 0)
	ln_lbl.text = str(line_num)
	ln_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	ln_lbl.add_theme_font_size_override("font_size", 11)
	ln_lbl.add_theme_color_override("font_color", num_col)
	hbox.add_child(ln_lbl)

	var prefix: String = kind if (kind == "+" or kind == "-") else " "
	var code_lbl := Label.new()
	code_lbl.text = "%s %s" % [prefix, text]
	code_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	code_lbl.clip_text = true
	code_lbl.add_theme_font_size_override("font_size", 12)
	code_lbl.add_theme_color_override("font_color", txt_col)
	hbox.add_child(code_lbl)

	return row_panel


func _refresh_summary() -> void:
	var sel_count: int = 0
	var add_lines: int = 0
	var del_lines: int = 0
	var dirty_selected: int = 0
	var dirty_skipped: int = 0
	var yn_tokens: PackedStringArray = PackedStringArray()

	for i: int in range(_hunks.size()):
		var is_sel: bool = i < _selected.size() and _selected[i]
		var is_dirty: bool = i < _dirty_flags.size() and _dirty_flags[i]
		yn_tokens.append("y" if is_sel else "n")
		if is_sel:
			sel_count += 1
			if is_dirty:
				dirty_selected += 1
			var lines_val: Variant = _hunks[i].get("lines", [])
			if lines_val is Array:
				for item: Variant in lines_val:
					if item is Dictionary:
						var k: String = str((item as Dictionary).get("kind", " "))
						if k == "+":
							add_lines += 1
						elif k == "-":
							del_lines += 1
		elif is_dirty:
			dirty_skipped += 1

	hunk_summary_label.text = "%d HUNKS · %d SELECTED (+%d -%d)" % [_hunks.size(), sel_count, add_lines, del_lines]
	var yn_str: String = ", ".join(yn_tokens)
	command_preview_label.text = "$ git add -p %s  (%s)" % [_rel_path, yn_str if not yn_str.is_empty() else "—"]

	if sel_count == 0:
		preview_strip_label.text = "尚未勾选任何代码块，请勾选至少 1 块后暂存。"
		preview_strip_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	elif dirty_selected > 0:
		preview_strip_label.text = "警告：已选中 %d 个含疑似密钥/调试日志的代码块，建议取消勾选以防污染提交！" % dirty_selected
		preview_strip_label.add_theme_color_override("font_color", Color("ff7381"))
	elif dirty_skipped > 0:
		preview_strip_label.text = "将把 %d 个干净代码块写入暂存区；%d 个疑似调试/密钥块保留在工作区，不会进入下次提交。" % [sel_count, dirty_skipped]
		preview_strip_label.add_theme_color_override("font_color", Color("cfd6e0"))
	else:
		preview_strip_label.text = "将把 %d 个代码块精准写入 Git Index 暂存区。" % sel_count
		preview_strip_label.add_theme_color_override("font_color", Color("cfd6e0"))

	submit_button.disabled = (sel_count == 0)
	if _ap_cost == 0:
		submit_button.text = "暂存已选 %d 块 · 0 AP ▸" % sel_count
	else:
		submit_button.text = "暂存已选 %d 块 · -%d AP ▸" % [sel_count, _ap_cost]


func _apply_fui_styling() -> void:
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_PANEL_BG, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	modal_frame.add_theme_stylebox_override("panel", frame_sb)

	header_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_HEADER_BG, Color.TRANSPARENT, 0, 16, 8))
	toolbar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_TOOLBAR_BG, Color.TRANSPARENT, 0, 16, 6))
	footer_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 16, 10))

	modal_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	hunk_summary_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	var strip_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_HEADER_BG, FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 8)
	strip_sb.border_width_left = 3
	strip_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	preview_strip_panel.add_theme_stylebox_override("panel", strip_sb)

	select_all_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("121c22"), Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.7), 1, 10, 4))
	select_all_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	submit_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM))
	submit_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("52d4e0"), Color.WHITE))
	submit_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM, Color.WHITE))
	submit_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	submit_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	submit_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)


func _play_ui_click() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_ui_click"):
		am.call("play_ui_click")


func _play_card_play() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_card_play"):
		am.call("play_card_play")
