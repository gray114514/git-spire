class_name CardView
extends Control

## Hardware-grade Industrial Minimalist FUI card matching docs/git-spire-mockup-v3.svg.
## Renders matte #12161C body, 0px sharp corners, 1px hairline border, 3px semantic top bar,
## schematic vector diagram per Git command family, monospace command strip, and crisp
## curse shatter dissolve animation. Zero idle _process() polling.

signal drag_started(card: CardView)
signal drag_moved(card: CardView, global_pos: Vector2)
signal drag_released(card: CardView, global_pos: Vector2)
signal card_clicked(card: CardView)
signal card_hovered(card: CardView, hovered: bool)

const CARD_WIDTH: float = 190.0
const CARD_HEIGHT: float = 248.0
const DRAG_THRESHOLD_PX: float = 8.0
const SHEEN_SHADER: Shader = preload("res://shaders/card_hover_sheen.gdshader")
const DISSOLVE_SHADER: Shader = preload("res://shaders/curse_dissolve.gdshader")

const COL_BG_NORMAL := Color("12161c")
const COL_BG_ELEVATED := Color("161a22")
const COL_BG_CURSE := Color("150d10")
const COL_BORDER_DEFAULT := Color("2a3340")
const COL_SCHEMATIC_BG := Color("0b0e13")
const COL_SCHEMATIC_BORDER := Color("1f2630")
const COL_CURSE_SCHEMATIC_BG := Color("0e080a")
const COL_CURSE_SCHEMATIC_BORDER := Color("4d1921")
const COL_CMD_BG := Color("0d1117")
const COL_CMD_BORDER := Color("222b36")

var card_data: Dictionary = {}
var instance_id: int = 0
var card_id: String = ""
var card_kind: String = "skill"
var ap_cost: int = 1
var is_unplayable: bool = false
var is_affordable: bool = true
var is_hovered: bool = false
var is_dragging: bool = false
var is_selected: bool = false
var is_recommended: bool = false
var locked_target_label: String = ""
var is_tool_dock: bool = false
var hand_slot_index: int = -1

var _pointer_down: bool = false
var _pointer_down_global: Vector2 = Vector2.ZERO
var _hover_tween: Tween = null
var _hover_activity: bool = false
var _purge_tween: Tween = null
var _purge_activity: bool = false
var _purge_progress: float = 0.0
var _hover_lift_y: float = 0.0
var _visual_scale: float = 1.0
var _sheen_material: ShaderMaterial = null
var _dissolve_material: ShaderMaterial = null
var _hover_sheen_amount: float = 0.0


func _ready() -> void:
	custom_minimum_size = Vector2(CARD_WIDTH, CARD_HEIGHT)
	size = Vector2(CARD_WIDTH, CARD_HEIGHT)
	pivot_offset_ratio = Vector2(0.5, 0.5)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	clip_contents = false

	mouse_entered.connect(_on_mouse_entered)
	mouse_exited.connect(_on_mouse_exited)
	focus_entered.connect(_on_focus_entered)
	focus_exited.connect(_on_focus_exited)
	_sheen_material = ShaderMaterial.new()
	_sheen_material.shader = SHEEN_SHADER
	_sheen_material.set_shader_parameter("hover_amount", 0.0)
	material = _sheen_material


func _exit_tree() -> void:
	_kill_hover_tween()
	_kill_purge_tween()


func setup(data: Dictionary, available_ap: int = 3) -> void:
	card_data = data.duplicate(true)
	instance_id = int(data.get("instance_id", 0))
	card_id = str(data.get("card_id", ""))
	card_kind = str(data.get("kind", "skill")).to_lower()
	ap_cost = int(data.get("cost", 1))
	is_unplayable = bool(data.get("unplayable", false)) or card_kind == "curse"
	is_affordable = (not is_unplayable) and (available_ap >= ap_cost)
	tooltip_text = "%s\n%s\n%s" % [
		str(data.get("name", card_id)),
		str(data.get("command_template", "")),
		str(data.get("description", "")),
	]
	queue_redraw()


func set_tool_dock_mode(enabled: bool) -> void:
	if is_tool_dock != enabled:
		is_tool_dock = enabled
		queue_redraw()


func set_available_ap(available_ap: int) -> void:
	var next_affordable: bool = (not is_unplayable) and (available_ap >= ap_cost)
	if next_affordable != is_affordable:
		is_affordable = next_affordable
		queue_redraw()


func set_locked_target(target_label: String) -> void:
	if locked_target_label != target_label:
		locked_target_label = target_label
		queue_redraw()


func set_selected_state(selected: bool) -> void:
	if is_selected != selected:
		is_selected = selected
		queue_redraw()


func set_recommended(active: bool) -> void:
	if is_recommended != active:
		is_recommended = active
		queue_redraw()


func requires_file_target() -> bool:
	var targets_val: Variant = card_data.get("target_types", [])
	if not (targets_val is Array):
		return false
	for item: Variant in targets_val:
		if str(item).to_lower() == "file":
			return true
	return false


func get_aim_origin_global() -> Vector2:
	var top_center_local := Vector2(size.x * 0.5, 0.0)
	return get_global_transform_with_canvas() * top_center_local


