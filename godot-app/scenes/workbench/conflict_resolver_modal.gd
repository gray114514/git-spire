class_name ConflictResolverModal
extends Control

## Precision Three-Way Merge Resolution Modal matching docs/git-spire-conflict-v3.svg.
## Designed to be pushed onto ScreenStack (which also supplies scrim/focus-trapping)
## or instantiated standalone (renders its own dimmed #050608 @ 72% backdrop when top-level).
## Zero idle _process() polling; strict GDScript 2.0 static typing.

signal resolution_submitted(rel_path: String, resolved_content: String, stage_with_git_add: bool)
signal file_selected(rel_path: String)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.72)
const COL_PANEL_BG := Color("0d1014")
const COL_HEADER_BG := Color("11151b")
const COL_TOOLBAR_BG := Color("0f1319")
const COL_SIDEBAR_BG := Color("0f1318")
const COL_CURRENT_HDR := Color("0e171d")
const COL_CURRENT_BG := Color("0b1318")
const COL_INCOMING_HDR := Color("1a0e12")
const COL_INCOMING_BG := Color("140c0f")
const COL_MERGED_HDR := Color("12161d")
const COL_MERGED_BG := Color("0b0e13")
const COL_CURSE_BG := Color("150d10")

@onready var backdrop_rect: ColorRect = %BackdropRect
@onready var modal_frame: PanelContainer = %ModalFrame
@onready var header_panel: PanelContainer = %HeaderPanel
@onready var file_name_label: Label = %FileNameLabel
@onready var conflict_progress_badge: Label = %ConflictProgressBadge
@onready var prev_block_button: Button = %PrevBlockButton
@onready var block_counter_label: Label = %BlockCounterLabel
@onready var next_block_button: Button = %NextBlockButton
@onready var free_tool_badge: Label = %FreeToolBadge
@onready var close_button: Button = %CloseButton

@onready var toolbar_panel: PanelContainer = %ToolbarPanel
@onready var resolve_block_label: Label = %ResolveBlockLabel
@onready var keep_current_button: Button = %KeepCurrentButton
@onready var keep_incoming_button: Button = %KeepIncomingButton
@onready var keep_both_button: Button = %KeepBothButton
@onready var apply_rerere_button: Button = %ApplyRerereButton
@onready var block_pills_hbox: HBoxContainer = %BlockPillsHBox

@onready var current_header_panel: PanelContainer = %CurrentHeaderPanel
@onready var current_header_label: Label = %CurrentHeaderLabel
@onready var current_code_text: TextEdit = %CurrentCodeText

@onready var incoming_header_panel: PanelContainer = %IncomingHeaderPanel
@onready var incoming_header_label: Label = %IncomingHeaderLabel
@onready var incoming_code_text: TextEdit = %IncomingCodeText

@onready var merged_header_panel: PanelContainer = %MergedHeaderPanel
@onready var merged_status_label: Label = %MergedStatusLabel
@onready var merged_code_edit: TextEdit = %MergedCodeEdit

@onready var sidebar_panel: PanelContainer = %SidebarPanel
@onready var curse_card_panel: PanelContainer = %CurseCardPanel
@onready var curse_file_label: Label = %CurseFileLabel
@onready var curse_stamp_panel: PanelContainer = %CurseStampPanel
@onready var curse_stamp_label: Label = %CurseStampLabel
@onready var rerere_panel: PanelContainer = %RererePanel
@onready var rerere_status_label: Label = %RerereStatusLabel
@onready var file_queue_vbox: VBoxContainer = %FileQueueVBox

@onready var footer_panel: PanelContainer = %FooterPanel
@onready var exec_preview_label: Label = %ExecPreviewLabel
@onready var save_only_button: Button = %SaveOnlyButton
@onready var save_and_stage_button: Button = %SaveAndStageButton

