class_name DeckViewerModal
extends Control

## Run Deck Inspector Modal toggled via top HUD `DECK` / `牌组` button.
## Displays all cards in the current run deck with `+` upgrade markers, AP cost,
## and exact Git command templates. Zero idle `_process()`.

signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)

var _cards: Array = []
var _backdrop: ColorRect = null
var _count_label: Label = null
var _list_vbox: VBoxContainer = null
var _close_button: Button = null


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

	if not _cards.is_empty():
		_refresh_view()
	focus_default()


func focus_default() -> void:
	if _close_button != null and _close_button.is_visible_in_tree():
		_close_button.grab_focus()


func on_escape_pressed() -> bool:
	_close_modal()
	return true


func load_deck(cards: Array) -> void:
	_cards = cards.duplicate(true)
	if _list_vbox != null:
		_refresh_view()


func _build_ui() -> void:
	_backdrop = ColorRect.new()
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = COL_BACKDROP
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_backdrop)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 150)
	margin.add_theme_constant_override("margin_top", 44)
	margin.add_theme_constant_override("margin_right", 150)
	margin.add_theme_constant_override("margin_bottom", 44)
	add_child(margin)

	var frame := PanelContainer.new()
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.TEXT_PRIMARY
	frame.add_theme_stylebox_override("panel", frame_sb)
	margin.add_child(frame)

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 0)
	frame.add_child(root_vbox)

	var hdr := PanelContainer.new()
	hdr.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("11151b"), Color.TRANSPARENT, 0, 18, 10))
	root_vbox.add_child(hdr)

	var hdr_hbox := HBoxContainer.new()
	hdr.add_child(hdr_hbox)

	var title_vbox := VBoxContainer.new()
	title_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_hbox.add_child(title_vbox)

	var code_lbl := Label.new()
	code_lbl.text = "DECK MANIFEST // 当前构筑全量卡牌"
	code_lbl.add_theme_font_size_override("font_size", 10)
	code_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	title_vbox.add_child(code_lbl)

	_count_label = Label.new()
	_count_label.text = "牌组总计 0 张"
	_count_label.add_theme_font_size_override("font_size", 17)
	title_vbox.add_child(_count_label)

	_close_button = Button.new()
	_close_button.custom_minimum_size = Vector2(88, 30)
	_close_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_close_button.text = "[ ESC ] 关闭"
	_close_button.pressed.connect(_close_modal)
	hdr_hbox.add_child(_close_button)

	var rule := ColorRect.new()
	rule.custom_minimum_size = Vector2(0, 1)
	rule.color = FuiThemeBuilder.BORDER_DEFAULT
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_vbox.add_child(rule)

	var body_margin := MarginContainer.new()
	body_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_margin.add_theme_constant_override("margin_left", 16)
	body_margin.add_theme_constant_override("margin_top", 12)
	body_margin.add_theme_constant_override("margin_right", 16)
	body_margin.add_theme_constant_override("margin_bottom", 12)
	root_vbox.add_child(body_margin)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body_margin.add_child(scroll)

	_list_vbox = VBoxContainer.new()
	_list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_vbox.add_theme_constant_override("separation", 6)
	scroll.add_child(_list_vbox)


func _refresh_view() -> void:
	for c: Node in _list_vbox.get_children():
		c.queue_free()

	var upgraded_cnt: int = 0
	for item: Variant in _cards:
		if item is Dictionary and bool((item as Dictionary).get("upgraded", false)):
			upgraded_cnt += 1
	_count_label.text = "牌组总计 %d 张（已升级+ %d 张）" % [_cards.size(), upgraded_cnt]

	for item: Variant in _cards:
		if not (item is Dictionary):
			continue
		var c: Dictionary = item
		var kind: String = str(c.get("kind", "skill")).to_lower()
		var upgraded: bool = bool(c.get("upgraded", false))
		var cname: String = str(c.get("name", c.get("card_id", "")))
		if upgraded and not cname.ends_with("+"):
			cname += "+"
		var cost: int = int(c.get("cost", 1))
		var cmd: String = str(c.get("command_template", ""))
		var desc: String = str(c.get("description", ""))

		var accent: Color = FuiThemeBuilder.ACCENT_ACTION if (upgraded or kind == "attack") else (
			FuiThemeBuilder.ACCENT_DANGER if kind == "curse" else FuiThemeBuilder.ACCENT_SYSTEM
		)

		var row := PanelContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 7)
		sb.border_width_left = 3
		sb.border_color = accent
		row.add_theme_stylebox_override("panel", sb)

		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 12)
		row.add_child(hbox)

		var cost_lbl := Label.new()
		cost_lbl.custom_minimum_size = Vector2(44, 0)
		cost_lbl.text = "%d AP" % cost
		cost_lbl.add_theme_font_size_override("font_size", 12)
		cost_lbl.add_theme_color_override("font_color", accent)
		hbox.add_child(cost_lbl)

		var name_lbl := Label.new()
		name_lbl.custom_minimum_size = Vector2(160, 0)
		name_lbl.text = cname
		name_lbl.clip_text = true
		name_lbl.add_theme_font_size_override("font_size", 13)
		name_lbl.add_theme_color_override("font_color", Color("ff8f5e") if upgraded else FuiThemeBuilder.TEXT_PRIMARY)
		hbox.add_child(name_lbl)

		var cmd_lbl := Label.new()
		cmd_lbl.custom_minimum_size = Vector2(210, 0)
		cmd_lbl.text = "$ " + cmd
		cmd_lbl.clip_text = true
		cmd_lbl.add_theme_font_size_override("font_size", 11)
		cmd_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		hbox.add_child(cmd_lbl)

		var desc_lbl := Label.new()
		desc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		desc_lbl.text = desc
		desc_lbl.clip_text = true
		desc_lbl.add_theme_font_size_override("font_size", 11)
		desc_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
		hbox.add_child(desc_lbl)

		_list_vbox.add_child(row)


func _close_modal() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_ui_click"):
		am.call("play_ui_click")
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()
	closed.emit()