func requires_commit_target() -> bool:
	var targets_val: Variant = card_data.get("target_types", [])
	if not (targets_val is Array):
		return false
	for item: Variant in targets_val:
		var t: String = str(item).to_lower()
		if t == "commit" or t == "branch" or t == "remote_branch" or t == "ref" or t == "dangling_commit":
			return true
	return false


func get_semantic_accent() -> Color:
	match card_kind:
		"attack":
			return FuiThemeBuilder.ACCENT_ACTION
		"skill":
			return FuiThemeBuilder.ACCENT_SYSTEM
		"power":
			return FuiThemeBuilder.TEXT_PRIMARY
		"curse", "status":
			return FuiThemeBuilder.ACCENT_DANGER
		_:
			return FuiThemeBuilder.ACCENT_SYSTEM


func get_footer_code() -> String:
	if card_kind == "curse":
		return "ERR.CONFLICT"
	var code_map: Dictionary[String, String] = {
		"add_patch": "CMD.014",
		"add_all": "CMD.012",
		"commit": "CMD.018",
		"stash": "CMD.027",
		"stash_pop": "CMD.028",
		"rebase": "CMD.031",
		"merge": "CMD.032",
		"cherry_pick": "CMD.036",
		"fetch": "CMD.021",
		"switch_branch": "CMD.024",
		"reflog_eye": "CMD.041",
		"reset_soft": "CMD.044",
		"restore_file": "CMD.019",
	}
	if code_map.has(card_id):
		return code_map[card_id]
	return "CMD.%03d" % (absi(card_id.hash()) % 900 + 100)


func play_purge_animation() -> void:
	if not is_inside_tree():
		queue_free()
		return
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	_kill_hover_tween()
	_kill_purge_tween()

	var am: Node = get_tree().root.get_node_or_null("AudioManager")
	if am != null and am.has_method(&"play_curse_purge"):
		am.call("play_curse_purge")

	_dissolve_material = ShaderMaterial.new()
	_dissolve_material.shader = DISSOLVE_SHADER
	_dissolve_material.set_shader_parameter("amount", 0.0)
	material = _dissolve_material

	var guard: Node = _get_frame_rate_guard()
	if guard != null:
		guard.call("begin_activity", &"card_purge")
		_purge_activity = true

	var tw: Tween = create_tween()
	_purge_tween = tw
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.set_ease(Tween.EASE_OUT)
	tw.tween_method(_set_purge_progress, 0.0, 1.0, 0.28)
	tw.finished.connect(_on_purge_finished)


func _set_purge_progress(p: float) -> void:
	_purge_progress = clampf(p, 0.0, 1.0)
	if _dissolve_material != null:
		_dissolve_material.set_shader_parameter("amount", _purge_progress)
	modulate.a = 1.0 - _purge_progress * 0.92
	queue_redraw()

func _on_purge_finished() -> void:
	_purge_tween = null
	if _purge_activity:
		_purge_activity = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"card_purge")
	queue_free()


func _kill_purge_tween() -> void:
	if _purge_tween != null and is_instance_valid(_purge_tween):
		_purge_tween.kill()
	_purge_tween = null
	if _purge_activity:
		_purge_activity = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"card_purge")


func _on_mouse_entered() -> void:
	if is_dragging:
		return
	is_hovered = true
	mouse_default_cursor_shape = (
		Control.CURSOR_FORBIDDEN if is_unplayable else Control.CURSOR_POINTING_HAND
	)
	if is_inside_tree():
		var am: Node = get_tree().root.get_node_or_null("AudioManager")
		if am != null and am.has_method(&"play_card_hover"):
			am.call("play_card_hover")
	_animate_hover(true)
	card_hovered.emit(self, true)
	queue_redraw()

func _on_mouse_exited() -> void:
	if is_dragging:
		return
	is_hovered = false
	_animate_hover(false)
	card_hovered.emit(self, false)
	queue_redraw()


func _on_focus_entered() -> void:
	if not is_hovered and not is_dragging:
		is_hovered = true
		_animate_hover(true)
		card_hovered.emit(self, true)
		queue_redraw()


func _on_focus_exited() -> void:
	if is_hovered and not is_dragging:
		is_hovered = false
		_animate_hover(false)
		card_hovered.emit(self, false)
		queue_redraw()


func _animate_hover(active: bool) -> void:
	var target_lift: float = (-10.0 if is_tool_dock else -24.0) if active else 0.0
	var target_scale: float = (1.0 if is_tool_dock else 1.06) if active else 1.0
	var target_sheen: float = 1.0 if active else 0.0
	if not is_inside_tree():
		_hover_lift_y = target_lift
		_visual_scale = target_scale
		_set_hover_sheen(target_sheen)
		return
	_kill_hover_tween()
	var guard: Node = _get_frame_rate_guard()
	if guard != null:
		guard.call("begin_activity", &"card_hover")
		_hover_activity = true

	var tw: Tween = create_tween().set_parallel(true)
	_hover_tween = tw
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.set_ease(Tween.EASE_OUT)
	tw.tween_property(self, "_hover_lift_y", target_lift, 0.2)
	tw.tween_property(self, "_visual_scale", target_scale, 0.2)
	if not is_tool_dock:
		tw.tween_property(self, "scale", Vector2(target_scale, target_scale), 0.2)
	tw.tween_method(_set_hover_sheen, _hover_sheen_amount, target_sheen, 0.2)
	tw.finished.connect(_on_hover_tween_finished)

