class_name XRayCanvas
extends Control

## Precision 3-column Content-Addressable Git Plumbing Object Graph (`Commit -> Tree -> Blob`).
## Renders deduplicated objects with crisp 45° chamfered metro edges:
## - Column 0 (Commits): white circles (HEAD highlighted solid white)
## - Column 1 (Trees): Instrument Cyan squares
## - Column 2 (Blobs): Signal Orange / graphite hexagons with `×N` dedup reference badge & preview
## Clicking any node selects it and emits `object_selected(obj_dict)`. Zero idle `_process()`.

signal object_selected(obj_dict: Dictionary)

const COL_BG := Color("090c10")
const COL_GRID := Color(1.0, 1.0, 1.0, 0.03)
const COL_EDGE_COMMIT_TREE := Color(0.212, 0.761, 0.812, 0.65)
const COL_EDGE_TREE_BLOB := Color(1.0, 0.369, 0.102, 0.55)
const COL_EDGE_TREE_BLOB_SHARED := Color(1.0, 0.369, 0.102, 0.92)
const COL_EDGE_DIM := Color(0.37, 0.41, 0.47, 0.25)

var _commits: Array[Dictionary] = []
var _trees: Array[Dictionary] = []
var _blobs: Array[Dictionary] = []

# Laid-out interactive hit nodes: [{ kind, oid, short_oid, pos, radius, data }]
var _nodes: Array[Dictionary] = []
var _pos_by_oid: Dictionary[String, Vector2] = {}
var _selected_oid: String = ""
var _hovered_oid: String = ""


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	resized.connect(_rebuild_layout)
	mouse_exited.connect(_on_mouse_exited)


func load_xray_graph(graph: Dictionary) -> void:
	_commits.clear()
	_trees.clear()
	_blobs.clear()

	var c_val: Variant = graph.get("commits", [])
	if c_val is Array:
		for item: Variant in c_val:
			if item is Dictionary:
				_commits.append((item as Dictionary).duplicate(true))

	var t_val: Variant = graph.get("trees", [])
	if t_val is Array:
		for item: Variant in t_val:
			if item is Dictionary:
				_trees.append((item as Dictionary).duplicate(true))

	var b_val: Variant = graph.get("blobs", [])
	if b_val is Array:
		for item: Variant in b_val:
			if item is Dictionary:
				_blobs.append((item as Dictionary).duplicate(true))

	_selected_oid = ""
	if not _commits.is_empty():
		_selected_oid = str(_commits[0].get("oid", ""))
	elif not _blobs.is_empty():
		_selected_oid = str(_blobs[0].get("oid", ""))

	_rebuild_layout()
	if not _selected_oid.is_empty():
		var sel_node: Dictionary = _find_node_by_oid(_selected_oid)
		if not sel_node.is_empty():
			object_selected.emit(sel_node)


func get_counts() -> Dictionary:
	return {
		"commits": _commits.size(),
		"trees": _trees.size(),
		"blobs": _blobs.size(),
	}


func get_selected_oid() -> String:
	return _selected_oid


func select_object_by_oid(oid: String) -> void:
	var n: Dictionary = _find_node_by_oid(oid)
	if n.is_empty():
		return
	_selected_oid = oid
	queue_redraw()
	object_selected.emit(n)


func _on_mouse_exited() -> void:
	if not _hovered_oid.is_empty():
		_hovered_oid = ""
		mouse_default_cursor_shape = Control.CURSOR_ARROW
		queue_redraw()