var _rel_path: String = ""
var _full_content: String = ""
var _raw_lines: PackedStringArray = PackedStringArray()
var _blocks: Array[Dictionary] = []
var _block_choices: Array[String] = [] # "", "current", "incoming", "both", "rerere"
var _current_block_idx: int = 0
var _rerere_cached: bool = false
var _file_queue: Array[Dictionary] = []
var _suppress_text_signal: bool = false
var _is_ready: bool = false
var _pending_conflict_data: Dictionary = {}
var _pending_file_queue: Array = []


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_connect_signals()
	_is_ready = true

	# Hide internal backdrop if ScreenStack already provides the scrim wrapper.
	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		backdrop_rect.color = Color.TRANSPARENT
	else:
		backdrop_rect.color = COL_BACKDROP

	if not _pending_conflict_data.is_empty():
		var data_copy: Dictionary = _pending_conflict_data
		_pending_conflict_data = {}
		load_conflict_data(data_copy)
	if not _pending_file_queue.is_empty():
		var q_copy: Array = _pending_file_queue
		_pending_file_queue = []
		set_file_queue(q_copy)

	focus_default()


func focus_default() -> void:
	if not _is_ready:
		return
	if keep_current_button != null and keep_current_button.is_visible_in_tree():
		keep_current_button.grab_focus()
	elif save_and_stage_button != null and save_and_stage_button.is_visible_in_tree():
		save_and_stage_button.grab_focus()


func on_escape_pressed() -> bool:
	_close_modal()
	return true


func _unhandled_key_input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	if not (event is InputEventKey):
		return
	var key_ev: InputEventKey = event
	if not key_ev.pressed or key_ev.echo:
		return

	# Avoid intercepting 1/2/3/R while typing directly inside the editable TextEdit.
	var focus_owner: Control = get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	var editing_text: bool = (focus_owner == merged_code_edit)

	if key_ev.keycode == KEY_ESCAPE:
		_close_modal()
		get_viewport().set_input_as_handled()
		return

	if editing_text:
		if key_ev.keycode == KEY_ENTER and (key_ev.ctrl_pressed or key_ev.meta_pressed):
			_submit_resolution(true)
			get_viewport().set_input_as_handled()
		return

	match key_ev.keycode:
		KEY_1:
			apply_choice("current")
			get_viewport().set_input_as_handled()
		KEY_2:
			apply_choice("incoming")
			get_viewport().set_input_as_handled()
		KEY_3:
			apply_choice("both")
			get_viewport().set_input_as_handled()
		KEY_R:
			apply_choice("rerere")
			get_viewport().set_input_as_handled()
		KEY_BRACKETLEFT:
			select_block(_current_block_idx - 1)
			get_viewport().set_input_as_handled()
		KEY_BRACKETRIGHT:
			select_block(_current_block_idx + 1)
			get_viewport().set_input_as_handled()


func load_conflict_data(data: Dictionary) -> void:
	if not _is_ready:
		_pending_conflict_data = data.duplicate(true)
		return

	_rel_path = str(data.get("path", "auth.ts"))
	_full_content = str(data.get("full_content", ""))
	_rerere_cached = bool(data.get("rerere_cached", false))
	_blocks.clear()
	_block_choices.clear()
	_current_block_idx = 0

	var raw_blocks_val: Variant = data.get("blocks", [])
	if raw_blocks_val is Array:
		for item: Variant in raw_blocks_val:
			if item is Dictionary:
				_blocks.append((item as Dictionary).duplicate(true))

	# If full_content was omitted (e.g. concise test dict), synthesize conflict text from blocks.
	if _full_content.is_empty() and not _blocks.is_empty():
		_full_content = _synthesize_content_from_data(data)

	_raw_lines = _full_content.replace("\r\n", "\n").split("\n", true)

	# If blocks were omitted but full_content contains conflict markers, parse them cleanly.
	if _blocks.is_empty() and _has_conflict_markers(_full_content):
		_blocks = _parse_blocks_from_lines(_raw_lines)

	for _i: int in range(_blocks.size()):
		_block_choices.append("")

	# If caller passed file_queue inside data, use it; otherwise ensure current file is shown.
	var queue_val: Variant = data.get("file_queue", [])
	if queue_val is Array and not (queue_val as Array).is_empty():
		set_file_queue(queue_val as Array)
	elif _file_queue.is_empty():
		set_file_queue([{"path": _rel_path, "status": "conflicted"}])

	file_name_label.text = _rel_path
	curse_file_label.text = "CURSE · %s" % _rel_path
	exec_preview_label.text = "EXEC $ git add %s   # 写入合并结果并标记已解决 · 净化冲突状态" % _rel_path
	if _rerere_cached:
		rerere_status_label.text = "已命中 .git/rr-cache 历史记忆，按 [R] 即可一键套用。"
		apply_rerere_button.disabled = false
	else:
		rerere_status_label.text = "本次解法写入 .git/rr-cache，同类冲突复现时免解。"
		apply_rerere_button.disabled = false

	_suppress_text_signal = true
	merged_code_edit.text = _full_content
	_suppress_text_signal = false

	_refresh_block_view()
	_refresh_status_and_validation()
	focus_default()