func _set_hover_sheen(val: float) -> void:
	_hover_sheen_amount = clampf(val, 0.0, 1.0)
	if _sheen_material != null and material == _sheen_material:
		_sheen_material.set_shader_parameter("hover_amount", _hover_sheen_amount)
		_sheen_material.set_shader_parameter("sheen_pos", lerpf(0.18, 0.72, _hover_sheen_amount))
func _on_hover_tween_finished() -> void:
	_hover_tween = null
	if _hover_activity:
		_hover_activity = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"card_hover")


func _kill_hover_tween() -> void:
	if _hover_tween != null and is_instance_valid(_hover_tween):
		_hover_tween.kill()
	_hover_tween = null
	if _hover_activity:
		_hover_activity = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"card_hover")


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_pointer_down = true
				_pointer_down_global = mb.global_position
				grab_focus()
				accept_event()
			else:
				if is_dragging:
					is_dragging = false
					_pointer_down = false
					locked_target_label = ""
					drag_released.emit(self, mb.global_position)
					_animate_hover(is_hovered)
					queue_redraw()
					accept_event()
				elif _pointer_down:
					_pointer_down = false
					card_clicked.emit(self)
					accept_event()
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed and is_dragging:
			# Right-click cancels active card drag cleanly.
			is_dragging = false
			_pointer_down = false
			locked_target_label = ""
			drag_released.emit(self, Vector2(-9999.0, -9999.0))
			_animate_hover(false)
			queue_redraw()
			accept_event()
		return

	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		if _pointer_down and not is_dragging:
			if mm.global_position.distance_to(_pointer_down_global) >= DRAG_THRESHOLD_PX:
				if not is_unplayable:
					is_dragging = true
					drag_started.emit(self)
					queue_redraw()
		if is_dragging:
			drag_moved.emit(self, mm.global_position)
			accept_event()
		return

	if event is InputEventKey:
		var key_ev: InputEventKey = event
		if key_ev.pressed and not key_ev.echo:
			if key_ev.keycode == KEY_ENTER or key_ev.keycode == KEY_KP_ENTER:
				card_clicked.emit(self)
				accept_event()


