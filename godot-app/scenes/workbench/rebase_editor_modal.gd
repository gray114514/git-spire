class_name RebaseEditorModal
extends Control

## MODAL.03 // GIT_SEQUENCE_EDITOR (`git rebase -i`) matching docs/git-spire-interactive-v3.svg.
## Renders 3px Signal Orange top bar, immutable ONTO BASE anchor, reorderable commit rows
## (↑/↓ reorder + action selector pick/squash/reword/fixup/drop + inline reword LineEdit),
## live Resulting Topology Preview mini-DAG, raw `.git/rebase-merge/git-rebase-todo` preview,
## and Signal Orange CTA emitting `rebase_submitted(base_ref, ops_json)` + `closed()`.
## Zero idle _process() polling; strict GDScript 2.0 typing.

signal rebase_submitted(base_ref: String, ops_json: String)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.72)
const COL_PANEL_BG := Color("0d1014")
const COL_HEADER_BG := Color("11151b")
const COL_TOOLBAR_BG := Color("0f1319")
const COL_BASE_BG := Color("140d10")

const VALID_ACTIONS: Array[String] = ["pick", "squash", "reword", "fixup", "drop"]

@onready var backdrop_rect: ColorRect = %BackdropRect
@onready var modal_frame: PanelContainer = %ModalFrame
@onready var header_panel: PanelContainer = %HeaderPanel
@onready var modal_index_label: Label = %ModalIndexLabel
@onready var rebase_title_label: Label = %RebaseTitleLabel
@onready var base_oid_label: Label = %BaseOidLabel
@onready var close_button: Button = %CloseButton

@onready var toolbar_panel: PanelContainer = %ToolbarPanel
@onready var base_anchor_panel: PanelContainer = %BaseAnchorPanel
@onready var base_anchor_label: Label = %BaseAnchorLabel
@onready var commit_rows_vbox: VBoxContainer = %CommitRowsVBox

@onready var preview_frame_panel: PanelContainer = %PreviewFramePanel
@onready var preview_count_label: Label = %PreviewCountLabel
@onready var topology_preview: RebaseTopologyPreview = %TopologyPreview

@onready var todo_panel: PanelContainer = %TodoPanel
@onready var todo_preview_text: RichTextLabel = %TodoPreviewText

@onready var footer_panel: PanelContainer = %FooterPanel
@onready var reset_order_button: Button = %ResetOrderButton
@onready var execute_button: Button = %ExecuteButton

