class_name RebaseTopologyPreview
extends Control

## Live linear mini-DAG preview for MODAL.03 // GIT_SEQUENCE_EDITOR.
## Collapses `squash`/`fixup` into the preceding kept commit and hides `drop` commits.
## Pure custom `_draw()`; zero idle `_process()`.

var _base_ref: String = "origin/main"
var _base_short_oid: String = "base"
var _resulting_nodes: Array[Dictionary] = []


func _ready() -> void:
	custom_minimum_size = Vector2(0, 108)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	clip_contents = true


func update_preview(base_ref: String, base_short_oid: String, ops: Array[Dictionary]) -> void:
	_base_ref = base_ref
	_base_short_oid = base_short_oid.left(7)
	_resulting_nodes.clear()

	for op: Dictionary in ops:
		var action: String = str(op.get("action", "pick")).to_lower()
		var short_oid: String = str(op.get("short_oid", "")).left(7)
		var summary: String = str(op.get("summary", ""))
		var new_msg: String = str(op.get("new_message", "")).strip_edges()

		if action == "drop":
			continue
		if (action == "squash" or action == "fixup") and not _resulting_nodes.is_empty():
			var prev: Dictionary = _resulting_nodes[_resulting_nodes.size() - 1]
			var absorbed: Array = prev.get("absorbed", [])
			absorbed.append(short_oid)
			prev["absorbed"] = absorbed
			prev["squashed"] = true
			if action == "squash" and not new_msg.is_empty():
				prev["summary"] = new_msg
			_resulting_nodes[_resulting_nodes.size() - 1] = prev
			continue

		var display_msg: String = new_msg if (action == "reword" and not new_msg.is_empty()) else summary
		_resulting_nodes.append({
			"short_oid": short_oid,
			"summary": display_msg,
			"action": action,
			"squashed": false,
			"absorbed": [],
		})

	queue_redraw()


func get_resulting_commit_count() -> int:
	return _resulting_nodes.size()


func _draw() -> void:
	var w: float = size.x
	var h: float = size.y
	if w < 60.0 or h < 40.0:
		return

	draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), Color("090c10"), true)
	var font: Font = get_theme_default_font()
	if font == null:
		return

	var cy: float = h * 0.52
	var total_nodes: int = 1 + _resulting_nodes.size()
	var margin_x: float = 72.0
	var span_x: float = maxf(60.0, w - margin_x * 2.0)
	var step_x: float = span_x / float(maxi(1, total_nodes - 1)) if total_nodes > 1 else 0.0

	# Background rail
	draw_line(Vector2(28.0, cy), Vector2(w - 28.0, cy), Color("252c36"), 2.0)

	var base_pos := Vector2(margin_x, cy)
	var prev_pos: Vector2 = base_pos

	for i: int in range(_resulting_nodes.size()):
		var nx: float = margin_x + float(i + 1) * step_x
		var cur_pos := Vector2(nx, cy)
		_draw_dashed_line(prev_pos + Vector2(18.0, 0.0), cur_pos - Vector2(18.0, 0.0), FuiThemeBuilder.ACCENT_ACTION, 2.0)
		prev_pos = cur_pos

	# Draw base node (Crimson circle)
	draw_circle(base_pos, 16.0, Color("1c0d11"))
	draw_arc(base_pos, 16.0, 0.0, TAU, 24, FuiThemeBuilder.ACCENT_DANGER, 2.0, true)
	_draw_centered(font, base_pos + Vector2(0.0, 4.0), _base_short_oid.left(4), 10, Color("fff0f2"))
	_draw_centered(font, base_pos + Vector2(0.0, -24.0), _base_ref.left(18), 9, Color("ff7381"))

	# Draw resulting replayed hexagons
	for i: int in range(_resulting_nodes.size()):
		var node_dict: Dictionary = _resulting_nodes[i]
		var nx: float = margin_x + float(i + 1) * step_x
		var p := Vector2(nx, cy)
		var is_head: bool = (i == _resulting_nodes.size() - 1)
		var is_squashed: bool = bool(node_dict.get("squashed", false))
		var short_oid: String = str(node_dict.get("short_oid", ""))
		var fill: Color = Color("21140e") if is_squashed else Color("151b22")
		var stroke: Color = FuiThemeBuilder.ACCENT_ACTION if is_squashed else FuiThemeBuilder.TEXT_PRIMARY

		_draw_hex(p, 18.0, fill, stroke, 2.0)
		_draw_centered(font, p + Vector2(0.0, 4.0), short_oid.left(4) + "'", 10, Color("ffb899") if is_squashed else FuiThemeBuilder.TEXT_PRIMARY)

		var absorbed_val: Variant = node_dict.get("absorbed", [])
		var absorbed: Array = absorbed_val if absorbed_val is Array else []
		if is_head:
			var head_rect := Rect2(p + Vector2(-24.0, -40.0), Vector2(48.0, 15.0))
			draw_rect(head_rect, FuiThemeBuilder.ACCENT_ACTION, true)
			_draw_centered(font, head_rect.get_center() + Vector2(0.0, 4.0), "HEAD", 9, FuiThemeBuilder.BG_CANVAS)
		elif not absorbed.is_empty():
			var sq_lbl: String = "%s +%d" % [short_oid.left(4), absorbed.size()]
			_draw_centered(font, p + Vector2(0.0, -24.0), sq_lbl, 9, Color("ff8f5e"))

		var msg_short: String = str(node_dict.get("summary", ""))
		if msg_short.length() > 22:
			msg_short = msg_short.left(20) + ".."
		_draw_centered(font, p + Vector2(0.0, 32.0), msg_short, 10, Color("cfd6e0"))

	if _resulting_nodes.is_empty():
		_draw_centered(font, Vector2(w * 0.62, cy + 4.0), "所有提交均已丢弃 (HEAD = BASE)", 11, Color("ff7381"))


func _draw_hex(center: Vector2, r: float, fill: Color, stroke: Color, width: float) -> void:
	var pts := PackedVector2Array()
	for i: int in range(6):
		var a: float = -PI * 0.5 + float(i) * (TAU / 6.0)
		pts.append(center + Vector2(cos(a) * r, sin(a) * r))
	draw_colored_polygon(pts, fill)
	var closed := pts.duplicate()
	closed.append(pts[0])
	draw_polyline(closed, stroke, width, true)


func _draw_dashed_line(a: Vector2, b: Vector2, col: Color, width: float) -> void:
	var d: float = a.distance_to(b)
	if d <= 2.0:
		return
	var dir: Vector2 = (b - a) / d
	var pos: float = 0.0
	while pos < d:
		var seg_end: float = minf(pos + 6.0, d)
		draw_line(a + dir * pos, a + dir * seg_end, col, width, true)
		pos += 10.0


func _draw_centered(font: Font, pos: Vector2, text: String, sz: int, col: Color) -> void:
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
	draw_string(font, Vector2(pos.x - tw * 0.5, pos.y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, col)
