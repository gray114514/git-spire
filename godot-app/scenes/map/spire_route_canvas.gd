class_name SpireRouteCanvas
extends Control

## Vertical 4-lane × 9-layer Git-DAG Spire Route Canvas matching docs/git-spire-map-v3.svg.
## Draws 45° chamfered metro route lines, solid cyan traveled history, solid white HEAD node,
## orange dashed next-move edges, geometric semantic node shapes (Circle/Diamond/Triangle/Square/Hex),
## and 4-corner optical lock reticle on the selected node.
## Supports mouse hover/click AND keyboard Left/Right/Up/Down navigation. Zero idle `_process()`.

signal node_selected(node_dict: Dictionary)
signal node_activated(node_dict: Dictionary)

const COL_BG := Color("090b0f")
const COL_GRID := Color(1.0, 1.0, 1.0, 0.025)
const COL_LANE := Color(1.0, 1.0, 1.0, 0.07)
const COL_EDGE_FUTURE := Color("2c3543")
const COL_EDGE_BOSS := Color("52232c")
const COL_EDGE_TRAVELED := Color("36c2cf")
const COL_EDGE_REACHABLE := Color("6f7a8a")
const COL_EDGE_SELECTED := Color("ff5e1a")

var _lanes: Array[String] = ["lane/safe", "lane/main", "lane/hotfix", "lane/risk"]
var _total_layers: int = 9
var _nodes: Array[Dictionary] = []
var _nodes_by_id: Dictionary[String, Dictionary] = {}
var _pos_by_id: Dictionary[String, Vector2] = {}
var _head_node_id: String = ""
var _selected_node_id: String = ""
var _hovered_node_id: String = ""
var _highlighted_kind: String = ""


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	clip_contents = true
	resized.connect(_recompute_positions)
	mouse_exited.connect(_on_mouse_exited)


func load_map(map_dict: Dictionary, head_node_id: String = "") -> void:
	_head_node_id = head_node_id
	_nodes.clear()
	_nodes_by_id.clear()

	var lanes_val: Variant = map_dict.get("lanes", [])
	if lanes_val is Array and not (lanes_val as Array).is_empty():
		_lanes.clear()
		for item: Variant in lanes_val:
			_lanes.append(str(item))
	else:
		_lanes = ["lane/safe", "lane/main", "lane/hotfix", "lane/risk"]

	_total_layers = maxi(1, int(map_dict.get("total_layers", 9)))

	var raw_nodes: Variant = map_dict.get("nodes", [])
	if raw_nodes is Array:
		for item: Variant in raw_nodes:
			if item is Dictionary:
				var n: Dictionary = (item as Dictionary).duplicate(true)
				var nid: String = str(n.get("id", ""))
				if nid.is_empty():
					continue
				_nodes.append(n)
				_nodes_by_id[nid] = n

	# Auto-select first reachable node (or fallback to first node)
	var next_selected: String = ""
	if not _selected_node_id.is_empty() and _nodes_by_id.has(_selected_node_id):
		if _is_node_reachable(_nodes_by_id[_selected_node_id]):
			next_selected = _selected_node_id
	if next_selected.is_empty():
		for n: Dictionary in _nodes:
			if _is_node_reachable(n):
				next_selected = str(n.get("id", ""))
				break
	if next_selected.is_empty() and not _nodes.is_empty():
		next_selected = str(_nodes[0].get("id", ""))

	_selected_node_id = next_selected
	_recompute_positions()
	if not _selected_node_id.is_empty() and _nodes_by_id.has(_selected_node_id):
		node_selected.emit(_nodes_by_id[_selected_node_id])


func set_highlighted_kind(kind: String) -> void:
	if _highlighted_kind == kind:
		_highlighted_kind = ""
	else:
		_highlighted_kind = kind
	queue_redraw()


func get_selected_node() -> Dictionary:
	return _nodes_by_id.get(_selected_node_id, {})


func select_node_by_id(node_id: String) -> void:
	if not _nodes_by_id.has(node_id):
		return
	_selected_node_id = node_id
	queue_redraw()
	node_selected.emit(_nodes_by_id[node_id])


