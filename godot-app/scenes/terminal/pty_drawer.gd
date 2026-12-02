class_name PtyDrawer
extends PanelContainer

## Expanded Real PTY Console Drawer + 0ms In-Memory Tab Completion Popover
## matching docs/git-spire-pty-v3.svg.
## Strict 0px FUI container, matte carbon surfaces, zero idle _process() polling.

signal macro_requested(cmd: String)
signal collapse_requested()
signal completion_accepted(insert_text: String)

const QUICK_MACROS: Array[Dictionary] = [
	{"cmd": "git status -sb", "accent": false},
	{"cmd": "git diff --stat", "accent": false},
	{"cmd": "git reflog -n 5", "accent": false},
	{"cmd": "git rebase --continue", "accent": true},
]

const MAX_COMPLETION_ROWS: int = 6

var _header_label: Label = null
var _pty_mode_button: Button = null
var _card_mode_button: Button = null
var _collapse_button: Button = null
var _output_log: RichTextLabel = null
var _footer_label: Label = null
var _macro_vbox: VBoxContainer = null

var _completion_popup: PanelContainer = null
var _completion_header_label: Label = null
var _completion_rows_vbox: VBoxContainer = null
var _completion_items: Array[Dictionary] = []
var _completion_selected_idx: int = 0
var _completion_row_buttons: Array[Button] = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	var outer_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0b0e12"), Color("2a3340"), 1, 0, 0)
	outer_sb.border_width_top = 2
	outer_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	add_theme_stylebox_override("panel", outer_sb)

	_build_ui()