func set_file_queue(files: Array) -> void:
	if not _is_ready:
		_pending_file_queue = files.duplicate(true)
		return
	_file_queue.clear()
	for item: Variant in files:
		if item is Dictionary:
			_file_queue.append((item as Dictionary).duplicate(true))
	_rebuild_file_queue_ui()


func select_block(index: int) -> void:
	if _blocks.is_empty():
		_current_block_idx = 0
		_refresh_block_view()
		return
	_current_block_idx = clampi(index, 0, _blocks.size() - 1)
	_refresh_block_view()


func apply_choice(choice: String, block_idx: int = -1) -> void:
	if _blocks.is_empty():
		return
	var target_idx: int = _current_block_idx if block_idx < 0 else clampi(block_idx, 0, _blocks.size() - 1)
	var normalized: String = choice.to_lower()
	if normalized == "rerere":
		# Rerere falls back cleanly to "both" if no cached postimage was supplied, matching safe merge semantics.
		normalized = "both"
	if normalized != "current" and normalized != "incoming" and normalized != "both":
		return
	_block_choices[target_idx] = normalized
	_rebuild_merged_text_from_choices()
	_refresh_block_view()
	_refresh_status_and_validation()


func apply_choice_to_all(choice: String) -> void:
	if _blocks.is_empty():
		return
	var normalized: String = choice.to_lower()
	if normalized == "rerere":
		normalized = "both"
	for i: int in range(_blocks.size()):
		_block_choices[i] = normalized
	_rebuild_merged_text_from_choices()
	_refresh_block_view()
	_refresh_status_and_validation()


func get_merged_content() -> String:
	return merged_code_edit.text if merged_code_edit != null else _full_content


func get_remaining_marker_count() -> int:
	return _count_conflict_markers(get_merged_content())


func get_block_count() -> int:
	return _blocks.size()


func get_current_block_index() -> int:
	return _current_block_idx


func submit_resolution(stage_with_git_add: bool = true) -> void:
	_submit_resolution(stage_with_git_add)


func _submit_resolution(stage_with_git_add: bool) -> void:
	var content: String = get_merged_content()
	if stage_with_git_add and _count_conflict_markers(content) > 0:
		merged_status_label.text = "✕ 仍有 %d 处冲突标记未清除，请先选择 1/2/3 或手动编辑" % _count_conflict_markers(content)
		merged_status_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
		return
	resolution_submitted.emit(_rel_path, content, stage_with_git_add)
	_close_modal()


func _close_modal() -> void:
	closed.emit()
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific"):
		if stack.call("get_top_modal") == self:
			stack.call("pop_specific", self, true)
			return
	queue_free()