func _draw() -> void:
	var w: float = size.x
	var h: float = size.y
	if w < 24.0 or h < 24.0:
		return

	var accent: Color = get_semantic_accent()
	var is_curse: bool = (card_kind == "curse")
	var elevated: bool = is_dragging or is_selected or is_hovered
	var top_bar_h: float = 5.0 if (is_dragging or is_selected) else 3.0

	# Crisp downward cast shadow (no blurred neon bloom)
	var shadow_off: float = 12.0 if elevated else 7.0
	draw_rect(
		Rect2(Vector2(0.0, shadow_off), Vector2(w, h)),
		Color(0.0, 0.0, 0.0, 0.52 if elevated else 0.36),
		true
	)

	# Card body fill (0px sharp corners)
	var bg_col: Color = COL_BG_CURSE if is_curse else (COL_BG_ELEVATED if elevated else COL_BG_NORMAL)
	draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), bg_col, true)

	# 45-degree diagonal crimson micro-hatch exclusively for Curse cards
	if is_curse:
		_draw_curse_hatch(w, h)

	var show_recommended: bool = is_recommended and is_affordable and not is_unplayable
	var rec_accent: Color = FuiThemeBuilder.ACCENT_ACTION if card_kind == "attack" else FuiThemeBuilder.ACCENT_SYSTEM

	# Outer hairline / active lock / recommended border
	var border_col: Color = COL_BORDER_DEFAULT
	var border_w: float = 1.2
	if is_dragging or is_selected:
		border_col = FuiThemeBuilder.ACCENT_ACTION
		border_w = 2.2
	elif is_curse:
		border_col = Color(FuiThemeBuilder.ACCENT_DANGER, 0.85)
		border_w = 1.3
	elif show_recommended:
		border_col = FuiThemeBuilder.ACCENT_ACTION if (is_hovered or has_focus()) else rec_accent
		border_w = 2.2
	elif has_focus() or is_hovered:
		border_col = accent
		border_w = 1.6
	draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), border_col, false, border_w)

	# Top semantic color bar
	var top_col: Color = FuiThemeBuilder.ACCENT_ACTION if (is_dragging or is_selected) else (rec_accent if show_recommended else accent)
	draw_rect(Rect2(Vector2.ZERO, Vector2(w, top_bar_h)), top_col, true)

	var font: Font = get_theme_default_font()
	if font == null:
		return

	var pad_x: float = 12.0
	var inner_w: float = w - pad_x * 2.0

	# Header: Square cost badge (26x26) + Title + Mono kind subtitle
	var cost_rect := Rect2(Vector2(pad_x, 14.0), Vector2(26.0, 26.0))
	var cost_bg: Color = Color("18212b")
	var cost_text_col: Color = accent
	var cost_border: Color = accent
	if is_curse:
		cost_bg = FuiThemeBuilder.ACCENT_DANGER
		cost_text_col = FuiThemeBuilder.BG_CANVAS
	elif is_dragging or is_selected or card_kind == "attack":
		cost_bg = FuiThemeBuilder.ACCENT_ACTION if is_affordable else Color("2a1a14")
		cost_text_col = FuiThemeBuilder.BG_CANVAS if is_affordable else Color("9e6450")
		cost_border = FuiThemeBuilder.ACCENT_ACTION
	elif not is_affordable:
		cost_bg = Color("13171d")
		cost_border = Color("3a4452")
		cost_text_col = FuiThemeBuilder.TEXT_MUTED

	draw_rect(cost_rect, cost_bg, true)
	draw_rect(cost_rect, cost_border, false, 1.2)

	var cost_str: String = "✕" if is_curse else ("∞" if is_tool_dock else str(ap_cost))
	_draw_centered_text(font, cost_rect.get_center() + Vector2(0.0, 5.0), cost_str, 14, cost_text_col)

	# Title & Kind Subtitle
	var title_x: float = pad_x + 34.0
	var reserve_badge_w: float = 54.0 if (show_recommended or (not is_affordable and not is_curse)) else 0.0
	var title_max_w: float = maxf(48.0, w - title_x - pad_x - reserve_badge_w)
	var card_name: String = str(card_data.get("name", card_id))
	if bool(card_data.get("upgraded", false)) and not card_name.ends_with("+"):
		card_name += "+"
	var title_col: Color = Color("fff0f2") if is_curse else (Color.WHITE if elevated else FuiThemeBuilder.TEXT_PRIMARY)
	draw_string(font, Vector2(title_x, 26.0), card_name, HORIZONTAL_ALIGNMENT_LEFT, title_max_w, 13, title_col)

	if show_recommended:
		var rec_rect := Rect2(Vector2(w - 58.0, top_bar_h + 4.0), Vector2(50.0, 16.0))
		draw_rect(rec_rect, rec_accent, true)
		_draw_centered_text(font, rec_rect.get_center() + Vector2(0.0, 3.5), "▸ 推荐", 9, FuiThemeBuilder.BG_CANVAS)
	var subtitle: String = _build_subtitle()
	var sub_col: Color = Color("ff7381") if is_curse else (Color("ff8f5e") if (is_dragging or card_kind == "attack") else FuiThemeBuilder.TEXT_MUTED)
	draw_string(font, Vector2(title_x, 39.0), subtitle, HORIZONTAL_ALIGNMENT_LEFT, title_max_w, 9, sub_col)

	# Schematic vector diagram frame (y=50..124, h=74)
	var diag_rect := Rect2(Vector2(pad_x, 50.0), Vector2(inner_w, 74.0))
	draw_rect(diag_rect, COL_CURSE_SCHEMATIC_BG if is_curse else COL_SCHEMATIC_BG, true)
	draw_rect(diag_rect, COL_CURSE_SCHEMATIC_BORDER if is_curse else COL_SCHEMATIC_BORDER, false, 1.0)
	_draw_schematic(diag_rect, accent, font)

	# Monospace command strip (y=132..158, h=26)
	var cmd_rect := Rect2(Vector2(pad_x, 132.0), Vector2(inner_w, 26.0))
	var cmd_bg: Color = Color("1f0b10") if is_curse else (Color("1c120d") if (is_dragging or card_kind == "attack") else COL_CMD_BG)
	var cmd_border: Color = Color(FuiThemeBuilder.ACCENT_DANGER, 0.55) if is_curse else (Color(FuiThemeBuilder.ACCENT_ACTION, 0.7) if (is_dragging or card_kind == "attack") else COL_CMD_BORDER)
	var cmd_col: Color = Color("ff7381") if is_curse else (Color("ffb899") if (is_dragging or card_kind == "attack") else accent)
	draw_rect(cmd_rect, cmd_bg, true)
	draw_rect(cmd_rect, cmd_border, false, 1.0)

	var cmd_tpl: String = str(card_data.get("command_template", ""))
	var cmd_display: String = cmd_tpl if cmd_tpl.begins_with("<") else ("$ " + cmd_tpl)
	cmd_display = cmd_display.replace("{target}", "[ref]").replace("{file}", "[file]")
	draw_string(font, Vector2(cmd_rect.position.x + 8.0, cmd_rect.position.y + 17.0), cmd_display, HORIZONTAL_ALIGNMENT_LEFT, cmd_rect.size.x - 14.0, 11, cmd_col)

	# Concise 2-line rules description (y=166..212)
	var desc_text: String = str(card_data.get("description", ""))
	var linked_file: String = str(card_data.get("linked_file", ""))
	if is_curse and not linked_file.is_empty():
		desc_text = "占用 1 手牌位，不可打出。\n解决 %s 并 add 净化。" % linked_file
	var lines: Array[String] = _wrap_two_lines(font, desc_text, inner_w - 4.0, 11)
	var line1_col: Color = Color("ffd6db") if is_curse else Color("cfd6e0")
	var line2_col: Color = Color("c78791") if is_curse else Color("8c96a6")
	if lines.size() >= 1:
		draw_string(font, Vector2(pad_x + 2.0, 180.0), lines[0], HORIZONTAL_ALIGNMENT_LEFT, inner_w - 4.0, 11, line1_col)
	if lines.size() >= 2:
		draw_string(font, Vector2(pad_x + 2.0, 198.0), lines[1], HORIZONTAL_ALIGNMENT_LEFT, inner_w - 4.0, 11, line2_col)

	# Bottom strip: Target Lock Banner (while dragging/aiming) OR Hovered Micro-Hint OR Footer Code
	if not locked_target_label.is_empty():
		var lock_rect := Rect2(Vector2(pad_x, h - 30.0), Vector2(inner_w, 22.0))
		draw_rect(lock_rect, FuiThemeBuilder.ACCENT_ACTION, true)
		_draw_centered_text(font, lock_rect.get_center() + Vector2(0.0, 4.0), "▲ TARGET: %s" % locked_target_label, 10, FuiThemeBuilder.BG_CANVAS)
	elif is_selected and not is_curse:
		var sel_rect := Rect2(Vector2(pad_x, h - 30.0), Vector2(inner_w, 22.0))
		draw_rect(sel_rect, FuiThemeBuilder.ACCENT_ACTION, true)
		_draw_centered_text(font, sel_rect.get_center() + Vector2(0.0, 4.0), "▸ 已选中 · 点选高亮目标", 10, FuiThemeBuilder.BG_CANVAS)
	elif (is_hovered or has_focus()) and not is_dragging and not is_curse and is_affordable:
		var hint_rect := Rect2(Vector2(pad_x, h - 28.0), Vector2(inner_w, 20.0))
		var needs_target: bool = requires_commit_target() or requires_file_target()
		var hint_col: Color = FuiThemeBuilder.ACCENT_ACTION if needs_target else (rec_accent if show_recommended else accent)
		var hint_txt: String = "▸ 点选目标" if needs_target else "▸ 点击打出"
		draw_rect(hint_rect, Color("0d151d"), true)
		draw_rect(hint_rect, hint_col, false, 1.0)
		if hand_slot_index >= 0 and hand_slot_index < 9:
			draw_string(font, Vector2(hint_rect.position.x + 6.0, hint_rect.position.y + 14.0), "[%d]" % (hand_slot_index + 1), HORIZONTAL_ALIGNMENT_LEFT, 28.0, 9, FuiThemeBuilder.TEXT_MUTED)
		_draw_centered_text(font, hint_rect.get_center() + Vector2(8.0, 3.5), hint_txt, 10, hint_col)
	else:
		if hand_slot_index >= 0 and hand_slot_index < 9:
			draw_string(font, Vector2(pad_x + 2.0, h - 10.0), "[%d]" % (hand_slot_index + 1), HORIZONTAL_ALIGNMENT_LEFT, 36.0, 9, FuiThemeBuilder.TEXT_MUTED)
		var footer_col: Color = Color("993440") if is_curse else Color("465060")
		var code_txt: String = get_footer_code()
		var code_w: float = font.get_string_size(code_txt, HORIZONTAL_ALIGNMENT_RIGHT, -1, 9).x
		draw_string(font, Vector2(w - pad_x - code_w, h - 10.0), code_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, footer_col)

	# Dim overlay + clear AP 不足 stencil pill when unaffordable (non-curse)
	if not is_affordable and not is_curse:
		draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), Color(0.03, 0.04, 0.05, 0.44), true)
		var ap_badge := Rect2(Vector2(w - 58.0, top_bar_h + 4.0), Vector2(50.0, 16.0))
		draw_rect(ap_badge, Color("241015"), true)
		draw_rect(ap_badge, FuiThemeBuilder.ACCENT_DANGER, false, 1.0)
		_draw_centered_text(font, ap_badge.get_center() + Vector2(0.0, 3.5), "AP 不足", 9, Color("ff808e"))
	# Curse Shatter Dissolve visual burst (strictly during purge animation)
	if _purge_progress > 0.001:
		_draw_purge_shatter(w, h, _purge_progress)