func _rebuild_layout() -> void:
	_nodes.clear()
	_pos_by_oid.clear()

	var w: float = maxf(640.0, size.x)
	var h: float = maxf(320.0, size.y)
	var top_pad: float = 54.0
	var bot_pad: float = 34.0
	var usable_h: float = maxf(140.0, h - top_pad - bot_pad)

	var col_x: Array[float] = [w * 0.16, w * 0.48, w * 0.80]

	# Column 0: Commits
	var c_count: int = _commits.size()
	for i: int in range(c_count):
		var c: Dictionary = _commits[i]
		var oid: String = str(c.get("oid", ""))
		var y: float = top_pad + (float(i) + 0.5) * (usable_h / float(maxi(1, c_count)))
		var pos := Vector2(col_x[0], y)
		_pos_by_oid[oid] = pos
		_nodes.append({
			"kind": "commit",
			"oid": oid,
			"short_oid": str(c.get("short_oid", oid.left(7))),
			"pos": pos,
			"radius": 20.0,
			"data": c,
		})

	# Column 1: Trees
	var t_count: int = _trees.size()
	for i: int in range(t_count):
		var t: Dictionary = _trees[i]
		var oid: String = str(t.get("oid", ""))
		var y: float = top_pad + (float(i) + 0.5) * (usable_h / float(maxi(1, t_count)))
		var pos := Vector2(col_x[1], y)
		_pos_by_oid[oid] = pos
		_nodes.append({
			"kind": "tree",
			"oid": oid,
			"short_oid": str(t.get("short_oid", oid.left(7))),
			"pos": pos,
			"radius": 20.0,
			"data": t,
		})

	# Column 2: Blobs (deduplicated!)
	var b_count: int = _blobs.size()
	for i: int in range(b_count):
		var b: Dictionary = _blobs[i]
		var oid: String = str(b.get("oid", ""))
		var y: float = top_pad + (float(i) + 0.5) * (usable_h / float(maxi(1, b_count)))
		var pos := Vector2(col_x[2], y)
		_pos_by_oid[oid] = pos
		_nodes.append({
			"kind": "blob",
			"oid": oid,
			"short_oid": str(b.get("short_oid", oid.left(7))),
			"pos": pos,
			"radius": 22.0,
			"data": b,
		})

	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		var hit_oid: String = _hit_test(mm.position)
		if hit_oid != _hovered_oid:
			_hovered_oid = hit_oid
			mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if not hit_oid.is_empty() else Control.CURSOR_ARROW
			queue_redraw()
		return

	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			var hit_oid: String = _hit_test(mb.position)
			if not hit_oid.is_empty():
				select_object_by_oid(hit_oid)
				accept_event()


func _hit_test(local_pos: Vector2) -> String:
	var best_oid: String = ""
	var best_d2: float = 34.0 * 34.0
	for n: Dictionary in _nodes:
		var p: Vector2 = n.get("pos", Vector2.ZERO)
		var d2: float = local_pos.distance_squared_to(p)
		if d2 <= best_d2:
			best_d2 = d2
			best_oid = str(n.get("oid", ""))
	return best_oid


func _find_node_by_oid(oid: String) -> Dictionary:
	for n: Dictionary in _nodes:
		if str(n.get("oid", "")) == oid:
			return n
	return {}