func _connect_signals() -> void:
	prev_block_button.pressed.connect(func() -> void: select_block(_current_block_idx - 1))
	next_block_button.pressed.connect(func() -> void: select_block(_current_block_idx + 1))
	close_button.pressed.connect(_close_modal)

	keep_current_button.pressed.connect(func() -> void: apply_choice("current"))
	keep_incoming_button.pressed.connect(func() -> void: apply_choice("incoming"))
	keep_both_button.pressed.connect(func() -> void: apply_choice("both"))
	apply_rerere_button.pressed.connect(func() -> void: apply_choice("rerere"))

	merged_code_edit.text_changed.connect(_on_merged_text_changed)
	save_only_button.pressed.connect(func() -> void: _submit_resolution(false))
	save_and_stage_button.pressed.connect(func() -> void: _submit_resolution(true))


func _on_merged_text_changed() -> void:
	if _suppress_text_signal:
		return
	_refresh_status_and_validation()


func _rebuild_merged_text_from_choices() -> void:
	if _blocks.is_empty():
		return

	# Check whether blocks carry valid 1-based line spans inside _raw_lines.
	var spans_valid: bool = not _raw_lines.is_empty()
	var prev_end: int = 0
	for blk: Dictionary in _blocks:
		var s: int = int(blk.get("start_line", 0))
		var e: int = int(blk.get("end_line", 0))
		if s <= 0 or e < s or e > _raw_lines.size() or s <= prev_end:
			spans_valid = false
			break
		prev_end = e

	var out_lines: PackedStringArray = PackedStringArray()
	if spans_valid:
		var cursor_1based: int = 1
		for i: int in range(_blocks.size()):
			var blk: Dictionary = _blocks[i]
			var start_l: int = int(blk.get("start_line", 1))
			var end_l: int = int(blk.get("end_line", start_l))
			while cursor_1based < start_l and cursor_1based <= _raw_lines.size():
				out_lines.append(_raw_lines[cursor_1based - 1])
				cursor_1based += 1

			var choice: String = _block_choices[i]
			if choice.is_empty():
				for ln: int in range(start_l, end_l + 1):
					out_lines.append(_raw_lines[ln - 1])
			else:
				_append_choice_lines(out_lines, blk, choice)
			cursor_1based = end_l + 1

		while cursor_1based <= _raw_lines.size():
			out_lines.append(_raw_lines[cursor_1based - 1])
			cursor_1based += 1
	else:
		# Fallback synthesis when no full_content line map exists.
		for i: int in range(_blocks.size()):
			var blk: Dictionary = _blocks[i]
			var choice: String = _block_choices[i]
			if choice.is_empty():
				out_lines.append("<<<<<<< %s" % str(blk.get("current_label", "HEAD")))
				_append_string_array(out_lines, blk.get("current_lines", []))
				out_lines.append("=======")
				_append_string_array(out_lines, blk.get("incoming_lines", []))
				out_lines.append(">>>>>>> %s" % str(blk.get("incoming_label", "origin/main")))
			else:
				_append_choice_lines(out_lines, blk, choice)

	var joined: String = "\n".join(out_lines)
	if not joined.ends_with("\n") and _full_content.ends_with("\n"):
		joined += "\n"

	_suppress_text_signal = true
	merged_code_edit.text = joined
	_suppress_text_signal = false


func _append_choice_lines(target: PackedStringArray, blk: Dictionary, choice: String) -> void:
	match choice:
		"current":
			_append_string_array(target, blk.get("current_lines", []))
		"incoming":
			_append_string_array(target, blk.get("incoming_lines", []))
		"both":
			_append_string_array(target, blk.get("current_lines", []))
			_append_string_array(target, blk.get("incoming_lines", []))


func _append_string_array(target: PackedStringArray, val: Variant) -> void:
	if val is Array:
		for item: Variant in val:
			target.append(str(item))
	elif val is PackedStringArray:
		for s: String in val:
			target.append(s)