func _build_subtitle() -> String:
	var tags: Array[String] = []
	tags.append(card_kind.to_upper())
	if is_tool_dock and not is_unplayable:
		tags.append("TOOL")
	elif bool(card_data.get("retain", false)):
		tags.append("RETAIN")
	elif bool(card_data.get("exhaust", false)):
		tags.append("EXHAUST")
	elif is_unplayable:
		tags.append("UNPLAYABLE")
	elif card_kind == "attack":
		tags.append("REWRITE")
	else:
		tags.append("GIT CMD")
	return "%s // %s" % [tags[0], tags[1]]


func _draw_curse_hatch(w: float, h: float) -> void:
	var hatch_col := Color(1.0, 0.231, 0.306, 0.12)
	var step: float = 12.0
	var offset: float = -h
	while offset < w:
		var p0 := Vector2(maxf(0.0, offset), maxf(0.0, -offset))
		var p1 := Vector2(minf(w, offset + h), minf(h, w - offset))
		if p0.x <= w and p1.x >= 0.0:
			draw_line(p0, p1, hatch_col, 1.4)
		offset += step


func _draw_purge_shatter(w: float, h: float, progress: float) -> void:
	# Sharp cyan fracture bolt across card + dispersing geometric shards (zero blur)
	var cyan := Color(0.212, 0.761, 0.812, 1.0 - progress * 0.65)
	var bolt := PackedVector2Array([
		Vector2(0.0, h * 0.56),
		Vector2(w * 0.38, h * 0.41),
		Vector2(w * 0.58, h * 0.58),
		Vector2(w, h * 0.36),
	])
	draw_polyline(bolt, cyan, 2.5, true)
	var spread: float = progress * 34.0
	for i: int in range(6):
		var angle: float = float(i) * (TAU / 6.0) + 0.35
		var c: Vector2 = Vector2(w * 0.5, h * 0.5) + Vector2(cos(angle), sin(angle)) * spread
		var s: float = maxf(2.0, (1.0 - progress) * 14.0)
		draw_rect(Rect2(c - Vector2(s * 0.5, s * 0.5), Vector2(s, s * 0.6)), cyan, true)


