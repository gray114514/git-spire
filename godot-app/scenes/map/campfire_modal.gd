class_name CampfireModal
extends Control

## Campfire / Forge Hardware Modal:
## 3 industrial maintenance options:
## 1) 升级卡牌 (+)  2) 精简牌组 (移除)  3) 仓库维护 (+20 稳定度).
## Strictly follows Git Spire v3 FUI spec; zero idle `_process()`.

signal campfire_action_chosen(action: String, card_instance_id: int)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)

var _campfire_data: Dictionary = {}
var _mode: String = "menu" # "menu" | "upgrade" | "remove"

var _backdrop: ColorRect = null
var _subtitle_label: Label = null
var _menu_box: HBoxContainer = null
var _card_picker_box: VBoxContainer = null
var _picker_title_label: Label = null
var _picker_list: VBoxContainer = null
var _rest_button: Button = null
var _upgrade_button: Button = null
var _remove_button: Button = null
var _back_button: Button = null
var _leave_button: Button = null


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

	if not _campfire_data.is_empty():
		_refresh_view()
	focus_default()


func focus_default() -> void:
	if _mode == "menu":
		if _upgrade_button != null and not _upgrade_button.disabled and _upgrade_button.is_visible_in_tree():
			_upgrade_button.grab_focus()
		elif _rest_button != null and _rest_button.is_visible_in_tree():
			_rest_button.grab_focus()
	elif _back_button != null and _back_button.is_visible_in_tree():
		_back_button.grab_focus()


func on_escape_pressed() -> bool:
	if _mode != "menu":
		_set_mode("menu")
		return true
	_on_leave_pressed()
	return true