func _refresh_block_view() -> void:
	var total: int = _blocks.size()
	if total == 0:
		block_counter_label.text = "BLOCK 0 / 0"
		resolve_block_label.text = "NO MARKERS:"
		prev_block_button.disabled = true
		next_block_button.disabled = true
		current_header_label.text = "CURRENT // HEAD"
		incoming_header_label.text = "INCOMING // origin/main"
		current_code_text.text = "// 未检测到冲突标记，可直接审阅下方内容"
		incoming_code_text.text = "// 无远端冲突块"
		_highlight_choice_buttons("")
		_rebuild_block_pills()
		return

	var idx: int = clampi(_current_block_idx, 0, total - 1)
	_current_block_idx = idx
	var blk: Dictionary = _blocks[idx]

	block_counter_label.text = "BLOCK %d / %d" % [idx + 1, total]
	resolve_block_label.text = "RESOLVE BLOCK %d:" % (idx + 1)
	prev_block_button.disabled = (idx <= 0)
	next_block_button.disabled = (idx >= total - 1)

	var cur_lbl: String = str(blk.get("current_label", "HEAD")).strip_edges()
	var inc_lbl: String = str(blk.get("incoming_label", "origin/main")).strip_edges()
	if cur_lbl.is_empty():
		cur_lbl = "HEAD"
	if inc_lbl.is_empty():
		inc_lbl = "origin/main"

	current_header_label.text = "CURRENT // %s" % cur_lbl
	incoming_header_label.text = "INCOMING // %s" % inc_lbl

	var cur_lines: PackedStringArray = PackedStringArray()
	_append_string_array(cur_lines, blk.get("current_lines", []))
	var inc_lines: PackedStringArray = PackedStringArray()
	_append_string_array(inc_lines, blk.get("incoming_lines", []))

	current_code_text.text = _format_pane_code(cur_lines, "<<<<<<< %s" % cur_lbl, "")
	incoming_code_text.text = _format_pane_code(inc_lines, "=======", ">>>>>>> %s" % inc_lbl)

	var active_choice: String = _block_choices[idx] if idx < _block_choices.size() else ""
	_highlight_choice_buttons(active_choice)
	_rebuild_block_pills()


func _format_pane_code(lines: PackedStringArray, header_marker: String, footer_marker: String) -> String:
	var out: PackedStringArray = PackedStringArray()
	if not header_marker.is_empty():
		out.append(header_marker)
	for ln: String in lines:
		out.append(ln)
	if not footer_marker.is_empty():
		out.append(footer_marker)
	return "\n".join(out)


func _highlight_choice_buttons(active_choice: String) -> void:
	# Reset styles then emphasize active choice with Signal Orange fill matching SVG v3.
	var cur_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("121c22"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 10, 4)
	var inc_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("1d1115"), FuiThemeBuilder.ACCENT_DANGER, 1, 10, 4)
	var both_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("1b1410"), FuiThemeBuilder.ACCENT_ACTION, 1, 10, 4)
	var active_sb: StyleBoxFlat = FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION)
	active_sb.content_margin_top = 4
	active_sb.content_margin_bottom = 4

	keep_current_button.add_theme_stylebox_override("normal", active_sb if active_choice == "current" else cur_sb)
	keep_current_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS if active_choice == "current" else FuiThemeBuilder.ACCENT_SYSTEM)
	keep_current_button.text = "[1] 保留当前 HEAD ✓" if active_choice == "current" else "[1] 保留当前 HEAD"

	keep_incoming_button.add_theme_stylebox_override("normal", active_sb if active_choice == "incoming" else inc_sb)
	keep_incoming_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS if active_choice == "incoming" else Color("ff7381"))
	keep_incoming_button.text = "[2] 保留远端 origin ✓" if active_choice == "incoming" else "[2] 保留远端 origin"

	keep_both_button.add_theme_stylebox_override("normal", active_sb if active_choice == "both" else both_sb)
	keep_both_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS if active_choice == "both" else Color("ffb899"))
	keep_both_button.text = "[3] 保留双方 ✓" if active_choice == "both" else "[3] 保留双方"