func _draw_schematic(r: Rect2, accent: Color, font: Font) -> void:
	var cx: float = r.position.x + r.size.x * 0.5
	var cy: float = r.position.y + r.size.y * 0.5

	match card_id:
		"add_patch", "add_all":
			# Split hunk blocks migrating across index divider
			draw_rect(Rect2(r.position + Vector2(14, 12), Vector2(46, 10)), Color(accent, 0.16), true)
			draw_rect(Rect2(r.position + Vector2(14, 12), Vector2(46, 10)), accent, false, 1.3)
			draw_rect(Rect2(r.position + Vector2(14, 29), Vector2(38, 10)), Color("3c4654"), false, 1.2)
			draw_rect(Rect2(r.position + Vector2(14, 46), Vector2(52, 10)), Color(accent, 0.16), true)
			draw_rect(Rect2(r.position + Vector2(14, 46), Vector2(52, 10)), accent, false, 1.3)
			_draw_dashed_line(Vector2(cx + 2.0, r.position.y + 6.0), Vector2(cx + 2.0, r.end.y - 6.0), FuiThemeBuilder.TEXT_PRIMARY, 1.2)
			draw_rect(Rect2(Vector2(cx + 18.0, r.position.y + 18.0), Vector2(42, 12)), accent, false, 1.3)
			draw_rect(Rect2(Vector2(cx + 18.0, r.position.y + 38.0), Vector2(34, 12)), accent, false, 1.3)
		"stash", "stash_pop":
			# Isometric stack buffer
			var top_poly := PackedVector2Array([
				Vector2(cx, cy - 20.0),
				Vector2(cx + 32.0, cy - 8.0),
				Vector2(cx, cy + 4.0),
				Vector2(cx - 32.0, cy - 8.0),
			])
			draw_colored_polygon(top_poly, Color(accent, 0.14))
			var top_out := top_poly.duplicate()
			top_out.append(top_poly[0])
			draw_polyline(top_out, accent, 1.4, true)
			draw_polyline(PackedVector2Array([Vector2(cx - 32.0, cy + 3.0), Vector2(cx, cy + 15.0), Vector2(cx + 32.0, cy + 3.0)]), Color("6f7a8a"), 1.3)
			draw_polyline(PackedVector2Array([Vector2(cx - 32.0, cy + 13.0), Vector2(cx, cy + 25.0), Vector2(cx + 32.0, cy + 13.0)]), Color("3c4654"), 1.3)
			draw_line(Vector2(cx, cy - 29.0), Vector2(cx, cy - 11.0), FuiThemeBuilder.TEXT_PRIMARY, 1.4)
		"rebase", "rebase_update_refs", "rebase_onto", "rebase_onto_stacked", "pull_rebase":
			# Linear replay diagram with hexagonal cloned nodes
			var y_top: float = r.position.y + 22.0
			var y_bot: float = r.position.y + 54.0
			_draw_dashed_line(Vector2(r.position.x + 14.0, y_top), Vector2(r.end.x - 14.0, y_top), FuiThemeBuilder.ACCENT_DANGER, 1.5)
			draw_line(Vector2(r.position.x + 14.0, y_bot), Vector2(cx + 12.0, y_bot), Color("6f7a8a"), 1.5)
			_draw_dashed_line(Vector2(cx + 4.0, y_bot), Vector2(cx + 28.0, y_top), FuiThemeBuilder.ACCENT_ACTION, 1.4)
			draw_circle(Vector2(r.position.x + 38.0, y_bot), 5.0, COL_BG_NORMAL)
			draw_arc(Vector2(r.position.x + 38.0, y_bot), 5.0, 0.0, TAU, 16, Color("9aa5b4"), 1.4)
			draw_circle(Vector2(cx - 6.0, y_bot), 5.0, COL_BG_NORMAL)
			draw_arc(Vector2(cx - 6.0, y_bot), 5.0, 0.0, TAU, 16, Color("9aa5b4"), 1.4)
			draw_circle(Vector2(cx - 6.0, y_top), 5.5, Color("1c0d11"))
			draw_arc(Vector2(cx - 6.0, y_top), 5.5, 0.0, TAU, 16, FuiThemeBuilder.ACCENT_DANGER, 1.6)
			_draw_mini_hex(Vector2(cx + 34.0, y_top), 6.5, FuiThemeBuilder.ACCENT_ACTION, true)
			_draw_mini_hex(Vector2(cx + 60.0, y_top), 6.5, FuiThemeBuilder.ACCENT_ACTION, false)
		"reflog_eye":
			# Radar / Time Aperture
			draw_arc(Vector2(cx, cy), 24.0, 0.0, TAU, 24, Color("3c4654"), 1.2)
			draw_arc(Vector2(cx, cy), 14.0, 0.0, TAU, 24, FuiThemeBuilder.TEXT_PRIMARY, 1.4)
			draw_line(Vector2(cx - 34.0, cy), Vector2(cx + 34.0, cy), Color("2b3340"), 1.2)
			draw_line(Vector2(cx, cy - 28.0), Vector2(cx, cy + 28.0), Color("2b3340"), 1.2)
			draw_circle(Vector2(cx, cy), 3.5, FuiThemeBuilder.TEXT_PRIMARY)
		"conflict_curse":
			# Split conflict blocks + crimson fracture lightning
			draw_rect(Rect2(Vector2(r.position.x + 12.0, r.position.y + 12.0), Vector2(52.0, 50.0)), Color("5e6878"), false, 1.4)
			draw_rect(Rect2(Vector2(r.end.x - 64.0, r.position.y + 12.0), Vector2(52.0, 50.0)), FuiThemeBuilder.ACCENT_DANGER, false, 1.4)
			draw_polyline(PackedVector2Array([
				Vector2(cx + 2.0, r.position.y + 4.0),
				Vector2(cx - 6.0, r.position.y + 28.0),
				Vector2(cx + 7.0, r.position.y + 40.0),
				Vector2(cx - 4.0, r.end.y - 4.0),
			]), FuiThemeBuilder.ACCENT_DANGER, 2.0, true)
		"fetch", "fetch_upstream", "pull_merge":
			# Remote cloud sync rail downward to local tracking ref
			var x_l: float = r.position.x + 26.0
			var x_r: float = r.end.x - 26.0
			_draw_dashed_line(Vector2(x_l, cy - 16.0), Vector2(x_r, cy - 16.0), FuiThemeBuilder.ACCENT_DANGER, 1.4)
			draw_line(Vector2(x_l, cy + 16.0), Vector2(x_r, cy + 16.0), accent, 1.4)
			draw_circle(Vector2(cx + 18.0, cy - 16.0), 5.5, FuiThemeBuilder.ACCENT_DANGER)
			draw_line(Vector2(cx + 18.0, cy - 9.0), Vector2(cx + 18.0, cy + 9.0), accent, 1.6)
			draw_polyline(PackedVector2Array([
				Vector2(cx + 13.0, cy + 4.0),
				Vector2(cx + 18.0, cy + 10.0),
				Vector2(cx + 23.0, cy + 4.0),
			]), accent, 1.6)
		"commit":
			# Staged blocks converging into a crisp solid HEAD node
			draw_rect(Rect2(Vector2(r.position.x + 18.0, cy - 16.0), Vector2(28.0, 10.0)), accent, false, 1.3)
			draw_rect(Rect2(Vector2(r.position.x + 18.0, cy + 6.0), Vector2(28.0, 10.0)), accent, false, 1.3)
			draw_line(Vector2(r.position.x + 48.0, cy - 11.0), Vector2(cx + 14.0, cy), accent, 1.4)
			draw_line(Vector2(r.position.x + 48.0, cy + 11.0), Vector2(cx + 14.0, cy), accent, 1.4)
			draw_circle(Vector2(cx + 26.0, cy), 10.0, FuiThemeBuilder.TEXT_PRIMARY)
			draw_circle(Vector2(cx + 26.0, cy), 4.0, FuiThemeBuilder.BG_CANVAS)
		"cherry_pick":
			# Plucking single commit from side rail onto active lane
			draw_line(Vector2(r.position.x + 16.0, cy - 16.0), Vector2(r.end.x - 16.0, cy - 16.0), Color("4e5866"), 1.3)
			draw_line(Vector2(r.position.x + 16.0, cy + 16.0), Vector2(r.end.x - 16.0, cy + 16.0), FuiThemeBuilder.TEXT_PRIMARY, 1.4)
			draw_circle(Vector2(cx - 10.0, cy - 16.0), 6.0, FuiThemeBuilder.ACCENT_ACTION)
			_draw_dashed_line(Vector2(cx - 10.0, cy - 10.0), Vector2(cx + 22.0, cy + 10.0), FuiThemeBuilder.ACCENT_ACTION, 1.5)
			_draw_mini_hex(Vector2(cx + 26.0, cy + 16.0), 7.0, FuiThemeBuilder.ACCENT_ACTION, true)
		"merge", "merge_ff", "merge_no_ff", "merge_squash", "merge_s_ours", "merge_x_ours":
			# Two parallel branches converging into merge commit diamond
			draw_polyline(PackedVector2Array([
				Vector2(r.position.x + 18.0, cy - 16.0),
				Vector2(cx, cy - 16.0),
				Vector2(cx + 20.0, cy),
				Vector2(r.end.x - 16.0, cy),
			]), FuiThemeBuilder.ACCENT_DANGER, 1.5)
			draw_polyline(PackedVector2Array([
				Vector2(r.position.x + 18.0, cy + 16.0),
				Vector2(cx, cy + 16.0),
				Vector2(cx + 20.0, cy),
			]), FuiThemeBuilder.TEXT_PRIMARY, 1.5)
			draw_circle(Vector2(cx + 20.0, cy), 7.0, accent)
		"merge_octopus":
			# 4-branch fan-in Octopus Merge diagram
			for lane_off: float in [-22.0, -7.0, 8.0, 23.0]:
				var col: Color = FuiThemeBuilder.ACCENT_SYSTEM if lane_off < 0.0 else FuiThemeBuilder.TEXT_PRIMARY
				draw_polyline(PackedVector2Array([
					Vector2(r.position.x + 16.0, cy + lane_off),
					Vector2(cx - 4.0, cy + lane_off),
					Vector2(cx + 22.0, cy),
				]), col, 1.4)
			draw_line(Vector2(cx + 22.0, cy), Vector2(r.end.x - 16.0, cy), accent, 1.8)
			draw_circle(Vector2(cx + 22.0, cy), 7.5, accent)
			draw_circle(Vector2(cx + 22.0, cy), 3.0, FuiThemeBuilder.BG_CANVAS)
		"gitignore_add":
			# Dashed filter shield blocking log/tmp files
			draw_rect(Rect2(Vector2(r.position.x + 16.0, cy - 18.0), Vector2(44.0, 12.0)), Color("4e5866"), false, 1.2)
			draw_rect(Rect2(Vector2(r.position.x + 16.0, cy + 6.0), Vector2(44.0, 12.0)), Color("4e5866"), false, 1.2)
			_draw_dashed_line(Vector2(cx + 4.0, r.position.y + 8.0), Vector2(cx + 4.0, r.end.y - 8.0), accent, 1.8)
			draw_arc(Vector2(cx + 34.0, cy), 14.0, 0.0, TAU, 20, accent, 1.6)
			draw_line(Vector2(cx + 24.0, cy - 10.0), Vector2(cx + 44.0, cy + 10.0), accent, 1.6)
		"switch_branch", "switch_create":
			draw_line(Vector2(r.position.x + 18.0, cy - 14.0), Vector2(r.end.x - 18.0, cy - 14.0), Color("4e5866"), 1.4)
			draw_line(Vector2(r.position.x + 18.0, cy + 14.0), Vector2(r.end.x - 18.0, cy + 14.0), accent, 1.6)
			draw_circle(Vector2(cx - 16.0, cy - 14.0), 5.0, Color("5e6878"))
			draw_circle(Vector2(cx + 18.0, cy + 14.0), 6.5, FuiThemeBuilder.TEXT_PRIMARY)
			_draw_dashed_line(Vector2(cx - 16.0, cy - 8.0), Vector2(cx + 18.0, cy + 8.0), accent, 1.4)
		_:
			# Generic Git commit track diagram
			draw_line(Vector2(r.position.x + 20.0, cy), Vector2(r.end.x - 20.0, cy), Color("4e5866"), 1.5)
			draw_circle(Vector2(cx - 32.0, cy), 5.5, COL_BG_NORMAL)
			draw_arc(Vector2(cx - 32.0, cy), 5.5, 0.0, TAU, 16, Color("9aa5b4"), 1.4)
			draw_circle(Vector2(cx, cy), 6.0, accent)
			draw_circle(Vector2(cx + 32.0, cy), 5.5, COL_BG_NORMAL)
			draw_arc(Vector2(cx + 32.0, cy), 5.5, 0.0, TAU, 16, accent, 1.5)
			if font != null:
				_draw_centered_text(font, Vector2(cx, r.end.y - 8.0), card_id.to_upper(), 9, FuiThemeBuilder.TEXT_MUTED)


