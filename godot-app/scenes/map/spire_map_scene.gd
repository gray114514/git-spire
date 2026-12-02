class_name SpireMapScene
extends Control

## Branching Git-DAG Spire Route Map matching docs/git-spire-map-v3.svg.
## Exact 3-column architectural hairline layout:
## - Top 48px Shared Telemetry Bar (Stability 10-seg, Act, Relics, Tokens, Seed, Deck, CLI streak, Title)
## - Left 256px Sector & Node Legend column (ACT 01/02/03 tabs, clickable geometric legend, build telemetry)
## - Center SpireRouteCanvas (4-lane x 9-layer climbing DAG)
## - Right 336px Encounter Briefing column (threat intel, relevant Git cmds, rewards, Pure CLI checkbox, Deploy CTA)
## Automatically opens RewardModal / CampfireModal / ShopModal / EventModal when run phase enters those states.
## Zero idle `_process()` polling; strict GDScript 2.0 static typing.

signal node_deploy_requested(node_id: String, pure_cli_mode: bool)
signal return_to_title_requested()

const RELIC_GLYPHS: Dictionary[String, String] = {
	".gitignore": "⊘",
	"rerere": "↻",
	"reflog_watch": "◷",
	"pre_commit_shield": "⛨",
	"alias_feather": "⚡",
	"bisect_compass": "⌖",
	"stash_pouch": "▤",
	"commit_template": "≡",
	"gpg_seal": "◈",
}

@onready var top_bar_panel: PanelContainer = %TopBarPanel
@onready var stability_segments: HBoxContainer = %StabilitySegments
@onready var stability_value_label: Label = %StabilityValueLabel
@onready var act_code_label: Label = %ActCodeLabel
@onready var act_title_label: Label = %ActTitleLabel
@onready var relic_slots: HBoxContainer = %RelicSlots
@onready var tokens_badge_label: Label = %TokensBadgeLabel
@onready var seed_badge_label: Label = %SeedBadgeLabel
@onready var deck_button: Button = %DeckButton
@onready var cli_streak_label: Label = %CliStreakLabel
@onready var menu_button: Button = %MenuButton

@onready var sector_title_label: Label = %SectorTitleLabel
@onready var sector_meta_label: Label = %SectorMetaLabel
@onready var act1_tab_panel: PanelContainer = %Act1TabPanel
@onready var act1_tab_label: Label = %Act1TabLabel
@onready var act2_tab_panel: PanelContainer = %Act2TabPanel
@onready var act2_tab_label: Label = %Act2TabLabel
@onready var act3_tab_panel: PanelContainer = %Act3TabPanel
@onready var act3_tab_label: Label = %Act3TabLabel
@onready var legend_vbox: VBoxContainer = %LegendVBox
@onready var build_panel: PanelContainer = %BuildPanel
@onready var build_summary_label: Label = %BuildSummaryLabel
@onready var mastery_value_label: Label = %MasteryValueLabel
@onready var mastery_fill_rect: ColorRect = %MasteryFillRect

@onready var route_canvas: SpireRouteCanvas = %SpireRouteCanvas

@onready var briefing_title_label: Label = %BriefingTitleLabel
@onready var briefing_meta_label: Label = %BriefingMetaLabel
@onready var threat_panel: PanelContainer = %ThreatPanel
@onready var threat_body_label: Label = %ThreatBodyLabel
@onready var commands_hbox: HBoxContainer = %CommandsHBox
@onready var rewards_panel: PanelContainer = %RewardsPanel
@onready var rewards_body_label: Label = %RewardsBodyLabel
@onready var pure_cli_checkbox: CheckBox = %PureCliCheckbox
@onready var deploy_button: Button = %DeployButton
@onready var status_banner_panel: PanelContainer = %StatusBannerPanel
@onready var status_banner_label: Label = %StatusBannerLabel
@onready var advance_act_button: Button = %AdvanceActButton

var _run_state: Dictionary = {}
var _selected_node: Dictionary = {}
var _active_overlay_phase: String = ""
var _active_overlay_node: Control = null


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_build_legend_rows()
	_connect_signals()

	var director: Node = _get_game_director()
	if director != null:
		if director.has_signal(&"run_state_updated") and not director.is_connected(&"run_state_updated", apply_run_state):
			director.connect(&"run_state_updated", apply_run_state)
		var existing: Variant = director.call("get_cached_run_state") if director.has_method(&"get_cached_run_state") else {}
		if existing is Dictionary and not (existing as Dictionary).is_empty():
			apply_run_state(existing as Dictionary)
		else:
			apply_run_state(_build_fallback_run_state())
	else:
		apply_run_state(_build_fallback_run_state())

	deploy_button.grab_focus()