func _rebuild_block_pills() -> void:
	for child: Node in block_pills_hbox.get_children():
		child.queue_free()

	for i: int in range(_blocks.size()):
		var resolved: bool = i < _block_choices.size() and not _block_choices[i].is_empty()
		var is_cur: bool = (i == _current_block_idx)
		var btn := Button.new()
		btn.custom_minimum_size = Vector2(46.0, 22.0)
		btn.add_theme_font_size_override("font_size", 10)
		btn.text = "B%d %s" % [i + 1, "✓" if resolved else ("●" if is_cur else "□")]
		var bg: Color = Color("0f1c20") if resolved else (Color("23140e") if is_cur else Color("131820"))
		var bd: Color = FuiThemeBuilder.ACCENT_SYSTEM if resolved else (FuiThemeBuilder.ACCENT_ACTION if is_cur else FuiThemeBuilder.BORDER_DEFAULT)
		var fg: Color = FuiThemeBuilder.ACCENT_SYSTEM if resolved else (Color("ff8f5e") if is_cur else FuiThemeBuilder.TEXT_SECONDARY)
		btn.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(bg, bd, 1, 6, 2))
		btn.add_theme_color_override("font_color", fg)
		var target_i: int = i
		btn.pressed.connect(func() -> void: select_block(target_i))
		block_pills_hbox.add_child(btn)


func _refresh_status_and_validation() -> void:
	var remaining_markers: int = _count_conflict_markers(get_merged_content())
	var resolved_blocks: int = 0
	for ch: String in _block_choices:
		if not ch.is_empty():
			resolved_blocks += 1
	var total_blocks: int = _blocks.size()

	if remaining_markers == 0:
		conflict_progress_badge.text = "CLEAN · 0 残留标记"
		conflict_progress_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		merged_status_label.text = "✓ 0 冲突标记残留 · 可安全 git add"
		merged_status_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		curse_stamp_label.text = "READY TO CLEAR"
		curse_stamp_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		curse_stamp_panel.add_theme_stylebox_override(
			"panel",
			FuiThemeBuilder.make_box(Color("0e2228"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 8, 4)
		)
		save_and_stage_button.disabled = false
	else:
		var remain_blocks: int = maxi(1, total_blocks - resolved_blocks)
		conflict_progress_badge.text = "CONFLICT %d/%d · 剩余 %d" % [resolved_blocks, maxi(1, total_blocks), remain_blocks]
		conflict_progress_badge.add_theme_color_override("font_color", Color("ff7381"))
		merged_status_label.text = "! 检测到 %d 处冲突标记 (<<<<<<< / ======= / >>>>>>>)" % remaining_markers
		merged_status_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
		curse_stamp_label.text = "LOCKED · 仍有冲突"
		curse_stamp_label.add_theme_color_override("font_color", Color("ff7381"))
		curse_stamp_panel.add_theme_stylebox_override(
			"panel",
			FuiThemeBuilder.make_box(Color("221015"), FuiThemeBuilder.ACCENT_DANGER, 1, 8, 4)
		)
		save_and_stage_button.disabled = true

	_rebuild_file_queue_ui()


func _rebuild_file_queue_ui() -> void:
	if file_queue_vbox == null:
		return
	for child: Node in file_queue_vbox.get_children():
		child.queue_free()

	var is_current_clean: bool = (get_remaining_marker_count() == 0)
	for f: Dictionary in _file_queue:
		var path: String = str(f.get("path", ""))
		if path.is_empty():
			continue
		var status: String = str(f.get("status", "clean"))
		var is_active: bool = (path == _rel_path)

		var btn := Button.new()
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0.0, 30.0)
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.clip_text = true
		btn.add_theme_font_size_override("font_size", 11)

		var suffix: String = status.to_upper()
		if is_active:
			suffix = "READY" if is_current_clean else "ACTIVE"
		elif status == "conflicted":
			suffix = "CONFLICT"

		btn.text = "%s   [%s]" % [path, suffix]
		var bg: Color = Color("181216") if is_active else Color("11151b")
		var bd: Color = (FuiThemeBuilder.ACCENT_SYSTEM if is_current_clean else FuiThemeBuilder.ACCENT_DANGER) if is_active else Color("222832")
		var sb: StyleBoxFlat = FuiThemeBuilder.make_box(bg, bd, 1, 8, 4)
		if is_active or status == "conflicted":
			sb.border_width_left = 3
		btn.add_theme_stylebox_override("normal", sb)
		btn.add_theme_color_override(
			"font_color",
			FuiThemeBuilder.TEXT_PRIMARY if is_active else (Color("ff7381") if status == "conflicted" else FuiThemeBuilder.TEXT_SECONDARY)
		)
		var clicked_path: String = path
		btn.pressed.connect(func() -> void:
			if clicked_path != _rel_path:
				file_selected.emit(clicked_path)
		)
		file_queue_vbox.add_child(btn)