func _build_ui() -> void:
	var root_vbox := VBoxContainer.new()
	root_vbox.name = "PtyRootVBox"
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 0)
	add_child(root_vbox)

	# 1. Header Strip (h=32)
	var header_panel := PanelContainer.new()
	header_panel.custom_minimum_size = Vector2(0.0, 32.0)
	header_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_panel.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(Color("10141a"), Color.TRANSPARENT, 0, 10, 4)
	)
	root_vbox.add_child(header_panel)

	var header_hbox := HBoxContainer.new()
	header_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_hbox.add_theme_constant_override("separation", 6)
	header_panel.add_child(header_hbox)

	var status_dot := ColorRect.new()
	status_dot.custom_minimum_size = Vector2(7.0, 7.0)
	status_dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	status_dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_dot.color = FuiThemeBuilder.ACCENT_SYSTEM
	header_hbox.add_child(status_dot)

	_header_label = Label.new()
	_header_label.text = "04 // REAL PTY CONSOLE · PORTABLE-PTY + VT100"
	_header_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header_label.clip_text = true
	_header_label.add_theme_font_size_override("font_size", 10)
	_header_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	header_hbox.add_child(_header_label)

	_pty_mode_button = Button.new()
	_pty_mode_button.text = "● PTY 终端"
	_pty_mode_button.custom_minimum_size = Vector2(82.0, 22.0)
	_pty_mode_button.add_theme_font_size_override("font_size", 10)
	_pty_mode_button.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_box(Color("122128"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 8, 2)
	)
	_pty_mode_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	header_hbox.add_child(_pty_mode_button)

	_card_mode_button = Button.new()
	_card_mode_button.text = "手牌扇面"
	_card_mode_button.custom_minimum_size = Vector2(72.0, 22.0)
	_card_mode_button.add_theme_font_size_override("font_size", 10)
	_card_mode_button.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 8, 2)
	)
	_card_mode_button.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	_card_mode_button.pressed.connect(func() -> void: collapse_requested.emit())
	header_hbox.add_child(_card_mode_button)

	_collapse_button = Button.new()
	_collapse_button.text = "[ ` ] 收起 ▾"
	_collapse_button.custom_minimum_size = Vector2(80.0, 22.0)
	_collapse_button.add_theme_font_size_override("font_size", 10)
	_collapse_button.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_FOCUS, 1, 8, 2)
	)
	_collapse_button.pressed.connect(func() -> void: collapse_requested.emit())
	header_hbox.add_child(_collapse_button)

	var header_rule := ColorRect.new()
	header_rule.custom_minimum_size = Vector2(0.0, 1.0)
	header_rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header_rule.color = Color("222832")
	root_vbox.add_child(header_rule)

	# 2. Main Split Body: Left Output Buffer (with floating Tab completion overlay) + Right Quick Macro Sidebar
	var body_hbox := HBoxContainer.new()
	body_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_hbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_hbox.add_theme_constant_override("separation", 0)
	root_vbox.add_child(body_hbox)

	var output_stage := Control.new()
	output_stage.name = "OutputStage"
	output_stage.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	output_stage.size_flags_vertical = Control.SIZE_EXPAND_FILL
	output_stage.clip_contents = true
	body_hbox.add_child(output_stage)

	_output_log = RichTextLabel.new()
	_output_log.name = "PtyOutputLog"
	_output_log.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_output_log.bbcode_enabled = true
	_output_log.scroll_following = true
	_output_log.selection_enabled = true
	_output_log.focus_mode = Control.FOCUS_CLICK
	_output_log.add_theme_font_size_override("normal_font_size", 12)
	_output_log.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 10, 6)
	)
	output_stage.add_child(_output_log)

	# Floating Tab Completion Popover anchored cleanly inside the right side of output_stage
	_completion_popup = PanelContainer.new()
	_completion_popup.name = "CompletionPopover"
	_completion_popup.visible = false
	_completion_popup.z_index = 25
	_completion_popup.mouse_filter = Control.MOUSE_FILTER_STOP
	_completion_popup.anchor_left = 0.25
	_completion_popup.anchor_right = 1.0
	_completion_popup.anchor_top = 0.0
	_completion_popup.anchor_bottom = 1.0
	_completion_popup.offset_left = 4.0
	_completion_popup.offset_top = 4.0
	_completion_popup.offset_right = -6.0
	_completion_popup.offset_bottom = -4.0
	_completion_popup.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(Color("12161d"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 0, 0)
	)
	output_stage.add_child(_completion_popup)

	var comp_vbox := VBoxContainer.new()
	comp_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	comp_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	comp_vbox.add_theme_constant_override("separation", 0)
	_completion_popup.add_child(comp_vbox)

	var comp_hdr := PanelContainer.new()
	comp_hdr.custom_minimum_size = Vector2(0.0, 22.0)
	comp_hdr.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(Color("0d131a"), Color.TRANSPARENT, 0, 8, 2)
	)
	comp_vbox.add_child(comp_hdr)

	var comp_hdr_hbox := HBoxContainer.new()
	comp_hdr.add_child(comp_hdr_hbox)

	_completion_header_label = Label.new()
	_completion_header_label.text = "TAB COMPLETION // GIX IN-MEMORY"
	_completion_header_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_completion_header_label.clip_text = true
	_completion_header_label.add_theme_font_size_override("font_size", 9)
	_completion_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	comp_hdr_hbox.add_child(_completion_header_label)

	var comp_hint := Label.new()
	comp_hint.text = "↑↓ 选择 · TAB 确认"
	comp_hint.add_theme_font_size_override("font_size", 9)
	comp_hint.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	comp_hdr_hbox.add_child(comp_hint)

	var comp_rule := ColorRect.new()
	comp_rule.custom_minimum_size = Vector2(0.0, 1.0)
	comp_rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	comp_rule.color = Color("222a36")
	comp_vbox.add_child(comp_rule)

	var comp_scroll := ScrollContainer.new()
	comp_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	comp_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	comp_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	comp_vbox.add_child(comp_scroll)

	_completion_rows_vbox = VBoxContainer.new()
	_completion_rows_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_completion_rows_vbox.add_theme_constant_override("separation", 1)
	comp_scroll.add_child(_completion_rows_vbox)

	# Vertical divider between terminal output and quick macro sidebar
	var body_sep := ColorRect.new()
	body_sep.custom_minimum_size = Vector2(1.0, 0.0)
	body_sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body_sep.color = Color("222832")
	body_hbox.add_child(body_sep)

	# Right Quick Macro Sidebar (w=156)
	var macro_panel := PanelContainer.new()
	macro_panel.custom_minimum_size = Vector2(156.0, 0.0)
	macro_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	macro_panel.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(Color("10141a"), Color.TRANSPARENT, 0, 8, 6)
	)
	body_hbox.add_child(macro_panel)

	var macro_scroll := ScrollContainer.new()
	macro_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	macro_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	macro_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	macro_panel.add_child(macro_scroll)

	_macro_vbox = VBoxContainer.new()
	_macro_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_macro_vbox.add_theme_constant_override("separation", 4)
	macro_scroll.add_child(_macro_vbox)

	var macro_hdr := Label.new()
	macro_hdr.text = "QUICK MACRO"
	macro_hdr.add_theme_font_size_override("font_size", 9)
	macro_hdr.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	_macro_vbox.add_child(macro_hdr)

	for spec: Dictionary in QUICK_MACROS:
		var cmd: String = str(spec.get("cmd", ""))
		var accent_flag: bool = bool(spec.get("accent", false))
		var m_btn := Button.new()
		m_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		m_btn.custom_minimum_size = Vector2(0.0, 24.0)
		m_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		m_btn.clip_text = true
		m_btn.add_theme_font_size_override("font_size", 10)
		m_btn.text = cmd
		m_btn.add_theme_stylebox_override(
			"normal",
			FuiThemeBuilder.make_box(Color("141922"), FuiThemeBuilder.BORDER_DEFAULT, 1, 6, 2)
		)
		m_btn.add_theme_color_override(
			"font_color",
			Color("ff8f5e") if accent_flag else Color("cfd6e0")
		)
		m_btn.pressed.connect(func() -> void: macro_requested.emit(cmd))
		_macro_vbox.add_child(m_btn)

	# 3. Footer Bar (h=22)
	var footer_rule := ColorRect.new()
	footer_rule.custom_minimum_size = Vector2(0.0, 1.0)
	footer_rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	footer_rule.color = Color("1e242d")
	root_vbox.add_child(footer_rule)

	var footer_panel := PanelContainer.new()
	footer_panel.custom_minimum_size = Vector2(0.0, 22.0)
	footer_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer_panel.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, Color.TRANSPARENT, 0, 10, 2)
	)
	root_vbox.add_child(footer_panel)

	_footer_label = Label.new()
	_footer_label.text = "SAFE SANDBOX SHELL: git · ls · cat · head · tail   |   ↑↓ 历史 · TAB 补全 · 右键节点填 HASH"
	_footer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_footer_label.clip_text = true
	_footer_label.add_theme_font_size_override("font_size", 9)
	_footer_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	footer_panel.add_child(_footer_label)


