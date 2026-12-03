class_name TitleScene
extends Control

## Ultra-clean Swiss Tech FUI Entry Screen for Git Spire (Phase 3 Full Edition).
## Provides: 新手学院 (6 课基础引导), 新战役 (ACT 1 → 3), 继续战役, 每日生产急救室,
## 自由沙盒实验室, 本地仓库透视器 (只读), 关卡工坊 / 全幕演练, optional seed input, and 退出.
## Zero idle `_process()` loops.

const WORKSHOP_MODAL_SCENE: PackedScene = preload("res://scenes/workshop/workshop_modal.tscn")

signal puzzle_archive_requested()
signal tutorial_requested(lesson_id: String)
signal new_run_requested(act: int, seed_val: int)
signal continue_run_requested()
signal daily_emergency_requested(date_seed: int)
signal free_sandbox_requested()
signal local_repo_inspector_requested()
signal workshop_browser_requested()

@onready var main_card_panel: PanelContainer = %MainCardPanel
@onready var system_index_label: Label = %SystemIndexLabel
@onready var title_label: Label = %TitleLabel
@onready var subtitle_label: Label = %SubtitleLabel
@onready var puzzle_archive_button: Button = %PuzzleArchiveButton
@onready var tutorial_button: Button = %TutorialButton
@onready var new_campaign_button: Button = %NewCampaignButton
@onready var continue_button: Button = %ContinueButton
@onready var daily_emergency_button: Button = %DailyEmergencyButton
@onready var free_sandbox_button: Button = %FreeSandboxButton
@onready var local_repo_button: Button = %LocalRepoButton
@onready var workshop_button: Button = %WorkshopButton
@onready var quit_button: Button = %QuitButton
@onready var seed_line_edit: LineEdit = %SeedLineEdit
@onready var status_footer_label: Label = %StatusFooterLabel


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_connect_signals()
	_refresh_save_availability()

	puzzle_archive_button.grab_focus()

func _connect_signals() -> void:
	puzzle_archive_button.pressed.connect(_on_puzzle_archive_pressed)
	tutorial_button.pressed.connect(_on_tutorial_pressed)
	new_campaign_button.pressed.connect(_on_new_campaign_pressed)
	continue_button.pressed.connect(_on_continue_pressed)
	daily_emergency_button.pressed.connect(_on_daily_emergency_pressed)
	free_sandbox_button.pressed.connect(_on_free_sandbox_pressed)
	local_repo_button.pressed.connect(_on_local_repo_pressed)
	workshop_button.pressed.connect(_on_workshop_pressed)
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



func _on_puzzle_archive_pressed() -> void:
	_play_sfx(&"play_card_play")
	puzzle_archive_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"open_puzzle_archive"):
		director.call("open_puzzle_archive")
func _on_tutorial_pressed() -> void:
	_play_sfx(&"play_card_play")
	tutorial_requested.emit("tut_01_git_add")
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"start_tutorial_lesson"):
		director.call("start_tutorial_lesson", "tut_01_git_add")


func _on_new_campaign_pressed() -> void:
	_play_sfx(&"play_card_play")
	var seed_val: int = _parse_seed_input()
	new_run_requested.emit(1, seed_val)
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"start_new_run"):
		director.call("start_new_run", 1, seed_val)


func _on_continue_pressed() -> void:
	_play_sfx(&"play_card_play")
	continue_run_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"continue_saved_run"):
		director.call("continue_saved_run")


func _on_daily_emergency_pressed() -> void:
	_play_sfx(&"play_card_play")
	var parsed_seed: int = _parse_seed_input()
	var director: Node = _get_game_director()
	var date_seed: int = parsed_seed
	if date_seed <= 0:
		if director != null and director.has_method(&"compute_today_date_seed"):
			date_seed = int(director.call("compute_today_date_seed"))
		else:
			var d: Dictionary = Time.get_date_dict_from_system()
			date_seed = int(d.get("year", 2026)) * 10000 + int(d.get("month", 12)) * 100 + int(d.get("day", 3))
	daily_emergency_requested.emit(date_seed)
	if director != null and director.has_method(&"start_daily_emergency"):
		director.call("start_daily_emergency", date_seed, false)


func _on_free_sandbox_pressed() -> void:
	_play_sfx(&"play_ui_click")
	free_sandbox_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"start_free_sandbox"):
		director.call("start_free_sandbox")


func _on_local_repo_pressed() -> void:
	_play_sfx(&"play_ui_click")
	local_repo_inspector_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"open_local_repo_inspector"):
		director.call("open_local_repo_inspector")