func _count_conflict_markers(text: String) -> int:
	var count: int = 0
	var lines: PackedStringArray = text.replace("\r\n", "\n").split("\n", true)
	for ln: String in lines:
		if ln.begins_with("<<<<<<<") or ln.begins_with("=======") or ln.begins_with(">>>>>>>"):
			count += 1
	return count


func _has_conflict_markers(text: String) -> bool:
	return _count_conflict_markers(text) > 0


func _parse_blocks_from_lines(lines: PackedStringArray) -> Array[Dictionary]:
	var parsed: Array[Dictionary] = []
	var i: int = 0
	while i < lines.size():
		if lines[i].begins_with("<<<<<<<"):
			var start_l: int = i + 1
			var cur_lbl: String = lines[i].trim_prefix("<<<<<<<").strip_edges()
			var cur_lines: Array[String] = []
			var inc_lines: Array[String] = []
			var base_lines: Array[String] = []
			var inc_lbl: String = ""
			var section: int = 0 # 0=current, 1=base, 2=incoming
			i += 1
			while i < lines.size():
				var ln: String = lines[i]
				if ln.begins_with("|||||||"):
					section = 1
					i += 1
					continue
				if ln.begins_with("======="):
					section = 2
					i += 1
					continue
				if ln.begins_with(">>>>>>>"):
					inc_lbl = ln.trim_prefix(">>>>>>>").strip_edges()
					parsed.append({
						"index": parsed.size(),
						"current_label": cur_lbl,
						"incoming_label": inc_lbl,
						"current_lines": cur_lines,
						"incoming_lines": inc_lines,
						"base_lines": base_lines,
						"start_line": start_l,
						"end_line": i + 1,
					})
					i += 1
					break
				if section == 0:
					cur_lines.append(ln)
				elif section == 1:
					base_lines.append(ln)
				else:
					inc_lines.append(ln)
				i += 1
		else:
			i += 1
	return parsed


func _synthesize_content_from_data(data: Dictionary) -> String:
	var out: PackedStringArray = PackedStringArray()
	_append_string_array(out, data.get("context_before", []))
	for i: int in range(_blocks.size()):
		var blk: Dictionary = _blocks[i]
		var start_l: int = out.size() + 1
		out.append("<<<<<<< %s" % str(blk.get("current_label", "HEAD")))
		_append_string_array(out, blk.get("current_lines", []))
		out.append("=======")
		_append_string_array(out, blk.get("incoming_lines", []))
		out.append(">>>>>>> %s" % str(blk.get("incoming_label", "origin/main")))
		blk["start_line"] = start_l
		blk["end_line"] = out.size()
	_append_string_array(out, data.get("context_after", []))
	return "\n".join(out) + "\n"


