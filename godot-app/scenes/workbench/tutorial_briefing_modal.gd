class_name TutorialBriefingModal
extends Control

## Act 0 Beginner Academy Concept Briefing Overlay (Locked v3 Industrial Minimalist FUI).
## Displays structured single-concept lesson metadata (why play cards, what the Git command does,
## and what visual delta to watch for), focused on the Signal Orange CTA so Enter/Space/click
## dismisses cleanly back to the battlefield. Zero idle `_process()` loops.

signal dismissed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)
const COL_PANEL_BG := Color("0d1014")
const COL_HEADER_BG := Color("11151b")

@onready var backdrop_rect: ColorRect = %BackdropRect
@onready var modal_frame: PanelContainer = %ModalFrame
@onready var header_panel: PanelContainer = %HeaderPanel
@onready var concept_badge_label: Label = %ConceptBadgeLabel
@onready var academy_tag_label: Label = %AcademyTagLabel
@onready var concept_title_label: Label = %ConceptTitleLabel
@onready var why_card_panel: PanelContainer = %WhyCardPanel
@onready var why_header_label: Label = %WhyHeaderLabel
@onready var why_body_label: Label = %WhyBodyLabel
@onready var command_card_panel: PanelContainer = %CommandCardPanel
@onready var command_header_label: Label = %CommandHeaderLabel
@onready var command_body_label: Label = %CommandBodyLabel
@onready var watch_card_panel: PanelContainer = %WatchCardPanel
@onready var watch_header_label: Label = %WatchHeaderLabel
@onready var watch_body_label: Label = %WatchBodyLabel
@onready var footer_panel: PanelContainer = %FooterPanel
@onready var hint_label: Label = %HintLabel
@onready var start_lesson_button: Button = %StartLessonButton

var _tutorial_data: Dictionary = {}
var _is_ready: bool = false
var _closing: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	start_lesson_button.pressed.connect(dismiss)
	_is_ready = true

	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		backdrop_rect.color = Color.TRANSPARENT
	else:
		backdrop_rect.color = COL_BACKDROP

	if not _tutorial_data.is_empty():
		_render_tutorial_data()
	focus_default()


func focus_default() -> void:
	if not _is_ready:
		return
	if start_lesson_button != null and start_lesson_button.is_visible_in_tree():
		start_lesson_button.grab_focus()


func on_escape_pressed() -> bool:
	dismiss()
	return true


func _unhandled_key_input(event: InputEvent) -> void:
	if not is_visible_in_tree() or _closing:
		return
	if not (event is InputEventKey):
		return
	var key_ev: InputEventKey = event
	if not key_ev.pressed or key_ev.echo:
		return
	if key_ev.keycode == KEY_ENTER or key_ev.keycode == KEY_KP_ENTER or key_ev.keycode == KEY_SPACE or key_ev.keycode == KEY_ESCAPE:
		dismiss()
		if get_viewport() != null:
			get_viewport().set_input_as_handled()


func load_tutorial_data(tutorial_meta: Dictionary) -> void:
	_tutorial_data = tutorial_meta.duplicate(true)
	if _is_ready:
		_render_tutorial_data()


func get_loaded_lesson_number() -> int:
	return int(_tutorial_data.get("lesson_number", 0))


func dismiss() -> void:
	if _closing:
		return
	_closing = true
	_play_sfx(&"play_ui_click")
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()
	dismissed.emit()


func _render_tutorial_data() -> void:
	var lesson_num: int = int(_tutorial_data.get("lesson_number", 1))
	var total_lessons: int = maxi(1, int(_tutorial_data.get("total_lessons", 6)))
	var badge: String = str(_tutorial_data.get("concept_badge", "")).strip_edges()
	if badge.is_empty():
		badge = "LESSON %02d/%02d // GIT BASICS" % [lesson_num, total_lessons]
	var title: String = str(_tutorial_data.get("concept_title", "本课概念讲解")).strip_edges()
	var why_txt: String = str(_tutorial_data.get("why_play_cards", "")).strip_edges()
	var cmd_txt: String = str(_tutorial_data.get("command_explained", "")).strip_edges()
	var watch_txt: String = str(_tutorial_data.get("watch_for", "")).strip_edges()

	concept_badge_label.text = badge
	academy_tag_label.text = "新手学院 · 第 %d / %d 课" % [lesson_num, total_lessons]
	concept_title_label.text = title
	why_body_label.text = why_txt if not why_txt.is_empty() else "打出 1 张卡牌 = 执行 1 条真实 Git 命令，让仓库满足右侧全部【击破条件】即可获胜。"
	command_body_label.text = cmd_txt if not cmd_txt.is_empty() else "观察下方高亮卡牌上的命令模板，点击即可执行。"
	watch_body_label.text = watch_txt if not watch_txt.is_empty() else "出牌后观察左侧三区矩阵与中央提交图的变化。"


func _apply_fui_styling() -> void:
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_PANEL_BG, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	modal_frame.add_theme_stylebox_override("panel", frame_sb)

	header_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_HEADER_BG, Color.TRANSPARENT, 0, 24, 14))
	footer_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 24, 12))

	concept_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	academy_tag_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	concept_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	hint_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	var why_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11161d"), FuiThemeBuilder.BORDER_DEFAULT, 1, 16, 12)
	why_sb.border_width_left = 3
	why_sb.border_color = FuiThemeBuilder.TEXT_SECONDARY
	why_card_panel.add_theme_stylebox_override("panel", why_sb)
	why_header_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	why_body_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)

	var cmd_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e181e"), Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.45), 1, 16, 12)
	cmd_sb.border_width_left = 3
	cmd_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	command_card_panel.add_theme_stylebox_override("panel", cmd_sb)
	command_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	command_body_label.add_theme_color_override("font_color", Color.WHITE)

	var watch_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("19120e"), Color(FuiThemeBuilder.ACCENT_ACTION, 0.45), 1, 16, 12)
	watch_sb.border_width_left = 3
	watch_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	watch_card_panel.add_theme_stylebox_override("panel", watch_sb)
	watch_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	watch_body_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)

	start_lesson_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	start_lesson_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	start_lesson_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	start_lesson_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	start_lesson_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	start_lesson_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