func _on_workshop_pressed() -> void:
	_play_sfx(&"play_ui_click")
	workshop_browser_requested.emit()
	open_workshop_modal()


func open_workshop_modal() -> WorkshopModal:
	var inst: Node = WORKSHOP_MODAL_SCENE.instantiate()
	if not (inst is WorkshopModal):
		return null
	var modal: WorkshopModal = inst as WorkshopModal
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"push_modal"):
		stack.call("push_modal", modal, self)
	else:
		add_child(modal)
	return modal
func _on_quit_pressed() -> void:
	_play_sfx(&"play_ui_click")
	if is_inside_tree():
		get_tree().quit(0)

func _apply_fui_styling() -> void:
	var card_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0d1014"), FuiThemeBuilder.BORDER_FOCUS, 1, 24, 14)
	card_sb.border_width_top = 4
	card_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	main_card_panel.add_theme_stylebox_override("panel", card_sb)

	system_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	subtitle_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	status_footer_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	# #1 Primary Signal Orange default-focused CTA: 拓扑解谜档案 · 4 章 25 关
	puzzle_archive_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	puzzle_archive_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	puzzle_archive_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	puzzle_archive_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	puzzle_archive_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	puzzle_archive_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)

	# #2 Instrument Cyan Beginner Academy CTA
	var tut_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0f1b22"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 14, 7)
	tut_sb.border_width_left = 3
	tut_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	var tut_hover_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("162933"), Color.WHITE, 1, 14, 7)
	tut_hover_sb.border_width_left = 3
	tut_hover_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	var tut_focus_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("162933"), FuiThemeBuilder.ACCENT_SYSTEM, 2, 14, 7)
	tutorial_button.add_theme_stylebox_override("normal", tut_sb)
	tutorial_button.add_theme_stylebox_override("hover", tut_hover_sb)
	tutorial_button.add_theme_stylebox_override("focus", tut_focus_sb)
	tutorial_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	tutorial_button.add_theme_color_override("font_hover_color", Color.WHITE)
	tutorial_button.add_theme_color_override("font_focus_color", Color.WHITE)

	var campaign_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("131a22"), FuiThemeBuilder.BORDER_FOCUS, 1, 14, 7)
	campaign_sb.border_width_left = 3
	campaign_sb.border_color = FuiThemeBuilder.TEXT_PRIMARY
	var campaign_hover_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("1a2430"), Color.WHITE, 1, 14, 7)
	campaign_hover_sb.border_width_left = 3
	campaign_hover_sb.border_color = FuiThemeBuilder.TEXT_PRIMARY
	var campaign_focus_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("1a2430"), FuiThemeBuilder.ACCENT_ACTION, 2, 14, 7)
	new_campaign_button.add_theme_stylebox_override("normal", campaign_sb)
	new_campaign_button.add_theme_stylebox_override("hover", campaign_hover_sb)
	new_campaign_button.add_theme_stylebox_override("focus", campaign_focus_sb)
	new_campaign_button.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	new_campaign_button.add_theme_color_override("font_hover_color", Color.WHITE)
	new_campaign_button.add_theme_color_override("font_focus_color", Color.WHITE)
	continue_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("111b20"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 14, 6))
	continue_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	var daily_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("191014"), FuiThemeBuilder.ACCENT_DANGER, 1, 10, 6)
	daily_sb.border_width_left = 3
	daily_emergency_button.add_theme_stylebox_override("normal", daily_sb)
	daily_emergency_button.add_theme_color_override("font_color", Color("ff808e"))

	var sandbox_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11171c"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 10, 6)
	sandbox_sb.border_width_left = 3
	free_sandbox_button.add_theme_stylebox_override("normal", sandbox_sb)
	free_sandbox_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	var inspector_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11171c"), FuiThemeBuilder.BORDER_FOCUS, 1, 10, 6)
	inspector_sb.border_width_left = 3
	inspector_sb.border_color = FuiThemeBuilder.TEXT_PRIMARY
	local_repo_button.add_theme_stylebox_override("normal", inspector_sb)

	var workshop_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("17130f"), FuiThemeBuilder.ACCENT_ACTION, 1, 10, 6)
	workshop_sb.border_width_left = 3
	workshop_button.add_theme_stylebox_override("normal", workshop_sb)
	workshop_button.add_theme_color_override("font_color", Color("ffa37a"))

func _get_game_director() -> Node:
	return get_tree().root.get_node_or_null("GameDirector") if is_inside_tree() else null


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