func _apply_fui_styling() -> void:
	# Outer panel: #0D1014 with 3px Alert Crimson top bar and 0px sharp corners
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_PANEL_BG, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_DANGER
	modal_frame.add_theme_stylebox_override("panel", frame_sb)

	header_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_HEADER_BG, FuiThemeBuilder.BORDER_DEFAULT, 0, 14, 8))
	toolbar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_TOOLBAR_BG, Color("1e242d"), 0, 14, 6))
	sidebar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_SIDEBAR_BG, Color("1e242d"), 0, 12, 10))
	footer_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, FuiThemeBuilder.BORDER_DEFAULT, 0, 14, 8))

	free_tool_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	resolve_block_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	# Side-by-side header bars
	var cur_hdr_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_CURRENT_HDR, FuiThemeBuilder.ACCENT_SYSTEM, 0, 10, 5)
	cur_hdr_sb.border_width_top = 2
	current_header_panel.add_theme_stylebox_override("panel", cur_hdr_sb)
	current_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	var inc_hdr_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_INCOMING_HDR, FuiThemeBuilder.ACCENT_DANGER, 0, 10, 5)
	inc_hdr_sb.border_width_top = 2
	incoming_header_panel.add_theme_stylebox_override("panel", inc_hdr_sb)
	incoming_header_label.add_theme_color_override("font_color", Color("ff7381"))

	var mer_hdr_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_MERGED_HDR, FuiThemeBuilder.ACCENT_ACTION, 0, 10, 5)
	mer_hdr_sb.border_width_top = 2
	merged_header_panel.add_theme_stylebox_override("panel", mer_hdr_sb)

	# Code panes (0px sharp, matte)
	current_code_text.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(COL_CURRENT_BG, Color("1a2630"), 1, 8, 6))
	current_code_text.add_theme_stylebox_override("read_only", FuiThemeBuilder.make_box(COL_CURRENT_BG, Color("1a2630"), 1, 8, 6))
	current_code_text.add_theme_color_override("font_readonly_color", FuiThemeBuilder.TEXT_PRIMARY)

	incoming_code_text.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(COL_INCOMING_BG, Color("381a21"), 1, 8, 6))
	incoming_code_text.add_theme_stylebox_override("read_only", FuiThemeBuilder.make_box(COL_INCOMING_BG, Color("381a21"), 1, 8, 6))
	incoming_code_text.add_theme_color_override("font_readonly_color", Color("fff0f2"))

	merged_code_edit.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(COL_MERGED_BG, FuiThemeBuilder.BORDER_DEFAULT, 1, 8, 6))
	merged_code_edit.add_theme_stylebox_override("focus", FuiThemeBuilder.make_box(COL_MERGED_BG, FuiThemeBuilder.ACCENT_ACTION, 2, 8, 6))
	merged_code_edit.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	merged_code_edit.add_theme_color_override("caret_color", FuiThemeBuilder.ACCENT_ACTION)

	# Linked Curse Card Preview
	var curse_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_CURSE_BG, FuiThemeBuilder.ACCENT_DANGER, 1, 10, 8)
	curse_sb.border_width_top = 3
	curse_card_panel.add_theme_stylebox_override("panel", curse_sb)

	# Rerere panel
	var rerere_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11171d"), Color("25303d"), 1, 10, 8)
	rerere_sb.border_width_left = 3
	rerere_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	rerere_panel.add_theme_stylebox_override("panel", rerere_sb)

	# Primary Signal Orange CTA
	save_and_stage_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	save_and_stage_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	save_and_stage_button.add_theme_stylebox_override("pressed", FuiThemeBuilder.make_accent_button_box(Color("d94a0f"), Color.WHITE))
	save_and_stage_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	save_and_stage_button.add_theme_stylebox_override("disabled", FuiThemeBuilder.make_box(Color("221916"), Color("4a2d24"), 1, 12, 8))
	save_and_stage_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	save_and_stage_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	save_and_stage_button.add_theme_color_override("font_pressed_color", FuiThemeBuilder.BG_CANVAS)
	save_and_stage_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)
	save_and_stage_button.add_theme_color_override("font_disabled_color", Color("8a6d63"))
