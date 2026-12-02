class_name RewardModal
extends Control

## Post-battle Reward Draft Modal (3 weighted card choices + optional relic claim + Pure CLI bonus notice).
## Strictly follows Git Spire v3 Industrial Minimalist FUI (0px corners, 1px hairlines, zero idle _process).

signal card_reward_chosen(card_id: String)
signal relic_reward_chosen(relic_id: String)
signal continue_requested()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)

var _reward_data: Dictionary = {}
var _card_claimed: bool = false
var _relic_claimed: bool = false
var _has_relic: bool = false

var _backdrop: ColorRect = null
var _title_label: Label = null
var _tokens_label: Label = null
var _cli_banner: PanelContainer = null
var _cli_banner_label: Label = null
var _cards_hbox: HBoxContainer = null
var _relic_section: PanelContainer = null
var _relic_name_label: Label = null
var _relic_desc_label: Label = null
var _claim_relic_button: Button = null
var _skip_cards_button: Button = null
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

	if not _reward_data.is_empty():
		_refresh_view()
	focus_default()


func focus_default() -> void:
	if _cards_hbox != null and _cards_hbox.get_child_count() > 0:
		var first_card: Node = _cards_hbox.get_child(0)
		var btn: Button = _find_button(first_card)
		if btn != null and not btn.disabled and btn.is_visible_in_tree():
			btn.grab_focus()
			return
	if _claim_relic_button != null and _claim_relic_button.visible and not _claim_relic_button.disabled:
		_claim_relic_button.grab_focus()
		return
	if _continue_button != null and _continue_button.is_visible_in_tree():
		_continue_button.grab_focus()


func on_escape_pressed() -> bool:
	_on_continue_pressed()
	return true


