class_name EventModal
extends Control

## Technical Dilemma Event Modal: renders narrative prompt & risk/reward decision rows
## with exact HP / Token / Card / Relic outcome previews. Zero idle `_process()`.

signal option_chosen(option_id: String)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)

var _event_data: Dictionary = {}

var _backdrop: ColorRect = null
var _title_label: Label = null
var _body_label: Label = null
var _options_vbox: VBoxContainer = null
var _resolution_panel: PanelContainer = null
var _resolution_label: Label = null
var _continue_button: Button = null


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_build_ui()
	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		_backdrop.color = Color.TRANSPARENT
	else:
		_backdrop.color = COL_BACKDROP

	if not _event_data.is_empty():
		_refresh_view()
	focus_default()


func focus_default() -> void:
	if _options_vbox != null and _options_vbox.get_child_count() > 0:
		var btn: Button = _find_button(_options_vbox.get_child(0))
		if btn != null and not btn.disabled and btn.is_visible_in_tree():
			btn.grab_focus()
			return
	if _continue_button != null and _continue_button.visible:
		_continue_button.grab_focus()


func on_escape_pressed() -> bool:
	if bool(_event_data.get("resolved", false)):
		_close_modal()
		return true
	return false


func load_event_data(data: Dictionary) -> void:
	_event_data = data.duplicate(true)
	if _options_vbox != null:
		_refresh_view()
		focus_default()


func _build_ui() -> void:
	_backdrop = ColorRect.new()
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = COL_BACKDROP
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_backdrop)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 220)
	margin.add_theme_constant_override("margin_top", 72)
	margin.add_theme_constant_override("margin_right", 220)
	margin.add_theme_constant_override("margin_bottom", 72)
	add_child(margin)

	var frame := PanelContainer.new()
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	frame.add_theme_stylebox_override("panel", frame_sb)
	margin.add_child(frame)

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 0)
	frame.add_child(root_vbox)

	var hdr := PanelContainer.new()
	hdr.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("11151b"), Color.TRANSPARENT, 0, 20, 12))
	root_vbox.add_child(hdr)

	var hdr_vbox := VBoxContainer.new()
	hdr_vbox.add_theme_constant_override("separation", 2)
	hdr.add_child(hdr_vbox)

	var idx_lbl := Label.new()
	idx_lbl.text = "NODE // TECHNICAL DILEMMA EVENT (技术抉择事件)"
	idx_lbl.add_theme_font_size_override("font_size", 10)
	idx_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	hdr_vbox.add_child(idx_lbl)

	_title_label = Label.new()
	_title_label.text = "紧急生产变更审批"
	_title_label.add_theme_font_size_override("font_size", 18)
	hdr_vbox.add_child(_title_label)

	var rule := ColorRect.new()
	rule.custom_minimum_size = Vector2(0, 1)
	rule.color = FuiThemeBuilder.BORDER_DEFAULT
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_vbox.add_child(rule)

	var body_margin := MarginContainer.new()
	body_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_margin.add_theme_constant_override("margin_left", 22)
	body_margin.add_theme_constant_override("margin_top", 18)
	body_margin.add_theme_constant_override("margin_right", 22)
	body_margin.add_theme_constant_override("margin_bottom", 18)
	root_vbox.add_child(body_margin)

	var body_vbox := VBoxContainer.new()
	body_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_vbox.add_theme_constant_override("separation", 14)
	body_margin.add_child(body_vbox)

	_body_label = Label.new()
	_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_label.add_theme_font_size_override("font_size", 13)
	_body_label.add_theme_color_override("font_color", Color("cfd6e0"))
	body_vbox.add_child(_body_label)

	var opt_scroll := ScrollContainer.new()
	opt_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	opt_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body_vbox.add_child(opt_scroll)

	_options_vbox = VBoxContainer.new()
	_options_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_options_vbox.add_theme_constant_override("separation", 10)
	opt_scroll.add_child(_options_vbox)

	_resolution_panel = PanelContainer.new()
	_resolution_panel.visible = false
	var res_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0f1b20"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 14, 10)
	res_sb.border_width_left = 4
	_resolution_panel.add_theme_stylebox_override("panel", res_sb)
	body_vbox.add_child(_resolution_panel)

	var res_hbox := HBoxContainer.new()
	res_hbox.add_theme_constant_override("separation", 12)
	_resolution_panel.add_child(res_hbox)

	_resolution_label = Label.new()
	_resolution_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_resolution_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_resolution_label.add_theme_font_size_override("font_size", 12)
	res_hbox.add_child(_resolution_label)

	_continue_button = Button.new()
	_continue_button.custom_minimum_size = Vector2(140, 34)
	_continue_button.text = "继续爬塔 ▸"
	_continue_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM))
	_continue_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	_continue_button.pressed.connect(_close_modal)
	res_hbox.add_child(_continue_button)