func load_campfire_data(data: Dictionary) -> void:
	_campfire_data = data.duplicate(true)
	_mode = "menu"
	if _menu_box != null:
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
	margin.add_theme_constant_override("margin_left", 140)
	margin.add_theme_constant_override("margin_top", 56)
	margin.add_theme_constant_override("margin_right", 140)
	margin.add_theme_constant_override("margin_bottom", 56)
	add_child(margin)

	var frame := PanelContainer.new()
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	frame.add_theme_stylebox_override("panel", frame_sb)
	margin.add_child(frame)

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 0)
	frame.add_child(root_vbox)

	# Header
	var hdr := PanelContainer.new()
	hdr.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("11151b"), Color.TRANSPARENT, 0, 20, 12))
	root_vbox.add_child(hdr)

	var hdr_hbox := HBoxContainer.new()
	hdr.add_child(hdr_hbox)

	var title_vbox := VBoxContainer.new()
	title_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vbox.add_theme_constant_override("separation", 2)
	hdr_hbox.add_child(title_vbox)

	var idx_lbl := Label.new()
	idx_lbl.text = "NODE // FORGE & REPO MAINTENANCE (篝火整备)"
	idx_lbl.add_theme_font_size_override("font_size", 10)
	idx_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	title_vbox.add_child(idx_lbl)

	var title_lbl := Label.new()
	title_lbl.text = "选择一项仓库整备操作"
	title_lbl.add_theme_font_size_override("font_size", 18)
	title_vbox.add_child(title_lbl)

	_subtitle_label = Label.new()
	_subtitle_label.text = "升级卡牌将解锁高阶参数（如 git add -p+ / git rebase -i+）"
	_subtitle_label.add_theme_font_size_override("font_size", 11)
	_subtitle_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	title_vbox.add_child(_subtitle_label)

	_leave_button = Button.new()
	_leave_button.custom_minimum_size = Vector2(96, 30)
	_leave_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_leave_button.text = "[ ESC ] 离开"
	_leave_button.pressed.connect(_on_leave_pressed)
	hdr_hbox.add_child(_leave_button)

	var rule := ColorRect.new()
	rule.custom_minimum_size = Vector2(0, 1)
	rule.color = FuiThemeBuilder.BORDER_DEFAULT
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_vbox.add_child(rule)

	# Content
	var body_margin := MarginContainer.new()
	body_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_margin.add_theme_constant_override("margin_left", 24)
	body_margin.add_theme_constant_override("margin_top", 20)
	body_margin.add_theme_constant_override("margin_right", 24)
	body_margin.add_theme_constant_override("margin_bottom", 20)
	root_vbox.add_child(body_margin)

	var body_stack := VBoxContainer.new()
	body_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_margin.add_child(body_stack)

	# 3-option main menu
	_menu_box = HBoxContainer.new()
	_menu_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_menu_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_menu_box.add_theme_constant_override("separation", 18)
	body_stack.add_child(_menu_box)

	_upgrade_button = _make_action_column(
		"01 // FORGE UPGRADE",
		"升级卡牌 (+)",
		"为 1 张 Git 卡牌锻造高阶参数形态（减费或解锁交互式模式）。",
		FuiThemeBuilder.ACCENT_ACTION,
		"选择要升级的卡牌 ▸",
		func() -> void: _set_mode("upgrade")
	)
	_remove_button = _make_action_column(
		"02 // GIT GC PRUNE",
		"精简牌组 (移除)",
		"永久移出 1 张冗余卡牌，提高核心连招与关键命令抽牌率。",
		FuiThemeBuilder.ACCENT_DANGER,
		"选择要移除的卡牌 ▸",
		func() -> void: _set_mode("remove")
	)
	_rest_button = _make_action_column(
		"03 // REPO MAINTENANCE",
		"仓库维护 (+20 稳定度)",
		"执行 git fsck 与全量备份，恢复 20 点仓库稳定度 HP。",
		FuiThemeBuilder.ACCENT_SYSTEM,
		"执行维护 · +20 HP ▸",
		func() -> void: _submit_action("rest", 0)
	)

	# Sub-view card picker (for Upgrade or Remove)
	_card_picker_box = VBoxContainer.new()
	_card_picker_box.visible = false
	_card_picker_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_card_picker_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_card_picker_box.add_theme_constant_override("separation", 10)
	body_stack.add_child(_card_picker_box)

	var picker_hdr := HBoxContainer.new()
	_card_picker_box.add_child(picker_hdr)

	_picker_title_label = Label.new()
	_picker_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_picker_title_label.add_theme_font_size_override("font_size", 15)
	picker_hdr.add_child(_picker_title_label)

	_back_button = Button.new()
	_back_button.custom_minimum_size = Vector2(110, 28)
	_back_button.text = "◂ 返回三选项"
	_back_button.pressed.connect(func() -> void: _set_mode("menu"))
	picker_hdr.add_child(_back_button)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_card_picker_box.add_child(scroll)

	_picker_list = VBoxContainer.new()
	_picker_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_picker_list.add_theme_constant_override("separation", 6)
	scroll.add_child(_picker_list)


func _make_action_column(
	code: String,
	title: String,
	desc: String,
	accent: Color,
	btn_label: String,
	cb: Callable
) -> Button:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_FOCUS, 1, 16, 16)
	sb.border_width_top = 3
	sb.border_color = accent
	panel.add_theme_stylebox_override("panel", sb)
	_menu_box.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 10)
	panel.add_child(vbox)

	var code_lbl := Label.new()
	code_lbl.text = code
	code_lbl.add_theme_font_size_override("font_size", 10)
	code_lbl.add_theme_color_override("font_color", accent)
	vbox.add_child(code_lbl)

	var title_lbl := Label.new()
	title_lbl.text = title
	title_lbl.add_theme_font_size_override("font_size", 17)
	vbox.add_child(title_lbl)

	var desc_lbl := Label.new()
	desc_lbl.text = desc
	desc_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc_lbl.add_theme_font_size_override("font_size", 12)
	desc_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	vbox.add_child(desc_lbl)

	var btn := Button.new()
	btn.custom_minimum_size = Vector2(0, 38)
	btn.text = btn_label
	btn.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("161c24"), accent, 1, 10, 6))
	btn.add_theme_color_override("font_color", accent)
	btn.pressed.connect(cb)
	vbox.add_child(btn)
	return btn