func load_reward_data(data: Dictionary) -> void:
	_reward_data = data.duplicate(true)
	_card_claimed = bool(data.get("card_claimed", false))
	_relic_claimed = bool(data.get("relic_claimed", false))
	if _cards_hbox != null:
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
	margin.add_theme_constant_override("margin_left", 110)
	margin.add_theme_constant_override("margin_top", 44)
	margin.add_theme_constant_override("margin_right", 110)
	margin.add_theme_constant_override("margin_bottom", 44)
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
	hdr.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("11151b"), Color.TRANSPARENT, 0, 20, 12))
	root_vbox.add_child(hdr)

	var hdr_hbox := HBoxContainer.new()
	hdr_hbox.add_theme_constant_override("separation", 12)
	hdr.add_child(hdr_hbox)

	var title_vbox := VBoxContainer.new()
	title_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_vbox.add_theme_constant_override("separation", 2)
	hdr_hbox.add_child(title_vbox)

	var idx_lbl := Label.new()
	idx_lbl.text = "CLEAR REWARDS // 事故清障战利品"
	idx_lbl.add_theme_font_size_override("font_size", 10)
	idx_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	title_vbox.add_child(idx_lbl)

	_title_label = Label.new()
	_title_label.text = "选择 1 张新 Git 卡牌加入构筑"
	_title_label.add_theme_font_size_override("font_size", 18)
	title_vbox.add_child(_title_label)

	_tokens_label = Label.new()
	_tokens_label.text = "◈ +35 CONFIG TOKENS"
	_tokens_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_tokens_label.add_theme_font_size_override("font_size", 14)
	_tokens_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	hdr_hbox.add_child(_tokens_label)

	var rule1 := ColorRect.new()
	rule1.custom_minimum_size = Vector2(0, 1)
	rule1.color = FuiThemeBuilder.BORDER_DEFAULT
	rule1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_vbox.add_child(rule1)

	# Body
	var body_margin := MarginContainer.new()
	body_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_margin.add_theme_constant_override("margin_left", 20)
	body_margin.add_theme_constant_override("margin_top", 14)
	body_margin.add_theme_constant_override("margin_right", 20)
	body_margin.add_theme_constant_override("margin_bottom", 14)
	root_vbox.add_child(body_margin)

	var body_vbox := VBoxContainer.new()
	body_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_vbox.add_theme_constant_override("separation", 12)
	body_margin.add_child(body_vbox)

	# Pure CLI Bonus Notice
	_cli_banner = PanelContainer.new()
	_cli_banner.visible = false
	var cli_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("1a1410"), FuiThemeBuilder.ACCENT_ACTION, 1, 14, 8)
	cli_sb.border_width_left = 4
	_cli_banner.add_theme_stylebox_override("panel", cli_sb)
	_cli_banner_label = Label.new()
	_cli_banner_label.text = "★ PURE CLI MASTER 奖励：本场零卡牌通关！已自动升级牌组中 1 张关键卡牌或提升稀有度！"
	_cli_banner_label.add_theme_font_size_override("font_size", 12)
	_cli_banner_label.add_theme_color_override("font_color", Color("ff8f5e"))
	_cli_banner.add_child(_cli_banner_label)
	body_vbox.add_child(_cli_banner)

	# 3-card draft row
	_cards_hbox = HBoxContainer.new()
	_cards_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cards_hbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_cards_hbox.add_theme_constant_override("separation", 16)
	_cards_hbox.alignment = BoxContainer.ALIGNMENT_CENTER
	body_vbox.add_child(_cards_hbox)

	# Optional Elite / Boss Relic claim strip
	_relic_section = PanelContainer.new()
	_relic_section.visible = false
	var rel_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), FuiThemeBuilder.ACCENT_ACTION, 1, 14, 10)
	rel_sb.border_width_left = 4
	_relic_section.add_theme_stylebox_override("panel", rel_sb)
	body_vbox.add_child(_relic_section)

	var rel_hbox := HBoxContainer.new()
	rel_hbox.add_theme_constant_override("separation", 12)
	_relic_section.add_child(rel_hbox)

	var rel_info := VBoxContainer.new()
	rel_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rel_info.add_theme_constant_override("separation", 2)
	rel_hbox.add_child(rel_info)

	var rel_tag := Label.new()
	rel_tag.text = "RELIC DROP // 精英工程遗物"
	rel_tag.add_theme_font_size_override("font_size", 10)
	rel_tag.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	rel_info.add_child(rel_tag)

	_relic_name_label = Label.new()
	_relic_name_label.add_theme_font_size_override("font_size", 14)
	rel_info.add_child(_relic_name_label)

	_relic_desc_label = Label.new()
	_relic_desc_label.add_theme_font_size_override("font_size", 11)
	_relic_desc_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	_relic_desc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rel_info.add_child(_relic_desc_label)

	_claim_relic_button = Button.new()
	_claim_relic_button.custom_minimum_size = Vector2(150, 36)
	_claim_relic_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_claim_relic_button.text = "装备此遗物 ▸"
	_claim_relic_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	_claim_relic_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	_claim_relic_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	_claim_relic_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	_claim_relic_button.pressed.connect(_on_claim_relic_pressed)
	rel_hbox.add_child(_claim_relic_button)

	var rule2 := ColorRect.new()
	rule2.custom_minimum_size = Vector2(0, 1)
	rule2.color = FuiThemeBuilder.BORDER_DEFAULT
	rule2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_vbox.add_child(rule2)

	# Footer
	var footer := PanelContainer.new()
	footer.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 20, 10))
	root_vbox.add_child(footer)

	var f_hbox := HBoxContainer.new()
	f_hbox.add_theme_constant_override("separation", 12)
	footer.add_child(f_hbox)

	_skip_cards_button = Button.new()
	_skip_cards_button.custom_minimum_size = Vector2(150, 36)
	_skip_cards_button.text = "跳过选牌（保持精简）"
	_skip_cards_button.pressed.connect(_on_skip_cards_pressed)
	f_hbox.add_child(_skip_cards_button)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	f_hbox.add_child(spacer)

	_continue_button = Button.new()
	_continue_button.custom_minimum_size = Vector2(190, 36)
	_continue_button.text = "返回高塔路线图 ▸"
	_continue_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM))
	_continue_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("52d4e0"), Color.WHITE))
	_continue_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	_continue_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	_continue_button.pressed.connect(_on_continue_pressed)
	f_hbox.add_child(_continue_button)


func _refresh_view() -> void:
	for c: Node in _cards_hbox.get_children():
		c.queue_free()

	var tokens_gained: int = int(_reward_data.get("tokens_gained", _reward_data.get("tokens_earned", 35)))
	_tokens_label.text = "◈ +%d CONFIG TOKENS" % tokens_gained

	var cli_master: bool = bool(_reward_data.get("pure_cli_master", _reward_data.get("pure_cli_bonus_upgrade", false)))
	_cli_banner.visible = cli_master

	var raw_cards: Variant = _reward_data.get("card_choices", _reward_data.get("reward_cards", []))
	var cards: Array = raw_cards if raw_cards is Array else []
	for item: Variant in cards:
		if item is Dictionary:
			_cards_hbox.add_child(_build_reward_card_column(item as Dictionary))

	if cards.is_empty():
		var none_lbl := Label.new()
		none_lbl.text = "本节点无额外选牌，请继续爬塔。"
		none_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		_cards_hbox.add_child(none_lbl)

	var relic_val: Variant = _reward_data.get("relic_choice", _reward_data.get("reward_relic", null))
	_has_relic = (relic_val is Dictionary) and not str((relic_val as Dictionary).get("id", "")).is_empty()
	_relic_section.visible = _has_relic
	if _has_relic:
		var r: Dictionary = relic_val as Dictionary
		_relic_name_label.text = "%s  (%s)" % [str(r.get("name", r.get("id", ""))), str(r.get("config_hint", ""))]
		_relic_desc_label.text = str(r.get("desc", ""))
		_claim_relic_button.disabled = _relic_claimed
		_claim_relic_button.text = "已装备 ✓" if _relic_claimed else "装备此遗物 ▸"

	_skip_cards_button.disabled = _card_claimed


