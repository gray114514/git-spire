class_name ShopModal
extends Control

## Relic & Card Config Shop Modal: spend Config Tokens on Cards, Relics, or Card Removal.
## Strictly follows Git Spire v3 FUI spec; zero idle `_process()`.

signal shop_buy_requested(kind: String, item_id: String)
signal shop_closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)

var _shop_data: Dictionary = {}
var _deck_cards: Array = []
var _tokens: int = 80
var _removing_card: bool = false

var _backdrop: ColorRect = null
var _tokens_label: Label = null
var _cards_grid: HBoxContainer = null
var _relics_grid: HBoxContainer = null
var _remove_service_button: Button = null
var _remove_picker_panel: PanelContainer = null
var _remove_picker_list: VBoxContainer = null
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

	if not _shop_data.is_empty():
		_refresh_view()
	focus_default()


func focus_default() -> void:
	if _leave_button != null and _leave_button.is_visible_in_tree():
		_leave_button.grab_focus()


func on_escape_pressed() -> bool:
	if _removing_card:
		_removing_card = false
		_refresh_view()
		return true
	_on_leave_pressed()
	return true


func load_shop_data(shop_data: Dictionary, tokens: int, deck_cards: Array = []) -> void:
	_shop_data = shop_data.duplicate(true)
	_tokens = tokens
	_deck_cards = deck_cards.duplicate(true)
	_removing_card = false
	if _cards_grid != null:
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
	margin.add_theme_constant_override("margin_left", 92)
	margin.add_theme_constant_override("margin_top", 38)
	margin.add_theme_constant_override("margin_right", 92)
	margin.add_theme_constant_override("margin_bottom", 38)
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

	# Header
	var hdr := PanelContainer.new()
	hdr.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("11151b"), Color.TRANSPARENT, 0, 18, 10))
	root_vbox.add_child(hdr)

	var hdr_hbox := HBoxContainer.new()
	hdr_hbox.add_theme_constant_override("separation", 14)
	hdr.add_child(hdr_hbox)

	var title_vbox := VBoxContainer.new()
	title_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vbox.add_theme_constant_override("separation", 1)
	hdr_hbox.add_child(title_vbox)

	var code_lbl := Label.new()
	code_lbl.text = "NODE // RELIC & GIT CONFIG EXCHANGE (遗物配置商店)"
	code_lbl.add_theme_font_size_override("font_size", 10)
	code_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	title_vbox.add_child(code_lbl)

	var title_lbl := Label.new()
	title_lbl.text = "选购 Git 卡牌、工程遗物或牌组清理服务"
	title_lbl.add_theme_font_size_override("font_size", 17)
	title_vbox.add_child(title_lbl)

	_tokens_label = Label.new()
	_tokens_label.text = "◈ 80 TOKENS"
	_tokens_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_tokens_label.add_theme_font_size_override("font_size", 15)
	_tokens_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	hdr_hbox.add_child(_tokens_label)

	_leave_button = Button.new()
	_leave_button.custom_minimum_size = Vector2(118, 32)
	_leave_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_leave_button.text = "[ ESC ] 离开商店"
	_leave_button.pressed.connect(_on_leave_pressed)
	hdr_hbox.add_child(_leave_button)

	var rule := ColorRect.new()
	rule.custom_minimum_size = Vector2(0, 1)
	rule.color = FuiThemeBuilder.BORDER_DEFAULT
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_vbox.add_child(rule)

	# Body
	var body_scroll := ScrollContainer.new()
	body_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vbox.add_child(body_scroll)

	var body_margin := MarginContainer.new()
	body_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_margin.add_theme_constant_override("margin_left", 18)
	body_margin.add_theme_constant_override("margin_top", 14)
	body_margin.add_theme_constant_override("margin_right", 18)
	body_margin.add_theme_constant_override("margin_bottom", 14)
	body_scroll.add_child(body_margin)

	var body_vbox := VBoxContainer.new()
	body_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_vbox.add_theme_constant_override("separation", 14)
	body_margin.add_child(body_vbox)

	var cards_hdr := Label.new()
	cards_hdr.text = "01 // GIT CARDS ON SHELF"
	cards_hdr.add_theme_font_size_override("font_size", 10)
	cards_hdr.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	body_vbox.add_child(cards_hdr)

	_cards_grid = HBoxContainer.new()
	_cards_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cards_grid.add_theme_constant_override("separation", 12)
	body_vbox.add_child(_cards_grid)

	var relics_hdr := Label.new()
	relics_hdr.text = "02 // ENGINEERING RELICS"
	relics_hdr.add_theme_font_size_override("font_size", 10)
	relics_hdr.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	body_vbox.add_child(relics_hdr)

	_relics_grid = HBoxContainer.new()
	_relics_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_relics_grid.add_theme_constant_override("separation", 12)
	body_vbox.add_child(_relics_grid)

	# Card Removal Service
	var svc_panel := PanelContainer.new()
	svc_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var svc_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("140d10"), FuiThemeBuilder.ACCENT_DANGER, 1, 14, 10)
	svc_sb.border_width_left = 3
	svc_panel.add_theme_stylebox_override("panel", svc_sb)
	body_vbox.add_child(svc_panel)

	var svc_hbox := HBoxContainer.new()
	svc_hbox.add_theme_constant_override("separation", 12)
	svc_panel.add_child(svc_hbox)

	var svc_info := VBoxContainer.new()
	svc_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	svc_info.add_theme_constant_override("separation", 2)
	svc_hbox.add_child(svc_info)

	var svc_title := Label.new()
	svc_title.text = "03 // 牌组清理服务 (git gc --prune)"
	svc_title.add_theme_font_size_override("font_size", 13)
	svc_info.add_child(svc_title)

	var svc_desc := Label.new()
	svc_desc.text = "花费代币永久移出 1 张牌组中的冗余卡牌（每次商店限用 1 次）。"
	svc_desc.add_theme_font_size_override("font_size", 11)
	svc_desc.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	svc_info.add_child(svc_desc)

	_remove_service_button = Button.new()
	_remove_service_button.custom_minimum_size = Vector2(170, 34)
	_remove_service_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_remove_service_button.text = "移出 1 张牌 · ◈ 50"
	_remove_service_button.pressed.connect(_on_remove_service_pressed)
	svc_hbox.add_child(_remove_service_button)

	_remove_picker_panel = PanelContainer.new()
	_remove_picker_panel.visible = false
	_remove_picker_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("11151b"), FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 10))
	body_vbox.add_child(_remove_picker_panel)

	var rp_vbox := VBoxContainer.new()
	rp_vbox.add_theme_constant_override("separation", 6)
	_remove_picker_panel.add_child(rp_vbox)

	var rp_lbl := Label.new()
	rp_lbl.text = "选择要永久移除的卡牌："
	rp_lbl.add_theme_font_size_override("font_size", 12)
	rp_lbl.add_theme_color_override("font_color", Color("ff7381"))
	rp_vbox.add_child(rp_lbl)

	_remove_picker_list = VBoxContainer.new()
	_remove_picker_list.add_theme_constant_override("separation", 5)
	rp_vbox.add_child(_remove_picker_list)


