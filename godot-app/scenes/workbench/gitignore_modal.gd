class_name GitignoreModal
extends Control

## Visual .gitignore Rule Editor Modal (Locked v3 Industrial Minimalist FUI).
## Shows current .gitignore rules, one-click quick chips, custom pattern LineEdit,
## live untracked-match preview, and Signal Orange tracked-file trap warning.
## Zero idle `_process()` loops.

signal rule_submitted(pattern: String)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)
const COL_PANEL_BG := Color("0d1014")
const COL_HEADER_BG := Color("11151b")

const QUICK_PATTERNS: Array[String] = [
	"*.log",
	"*.tmp",
	".env",
	"dist/",
	"build/",
	"*.o",
]

@onready var backdrop_rect: ColorRect = %BackdropRect
@onready var modal_frame: PanelContainer = %ModalFrame
@onready var header_panel: PanelContainer = %HeaderPanel
@onready var header_index_label: Label = %HeaderIndexLabel
@onready var header_title_label: Label = %HeaderTitleLabel
@onready var close_button: Button = %CloseButton
@onready var current_rules_header: Label = %CurrentRulesHeader
@onready var current_rules_panel: PanelContainer = %CurrentRulesPanel
@onready var current_rules_vbox: VBoxContainer = %CurrentRulesVBox
@onready var quick_chips_header: Label = %QuickChipsHeader
@onready var quick_chips_hbox: HBoxContainer = %QuickChipsHBox
@onready var custom_input_header: Label = %CustomInputHeader
@onready var pattern_line_edit: LineEdit = %PatternLineEdit
@onready var submit_rule_button: Button = %SubmitRuleButton
@onready var tracked_warning_panel: PanelContainer = %TrackedWarningPanel
@onready var tracked_warning_label: Label = %TrackedWarningLabel
@onready var preview_panel: PanelContainer = %PreviewPanel
@onready var preview_header_label: Label = %PreviewHeaderLabel
@onready var preview_body_label: Label = %PreviewBodyLabel
@onready var footer_panel: PanelContainer = %FooterPanel
@onready var footer_hint_label: Label = %FooterHintLabel

var _current_rules: Array[String] = []
var _repo_files: Array[Dictionary] = []
var _is_ready: bool = false
var _closing: bool = false
var _last_matched_untracked: Array[String] = []
var _last_matched_tracked: Array[String] = []


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_build_quick_chips()
	_connect_signals()
	_is_ready = true

	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		backdrop_rect.color = Color.TRANSPARENT
	else:
		backdrop_rect.color = COL_BACKDROP

	_rebuild_current_rules_ui()
	_update_live_preview(pattern_line_edit.text)
	focus_default()


func focus_default() -> void:
	if not _is_ready:
		return
	if pattern_line_edit != null and pattern_line_edit.is_visible_in_tree():
		pattern_line_edit.grab_focus()
	elif submit_rule_button != null and submit_rule_button.is_visible_in_tree():
		submit_rule_button.grab_focus()


func on_escape_pressed() -> bool:
	_close_modal()
	return true


func load_context(rules: Array, files: Array) -> void:
	_current_rules.clear()
	for r: Variant in rules:
		var line: String = str(r).strip_edges()
		if not line.is_empty():
			_current_rules.append(line)

	_repo_files.clear()
	for item: Variant in files:
		if item is Dictionary:
			_repo_files.append((item as Dictionary).duplicate(true))

	if _is_ready:
		_rebuild_current_rules_ui()
		_update_live_preview(pattern_line_edit.text)


func set_pattern(pattern: String) -> void:
	if pattern_line_edit != null:
		pattern_line_edit.text = pattern
		pattern_line_edit.caret_column = pattern.length()
	_update_live_preview(pattern)


func get_matched_untracked_files() -> Array[String]:
	return _last_matched_untracked.duplicate()


func get_matched_tracked_files() -> Array[String]:
	return _last_matched_tracked.duplicate()


func is_tracked_warning_visible() -> bool:
	return tracked_warning_panel != null and tracked_warning_panel.visible


func submit_current_pattern() -> void:
	var pat: String = pattern_line_edit.text.strip_edges()
	if pat.is_empty():
		return
	_play_sfx(&"play_card_play")
	rule_submitted.emit(pat)
	_close_modal()


func _connect_signals() -> void:
	close_button.pressed.connect(_close_modal)
	submit_rule_button.pressed.connect(submit_current_pattern)
	pattern_line_edit.text_changed.connect(_update_live_preview)
	pattern_line_edit.text_submitted.connect(func(_txt: String) -> void: submit_current_pattern())


func _build_quick_chips() -> void:
	for child: Node in quick_chips_hbox.get_children():
		child.queue_free()
	for pat: String in QUICK_PATTERNS:
		var chip := Button.new()
		chip.text = "+ %s" % pat
		chip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		chip.custom_minimum_size = Vector2(0.0, 30.0)
		chip.add_theme_font_size_override("font_size", 11)
		var chip_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("111820"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 6, 4)
		var chip_hover: StyleBoxFlat = FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM, Color.WHITE)
		chip.add_theme_stylebox_override("normal", chip_sb)
		chip.add_theme_stylebox_override("hover", chip_hover)
		chip.add_theme_stylebox_override("focus", FuiThemeBuilder.make_box(Color("15232c"), FuiThemeBuilder.ACCENT_ACTION, 2, 6, 4))
		chip.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		chip.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
		chip.pressed.connect(_on_quick_chip_pressed.bind(pat))
		quick_chips_hbox.add_child(chip)