func _draw() -> void:
	var w: float = size.x
	var h: float = size.y
	if w < 40.0 or h < 40.0:
		return

	draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), COL_BG, true)

	# Precision architectural 64px hairline grid
	var gx: float = 0.0
	while gx < w:
		draw_line(Vector2(gx, 0.0), Vector2(gx, h), COL_GRID, 1.0)
		gx += 64.0
	var gy: float = 0.0
	while gy < h:
		draw_line(Vector2(0.0, gy), Vector2(w, gy), COL_GRID, 1.0)
		gy += 64.0

	var font: Font = get_theme_default_font()
	if font == null:
		return

	# Column headers & guide rails
	var col_x: Array[float] = [w * 0.16, w * 0.48, w * 0.80]
	var col_titles: Array[String] = [
		"01 // COMMIT OBJECTS (%d)" % _commits.size(),
		"02 // TREE SNAPSHOTS (%d)" % _trees.size(),
		"03 // DEDUPLICATED BLOBS (%d)" % _blobs.size(),
	]
	var col_colors: Array[Color] = [
		FuiThemeBuilder.TEXT_PRIMARY,
		FuiThemeBuilder.ACCENT_SYSTEM,
		FuiThemeBuilder.ACCENT_ACTION,
	]
	for idx: int in range(3):
		draw_line(Vector2(col_x[idx], 36.0), Vector2(col_x[idx], h - 14.0), Color(1.0, 1.0, 1.0, 0.05), 1.0)
		_draw_centered(font, Vector2(col_x[idx], 24.0), col_titles[idx], 10, col_colors[idx])

	if _nodes.is_empty():
		_draw_centered(font, Vector2(w * 0.5, h * 0.5), "暂无可检视的 Git 对象图（等待 X-RAY 数据）", 13, FuiThemeBuilder.TEXT_MUTED)
		return

	# 1. Draw Commit -> Tree 45° metro edges
	for c: Dictionary in _commits:
		var c_oid: String = str(c.get("oid", ""))
		var t_oid: String = str(c.get("tree_oid", ""))
		if _pos_by_oid.has(c_oid) and _pos_by_oid.has(t_oid):
			var p0: Vector2 = _pos_by_oid[c_oid] + Vector2(20.0, 0.0)
			var p1: Vector2 = _pos_by_oid[t_oid] - Vector2(20.0, 0.0)
			var highlighted: bool = (_selected_oid.is_empty() or _selected_oid == c_oid or _selected_oid == t_oid)
			var edge_col: Color = COL_EDGE_COMMIT_TREE if highlighted else COL_EDGE_DIM
			_draw_metro_edge(p0, p1, edge_col, 2.0 if highlighted else 1.2)

	# 2. Draw Tree -> Blob / Sub-tree 45° metro edges
	for t: Dictionary in _trees:
		var t_oid: String = str(t.get("oid", ""))
		if not _pos_by_oid.has(t_oid):
			continue
		var entries_val: Variant = t.get("entries", [])
		if not (entries_val is Array):
			continue
		for item: Variant in entries_val:
			if not (item is Dictionary):
				continue
			var e: Dictionary = item
			var target_oid: String = str(e.get("target_oid", ""))
			if not _pos_by_oid.has(target_oid):
				continue
			var p0: Vector2 = _pos_by_oid[t_oid] + Vector2(20.0, 0.0)
			var p1: Vector2 = _pos_by_oid[target_oid] - Vector2(22.0, 0.0)
			var highlighted: bool = (_selected_oid.is_empty() or _selected_oid == t_oid or _selected_oid == target_oid)
			var is_shared: bool = _blob_ref_count(target_oid) > 1
			var edge_col: Color = (COL_EDGE_TREE_BLOB_SHARED if is_shared else COL_EDGE_TREE_BLOB) if highlighted else COL_EDGE_DIM
			_draw_metro_edge(p0, p1, edge_col, 2.2 if (highlighted and is_shared) else (1.8 if highlighted else 1.1))

			# Entry filename label near midpoint
			var mid: Vector2 = p0.lerp(p1, 0.5)
			if highlighted:
				var fname: String = str(e.get("name", ""))
				if fname.length() > 14:
					fname = fname.left(12) + ".."
				_draw_centered(font, mid + Vector2(0.0, -5.0), fname, 9, Color("9aa5b4"))

	# 3. Draw Nodes by Semantic Shape
	for n: Dictionary in _nodes:
		var kind: String = str(n.get("kind", ""))
		var oid: String = str(n.get("oid", ""))
		var short_oid: String = str(n.get("short_oid", oid.left(4))).left(6)
		var pos: Vector2 = n.get("pos", Vector2.ZERO)
		var data: Dictionary = n.get("data", {})
		var is_sel: bool = (oid == _selected_oid)
		var is_hov: bool = (oid == _hovered_oid)

		if is_sel or is_hov:
			_draw_reticle(pos, 29.0, FuiThemeBuilder.ACCENT_ACTION if is_sel else FuiThemeBuilder.ACCENT_SYSTEM)

		if kind == "commit":
			var is_head: bool = bool(data.get("is_head", false))
			var fill: Color = FuiThemeBuilder.TEXT_PRIMARY if is_head else Color("12161d")
			var stroke: Color = Color.WHITE if is_head else FuiThemeBuilder.TEXT_PRIMARY
			var txt_col: Color = FuiThemeBuilder.BG_CANVAS if is_head else FuiThemeBuilder.TEXT_PRIMARY
			draw_circle(pos, 18.0, fill)
			draw_arc(pos, 18.0, 0.0, TAU, 24, stroke, 2.0, true)
			_draw_centered(font, pos + Vector2(0.0, 4.0), short_oid.left(4), 10, txt_col)
			var sum: String = str(data.get("summary", ""))
			if sum.length() > 20:
				sum = sum.left(18) + ".."
			draw_string(font, pos + Vector2(-118.0, 4.0), sum, HORIZONTAL_ALIGNMENT_RIGHT, 94.0, 10, Color("cfd6e0"))
		elif kind == "tree":
			var sq := Rect2(pos - Vector2(18.0, 18.0), Vector2(36.0, 36.0))
			draw_rect(sq, Color("0f1e24"), true)
			draw_rect(sq, FuiThemeBuilder.ACCENT_SYSTEM, false, 2.0)
			_draw_centered(font, pos + Vector2(0.0, 4.0), short_oid.left(4), 10, FuiThemeBuilder.ACCENT_SYSTEM)
			var entries_cnt: int = (data.get("entries", []) as Array).size() if data.get("entries", []) is Array else 0
			_draw_centered(font, pos + Vector2(0.0, 30.0), "%d entries" % entries_cnt, 9, Color("6f7a8a"))
		else:
			var ref_cnt: int = int(data.get("ref_count", 1))
			var is_dedup: bool = ref_cnt > 1
			var fill_b: Color = Color("21140e") if is_dedup else Color("12161d")
			var stroke_b: Color = FuiThemeBuilder.ACCENT_ACTION if is_dedup else Color("8c96a6")
			_draw_hex(pos, 20.0, fill_b, stroke_b, 2.2 if is_dedup else 1.6)
			_draw_centered(font, pos + Vector2(0.0, 4.0), short_oid.left(4), 10, Color("ffb899") if is_dedup else FuiThemeBuilder.TEXT_PRIMARY)

			# Dedup reference count badge (`×N`)
			var badge_rect := Rect2(pos + Vector2(18.0, -24.0), Vector2(28.0, 16.0))
			draw_rect(badge_rect, FuiThemeBuilder.ACCENT_ACTION if is_dedup else Color("1c222b"), true)
			_draw_centered(
				font,
				badge_rect.get_center() + Vector2(0.0, 4.0),
				"×%d" % ref_cnt,
				9,
				FuiThemeBuilder.BG_CANVAS if is_dedup else FuiThemeBuilder.TEXT_SECONDARY
			)

			# First-line blob preview + byte size
			var prev: String = str(data.get("preview_line", "")).strip_edges()
			if prev.length() > 24:
				prev = prev.left(22) + ".."
			var sz_bytes: int = int(data.get("size", 0))
			draw_string(font, pos + Vector2(28.0, 2.0), prev, HORIZONTAL_ALIGNMENT_LEFT, 180.0, 10, Color("cfd6e0"))
			draw_string(font, pos + Vector2(28.0, 15.0), "%d B · content-addressed" % sz_bytes, HORIZONTAL_ALIGNMENT_LEFT, 180.0, 9, FuiThemeBuilder.TEXT_MUTED)