func _exit_tree() -> void:
	var director: Node = _get_game_director()
	if director != null and director.is_connected(&"run_state_updated", apply_run_state):
		director.disconnect(&"run_state_updated", apply_run_state)


func get_route_canvas() -> SpireRouteCanvas:
	return route_canvas


func get_selected_node() -> Dictionary:
	return _selected_node


func apply_run_state(run_state: Dictionary) -> void:
	_run_state = run_state.duplicate(true)

	var hp: int = int(run_state.get("hp", 80))
	var max_hp: int = maxi(1, int(run_state.get("max_hp", 80)))
	_build_stability_gauge(hp, max_hp)

	var act: int = int(run_state.get("act", 1))
	var act_title: String = str(run_state.get("act_title", _default_act_title(act)))
	act_code_label.text = "CAMPAIGN ROUTE // ACT.%02d" % act
	act_title_label.text = "%s · 分支高塔导航" % act_title
	sector_title_label.text = act_title
	var map_dict: Dictionary = run_state.get("map", {}) if run_state.get("map", {}) is Dictionary else {}
	var layers: int = int(map_dict.get("total_layers", 9))
	sector_meta_label.text = "ACT %02d OF 03 · %d LAYERS" % [act, layers]
	_update_act_tabs(act)

	var tokens: int = int(run_state.get("tokens", 80))
	tokens_badge_label.text = "◈ %d TOKEN" % tokens

	var seed_hex: String = str(run_state.get("seed_hex", "#%06X" % (int(run_state.get("seed", 0)) & 0xFFFFFF)))
	seed_badge_label.text = "SEED: %s" % seed_hex

	var deck_val: Variant = run_state.get("deck", [])
	var deck_arr: Array = deck_val if deck_val is Array else []
	var upgraded_cnt: int = 0
	for item: Variant in deck_arr:
		if item is Dictionary and bool((item as Dictionary).get("upgraded", false)):
			upgraded_cnt += 1
	deck_button.text = "牌组 %d" % deck_arr.size()

	var streak: int = int(run_state.get("pure_cli_streak", 0))
	cli_streak_label.text = "★ %d CLI" % streak
	build_summary_label.text = "牌组精简度：%d 张（%d 升级+）\n纯 CLI 连续通关：%d 场\n当前代币：◈ %d" % [
		deck_arr.size(),
		upgraded_cnt,
		streak,
		tokens,
	]

	# Relics rail
	var relics_val: Variant = run_state.get("relic_details", run_state.get("relics", []))
	if relics_val is Array:
		_build_relic_rail(relics_val as Array)

	# Compute visited mastery %
	var nodes_val: Variant = map_dict.get("nodes", [])
	var visited_cnt: int = 0
	var total_layers_cleared: int = 0
	if nodes_val is Array:
		for item: Variant in nodes_val:
			if item is Dictionary:
				var n: Dictionary = item
				if bool(n.get("visited", false)) or str(n.get("status", "")) == "cleared":
					visited_cnt += 1
					total_layers_cleared = maxi(total_layers_cleared, int(n.get("layer", 0)))
	var pct: int = clampi(int(round(float(total_layers_cleared) / float(maxi(1, layers)) * 100.0)), 0, 100)
	mastery_value_label.text = "%d%%" % pct
	mastery_fill_rect.anchor_right = float(pct) / 100.0

	var head_id: String = str(run_state.get("head_node_id", ""))
	if run_state.get("head_node_id", null) == null:
		head_id = ""
	route_canvas.load_map(map_dict, head_id)

	var phase: String = str(run_state.get("phase", "map")).to_lower()
	_handle_run_phase(phase, run_state)