func _draw_mini_hex(center: Vector2, radius: float, color: Color, filled: bool) -> void:
	var pts := PackedVector2Array()
	for i: int in range(6):
		var a: float = -PI * 0.5 + float(i) * (TAU / 6.0)
		pts.append(center + Vector2(cos(a), sin(a)) * radius)
	if filled:
		draw_colored_polygon(pts, color)
	else:
		draw_colored_polygon(pts, COL_BG_ELEVATED)
		var out := pts.duplicate()
		out.append(pts[0])
		draw_polyline(out, color, 1.4, true)


func _draw_dashed_line(p0: Vector2, p1: Vector2, color: Color, width: float) -> void:
	var diff: Vector2 = p1 - p0
	var length: float = diff.length()
	if length <= 0.1:
		return
	var dir: Vector2 = diff / length
	var t: float = 0.0
	while t < length:
		var t2: float = minf(length, t + 4.0)
		draw_line(p0 + dir * t, p0 + dir * t2, color, width)
		t += 7.0


func _draw_centered_text(font: Font, baseline_center: Vector2, text: String, font_size: int, color: Color) -> void:
	var sz: Vector2 = font.get_string_size(text, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
	draw_string(font, Vector2(baseline_center.x - sz.x * 0.5, baseline_center.y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)


func _wrap_two_lines(font: Font, text: String, max_w: float, font_size: int) -> Array[String]:
	var explicit_lines: PackedStringArray = text.split("\n", false)
	if explicit_lines.size() >= 2:
		return [explicit_lines[0], explicit_lines[1]]
	var clean: String = text.replace("\n", " ").strip_edges()
	if clean.is_empty():
		return []
	if font.get_string_size(clean, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= max_w:
		return [clean]
	var split_idx: int = clean.length()
	for i: int in range(1, clean.length() + 1):
		if font.get_string_size(clean.left(i), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x > max_w:
			split_idx = maxi(1, i - 1)
			break
	var line1: String = clean.left(split_idx).strip_edges()
	var line2: String = clean.substr(split_idx).strip_edges()
	return [line1, line2]


func _get_frame_rate_guard() -> Node:
	if not is_inside_tree():
		return null
	return get_tree().root.get_node_or_null("FrameRateGuard")