func step_selection(delta: int) -> void:
	var pool: Array[Dictionary] = _get_reachable_nodes()
	if pool.is_empty():
		pool = _nodes
	if pool.is_empty():
		return
	var cur_idx: int = 0
	for i: int in range(pool.size()):
		if str(pool[i].get("id", "")) == _selected_node_id:
			cur_idx = i
			break
	var next_idx: int = posmod(cur_idx + delta, pool.size())
	var target_id: String = str(pool[next_idx].get("id", ""))
	if target_id != _selected_node_id:
		_play_sfx(&"target_lock")
		select_node_by_id(target_id)


func get_node_count() -> int:
	return _nodes.size()


func _get_reachable_nodes() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for n: Dictionary in _nodes:
		if _is_node_reachable(n):
			out.append(n)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var la: int = int(a.get("layer", 0))
		var lb: int = int(b.get("layer", 0))
		if la != lb:
			return la < lb
		return int(a.get("lane", 0)) < int(b.get("lane", 0))
	)
	return out


func _is_node_reachable(n: Dictionary) -> bool:
	if bool(n.get("reachable", false)):
		return true
	return str(n.get("status", "")).to_lower() == "reachable"


func _is_node_visited(n: Dictionary) -> bool:
	if bool(n.get("visited", false)):
		return true
	var st: String = str(n.get("status", "")).to_lower()
	return st == "cleared" or st == "current"


func _on_mouse_exited() -> void:
	if not _hovered_node_id.is_empty():
		_hovered_node_id = ""
		mouse_default_cursor_shape = Control.CURSOR_ARROW
		queue_redraw()


func _recompute_positions() -> void:
	_pos_by_id.clear()
	var w: float = maxf(360.0, size.x)
	var h: float = maxf(360.0, size.y)

	var left_pad: float = 96.0
	var right_pad: float = 72.0
	var top_pad: float = 68.0
	var bot_pad: float = 48.0
	var usable_w: float = maxf(120.0, w - left_pad - right_pad)
	var usable_h: float = maxf(120.0, h - top_pad - bot_pad)

	var lane_cnt: int = maxi(1, _lanes.size())

	for n: Dictionary in _nodes:
		var nid: String = str(n.get("id", ""))
		var layer_i: int = int(n.get("layer", 1))
		var lane_i: int = int(n.get("lane", 0))
		var kind: String = str(n.get("kind", "battle")).to_lower()

		var px: float = 0.0
		if kind == "boss":
			px = left_pad + usable_w * 0.5
		elif n.has("x_norm"):
			px = left_pad + clampf(float(n.get("x_norm", 0.5)), 0.0, 1.0) * usable_w
		else:
			var frac_x: float = (float(lane_i) + 0.5) / float(lane_cnt) if lane_cnt > 1 else 0.5
			px = left_pad + frac_x * usable_w

		# Climb bottom (layer 1) -> top (layer total_layers = BOSS)
		var layer_frac: float = float(layer_i - 1) / float(maxi(1, _total_layers - 1))
		var py: float = (top_pad + usable_h) - layer_frac * usable_h
		_pos_by_id[nid] = Vector2(px, py)

	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		var hit: String = _hit_test(mm.position)
		if hit != _hovered_node_id:
			_hovered_node_id = hit
			mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if not hit.is_empty() else Control.CURSOR_ARROW
			queue_redraw()
		return

	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			grab_focus()
			var hit: String = _hit_test(mb.position)
			if not hit.is_empty():
				if hit == _selected_node_id and _is_node_reachable(_nodes_by_id[hit]):
					_play_sfx(&"card_play")
					node_activated.emit(_nodes_by_id[hit])
				else:
					_play_sfx(&"target_lock")
					select_node_by_id(hit)
				accept_event()
		return

	if event is InputEventKey:
		var key_ev: InputEventKey = event
		if not key_ev.pressed or key_ev.echo:
			return
		match key_ev.keycode:
			KEY_LEFT, KEY_UP:
				step_selection(-1)
				accept_event()
			KEY_RIGHT, KEY_DOWN:
				step_selection(1)
				accept_event()
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				var sel: Dictionary = get_selected_node()
				if not sel.is_empty() and _is_node_reachable(sel):
					_play_sfx(&"card_play")
					node_activated.emit(sel)
					accept_event()