func _handle_run_phase(phase: String, run_state: Dictionary) -> void:
	# Handle Act Clear / Victory / Game Over banners right in the right column
	var is_act_clear: bool = (phase == "act_clear")
	var is_victory: bool = (phase == "victory")
	var is_game_over: bool = (phase == "game_over" or phase == "defeat")

	status_banner_panel.visible = is_act_clear or is_victory or is_game_over
	advance_act_button.visible = is_act_clear
	if is_act_clear:
		status_banner_label.text = "ACT.%02d BOSS 已清除！准备跃迁至下一章高塔。" % int(run_state.get("act", 1))
		status_banner_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	elif is_victory:
		status_banner_label.text = "战役通关！所有高塔事故均已完美收口。"
		status_banner_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	elif is_game_over:
		status_banner_label.text = "仓库稳定度归零，本次攀塔已终止。返回主菜单重新开局。"
		status_banner_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)

	# Only open support overlays when in this scene and phase requires one
	if not is_inside_tree():
		return
	if phase == "reward":
		var payload: Dictionary = _pick_phase_dict(run_state, "pending_reward")
		_open_or_update_reward_modal(payload)
	elif phase == "campfire":
		var payload: Dictionary = _pick_phase_dict(run_state, "active_campfire")
		_open_or_update_campfire_modal(payload)
	elif phase == "shop":
		var payload: Dictionary = _pick_phase_dict(run_state, "active_shop")
		var deck_val: Variant = run_state.get("deck", [])
		_open_or_update_shop_modal(payload, int(run_state.get("tokens", 0)), deck_val if deck_val is Array else [])
	elif phase == "event":
		var payload: Dictionary = _pick_phase_dict(run_state, "active_event")
		_open_or_update_event_modal(payload)
	else:
		_close_active_phase_overlay()


func _pick_phase_dict(run_state: Dictionary, primary_key: String) -> Dictionary:
	var p: Variant = run_state.get(primary_key, null)
	if p is Dictionary and not (p as Dictionary).is_empty():
		return p as Dictionary
	var fallback: Variant = run_state.get("active_node_payload", {})
	return fallback as Dictionary if fallback is Dictionary else {}


func _open_or_update_reward_modal(payload: Dictionary) -> void:
	if _active_overlay_phase == "reward" and _active_overlay_node is RewardModal and is_instance_valid(_active_overlay_node):
		(_active_overlay_node as RewardModal).load_reward_data(payload)
		return
	_close_active_phase_overlay()
	var modal := RewardModal.new()
	modal.card_reward_chosen.connect(_on_reward_card_chosen)
	modal.relic_reward_chosen.connect(_on_reward_relic_chosen)
	modal.continue_requested.connect(_on_overlay_closed_manually)
	_push_phase_overlay("reward", modal)
	modal.load_reward_data(payload)


func _open_or_update_campfire_modal(payload: Dictionary) -> void:
	if _active_overlay_phase == "campfire" and _active_overlay_node is CampfireModal and is_instance_valid(_active_overlay_node):
		(_active_overlay_node as CampfireModal).load_campfire_data(payload)
		return
	_close_active_phase_overlay()
	var modal := CampfireModal.new()
	modal.campfire_action_chosen.connect(_on_campfire_action_chosen)
	modal.closed.connect(_on_overlay_closed_manually)
	_push_phase_overlay("campfire", modal)
	modal.load_campfire_data(payload)


func _open_or_update_shop_modal(payload: Dictionary, tokens: int, deck: Array) -> void:
	if _active_overlay_phase == "shop" and _active_overlay_node is ShopModal and is_instance_valid(_active_overlay_node):
		(_active_overlay_node as ShopModal).load_shop_data(payload, tokens, deck)
		return
	_close_active_phase_overlay()
	var modal := ShopModal.new()
	modal.shop_buy_requested.connect(_on_shop_buy_requested)
	modal.shop_closed.connect(_on_overlay_closed_manually)
	_push_phase_overlay("shop", modal)
	modal.load_shop_data(payload, tokens, deck)


func _open_or_update_event_modal(payload: Dictionary) -> void:
	if _active_overlay_phase == "event" and _active_overlay_node is EventModal and is_instance_valid(_active_overlay_node):
		(_active_overlay_node as EventModal).load_event_data(payload)
		return
	_close_active_phase_overlay()
	var modal := EventModal.new()
	modal.option_chosen.connect(_on_event_option_chosen)
	modal.closed.connect(_on_overlay_closed_manually)
	_push_phase_overlay("event", modal)
	modal.load_event_data(payload)