func _blob_ref_count(oid: String) -> int:
	for b: Dictionary in _blobs:
		if str(b.get("oid", "")) == oid:
			return int(b.get("ref_count", 1))
	return 1


func _draw_metro_edge(a: Vector2, b: Vector2, col: Color, width: float) -> void:
	var dy: float = b.y - a.y
	if absf(dy) < 2.0:
		draw_line(a, b, col, width, true)
		return
	var diag: float = minf(absf(dy), absf(b.x - a.x) * 0.35)
	var mid_x: float = (a.x + b.x) * 0.5
	var p1 := Vector2(mid_x - diag * 0.5, a.y)
	var p2 := Vector2(mid_x + diag * 0.5, b.y)
	draw_polyline(PackedVector2Array([a, p1, p2, b]), col, width, true)


func _draw_hex(center: Vector2, r: float, fill: Color, stroke: Color, width: float) -> void:
	var pts := PackedVector2Array()
	for i: int in range(6):
		var a: float = -PI * 0.5 + float(i) * (TAU / 6.0)
		pts.append(center + Vector2(cos(a) * r, sin(a) * r))
	draw_colored_polygon(pts, fill)
	var closed := pts.duplicate()
	closed.append(pts[0])
	draw_polyline(closed, stroke, width, true)


func _draw_reticle(center: Vector2, half: float, col: Color) -> void:
	var arm: float = 9.0
	var corners: Array[Vector2] = [
		Vector2(-half, -half),
		Vector2(half, -half),
		Vector2(-half, half),
		Vector2(half, half),
	]
	for c: Vector2 in corners:
		var sx: float = -1.0 if c.x > 0.0 else 1.0
		var sy: float = -1.0 if c.y > 0.0 else 1.0
		var p: Vector2 = center + c
		draw_polyline(PackedVector2Array([p + Vector2(0.0, sy * arm), p, p + Vector2(sx * arm, 0.0)]), col, 2.0, true)


func _draw_centered(font: Font, pos: Vector2, text: String, sz: int, col: Color) -> void:
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
	draw_string(font, Vector2(pos.x - tw * 0.5, pos.y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, col)