func _hit_test(local_pos: Vector2) -> String:
	var best_id: String = ""
	var best_d2: float = 34.0 * 34.0
	for nid: String in _pos_by_id.keys():
		var d2: float = local_pos.distance_squared_to(_pos_by_id[nid])
		if d2 <= best_d2:
			best_d2 = d2
			best_id = nid
	return best_id


func _draw() -> void:
	var w: float = size.x
	var h: float = size.y
	if w < 40.0 or h < 40.0:
		return

	draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), COL_BG, true)

	# 80px matte tech grid + hairline crosshairs
	var gx: float = 0.0
	while gx < w:
		draw_line(Vector2(gx, 0.0), Vector2(gx, h), COL_GRID, 1.0)
		gx += 80.0
	var gy: float = 0.0
	while gy < h:
		draw_line(Vector2(0.0, gy), Vector2(w, gy), COL_GRID, 1.0)
		gy += 80.0

	var font: Font = get_theme_default_font()
	if font == null:
		return

	var left_pad: float = 96.0
	var right_pad: float = 72.0
	var top_pad: float = 68.0
	var bot_pad: float = 48.0
	var usable_w: float = maxf(120.0, w - left_pad - right_pad)
	var usable_h: float = maxf(120.0, h - top_pad - bot_pad)

	# Vertical 4-lane swimlane guides
	var lane_cnt: int = maxi(1, _lanes.size())
	for li: int in range(lane_cnt):
		var lx: float = left_pad + (float(li) + 0.5) / float(lane_cnt) * usable_w
		draw_line(Vector2(lx, top_pad - 18.0), Vector2(lx, h - 26.0), COL_LANE, 1.0)
		_draw_centered(font, Vector2(lx, h - 10.0), _lanes[li], 10, Color("465060"))

	# Horizontal floor elevation ruler (FL.01 .. FL.09 BOSS)
	var head_layer: int = -1
	if not _head_node_id.is_empty() and _nodes_by_id.has(_head_node_id):
		head_layer = int(_nodes_by_id[_head_node_id].get("layer", -1))

	for layer_i: int in range(1, _total_layers + 1):
		var frac: float = float(layer_i - 1) / float(maxi(1, _total_layers - 1))
		var ly: float = (top_pad + usable_h) - frac * usable_h
		var is_boss_layer: bool = (layer_i == _total_layers)
		var is_head_layer: bool = (layer_i == head_layer)
		var is_next_layer: bool = (head_layer > 0 and layer_i == head_layer + 1) or (head_layer <= 0 and layer_i == 1)

		var line_col: Color = Color(1.0, 0.231, 0.306, 0.16) if is_boss_layer else (
			Color(1.0, 0.369, 0.102, 0.20) if is_next_layer else Color(1.0, 1.0, 1.0, 0.04)
		)
		draw_line(Vector2(74.0, ly), Vector2(w - 18.0, ly), line_col, 1.0)

		var lbl_txt: String = "FL.%02d BOSS" % layer_i if is_boss_layer else (
			"FL.%02d HEAD" % layer_i if is_head_layer else (
				"FL.%02d NEXT" % layer_i if is_next_layer else ("FL.%02d" % layer_i)
			)
		)
		var lbl_col: Color = FuiThemeBuilder.ACCENT_DANGER if is_boss_layer else (
			FuiThemeBuilder.TEXT_PRIMARY if is_head_layer else (
				FuiThemeBuilder.ACCENT_ACTION if is_next_layer else Color("465060")
			)
		)
		draw_string(font, Vector2(12.0, ly + 4.0), lbl_txt, HORIZONTAL_ALIGNMENT_LEFT, 76.0, 9, lbl_col)

	# 1. Draw all route edges (45° vertical-first chamfered metro paths)
	for n: Dictionary in _nodes:
		var from_id: String = str(n.get("id", ""))
		if not _pos_by_id.has(from_id):
			continue
		var p0: Vector2 = _pos_by_id[from_id]
		var children_val: Variant = n.get("children", n.get("next_ids", []))
		if not (children_val is Array):
			continue
		var from_visited: bool = _is_node_visited(n)
		for ch_val: Variant in children_val:
			var to_id: String = str(ch_val)
			if not _pos_by_id.has(to_id) or not _nodes_by_id.has(to_id):
				continue
			var p1: Vector2 = _pos_by_id[to_id]
			var to_node: Dictionary = _nodes_by_id[to_id]
			var to_visited: bool = _is_node_visited(to_node)
			var to_reachable: bool = _is_node_reachable(to_node)
			var is_boss_edge: bool = str(to_node.get("kind", "")).to_lower() == "boss"

			if from_visited and to_visited:
				_draw_metro_vertical(p0, p1, COL_EDGE_TRAVELED, 3.0, false)
			elif from_id == _head_node_id and to_reachable:
				var is_sel_edge: bool = (to_id == _selected_node_id)
				_draw_metro_vertical(
					p0,
					p1,
					COL_EDGE_SELECTED if is_sel_edge else COL_EDGE_REACHABLE,
					3.0 if is_sel_edge else 2.2,
					true
				)
			else:
				_draw_metro_vertical(p0, p1, COL_EDGE_BOSS if is_boss_edge else COL_EDGE_FUTURE, 2.0, false)

	# 2. Draw all nodes by semantic shape
	for n: Dictionary in _nodes:
		var nid: String = str(n.get("id", ""))
		if not _pos_by_id.has(nid):
			continue
		var p: Vector2 = _pos_by_id[nid]
		_draw_map_node(font, n, p)