func _push_phase_overlay(phase_name: String, modal: Control) -> void:
	_active_overlay_phase = phase_name
	_active_overlay_node = modal
	var stack: Node = _get_screen_stack()
	if stack != null and stack.has_method(&"push_modal"):
		stack.call("push_modal", modal, self)
	else:
		add_child(modal)


func _close_active_phase_overlay() -> void:
	if _active_overlay_node != null and is_instance_valid(_active_overlay_node):
		var stack: Node = _get_screen_stack()
		if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == _active_overlay_node:
			stack.call("pop_specific", _active_overlay_node, true)
		else:
			_active_overlay_node.queue_free()
	_active_overlay_node = null
	_active_overlay_phase = ""


func _on_overlay_closed_manually() -> void:
	_active_overlay_node = null
	_active_overlay_phase = ""


func _on_reward_card_chosen(card_id: String) -> void:
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"claim_card_reward"):
		director.call("claim_card_reward", card_id)


func _on_reward_relic_chosen(relic_id: String) -> void:
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"claim_relic_reward"):
		director.call("claim_relic_reward", relic_id)


func _on_campfire_action_chosen(action: String, card_instance_id: int) -> void:
	_active_overlay_node = null
	_active_overlay_phase = ""
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"campfire_action"):
		director.call("campfire_action", action, card_instance_id)


func _on_shop_buy_requested(kind: String, item_id: String) -> void:
	if kind == "leave":
		_active_overlay_node = null
		_active_overlay_phase = ""
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"shop_buy"):
		director.call("shop_buy", kind, item_id)


func _on_event_option_chosen(option_id: String) -> void:
	_active_overlay_node = null
	_active_overlay_phase = ""
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"choose_event_option"):
		director.call("choose_event_option", option_id)


func _connect_signals() -> void:
	route_canvas.node_selected.connect(_on_node_selected)
	route_canvas.node_activated.connect(_on_node_activated)
	deploy_button.pressed.connect(_on_deploy_pressed)
	deck_button.pressed.connect(_on_deck_button_pressed)
	menu_button.pressed.connect(_on_menu_button_pressed)
	advance_act_button.pressed.connect(_on_advance_act_pressed)


func _on_node_selected(node_dict: Dictionary) -> void:
	_selected_node = node_dict
	var kind: String = str(node_dict.get("kind", "battle")).to_lower()
	var layer_i: int = int(node_dict.get("layer", 1))
	var par: int = int(node_dict.get("par_turns", 4))
	var reachable: bool = bool(node_dict.get("reachable", false)) or str(node_dict.get("status", "")) == "reachable"

	briefing_title_label.text = str(node_dict.get("title", "遭遇节点"))
	briefing_meta_label.text = "FL.%02d %s // PAR: %d TURNS" % [layer_i, kind.to_upper(), par]

	var threat_txt: String = str(node_dict.get("threat_summary", node_dict.get("subtitle", "")))
	if threat_txt.is_empty():
		match kind:
			"campfire":
				threat_txt = "安全维护节点：升级卡牌 (+)、精简冗余牌或恢复 +20 仓库稳定度。"
			"shop":
				threat_txt = "工程配置交易所：消耗配置代币选购高阶 Git 卡牌、被动遗物或移除冗余牌。"
			"event":
				threat_txt = "突发生产技术抉择：权衡仓库稳定度、代币收益与构筑改动。"
			"elite":
				threat_txt = "高危线上救火事故：并发远端袭击与冲突压力更高，击败必掉工程遗物。"
			"boss":
				threat_txt = "关底 Boss 复合事故：检验本章核心 Git 机制掌控力，通关节锁下一章。"
			_:
				threat_txt = "常规 Git 事故遭遇战：按右侧断言收口仓库拓扑即可获胜。"
	threat_body_label.text = threat_txt

	# Relevant Git commands chips
	for c: Node in commands_hbox.get_children():
		c.queue_free()
	var cmds_val: Variant = node_dict.get("commands", [])
	var cmds: Array = cmds_val if cmds_val is Array else []
	if cmds.is_empty():
		cmds = ["git status", "git add", "git commit"]
	for item: Variant in cmds:
		var chip := PanelContainer.new()
		chip.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("11151b"), FuiThemeBuilder.BORDER_DEFAULT, 1, 8, 3))
		var lbl := Label.new()
		lbl.text = str(item)
		lbl.add_theme_font_size_override("font_size", 10)
		lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		chip.add_child(lbl)
		commands_hbox.add_child(chip)

	match kind:
		"elite":
			rewards_body_label.text = "◆ 稀有 Git 卡牌三选一\n◆ 1 件工程遗物（精英保底掉落）\n◈ +65 配置代币\n★ 纯 CLI 通关额外奖励：免费升级 1 张牌"
		"boss":
			rewards_body_label.text = "◆ 稀有/史诗卡牌三选一\n◆ 1 件 Boss 工程遗物\n◈ +100 配置代币 · 通关本章"
		"campfire":
			rewards_body_label.text = "◆ 升级 1 张牌 (+)\n◆ 或移出 1 张冗余牌\n◆ 或恢复 +20 仓库稳定度"
		"shop":
			rewards_body_label.text = "◆ 选购 3 张随机 Git 卡牌\n◆ 选购 2 件被动工程遗物\n◆ 牌组精简服务 (◈ 50)"
		"event":
			rewards_body_label.text = "◆ 未知风险/收益技术抉择\n◆ 可能获得额外代币、遗物或卡牌升级"
		_:
			rewards_body_label.text = "◆ Git 卡牌三选一\n◈ +35 配置代币\n★ 纯 CLI 通关额外奖励：免费升级 1 张牌"

	var is_combat: bool = (kind == "battle" or kind == "elite" or kind == "boss")
	pure_cli_checkbox.visible = is_combat
	deploy_button.disabled = not reachable
	if not reachable:
		deploy_button.text = "未连通节点（不可达）"
	elif is_combat:
		deploy_button.text = "部署并进入战斗 [ ENTER ] ▸"
	else:
		deploy_button.text = "进入节点 [ ENTER ] ▸"