func _refresh_view() -> void:
	_tokens_label.text = "◈ %d TOKENS" % _tokens

	for c: Node in _cards_grid.get_children():
		c.queue_free()
	for c: Node in _relics_grid.get_children():
		c.queue_free()

	var cards_val: Variant = _shop_data.get("cards", _shop_data.get("shop_cards", []))
	if cards_val is Array:
		for item: Variant in cards_val:
			if item is Dictionary:
				_cards_grid.add_child(_build_shop_card_tile(item as Dictionary))

	var relics_val: Variant = _shop_data.get("relics", _shop_data.get("shop_relics", []))
	if relics_val is Array:
		for item: Variant in relics_val:
			if item is Dictionary:
				_relics_grid.add_child(_build_shop_relic_tile(item as Dictionary))

	var rem_price: int = int(_shop_data.get("remove_card_price", _shop_data.get("remove_price", 50)))
	var rem_used: bool = bool(_shop_data.get("remove_card_used", _shop_data.get("remove_used", false)))
	_remove_service_button.disabled = rem_used or _tokens < rem_price or _deck_cards.is_empty()
	_remove_service_button.text = "已使用 ✓" if rem_used else ("移出 1 张牌 · ◈ %d" % rem_price)

	_remove_picker_panel.visible = _removing_card and not rem_used
	if _remove_picker_panel.visible:
		for c: Node in _remove_picker_list.get_children():
			c.queue_free()
		for item: Variant in _deck_cards:
			if not (item is Dictionary):
				continue
			var d: Dictionary = item
			var inst_id: int = int(d.get("run_card_id", d.get("instance_id", 0)))
			var btn := Button.new()
			btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			btn.text = "✕ 移除  %s  (%s)" % [str(d.get("name", d.get("card_id", ""))), str(d.get("command_template", ""))]
			btn.pressed.connect(func() -> void:
				_removing_card = false
				_play_sfx(&"card_play")
				shop_buy_requested.emit("remove_card", str(inst_id))
			)
			_remove_picker_list.add_child(btn)