func append_command_output(output: Dictionary) -> void:
	if _output_log == null:
		return
	var cmd: String = str(output.get("command", ""))
	var exit_code: int = int(output.get("exit_code", -1))
	var screen_text: String = str(output.get("screen_text", ""))
	var elapsed_ms: int = int(output.get("elapsed_ms", 0))

	var exit_col: String = "#36c2cf" if exit_code == 0 else "#ff3b4e"
	var timing_part: String = (" · %dms" % elapsed_ms) if elapsed_ms > 0 else ""
	var header: String = "[color=#36c2cf]$[/color] [b]%s[/b] [color=%s](exit %d%s)[/color]\n" % [
		_escape_bbcode(cmd),
		exit_col,
		exit_code,
		timing_part,
	]
	_output_log.append_text(header)
	if not screen_text.strip_edges().is_empty():
		_output_log.append_text("[color=#cfd6e0]%s[/color]\n" % _escape_bbcode(screen_text.strip_edges()))
	else:
		_output_log.append_text("[color=#5e6878](no output)[/color]\n")


func append_system_line(text: String) -> void:
	if _output_log == null:
		return
	_output_log.append_text("[color=#5e6878]// %s[/color]\n" % _escape_bbcode(text))


func append_error_line(text: String) -> void:
	if _output_log == null:
		return
	_output_log.append_text("[color=#ff3b4e][ERROR] %s[/color]\n" % _escape_bbcode(text))