func _on_node_activated(node_dict: Dictionary) -> void:
	_selected_node = node_dict
	_on_deploy_pressed()


func _on_deploy_pressed() -> void:
	if _selected_node.is_empty():
		return
	var nid: String = str(_selected_node.get("id", ""))
	if nid.is_empty():
		return
	var reachable: bool = bool(_selected_node.get("reachable", false)) or str(_selected_node.get("status", "")) == "reachable"
	if not reachable:
		return
	var pure_cli: bool = pure_cli_checkbox.button_pressed
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_card_play"):
		am.call("play_card_play")

	node_deploy_requested.emit(nid, pure_cli)
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"select_map_node"):
		director.call("select_map_node", nid, pure_cli)


func _on_deck_button_pressed() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_ui_click"):
		am.call("play_ui_click")
	var modal := DeckViewerModal.new()
	var deck_val: Variant = _run_state.get("deck", [])
	var stack: Node = _get_screen_stack()
	if stack != null and stack.has_method(&"push_modal"):
		stack.call("push_modal", modal, self)
	else:
		add_child(modal)
	modal.load_deck(deck_val if deck_val is Array else [])


func _on_menu_button_pressed() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_ui_click"):
		am.call("play_ui_click")
	return_to_title_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"goto_title"):
		director.call("goto_title")


func _on_advance_act_pressed() -> void:
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"advance_to_next_act"):
		director.call("advance_to_next_act")


func _build_legend_rows() -> void:
	for c: Node in legend_vbox.get_children():
		c.queue_free()
	var items: Array[Dictionary] = [
		{"kind": "battle", "glyph": "○", "name": "常规事故战", "tag": "BATTLE", "col": Color("cfd6e0")},
		{"kind": "elite", "glyph": "◆", "name": "精英线上救火", "tag": "ELITE", "col": FuiThemeBuilder.ACCENT_DANGER},
		{"kind": "campfire", "glyph": "▲", "name": "篝火 · 卡牌升级+", "tag": "FORGE", "col": FuiThemeBuilder.ACCENT_ACTION},
		{"kind": "event", "glyph": "□", "name": "技术抉择事件", "tag": "EVENT", "col": FuiThemeBuilder.ACCENT_SYSTEM},
		{"kind": "shop", "glyph": "⬡", "name": "遗物配置商店", "tag": "SHOP", "col": Color("8c96a6")},
		{"kind": "boss", "glyph": "⬢", "name": "关底 Boss 事故", "tag": "BOSS", "col": FuiThemeBuilder.ACCENT_DANGER},
	]
	for item: Dictionary in items:
		var btn := Button.new()
		btn.flat = true
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.custom_minimum_size = Vector2(0, 26)
		btn.text = "%s  %s   [%s]" % [str(item["glyph"]), str(item["name"]), str(item["tag"])]
		btn.add_theme_font_size_override("font_size", 11)
		btn.add_theme_color_override("font_color", item["col"] as Color)
		btn.pressed.connect(route_canvas.set_highlighted_kind.bind(str(item["kind"])))
		legend_vbox.add_child(btn)