func _on_quick_chip_pressed(pat: String) -> void:
	_play_sfx(&"play_ui_click")
	set_pattern(pat)
	pattern_line_edit.grab_focus()


func _rebuild_current_rules_ui() -> void:
	for child: Node in current_rules_vbox.get_children():
		child.queue_free()
	if _current_rules.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "（当前 .gitignore 尚未配置任何规则）"
		empty_lbl.add_theme_font_size_override("font_size", 11)
		empty_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		current_rules_vbox.add_child(empty_lbl)
		return
	for idx: int in range(_current_rules.size()):
		var rule_txt: String = _current_rules[idx]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var num_lbl := Label.new()
		num_lbl.text = "%02d" % (idx + 1)
		num_lbl.custom_minimum_size = Vector2(24.0, 0.0)
		num_lbl.add_theme_font_size_override("font_size", 10)
		num_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		row.add_child(num_lbl)
		var pat_lbl := Label.new()
		pat_lbl.text = rule_txt
		pat_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pat_lbl.add_theme_font_size_override("font_size", 12)
		pat_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM if not rule_txt.begins_with("#") else FuiThemeBuilder.TEXT_MUTED)
		row.add_child(pat_lbl)
		current_rules_vbox.add_child(row)


func _update_live_preview(raw_pattern: String) -> void:
	_last_matched_untracked.clear()
	_last_matched_tracked.clear()

	var pat: String = raw_pattern.strip_edges()
	submit_rule_button.disabled = pat.is_empty()
	if pat.is_empty():
		tracked_warning_panel.visible = false
		preview_body_label.text = "输入或点选上方快捷规则，即时预览受影响的未追踪文件。"
		preview_body_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
		return

	for f: Dictionary in _repo_files:
		var rel_path: String = str(f.get("path", ""))
		if rel_path.is_empty():
			continue
		if not _matches_gitignore_pattern(rel_path, pat):
			continue
		var st: String = str(f.get("status", "clean")).to_lower()
		var in_head: bool = bool(f.get("in_head", false))
		var in_index: bool = bool(f.get("in_index", false))
		if in_head or in_index or st == "clean" or st == "modified" or st == "staged" or st == "staged_and_modified" or st == "deleted" or st == "conflicted":
			_last_matched_tracked.append(rel_path)
		elif st == "untracked":
			_last_matched_untracked.append(rel_path)

	if not _last_matched_tracked.is_empty():
		tracked_warning_panel.visible = true
		var tracked_joined: String = ", ".join(_last_matched_tracked)
		tracked_warning_label.text = "⚠ 注意：%s 已被追踪！写入 .gitignore 后仍需打出【剥离追踪 git rm --cached】解除追踪！" % tracked_joined
	else:
		tracked_warning_panel.visible = false

	if not _last_matched_untracked.is_empty():
		preview_body_label.text = "✓ 将移入【已忽略 · .gitignore】(%d 项)：%s" % [
			_last_matched_untracked.size(),
			", ".join(_last_matched_untracked),
		]
		preview_body_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	elif not _last_matched_tracked.is_empty():
		preview_body_label.text = "未匹配到新的未追踪文件；匹配到的 %s 当前已在 HEAD/暂存区中被追踪。" % ", ".join(_last_matched_tracked)
		preview_body_label.add_theme_color_override("font_color", Color("ffb899"))
	else:
		preview_body_label.text = "当前工作区暂无匹配 \"%s\" 的未追踪文件（规则仍可提前写入 .gitignore 生效）。" % pat
		preview_body_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)


static func _matches_gitignore_pattern(rel_path: String, pattern: String) -> bool:
	var p: String = pattern.strip_edges()
	if p.is_empty() or p.begins_with("#") or p.begins_with("!"):
		return false
	var norm_path: String = rel_path.replace("\\", "/").trim_prefix("./")
	if p.ends_with("/"):
		var dir_pat: String = p.trim_suffix("/").trim_prefix("/")
		if norm_path == dir_pat or norm_path.begins_with(dir_pat + "/"):
			return true
		for seg: String in norm_path.split("/", false):
			if seg == dir_pat:
				return true
		return false
	if p.begins_with("/"):
		var anchored: String = p.trim_prefix("/")
		return norm_path.match(anchored)
	if p.contains("/"):
		return norm_path.match(p) or norm_path.match("*/" + p)
	var base_name: String = norm_path.get_file()
	return base_name.match(p) or norm_path.match(p)


func _close_modal() -> void:
	if _closing:
		return
	_closing = true
	_play_sfx(&"play_ui_click")
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()
	closed.emit()


func _apply_fui_styling() -> void:
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_PANEL_BG, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	modal_frame.add_theme_stylebox_override("panel", frame_sb)

	header_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_HEADER_BG, Color.TRANSPARENT, 0, 22, 12))
	footer_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 22, 10))

	header_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	header_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	current_rules_header.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	quick_chips_header.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	custom_input_header.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	footer_hint_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	current_rules_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("0a0d12"), FuiThemeBuilder.BORDER_DEFAULT, 1, 10, 8))

	var warn_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("22130b"), FuiThemeBuilder.ACCENT_ACTION, 1, 12, 8)
	warn_sb.border_width_left = 4
	tracked_warning_panel.add_theme_stylebox_override("panel", warn_sb)
	tracked_warning_label.add_theme_color_override("font_color", Color("ffb899"))

	var prev_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e151c"), Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.45), 1, 12, 8)
	prev_sb.border_width_left = 3
	prev_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	preview_panel.add_theme_stylebox_override("panel", prev_sb)
	preview_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	submit_rule_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	submit_rule_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	submit_rule_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	submit_rule_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	submit_rule_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	submit_rule_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