func _build_reward_card_column(card_dict: Dictionary) -> Control:
	var cid: String = str(card_dict.get("card_id", card_dict.get("id", "")))
	var cname: String = str(card_dict.get("name", cid))
	var kind: String = str(card_dict.get("kind", "skill")).to_lower()
	var rarity: String = str(card_dict.get("rarity", "common")).to_upper()
	var cost: int = int(card_dict.get("cost", 1))
	var cmd: String = str(card_dict.get("command_template", ""))
	var desc: String = str(card_dict.get("description", ""))
	var upgraded: bool = bool(card_dict.get("upgraded", false))
	if upgraded and not cname.ends_with("+"):
		cname += "+"

	var accent: Color = FuiThemeBuilder.ACCENT_ACTION if kind == "attack" else (
		FuiThemeBuilder.TEXT_PRIMARY if kind == "power" else FuiThemeBuilder.ACCENT_SYSTEM
	)

	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(240, 260)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_FOCUS, 1, 14, 12)
	sb.border_width_top = 3
	sb.border_color = accent
	card.add_theme_stylebox_override("panel", sb)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 8)
	card.add_child(vbox)

	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 8)
	vbox.add_child(top_row)

	var cost_lbl := Label.new()
	cost_lbl.text = "[%d AP]" % cost
	cost_lbl.add_theme_font_size_override("font_size", 12)
	cost_lbl.add_theme_color_override("font_color", accent)
	top_row.add_child(cost_lbl)

	var name_lbl := Label.new()
	name_lbl.text = cname
	name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_lbl.clip_text = true
	name_lbl.add_theme_font_size_override("font_size", 15)
	top_row.add_child(name_lbl)

	var meta_lbl := Label.new()
	meta_lbl.text = "%s // %s" % [kind.to_upper(), rarity]
	meta_lbl.add_theme_font_size_override("font_size", 10)
	meta_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	vbox.add_child(meta_lbl)

	var cmd_panel := PanelContainer.new()
	cmd_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, FuiThemeBuilder.BORDER_DEFAULT, 1, 8, 5))
	var cmd_lbl := Label.new()
	cmd_lbl.text = "$ " + cmd
	cmd_lbl.clip_text = true
	cmd_lbl.add_theme_font_size_override("font_size", 11)
	cmd_lbl.add_theme_color_override("font_color", accent)
	cmd_panel.add_child(cmd_lbl)
	vbox.add_child(cmd_panel)

	var desc_lbl := Label.new()
	desc_lbl.text = desc
	desc_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc_lbl.add_theme_font_size_override("font_size", 12)
	desc_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	vbox.add_child(desc_lbl)

	var pick_btn := Button.new()
	pick_btn.custom_minimum_size = Vector2(0, 34)
	pick_btn.disabled = _card_claimed
	pick_btn.text = "已领取 ✓" if _card_claimed else "收入牌组 ▸"
	pick_btn.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("161c24"), accent, 1, 10, 6))
	pick_btn.add_theme_color_override("font_color", accent)
	pick_btn.pressed.connect(_on_card_picked.bind(cid))
	vbox.add_child(pick_btn)

	return card


func _on_card_picked(card_id: String) -> void:
	if _card_claimed:
		return
	_card_claimed = true
	_play_sfx(&"card_play")
	_refresh_view()
	card_reward_chosen.emit(card_id)


func _on_skip_cards_pressed() -> void:
	if _card_claimed:
		return
	_card_claimed = true
	_play_sfx(&"ui_click")
	_refresh_view()
	card_reward_chosen.emit("")


func _on_claim_relic_pressed() -> void:
	if _relic_claimed or not _has_relic:
		return
	var relic_val: Variant = _reward_data.get("relic_choice", _reward_data.get("reward_relic", {}))
	if not (relic_val is Dictionary):
		return
	var rid: String = str((relic_val as Dictionary).get("id", ""))
	if rid.is_empty():
		return
	_relic_claimed = true
	_play_sfx(&"victory_chord")
	_refresh_view()
	relic_reward_chosen.emit(rid)


func _on_continue_pressed() -> void:
	_play_sfx(&"ui_click")
	if not _card_claimed:
		card_reward_chosen.emit("")
	_pop_or_free()
	continue_requested.emit()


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
