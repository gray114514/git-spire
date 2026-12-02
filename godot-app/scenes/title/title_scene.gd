class_name TitleScene
extends Control

## Ultra-clean Swiss Tech FUI Entry Screen for Git Spire.
## Provides: 新战役 (ACT 1), 继续战役 (enabled when saved run exists), 快速演练 (凌晨热修精英战),
## optional deterministic seed input, and 退出. Zero idle `_process()` loops.

signal new_run_requested(act: int, seed_val: int)
signal continue_run_requested()
signal quick_drill_requested()

@onready var main_card_panel: PanelContainer = %MainCardPanel
@onready var system_index_label: Label = %SystemIndexLabel
@onready var title_label: Label = %TitleLabel
@onready var subtitle_label: Label = %SubtitleLabel
@onready var new_campaign_button: Button = %NewCampaignButton
@onready var continue_button: Button = %ContinueButton
@onready var quick_drill_button: Button = %QuickDrillButton
@onready var quit_button: Button = %QuitButton
@onready var seed_line_edit: LineEdit = %SeedLineEdit
@onready var status_footer_label: Label = %StatusFooterLabel


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_connect_signals()
	_refresh_save_availability()

	new_campaign_button.grab_focus()


func _connect_signals() -> void:
	new_campaign_button.pressed.connect(_on_new_campaign_pressed)
	continue_button.pressed.connect(_on_continue_pressed)
	quick_drill_button.pressed.connect(_on_quick_drill_pressed)
	quit_button.pressed.connect(_on_quit_pressed)


func _refresh_save_availability() -> void:
	var has_save: bool = false
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"has_saved_run"):
		has_save = bool(director.call("has_saved_run"))
	continue_button.disabled = not has_save
	continue_button.text = "继续战役 // RESUME SAVE ▸" if has_save else "继续战役（暂无存档）"

	var bridge_ok: bool = ClassDB.class_exists(&"GitSpireBridge")
	status_footer_label.text = (
		"ENGINE: RUST GIX + REAL PTY READY  ·  V3 FUI LOCKED  ·  16:9 HIDPI"
		if bridge_ok
		else "ENGINE: UI PREVIEW MODE (GDEXTENSION STANDBY)  ·  V3 FUI LOCKED"
	)


func _parse_seed_input() -> int:
	var raw: String = seed_line_edit.text.strip_edges()
	if raw.is_empty():
		return 0
	if raw.begins_with("#"):
		raw = raw.trim_prefix("#")
	if raw.is_valid_int():
		return absi(int(raw))
	if raw.is_valid_hex_number(false):
		return absi(raw.hex_to_int())
	return absi(raw.hash())


func _on_new_campaign_pressed() -> void:
	_play_sfx(&"card_play")
	var seed_val: int = _parse_seed_input()
	new_run_requested.emit(1, seed_val)
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"start_new_run"):
		director.call("start_new_run", 1, seed_val)


func _on_continue_pressed() -> void:
	_play_sfx(&"card_play")
	continue_run_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"continue_saved_run"):
		director.call("continue_saved_run")


func _on_quick_drill_pressed() -> void:
	_play_sfx(&"ui_click")
	quick_drill_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"start_quick_drill"):
		director.call("start_quick_drill", "act2_hotfix_beast", 20261202)


func _on_quit_pressed() -> void:
	_play_sfx(&"ui_click")
	if is_inside_tree():
		get_tree().quit(0)


func _apply_fui_styling() -> void:
	var card_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0d1014"), FuiThemeBuilder.BORDER_FOCUS, 1, 32, 28)
	card_sb.border_width_top = 4
	card_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	main_card_panel.add_theme_stylebox_override("panel", card_sb)

	system_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	subtitle_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	status_footer_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	new_campaign_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	new_campaign_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	new_campaign_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	new_campaign_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	new_campaign_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	new_campaign_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)

	continue_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("111b20"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 14, 10))
	continue_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)


func _get_game_director() -> Node:
	return get_tree().root.get_node_or_null("GameDirector") if is_inside_tree() else null


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