var _base_ref: String = "origin/main"
var _base_oid: String = ""
var _base_short_oid: String = "base"
var _base_summary: String = ""
var _original_ops: Array[Dictionary] = []
var _ops: Array[Dictionary] = []
var _ap_cost: int = 2
var _is_ready: bool = false
var _pending_plan: Dictionary = {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_connect_signals()
	_is_ready = true

	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		backdrop_rect.color = Color.TRANSPARENT
	else:
		backdrop_rect.color = COL_BACKDROP

	if not _pending_plan.is_empty():
		var plan_copy: Dictionary = _pending_plan
		_pending_plan = {}
		load_rebase_plan(plan_copy, _ap_cost)

	focus_default()


func focus_default() -> void:
	if not _is_ready:
		return
	if execute_button != null and not execute_button.disabled and execute_button.is_visible_in_tree():
		execute_button.grab_focus()
	elif reset_order_button != null and reset_order_button.is_visible_in_tree():
		reset_order_button.grab_focus()
	elif close_button != null and close_button.is_visible_in_tree():
		close_button.grab_focus()


func on_escape_pressed() -> bool:
	_close_modal()
	return true


func load_rebase_plan(plan: Dictionary, ap_cost: int = 2) -> void:
	_ap_cost = maxi(0, ap_cost)
	if not _is_ready:
		_pending_plan = plan.duplicate(true)
		return

	_base_ref = str(plan.get("base_ref", "origin/main"))
	_base_oid = str(plan.get("base_oid", ""))
	_base_short_oid = str(plan.get("base_short_oid", _base_oid.left(7)))
	if _base_short_oid.is_empty():
		_base_short_oid = "base"
	_base_summary = str(plan.get("base_summary", ""))

	_original_ops.clear()
	_ops.clear()

	var commits_val: Variant = plan.get("commits", [])
	if commits_val is Array:
		for item: Variant in commits_val:
			if item is Dictionary:
				var c: Dictionary = item
				var act: String = str(c.get("action", "pick")).to_lower()
				if not VALID_ACTIONS.has(act):
					act = "pick"
				var entry: Dictionary = {
					"oid": str(c.get("oid", "")),
					"short_oid": str(c.get("short_oid", str(c.get("oid", "")).left(7))),
					"summary": str(c.get("summary", "")),
					"action": act,
					"diff_summary": str(c.get("diff_summary", "")),
					"new_message": str(c.get("new_message", "")),
				}
				_original_ops.append(entry.duplicate(true))
				_ops.append(entry)

	rebase_title_label.text = "git rebase -i %s" % _base_ref
	base_oid_label.text = "BASE: %s" % _base_short_oid.left(7)
	base_anchor_label.text = "ONTO BASE // %s  %s  \"%s\"" % [_base_short_oid.left(7), _base_ref, _base_summary]

	_rebuild_rows()
	_refresh_previews()
	focus_default()


func set_row_action(index: int, action: String) -> void:
	if index < 0 or index >= _ops.size():
		return
	var norm: String = action.to_lower()
	if not VALID_ACTIONS.has(norm):
		return
	# First kept commit cannot be squash/fixup if nothing precedes it; normalize cleanly if index == 0.
	if index == 0 and (norm == "squash" or norm == "fixup"):
		norm = "pick"
	_ops[index]["action"] = norm
	if norm == "reword" and str(_ops[index].get("new_message", "")).is_empty():
		_ops[index]["new_message"] = str(_ops[index].get("summary", ""))
	_play_ui_click()
	_rebuild_rows()
	_refresh_previews()


func move_row(index: int, delta: int) -> void:
	var target: int = index + delta
	if index < 0 or index >= _ops.size() or target < 0 or target >= _ops.size():
		return
	var tmp: Dictionary = _ops[index]
	_ops[index] = _ops[target]
	_ops[target] = tmp
	# Guarantee first non-dropped commit is not orphaned squash/fixup
	_sanitize_sequence()
	_play_ui_click()
	_rebuild_rows()
	_refresh_previews()


func set_row_new_message(index: int, message: String) -> void:
	if index < 0 or index >= _ops.size():
		return
	_ops[index]["new_message"] = message
	_refresh_previews()


func reset_order() -> void:
	_ops.clear()
	for item: Dictionary in _original_ops:
		_ops.append(item.duplicate(true))
	_play_ui_click()
	_rebuild_rows()
	_refresh_previews()


func get_ops_json() -> String:
	var payload: Array[Dictionary] = []
	for item: Dictionary in _ops:
		payload.append({
			"oid": str(item.get("oid", "")),
			"short_oid": str(item.get("short_oid", "")),
			"action": str(item.get("action", "pick")),
			"new_message": str(item.get("new_message", "")),
		})
	return JSON.stringify(payload)


func get_commit_count() -> int:
	return _ops.size()


func get_resulting_commit_count() -> int:
	return topology_preview.get_resulting_commit_count() if topology_preview != null else 0


func submit_rebase() -> void:
	if _ops.is_empty():
		return
	_sanitize_sequence()
	_play_card_play()
	var base_out: String = _base_ref
	var json_out: String = get_ops_json()
	_pop_from_stack_or_free()
	rebase_submitted.emit(base_out, json_out)


func _connect_signals() -> void:
	close_button.pressed.connect(_close_modal)
	reset_order_button.pressed.connect(reset_order)
	execute_button.pressed.connect(submit_rebase)


func _close_modal() -> void:
	_play_ui_click()
	_pop_from_stack_or_free()
	closed.emit()


func _pop_from_stack_or_free() -> void:
	var stack: Node = get_tree().root.get_node_or_null("ScreenStack") if is_inside_tree() else null
	if stack != null and stack.has_method(&"pop_specific") and stack.call("get_top_modal") == self:
		stack.call("pop_specific", self, true)
	else:
		queue_free()


func _sanitize_sequence() -> void:
	var seen_base_commit: bool = false
	for i: int in range(_ops.size()):
		var act: String = str(_ops[i].get("action", "pick"))
		if act == "drop":
			continue
		if not seen_base_commit and (act == "squash" or act == "fixup"):
			_ops[i]["action"] = "pick"
		seen_base_commit = true


func _rebuild_rows() -> void:
	for child: Node in commit_rows_vbox.get_children():
		child.queue_free()

	if _ops.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "当前分支相对于 %s 暂无可交互式变基的提交。" % _base_ref
		empty_lbl.add_theme_font_size_override("font_size", 12)
		empty_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		commit_rows_vbox.add_child(empty_lbl)
		return

	var kept_rank: int = 0
	for i: int in range(_ops.size()):
		var op: Dictionary = _ops[i]
		var act: String = str(op.get("action", "pick"))
		if act == "pick" or act == "reword":
			kept_rank += 1
		commit_rows_vbox.add_child(_build_commit_row(i, op, kept_rank))


func _build_commit_row(idx: int, op: Dictionary, kept_rank: int) -> Control:
	var action: String = str(op.get("action", "pick"))
	var short_oid: String = str(op.get("short_oid", "")).left(7)
	var summary: String = str(op.get("summary", ""))
	var diff_summary: String = str(op.get("diff_summary", ""))
	var new_msg: String = str(op.get("new_message", ""))

	var accent: Color = _action_color(action)
	var bg_col: Color = Color("11161d")
	var border_col: Color = Color("2a3340")
	if action == "squash":
		bg_col = Color("1a1412")
		border_col = FuiThemeBuilder.ACCENT_ACTION
	elif action == "drop":
		bg_col = Color("130d10")
		border_col = Color("522029")

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(bg_col, border_col, 1, 10, 6)
	sb.border_width_left = 3
	sb.border_color = accent
	panel.add_theme_stylebox_override("panel", sb)

	var outer_vbox := VBoxContainer.new()
	outer_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	outer_vbox.add_theme_constant_override("separation", 6)
	panel.add_child(outer_vbox)

	var hbox := HBoxContainer.new()
	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_theme_constant_override("separation", 8)
	outer_vbox.add_child(hbox)

	# Reorder buttons (↑ / ↓) + grip icon
	var order_box := HBoxContainer.new()
	order_box.add_theme_constant_override("separation", 3)
	hbox.add_child(order_box)

	var up_btn := Button.new()
	up_btn.custom_minimum_size = Vector2(24, 24)
	up_btn.text = "↑"
	up_btn.disabled = (idx == 0)
	up_btn.add_theme_font_size_override("font_size", 11)
	up_btn.pressed.connect(move_row.bind(idx, -1))
	order_box.add_child(up_btn)

	var down_btn := Button.new()
	down_btn.custom_minimum_size = Vector2(24, 24)
	down_btn.text = "↓"
	down_btn.disabled = (idx == _ops.size() - 1)
	down_btn.add_theme_font_size_override("font_size", 11)
	down_btn.pressed.connect(move_row.bind(idx, 1))
	order_box.add_child(down_btn)

	# Action selector dropdown
	var opt := OptionButton.new()
	opt.custom_minimum_size = Vector2(92, 28)
	opt.add_theme_font_size_override("font_size", 11)
	for a_idx: int in range(VALID_ACTIONS.size()):
		var a_name: String = VALID_ACTIONS[a_idx]
		opt.add_item(a_name, a_idx)
		if idx == 0 and (a_name == "squash" or a_name == "fixup"):
			opt.set_item_disabled(a_idx, true)
		if a_name == action:
			opt.select(a_idx)
	opt.add_theme_color_override("font_color", accent)
	opt.item_selected.connect(func(sel_i: int) -> void:
		if sel_i >= 0 and sel_i < VALID_ACTIONS.size():
			set_row_action(idx, VALID_ACTIONS[sel_i])
	)
	hbox.add_child(opt)

	# Commit hash + summary + hint
	var info_vbox := VBoxContainer.new()
	info_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_vbox.add_theme_constant_override("separation", 2)
	hbox.add_child(info_vbox)

	var top_line := HBoxContainer.new()
	top_line.add_theme_constant_override("separation", 8)
	info_vbox.add_child(top_line)

	var oid_lbl := Label.new()
	oid_lbl.text = short_oid
	oid_lbl.add_theme_font_size_override("font_size", 12)
	oid_lbl.add_theme_color_override("font_color", Color("8c5860") if action == "drop" else (Color("ffb899") if action == "squash" else FuiThemeBuilder.TEXT_PRIMARY))
	top_line.add_child(oid_lbl)

	var sum_lbl := Label.new()
	sum_lbl.text = summary
	sum_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sum_lbl.clip_text = true
	sum_lbl.add_theme_font_size_override("font_size", 12)
	sum_lbl.add_theme_color_override("font_color", Color("8c5860") if action == "drop" else FuiThemeBuilder.TEXT_PRIMARY)
	top_line.add_child(sum_lbl)

	var hint_lbl := Label.new()
	hint_lbl.add_theme_font_size_override("font_size", 10)
	match action:
		"squash":
			hint_lbl.text = "↑ 压缩并入上一条提交 · 合并变更与提交信息"
			hint_lbl.add_theme_color_override("font_color", Color("ff8f5e"))
		"fixup":
			hint_lbl.text = "↑ 静默并入上一条提交 · 丢弃本条提交信息"
			hint_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
		"drop":
			hint_lbl.text = "✕ 丢弃此污染提交（不会出现在重放历史中）"
			hint_lbl.add_theme_color_override("font_color", Color("ff7381"))
		"reword":
			hint_lbl.text = "✎ 保留变更，改写下方新提交信息"
			hint_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
		_:
			hint_lbl.text = diff_summary if not diff_summary.is_empty() else "保留此提交并线性重放"
			hint_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	info_vbox.add_child(hint_lbl)

	# Right status badge
	var tag_lbl := Label.new()
	tag_lbl.custom_minimum_size = Vector2(78, 0)
	tag_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	tag_lbl.add_theme_font_size_override("font_size", 10)
	tag_lbl.add_theme_color_override("font_color", accent)
	match action:
		"pick":
			tag_lbl.text = "#%d KEEP" % kept_rank
		"reword":
			tag_lbl.text = "#%d REWORD" % kept_rank
		"squash":
			tag_lbl.text = "↑ SQUASH"
		"fixup":
			tag_lbl.text = "↑ FIXUP"
		"drop":
			tag_lbl.text = "DROPPED"
	hbox.add_child(tag_lbl)

	# Inline reword message LineEdit when `reword` selected
	if action == "reword":
		var msg_edit := LineEdit.new()
		msg_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		msg_edit.placeholder_text = "输入新的规范提交信息..."
		msg_edit.text = new_msg if not new_msg.is_empty() else summary
		msg_edit.add_theme_font_size_override("font_size", 12)
		msg_edit.text_changed.connect(set_row_new_message.bind(idx))
		outer_vbox.add_child(msg_edit)

	return panel


func _refresh_previews() -> void:
	topology_preview.update_preview(_base_ref, _base_short_oid, _ops)
	var out_count: int = topology_preview.get_resulting_commit_count()
	preview_count_label.text = "%d COMMITS → %d ATOMIC COMMITS" % [_ops.size(), out_count]

	var bb_lines: PackedStringArray = PackedStringArray()
	for op: Dictionary in _ops:
		var act: String = str(op.get("action", "pick"))
		var short_oid: String = str(op.get("short_oid", "")).left(7)
		var msg: String = str(op.get("new_message", "")).strip_edges()
		if act != "reword" or msg.is_empty():
			msg = str(op.get("summary", ""))
		var col_hex: String = _action_hex(act)
		var padded_act: String = act.rpad(6, " ")
		bb_lines.append("[color=%s][b]%s[/b][/color]  [color=#cfd6e0]%s[/color]  [color=#9aa5b4]%s[/color]" % [col_hex, padded_act, short_oid, msg])

	todo_preview_text.text = "\n".join(bb_lines)
	execute_button.disabled = _ops.is_empty()
	if _ap_cost == 0:
		execute_button.text = "执行交互式变基 · 0 AP ▸"
	else:
		execute_button.text = "执行交互式变基 · -%d AP ▸" % _ap_cost


func _action_color(action: String) -> Color:
	match action:
		"pick":
			return FuiThemeBuilder.ACCENT_SYSTEM
		"squash":
			return FuiThemeBuilder.ACCENT_ACTION
		"reword":
			return FuiThemeBuilder.TEXT_PRIMARY
		"fixup":
			return FuiThemeBuilder.TEXT_SECONDARY
		"drop":
			return FuiThemeBuilder.ACCENT_DANGER
		_:
			return FuiThemeBuilder.ACCENT_SYSTEM


func _action_hex(action: String) -> String:
	match action:
		"pick":
			return "#36c2cf"
		"squash":
			return "#ff8f5e"
		"reword":
			return "#eef2f6"
		"fixup":
			return "#9aa5b4"
		"drop":
			return "#ff7381"
		_:
			return "#36c2cf"


func _apply_fui_styling() -> void:
	var frame_sb: StyleBoxFlat = FuiThemeBuilder.make_box(COL_PANEL_BG, FuiThemeBuilder.BORDER_FOCUS, 1, 0, 0)
	frame_sb.border_width_top = 3
	frame_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	modal_frame.add_theme_stylebox_override("panel", frame_sb)

	header_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_HEADER_BG, Color.TRANSPARENT, 0, 16, 8))
	toolbar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_TOOLBAR_BG, Color.TRANSPARENT, 0, 16, 6))
	footer_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 16, 10))

	modal_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	base_oid_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	base_anchor_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_BASE_BG, Color("4d1d26"), 1, 12, 6))
	base_anchor_label.add_theme_color_override("font_color", Color("ff7381"))

	preview_frame_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("090c10"), FuiThemeBuilder.BORDER_DEFAULT, 1, 0, 0))
	preview_count_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)

	todo_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("0b0e12"), Color("1e242d"), 1, 10, 6))
	todo_preview_text.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color.TRANSPARENT, Color.TRANSPARENT, 0, 0, 0))

	execute_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	execute_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	execute_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	execute_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	execute_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	execute_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)


func _play_ui_click() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_ui_click"):
		am.call("play_ui_click")


func _play_card_play() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_card_play"):
		am.call("play_card_play")