func _set_mode(next_mode: String) -> void:
	_mode = next_mode
	_play_sfx(&"ui_click")
	_refresh_view()
	focus_default()


func _refresh_view() -> void:
	var heal_amt: int = int(_campfire_data.get("heal_amount", 20))
	_rest_button.text = "执行维护 · +%d HP ▸" % heal_amt

	var up_cards: Array = _get_card_array("upgradeable_cards", "campfire_cards")
	var rem_cards: Array = _get_card_array("removable_cards", "campfire_cards")
	_upgrade_button.disabled = up_cards.is_empty()
	_remove_button.disabled = rem_cards.is_empty()

	_menu_box.visible = (_mode == "menu")
	_card_picker_box.visible = (_mode != "menu")

	if _mode == "menu":
		return

	for c: Node in _picker_list.get_children():
		c.queue_free()

	var is_upgrade: bool = (_mode == "upgrade")
	_picker_title_label.text = "选择要锻造升级 (+) 的卡牌：" if is_upgrade else "选择要永久移出牌组的卡牌："
	var list: Array = up_cards if is_upgrade else rem_cards
	for item: Variant in list:
		if item is Dictionary:
			_picker_list.add_child(_build_picker_row(item as Dictionary, is_upgrade))


func _get_card_array(primary_key: String, fallback_key: String) -> Array:
	var v: Variant = _campfire_data.get(primary_key, _campfire_data.get(fallback_key, []))
	return v if v is Array else []


func _build_picker_row(c: Dictionary, is_upgrade: bool) -> Control:
	var inst_id: int = int(c.get("run_card_id", c.get("instance_id", 0)))
	var cname: String = str(c.get("name", c.get("card_id", "")))
	var cmd: String = str(c.get("command_template", ""))
	var up_name: String = str(c.get("upgrade_name", cname + "+"))
	var up_desc: String = str(c.get("upgrade_description", c.get("description", "")))

	var row := PanelContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var accent: Color = FuiThemeBuilder.ACCENT_ACTION if is_upgrade else FuiThemeBuilder.ACCENT_DANGER
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 8)
	sb.border_width_left = 3
	sb.border_color = accent
	row.add_theme_stylebox_override("panel", sb)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 12)
	row.add_child(hbox)

	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.add_theme_constant_override("separation", 2)
	hbox.add_child(info)

	var lbl := Label.new()
	lbl.text = ("%s  →  %s" % [cname, up_name]) if is_upgrade else ("%s  (%s)" % [cname, cmd])
	lbl.add_theme_font_size_override("font_size", 13)
	info.add_child(lbl)

	var sub := Label.new()
	sub.text = up_desc if is_upgrade else str(c.get("description", ""))
	sub.clip_text = true
	sub.add_theme_font_size_override("font_size", 11)
	sub.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	info.add_child(sub)

	var act_btn := Button.new()
	act_btn.custom_minimum_size = Vector2(118, 32)
	act_btn.text = "锻造升级 ▸" if is_upgrade else "移出牌组 ✕"
	act_btn.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("161c24"), accent, 1, 10, 4))
	act_btn.add_theme_color_override("font_color", accent)
	act_btn.pressed.connect(_submit_action.bind("upgrade" if is_upgrade else "remove", inst_id))
	hbox.add_child(act_btn)

	return row


func _submit_action(action: String, card_instance_id: int) -> void:
	_play_sfx(&"card_play")
	_pop_or_free()
	campfire_action_chosen.emit(action, card_instance_id)


func _on_leave_pressed() -> void:
	_play_sfx(&"ui_click")
	_pop_or_free()
	campfire_action_chosen.emit("leave", 0)
	closed.emit()


func _pop_or_free() -> void:
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