func _draw_map_node(font: Font, n: Dictionary, p: Vector2) -> void:
	var nid: String = str(n.get("id", ""))
	var kind: String = str(n.get("kind", "battle")).to_lower()
	var is_head: bool = (nid == _head_node_id)
	var is_visited: bool = _is_node_visited(n)
	var is_reachable: bool = _is_node_reachable(n)
	var is_selected: bool = (nid == _selected_node_id)
	var is_hovered: bool = (nid == _hovered_node_id)

	var dimmed: bool = (not is_head and not is_visited and not is_reachable)
	if not _highlighted_kind.is_empty() and kind != _highlighted_kind:
		dimmed = true
	var alpha: float = 0.42 if dimmed else 1.0

	if is_selected or is_hovered:
		var r_size: float = 34.0 if kind == "boss" else 28.0
		_draw_reticle(p, r_size, FuiThemeBuilder.ACCENT_ACTION if is_selected else FuiThemeBuilder.ACCENT_SYSTEM)

	if is_head:
		# Solid White HEAD Node matching Battle DAG Contract
		draw_circle(p, 21.0, FuiThemeBuilder.TEXT_PRIMARY)
		draw_arc(p, 21.0, 0.0, TAU, 24, Color.WHITE, 2.0, true)
		_draw_centered(font, p + Vector2(0.0, 4.0), "HEAD", 10, FuiThemeBuilder.BG_CANVAS)
		return

	if is_visited:
		var v_col := Color(FuiThemeBuilder.ACCENT_SYSTEM, 1.0)
		var v_fill := Color("0e1b20")
		_draw_kind_shape(kind, p, 14.0, v_fill, v_col, 2.0)
		_draw_centered(font, p + Vector2(0.0, 4.0), "✓", 11, v_col)
		return

	match kind:
		"boss":
			draw_arc(p, 38.0, 0.0, TAU, 32, Color(FuiThemeBuilder.ACCENT_DANGER, 0.25 * alpha), 1.2, true)
			_draw_hex(p, 28.0, Color("180b0f", alpha), Color(FuiThemeBuilder.ACCENT_DANGER, alpha), 2.4)
			# Fork Monolith Glyph
			var gc := Color(FuiThemeBuilder.TEXT_PRIMARY, alpha)
			draw_line(p + Vector2(0, 12), p + Vector2(0, 0), gc, 2.0)
			draw_polyline(PackedVector2Array([p, p + Vector2(-9, -9), p + Vector2(-9, -13)]), gc, 2.0)
			draw_polyline(PackedVector2Array([p, p + Vector2(9, -9), p + Vector2(9, -13)]), gc, 2.0)
			draw_circle(p + Vector2(-9, -13), 2.5, Color(FuiThemeBuilder.ACCENT_DANGER, alpha))
			draw_circle(p + Vector2(9, -13), 2.5, Color(FuiThemeBuilder.ACCENT_ACTION, alpha))
			var btitle: String = str(n.get("title", "ACT BOSS"))
			var tag_r := Rect2(p + Vector2(36.0, -14.0), Vector2(168.0, 28.0))
			draw_rect(tag_r, Color("160d10", alpha), true)
			draw_rect(tag_r, Color(FuiThemeBuilder.ACCENT_DANGER, alpha), false, 1.2)
			draw_rect(Rect2(tag_r.position, Vector2(3.0, tag_r.size.y)), Color(FuiThemeBuilder.ACCENT_DANGER, alpha), true)
			draw_string(font, tag_r.position + Vector2(10.0, 18.0), btitle, HORIZONTAL_ALIGNMENT_LEFT, 152.0, 11, Color(FuiThemeBuilder.TEXT_PRIMARY, alpha))
		"elite":
			_draw_diamond(p, 20.0 if is_selected else 17.0, Color("210d12", alpha), Color(FuiThemeBuilder.ACCENT_DANGER, alpha), 2.2)
			_draw_diamond(p, 9.0, Color(FuiThemeBuilder.ACCENT_DANGER, alpha), Color.TRANSPARENT, 0.0)
			_draw_centered(font, p + Vector2(0.0, 4.0), "!", 11, Color(FuiThemeBuilder.BG_CANVAS, alpha))
		"campfire":
			_draw_triangle(p, 17.0, Color("1b130e", alpha), Color(FuiThemeBuilder.ACCENT_ACTION, alpha), 1.8)
			_draw_centered(font, p + Vector2(0.0, 7.0), "+", 11, Color("ff8f5e", alpha))
		"event":
			var sq := Rect2(p - Vector2(15.0, 15.0), Vector2(30.0, 30.0))
			draw_rect(sq, Color("10181f", alpha), true)
			draw_rect(sq, Color(FuiThemeBuilder.ACCENT_SYSTEM, alpha), false, 1.8)
			_draw_centered(font, p + Vector2(0.0, 5.0), "?", 14, Color(FuiThemeBuilder.ACCENT_SYSTEM, alpha))
		"shop":
			_draw_hex(p, 16.0, Color("12161d", alpha), Color("8c96a6", alpha), 1.6)
			_draw_centered(font, p + Vector2(0.0, 4.0), "◈", 11, Color("cfd6e0", alpha))
		_:
			draw_circle(p, 15.0, Color("12161d", alpha))
			draw_arc(p, 15.0, 0.0, TAU, 24, Color("cfd6e0", alpha), 1.8, true)
			_draw_centered(font, p + Vector2(0.0, 4.0), "⚔", 10, Color("cfd6e0", alpha))

	# Callout tag for active selected non-boss node
	if is_selected and kind != "boss":
		var short_t: String = str(n.get("title", kind.to_upper()))
		if short_t.length() > 14:
			short_t = short_t.left(13) + ".."
		var tw: float = maxf(96.0, font.get_string_size(short_t, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 18.0)
		var tag_x: float = p.x + 30.0 if (p.x + 30.0 + tw < size.x - 8.0) else (p.x - 30.0 - tw)
		var callout := Rect2(Vector2(tag_x, p.y - 12.0), Vector2(tw, 24.0))
		draw_rect(callout, FuiThemeBuilder.ACCENT_ACTION, true)
		_draw_centered(font, callout.get_center() + Vector2(0.0, 4.0), short_t, 10, FuiThemeBuilder.BG_CANVAS)


func _draw_kind_shape(kind: String, p: Vector2, r: float, fill: Color, stroke: Color, w: float) -> void:
	match kind:
		"elite":
			_draw_diamond(p, r, fill, stroke, w)
		"campfire":
			_draw_triangle(p, r, fill, stroke, w)
		"event":
			var sq := Rect2(p - Vector2(r * 0.85, r * 0.85), Vector2(r * 1.7, r * 1.7))
			draw_rect(sq, fill, true)
			draw_rect(sq, stroke, false, w)
		"shop", "boss":
			_draw_hex(p, r, fill, stroke, w)
		_:
			draw_circle(p, r, fill)
			draw_arc(p, r, 0.0, TAU, 24, stroke, w, true)


func _draw_metro_vertical(a: Vector2, b: Vector2, col: Color, width: float, dashed: bool) -> void:
	var pts: PackedVector2Array = PackedVector2Array()
	if absf(b.x - a.x) < 2.0:
		pts = PackedVector2Array([a, b])
	else:
		var mid_y: float = (a.y + b.y) * 0.5
		var diag: float = minf(absf(b.y - a.y) * 0.4, absf(b.x - a.x) * 0.45)
		var dir_y: float = signf(b.y - a.y)
		var p1 := Vector2(a.x, mid_y - dir_y * diag * 0.5)
		var p2 := Vector2(b.x, mid_y + dir_y * diag * 0.5)
		pts = PackedVector2Array([a, p1, p2, b])

	if not dashed:
		draw_polyline(pts, col, width, true)
	else:
		for i: int in range(pts.size() - 1):
			_draw_dashed_seg(pts[i], pts[i + 1], col, width)


func _draw_dashed_seg(a: Vector2, b: Vector2, col: Color, width: float) -> void:
	var d: float = a.distance_to(b)
	if d <= 2.0:
		return
	var dir: Vector2 = (b - a) / d
	var pos: float = 0.0
	while pos < d:
		draw_line(a + dir * pos, a + dir * minf(pos + 7.0, d), col, width, true)
		pos += 11.0


func _draw_diamond(c: Vector2, r: float, fill: Color, stroke: Color, w: float) -> void:
	var pts := PackedVector2Array([
		c + Vector2(0, -r),
		c + Vector2(r, 0),
		c + Vector2(0, r),
		c + Vector2(-r, 0),
	])
	draw_colored_polygon(pts, fill)
	if w > 0.0 and stroke.a > 0.0:
		var cl := pts.duplicate()
		cl.append(pts[0])
		draw_polyline(cl, stroke, w, true)


func _draw_triangle(c: Vector2, r: float, fill: Color, stroke: Color, w: float) -> void:
	var pts := PackedVector2Array([
		c + Vector2(0, -r),
		c + Vector2(r, r * 0.8),
		c + Vector2(-r, r * 0.8),
	])
	draw_colored_polygon(pts, fill)
	var cl := pts.duplicate()
	cl.append(pts[0])
	draw_polyline(cl, stroke, w, true)


func _draw_hex(c: Vector2, r: float, fill: Color, stroke: Color, w: float) -> void:
	var pts := PackedVector2Array()
	for i: int in range(6):
		var a: float = -PI * 0.5 + float(i) * (TAU / 6.0)
		pts.append(c + Vector2(cos(a) * r, sin(a) * r))
	draw_colored_polygon(pts, fill)
	var cl := pts.duplicate()
	cl.append(pts[0])
	draw_polyline(cl, stroke, w, true)


func _draw_reticle(c: Vector2, half: float, col: Color) -> void:
	var arm: float = 10.0
	for corner: Vector2 in [
		Vector2(-half, -half),
		Vector2(half, -half),
		Vector2(-half, half),
		Vector2(half, half),
	]:
		var sx: float = -1.0 if corner.x > 0.0 else 1.0
		var sy: float = -1.0 if corner.y > 0.0 else 1.0
		var p: Vector2 = c + corner
		draw_polyline(PackedVector2Array([p + Vector2(0, sy * arm), p, p + Vector2(sx * arm, 0)]), col, 2.0, true)


func _draw_centered(font: Font, pos: Vector2, text: String, sz: int, col: Color) -> void:
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
	draw_string(font, Vector2(pos.x - tw * 0.5, pos.y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, col)


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