func _build_stability_gauge(current_hp: int, max_hp: int) -> void:
	for child: Node in stability_segments.get_children():
		child.queue_free()
	var total_segments: int = 10
	var filled: int = int(round(float(current_hp) / maxf(1.0, float(max_hp)) * float(total_segments)))
	for i: int in range(total_segments):
		var seg := ColorRect.new()
		seg.custom_minimum_size = Vector2(8.0, 12.0)
		seg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if i < filled - 1:
			seg.color = FuiThemeBuilder.TEXT_PRIMARY
		elif i == filled - 1 and filled > 0:
			seg.color = FuiThemeBuilder.ACCENT_ACTION
		else:
			seg.color = Color("1d222b")
		stability_segments.add_child(seg)
	stability_value_label.text = "%d/%d" % [current_hp, max_hp]


func _build_relic_rail(relics: Array) -> void:
	for child: Node in relic_slots.get_children():
		child.queue_free()
	var count: int = 0
	for item: Variant in relics:
		var rid: String = ""
		var rname: String = ""
		var rdesc: String = ""
		if item is Dictionary:
			var r: Dictionary = item
			rid = str(r.get("id", ""))
			rname = str(r.get("name", rid))
			rdesc = str(r.get("desc", ""))
		else:
			rid = str(item)
			rname = rid
		if rid.is_empty():
			continue
		var slot := PanelContainer.new()
		slot.custom_minimum_size = Vector2(26, 26)
		slot.tooltip_text = "%s\n%s" % [rname, rdesc]
		slot.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("13171d"), FuiThemeBuilder.BORDER_FOCUS, 1, 2, 1))
		var lbl := Label.new()
		lbl.text = RELIC_GLYPHS.get(rid, "◇")
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.add_theme_font_size_override("font_size", 12)
		slot.add_child(lbl)
		relic_slots.add_child(slot)
		count += 1
	for _i: int in range(maxi(0, 6 - count)):
		var empty_slot := PanelContainer.new()
		empty_slot.custom_minimum_size = Vector2(26, 26)
		empty_slot.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color.TRANSPARENT, Color("222831"), 1, 2, 1))
		relic_slots.add_child(empty_slot)


func _update_act_tabs(active_act: int) -> void:
	var panels: Array[PanelContainer] = [act1_tab_panel, act2_tab_panel, act3_tab_panel]
	var labels: Array[Label] = [act1_tab_label, act2_tab_label, act3_tab_label]
	var names: Array[String] = ["ACT.01  单兵废墟", "ACT.02  分叉高塔", "ACT.03  深渊内核"]
	for i: int in range(3):
		var a_num: int = i + 1
		if a_num < active_act:
			panels[i].add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("0f1518"), FuiThemeBuilder.BORDER_DEFAULT, 1, 10, 4))
			labels[i].text = "✓ " + names[i]
			labels[i].add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		elif a_num == active_act:
			var sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("181310"), FuiThemeBuilder.ACCENT_ACTION, 1, 10, 5)
			sb.border_width_left = 3
			panels[i].add_theme_stylebox_override("panel", sb)
			labels[i].text = "● " + names[i]
			labels[i].add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
		else:
			panels[i].add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, Color("1e242d"), 1, 10, 4))
			labels[i].text = "○ " + names[i]
			labels[i].add_theme_color_override("font_color", Color("4e5866"))


func _default_act_title(act: int) -> String:
	match act:
		1:
			return "单兵废墟"
		2:
			return "分叉高塔"
		_:
			return "深渊内核"