func show_completions(items: Array) -> void:
	_completion_items.clear()
	for item: Variant in items:
		if item is Dictionary:
			_completion_items.append((item as Dictionary).duplicate(true))
		if _completion_items.size() >= MAX_COMPLETION_ROWS:
			break

	if _completion_items.is_empty():
		hide_completions()
		return

	_completion_selected_idx = 0
	_rebuild_completion_rows()
	_completion_popup.visible = true


func hide_completions() -> void:
	_completion_items.clear()
	_completion_selected_idx = 0
	if _completion_popup != null:
		_completion_popup.visible = false


func is_completions_visible() -> bool:
	return _completion_popup != null and _completion_popup.visible and not _completion_items.is_empty()


func move_selection(delta: int) -> void:
	if not is_completions_visible():
		return
	var count: int = _completion_items.size()
	if count <= 0:
		return
	_completion_selected_idx = posmod(_completion_selected_idx + delta, count)
	_update_completion_row_styles()


func accept_selected() -> String:
	if not is_completions_visible():
		return ""
	var item: Dictionary = _completion_items[_completion_selected_idx]
	var insert_text: String = str(item.get("insert_text", item.get("label", "")))
	hide_completions()
	completion_accepted.emit(insert_text)
	return insert_text


func get_completion_count() -> int:
	return _completion_items.size()


func get_selected_completion_index() -> int:
	return _completion_selected_idx


func _rebuild_completion_rows() -> void:
	if _completion_rows_vbox == null:
		return
	for child: Node in _completion_rows_vbox.get_children():
		child.queue_free()
	_completion_row_buttons.clear()

	_completion_header_label.text = "TAB COMPLETION // GIX IN-MEMORY (%d)" % _completion_items.size()

	for i: int in range(_completion_items.size()):
		var item: Dictionary = _completion_items[i]
		var label_txt: String = str(item.get("label", ""))
		var detail_txt: String = str(item.get("detail", ""))
		var kind_txt: String = str(item.get("kind", "")).to_upper()

		var btn := Button.new()
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0.0, 24.0)
		btn.focus_mode = Control.FOCUS_NONE
		btn.clip_text = true
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.add_theme_font_size_override("font_size", 11)
		btn.text = "%-16s  %s  [%s]" % [label_txt, detail_txt, kind_txt]

		var row_idx: int = i
		btn.pressed.connect(func() -> void:
			_completion_selected_idx = row_idx
			accept_selected()
		)
		_completion_rows_vbox.add_child(btn)
		_completion_row_buttons.append(btn)

	_update_completion_row_styles()


func _update_completion_row_styles() -> void:
	for i: int in range(_completion_row_buttons.size()):
		var btn: Button = _completion_row_buttons[i]
		var selected: bool = (i == _completion_selected_idx)
		if selected:
			var sel_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("17242e"), FuiThemeBuilder.ACCENT_SYSTEM, 0, 8, 2)
			sel_sb.border_width_left = 3
			sel_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
			btn.add_theme_stylebox_override("normal", sel_sb)
			btn.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
		else:
			btn.add_theme_stylebox_override(
				"normal",
				FuiThemeBuilder.make_box(Color("12161d"), Color.TRANSPARENT, 0, 8, 2)
			)
			btn.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)


func _escape_bbcode(text: String) -> String:
	return text.replace("[", "[lb]")