func _build_shop_card_tile(item: Dictionary) -> Control:
	var cid: String = str(item.get("card_id", item.get("id", "")))
	var price: int = int(item.get("price", 45))
	var sold: bool = bool(item.get("sold", false))
	var can_buy: bool = (not sold) and (_tokens >= price)

	var tile := PanelContainer.new()
	tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 10)
	sb.border_width_top = 3
	sb.border_color = FuiThemeBuilder.TEXT_MUTED if sold else FuiThemeBuilder.ACCENT_SYSTEM
	tile.add_theme_stylebox_override("panel", sb)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	tile.add_child(vbox)

	var title := Label.new()
	title.text = str(item.get("name", cid))
	title.clip_text = true
	title.add_theme_font_size_override("font_size", 14)
	vbox.add_child(title)

	var desc := Label.new()
	desc.text = str(item.get("description", ""))
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc.custom_minimum_size = Vector2(0, 46)
	desc.add_theme_font_size_override("font_size", 11)
	desc.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	vbox.add_child(desc)

	var buy_btn := Button.new()
	buy_btn.custom_minimum_size = Vector2(0, 30)
	buy_btn.disabled = not can_buy
	buy_btn.text = "已售罄" if sold else ("购买 · ◈ %d" % price)
	buy_btn.pressed.connect(func() -> void:
		_play_sfx(&"card_play")
		shop_buy_requested.emit("card", cid)
	)
	vbox.add_child(buy_btn)
	return tile


func _build_shop_relic_tile(item: Dictionary) -> Control:
	var rid: String = str(item.get("relic_id", item.get("id", "")))
	var price: int = int(item.get("price", 90))
	var sold: bool = bool(item.get("sold", false))
	var can_buy: bool = (not sold) and (_tokens >= price)

	var tile := PanelContainer.new()
	tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 10)
	sb.border_width_top = 3
	sb.border_color = FuiThemeBuilder.TEXT_MUTED if sold else FuiThemeBuilder.ACCENT_ACTION
	tile.add_theme_stylebox_override("panel", sb)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	tile.add_child(vbox)

	var title := Label.new()
	title.text = str(item.get("name", rid))
	title.clip_text = true
	title.add_theme_font_size_override("font_size", 14)
	vbox.add_child(title)

	var hint := Label.new()
	hint.text = str(item.get("config_hint", ""))
	hint.clip_text = true
	hint.add_theme_font_size_override("font_size", 10)
	hint.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	vbox.add_child(hint)

	var desc := Label.new()
	desc.text = str(item.get("desc", ""))
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc.custom_minimum_size = Vector2(0, 44)
	desc.add_theme_font_size_override("font_size", 11)
	desc.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	vbox.add_child(desc)

	var buy_btn := Button.new()
	buy_btn.custom_minimum_size = Vector2(0, 30)
	buy_btn.disabled = not can_buy
	buy_btn.text = "已售罄" if sold else ("装备遗物 · ◈ %d" % price)
	buy_btn.pressed.connect(func() -> void:
		_play_sfx(&"victory_chord")
		shop_buy_requested.emit("relic", rid)
	)
	vbox.add_child(buy_btn)
	return tile


func _on_remove_service_pressed() -> void:
	_removing_card = not _removing_card
	_play_sfx(&"ui_click")
	_refresh_view()


func _on_leave_pressed() -> void:
	_play_sfx(&"ui_click")
	_pop_or_free()
	shop_buy_requested.emit("leave", "")
	shop_closed.emit()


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