func _apply_fui_styling() -> void:
	top_bar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, Color.TRANSPARENT, 0, 14, 6))
	act_code_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	tokens_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	seed_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	cli_streak_label.add_theme_color_override("font_color", Color("ff8f5e"))
	sector_meta_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	mastery_value_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	var build_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("10141a"), FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 8)
	build_sb.border_width_left = 3
	build_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	build_panel.add_theme_stylebox_override("panel", build_sb)

	briefing_meta_label.add_theme_color_override("font_color", Color("ff7381"))
	var threat_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("140d10"), Color("4d1d26"), 1, 12, 8)
	threat_sb.border_width_left = 3
	threat_sb.border_color = FuiThemeBuilder.ACCENT_DANGER
	threat_panel.add_theme_stylebox_override("panel", threat_sb)

	var rew_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0f1419"), FuiThemeBuilder.BORDER_DEFAULT, 1, 12, 8)
	rew_sb.border_width_left = 3
	rew_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	rewards_panel.add_theme_stylebox_override("panel", rew_sb)

	deploy_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	deploy_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	deploy_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	deploy_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	deploy_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	deploy_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)

	advance_act_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM))
	advance_act_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)


func _get_screen_stack() -> Node:
	return get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null


func _get_game_director() -> Node:
	return get_tree().root.get_node_or_null("GameDirector") if is_inside_tree() else null


func _build_fallback_run_state() -> Dictionary:
	return {
		"schema_version": 1,
		"seed": 20261202,
		"seed_hex": "#7A4F2C",
		"act": 1,
		"act_title": "单兵废墟",
		"hp": 80,
		"max_hp": 80,
		"tokens": 80,
		"pure_cli_streak": 0,
		"head_node_id": "",
		"phase": "map",
		"relic_details": [
			{"id": ".gitignore", "name": ".gitignore 护符", "desc": "自动忽略构建垃圾产物"},
			{"id": "pre_commit_shield", "name": "pre-commit 护盾", "desc": "吸收首次 5 点稳定度伤害"},
		],
		"deck": [
			{"run_card_id": 1, "card_id": "add_all", "name": "暂存变更", "kind": "skill", "cost": 1, "command_template": "git add .", "description": "暂存全部修改", "upgraded": false},
			{"run_card_id": 2, "card_id": "commit", "name": "固化快照", "kind": "skill", "cost": 1, "command_template": "git commit -m \"feat\"", "description": "固化暂存快照", "upgraded": false},
			{"run_card_id": 3, "card_id": "add_patch", "name": "精准手术刀+", "kind": "skill", "cost": 1, "command_template": "git add -p {target}", "description": "拆块精准暂存", "upgraded": true},
		],
		"map": {
			"act": 1,
			"total_layers": 9,
			"lanes": ["lane/safe", "lane/main", "lane/hotfix", "lane/risk"],
			"nodes": [
				{"id": "a1_l1_n1", "layer": 1, "lane": 1, "kind": "battle", "title": "首次提交 · 干净工作区", "encounter_id": "act1_first_commit", "children": ["a1_l2_n1", "a1_l2_n2"], "visited": false, "reachable": true, "par_turns": 3, "commands": ["git status", "git add", "git commit"]},
				{"id": "a1_l1_n2", "layer": 1, "lane": 2, "kind": "battle", "title": "忽略产物 · 日志清理", "encounter_id": "act1_ignore_noise", "children": ["a1_l2_n2"], "visited": false, "reachable": true, "par_turns": 3, "commands": ["git status", "git add"]},
				{"id": "a1_l2_n1", "layer": 2, "lane": 0, "kind": "event", "title": "凌晨值班审批", "children": ["a1_l3_n1"], "visited": false, "reachable": false},
				{"id": "a1_l2_n2", "layer": 2, "lane": 2, "kind": "elite", "title": "精英 · 秘钥拆块拆弹", "encounter_id": "act1_secret_hunk", "children": ["a1_l3_n2"], "visited": false, "reachable": false, "par_turns": 4, "commands": ["git add -p", "git commit"]},
				{"id": "a1_l3_n1", "layer": 3, "lane": 1, "kind": "campfire", "title": "篝火 · 卡牌锻造", "children": ["a1_l9_boss"], "visited": false, "reachable": false},
				{"id": "a1_l3_n2", "layer": 3, "lane": 2, "kind": "shop", "title": "遗物配置商店", "children": ["a1_l9_boss"], "visited": false, "reachable": false},
				{"id": "a1_l9_boss", "layer": 9, "lane": 1, "kind": "boss", "title": "Act 1 Boss · 历史污染总闸", "encounter_id": "act1_boss_history", "children": [], "visited": false, "reachable": false, "par_turns": 6, "commands": ["git add -p", "git rebase -i", "git commit"]},
			],
		},
	}