func _refresh_view() -> void:
	_title_label.text = str(_event_data.get("title", "技术抉择事件"))
	_body_label.text = str(_event_data.get("description", _event_data.get("prompt", "")))

	for c: Node in _options_vbox.get_children():
		c.queue_free()

	var resolved: bool = bool(_event_data.get("resolved", false))
	_resolution_panel.visible = resolved
	if resolved:
		_resolution_label.text = str(_event_data.get("resolution_summary", "抉择已完成，返回高塔路线图。"))

	var opts_val: Variant = _event_data.get("options", [])
	if opts_val is Array:
		for i: int in range((opts_val as Array).size()):
			var item: Variant = (opts_val as Array)[i]
			if item is Dictionary:
				_options_vbox.add_child(_build_option_row(i, item as Dictionary, resolved))


func _build_option_row(index: int, opt: Dictionary, resolved: bool) -> Control:
	var oid: String = str(opt.get("id", "opt_%d" % index))
	var label_txt: String = str(opt.get("label", oid))
	var desc_txt: String = str(opt.get("desc", opt.get("preview", opt.get("hint", ""))))
	var hp_delta: int = int(opt.get("hp_delta", 0))
	var tok_delta: int = int(opt.get("tokens_delta", opt.get("token_delta", 0)))

	var tags: PackedStringArray = PackedStringArray()
	if hp_delta != 0:
		tags.append("%s%d HP" % ["+" if hp_delta > 0 else "", hp_delta])
	if tok_delta != 0:
		tags.append("%s%d TOKENS" % ["+" if tok_delta > 0 else "", tok_delta])
	var delta_str: String = "  |  ".join(tags)

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var accent: Color = FuiThemeBuilder.ACCENT_DANGER if hp_delta < 0 else (
		FuiThemeBuilder.ACCENT_ACTION if tok_delta > 0 else FuiThemeBuilder.ACCENT_SYSTEM
	)
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 14, 10)
	sb.border_width_left = 3
	sb.border_color = accent
	panel.add_theme_stylebox_override("panel", sb)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 12)
	panel.add_child(hbox)

	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.add_theme_constant_override("separation", 3)
	hbox.add_child(info)

	var top_lbl := Label.new()
	top_lbl.text = "[%d] %s" % [index + 1, label_txt]
	top_lbl.add_theme_font_size_override("font_size", 14)
	info.add_child(top_lbl)

	var sub_lbl := Label.new()
	sub_lbl.text = desc_txt + ("" if delta_str.is_empty() else ("   (" + delta_str + ")"))
	sub_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sub_lbl.add_theme_font_size_override("font_size", 11)
	sub_lbl.add_theme_color_override("font_color", accent if not delta_str.is_empty() else FuiThemeBuilder.TEXT_SECONDARY)
	info.add_child(sub_lbl)

	var choose_btn := Button.new()
	choose_btn.custom_minimum_size = Vector2(118, 34)
	choose_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	choose_btn.disabled = resolved
	choose_btn.text = "执行抉择 ▸"
	choose_btn.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("161c24"), accent, 1, 10, 4))
	choose_btn.add_theme_color_override("font_color", accent)
	choose_btn.pressed.connect(func() -> void:
		_play_sfx(&"card_play")
		_pop_or_free()
		option_chosen.emit(oid)
	)
	hbox.add_child(choose_btn)

	return panel


func _close_modal() -> void:
	_play_sfx(&"ui_click")
	_pop_or_free()
	closed.emit()


func _pop_or_free() -> void:
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()


func _find_button(node: Node) -> Button:
	if node is Button:
		return node as Button
	for child: Node in node.get_children():
		var found: Button = _find_button(child)
		if found != null:
			return found
	return null


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
