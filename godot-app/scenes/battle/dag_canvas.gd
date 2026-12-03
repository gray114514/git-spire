class_name DagCanvas
extends Control

## Precision vector Git Commit DAG canvas implementing the locked v3 Industrial Minimalist FUI spec.
## Renders deterministic swimlanes, 45-degree chamfered metro edges, stencil ref tags,
## optical reticle targeting, and smooth 250ms cubic tweens bracketed by FrameRateGuard.
## Zero per-frame _process() polling.

signal commit_selected(oid: String, short_oid: String)
signal commit_hash_requested(short_oid: String)

const NODE_RADIUS: float = 19.0
const HEAD_NODE_RADIUS: float = 22.0
const GHOST_NODE_RADIUS: float = 17.0
const HIT_RADIUS: float = 28.0
const TWEEN_DURATION: float = 0.25

const COL_BG_GRID := Color(1.0, 1.0, 1.0, 0.028)
const COL_GRID_CROSS := Color(1.0, 1.0, 1.0, 0.10)
const COL_RAIL_REMOTE := Color(1.0, 0.231, 0.306, 0.28)
const COL_RAIL_UPSTREAM := Color(0.212, 0.761, 0.812, 0.34)
const COL_RAIL_MAIN := Color(1.0, 1.0, 1.0, 0.11)
const COL_RAIL_ACTIVE := Color(1.0, 1.0, 1.0, 0.16)
const COL_RAIL_REFLOG := Color(1.0, 1.0, 1.0, 0.06)

const COL_EDGE_BASE := Color("4e5866")
const COL_EDGE_MAIN := Color("cfd6e0")
const COL_EDGE_ACTIVE := Color("eef2f6")
const COL_EDGE_REMOTE := Color("ff3b4e")
const COL_EDGE_UPSTREAM := Color("36c2cf")
const COL_EDGE_MERGE_FAN := Color("9aa5b4")
const COL_EDGE_GHOST := Color("363f4d")

const COL_NODE_FILL := Color("12161d")
const COL_NODE_OLD_FILL := Color("0d1015")
const COL_NODE_REMOTE_FILL := Color("1c0d11")
const COL_NODE_UPSTREAM_FILL := Color("0d1c22")
const COL_NODE_HEAD_FILL := Color("eef2f6")
const COL_NODE_GHOST_FILL := Color("0b0d10")

const COL_TAG_BG := Color("181e27")
const COL_TAG_REMOTE_BG := Color("ff3b4e")
const COL_TAG_UPSTREAM_BG := Color("36c2cf")
const COL_TAG_HEAD_BG := Color("ff5e1a")

const COL_PREVIEW_FILL := Color("17110d")
const COL_PREVIEW_HEAD_FILL := Color("24150e")
const COL_PREVIEW_TEXT := Color("ffb899")

var _snapshot: Dictionary = {}
var _commits: Array[Dictionary] = []
var _commits_by_oid: Dictionary[String, Dictionary] = {}
var _refs_by_oid: Dictionary[String, Array] = {}
var _remote_oids: Dictionary[String, bool] = {}
var _upstream_oids: Dictionary[String, bool] = {}
var _lane_labels: Array[String] = []
var _head_commit_oid: String = ""
var _head_branch_name: String = ""

# Current interpolated logical coordinates (keyed by commit oid -> Vector2)
var _node_positions: Dictionary[String, Vector2] = {}
var _target_positions: Dictionary[String, Vector2] = {}

# Active tween management
var _active_tween: Tween = null
var _tween_activity_active: bool = false

# Pointer interaction state
var _hovered_oid: String = ""
var _selected_oid: String = ""

# Phase 1 card-aiming & CLI preview state
var _preview_target_oid: String = ""
var _preview_commit_oids: Array[String] = []
var _preview_commit_labels: Array[String] = []
var _preview_accent: Color = Color("ff5e1a")


# Click-to-target highlighted candidate commits
var _target_candidate_oids: Dictionary[String, bool] = {}
var _target_mode_accent: Color = Color("ff5e1a")
# Conflict jitter transient state (120ms horizontal shake bracketed by FrameRateGuard)
var _jitter_oid: String = ""
var _jitter_offset_x: float = 0.0
var _jitter_tween: Tween = null
var _jitter_activity_active: bool = false

# Phase 3 Git Bisect telemetry state
var _bisect_active: bool = false
var _bisect_good_oids: Dictionary[String, bool] = {}
var _bisect_bad_oids: Dictionary[String, bool] = {}
var _bisect_current_oid: String = ""
var _bisect_culprit_oid: String = ""
var _bisect_remaining: int = 0
# Cached viewport fit transform (logical coordinates -> local canvas space)
var _content_scale: float = 1.0
var _content_offset: Vector2 = Vector2.ZERO
var _lane_y_logical: Array[float] = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	focus_mode = Control.FOCUS_NONE
	resized.connect(_on_resized)
	mouse_exited.connect(_on_mouse_exited)


func _exit_tree() -> void:
	_stop_active_tween()
	_stop_jitter_tween()

## Applies a RepoSnapshot dictionary (parsed from Rust GDExtension JSON or fallback data).
## Smoothly tweens node positions over 250ms while disabling low_processor_mode only for the burst.
func apply_snapshot(snapshot: Dictionary) -> void:
	_snapshot = snapshot
	_commits.clear()
	_commits_by_oid.clear()
	_refs_by_oid.clear()
	_remote_oids.clear()
	_upstream_oids.clear()
	_lane_labels.clear()
	_lane_y_logical.clear()

	var head_val: Variant = snapshot.get("head", {})
	if head_val is Dictionary:
		var head_dict: Dictionary = head_val
		_head_commit_oid = str(head_dict.get("commit_oid", ""))
		var target_ref: String = str(head_dict.get("target", ""))
		if target_ref.begins_with("refs/heads/"):
			_head_branch_name = target_ref.trim_prefix("refs/heads/")
		else:
			_head_branch_name = target_ref
	else:
		_head_commit_oid = ""
		_head_branch_name = ""

	var raw_labels: Variant = snapshot.get("lane_labels", [])
	if raw_labels is Array:
		for item: Variant in raw_labels:
			_lane_labels.append(str(item))

	var raw_refs: Variant = snapshot.get("refs", [])
	if raw_refs is Array:
		for item: Variant in raw_refs:
			if item is Dictionary:
				var r: Dictionary = item
				var oid: String = str(r.get("target_oid", ""))
				if oid.is_empty():
					continue
				if not _refs_by_oid.has(oid):
					_refs_by_oid[oid] = []
				var bucket: Array = _refs_by_oid[oid]
				bucket.append(r)
				var kind: String = str(r.get("kind", ""))
				var short_name: String = str(r.get("short_name", ""))
				if kind == "remote_branch":
					if short_name.begins_with("upstream/"):
						_upstream_oids[oid] = true
					else:
						_remote_oids[oid] = true

	var raw_commits: Variant = snapshot.get("commits", [])
	var max_lane: int = maxi(0, _lane_labels.size() - 1)
	if raw_commits is Array:
		for item: Variant in raw_commits:
			if item is Dictionary:
				var c: Dictionary = item
				var oid: String = str(c.get("oid", ""))
				if oid.is_empty():
					continue
				_commits.append(c)
				_commits_by_oid[oid] = c
				var lane_idx: int = int(c.get("lane", 0))
				if lane_idx > max_lane:
					max_lane = lane_idx

	# Determine canonical logical Y for each swimlane from commit coordinates or layout defaults.
	var lane_count: int = maxi(_lane_labels.size(), max_lane + 1)
	_lane_y_logical.resize(lane_count)
	var lane_seen: Array[bool] = []
	lane_seen.resize(lane_count)
	for i: int in range(lane_count):
		_lane_y_logical[i] = 130.0 + float(i) * 104.0
		lane_seen[i] = false
	for c: Dictionary in _commits:
		var lane_idx: int = int(c.get("lane", 0))
		if lane_idx >= 0 and lane_idx < lane_count and not lane_seen[lane_idx]:
			_lane_y_logical[lane_idx] = float(c.get("y", _lane_y_logical[lane_idx]))
			lane_seen[lane_idx] = true

	# Prune stale node positions no longer in snapshot and compute target coordinates.
	var next_targets: Dictionary[String, Vector2] = {}
	var start_positions: Dictionary[String, Vector2] = {}
	var needs_animation: bool = false

	for c: Dictionary in _commits:
		var oid: String = str(c.get("oid", ""))
		var target_pos := Vector2(float(c.get("x", 168.0)), float(c.get("y", 130.0)))
		next_targets[oid] = target_pos
		if _node_positions.has(oid):
			var prev_pos: Vector2 = _node_positions[oid]
			start_positions[oid] = prev_pos
			if prev_pos.distance_squared_to(target_pos) > 0.25:
				needs_animation = true
		else:
			# Newly appearing commit slides in gently from its first parent (if known) or left offset.
			var spawn_pos: Vector2 = target_pos
			var parents_val: Variant = c.get("parents", [])
			if parents_val is Array and not parents_val.is_empty():
				var first_parent: String = str(parents_val[0])
				if _node_positions.has(first_parent):
					spawn_pos = _node_positions[first_parent]
					needs_animation = true
				elif not _node_positions.is_empty():
					spawn_pos = target_pos + Vector2(-28.0, 0.0)
					needs_animation = true
			elif not _node_positions.is_empty():
				spawn_pos = target_pos + Vector2(-24.0, 0.0)
				needs_animation = true
			start_positions[oid] = spawn_pos

	_target_positions = next_targets

	if not _hovered_oid.is_empty() and not _commits_by_oid.has(_hovered_oid):
		_hovered_oid = ""
	if not _selected_oid.is_empty() and not _commits_by_oid.has(_selected_oid):
		_selected_oid = ""

	_recompute_viewport_fit()

	if needs_animation and is_inside_tree():
		_node_positions = _copy_pos_map(start_positions)
		_start_position_tween(start_positions, next_targets)
	else:
		_stop_active_tween()
		_node_positions = _copy_pos_map(next_targets)
		queue_redraw()


## Phase 1 Card Aiming API: highlights target commit with optical reticle brackets
## and draws hexagonal projected replay commits for `commit_oids`.
func set_rebase_preview(target_oid: String, commit_oids: Array[String]) -> void:
	_preview_target_oid = target_oid
	_preview_commit_oids.clear()
	_preview_commit_labels.clear()
	_preview_accent = FuiThemeBuilder.ACCENT_ACTION
	for oid: String in commit_oids:
		_preview_commit_oids.append(oid)
		var short_lbl: String = oid.left(4)
		if _commits_by_oid.has(oid):
			short_lbl = str(_commits_by_oid[oid].get("short_oid", short_lbl))
		_preview_commit_labels.append(short_lbl.left(4) + "'")
	_recompute_viewport_fit()
	queue_redraw()


## Unified Phase 1 preview API for both Card aiming (Signal Orange) and CLI preview (Instrument Cyan).
## `projected_commits` accepts either Strings (oids) or Dictionaries (`{ oid, short_oid, summary }`).
func set_preview_from_dict(
	target_oid: String,
	projected_commits: Array,
	accent_color: Color = Color("ff5e1a")
) -> void:
	_preview_target_oid = target_oid
	_preview_commit_oids.clear()
	_preview_commit_labels.clear()
	_preview_accent = accent_color
	for item: Variant in projected_commits:
		if item is Dictionary:
			var d: Dictionary = item
			var oid: String = str(d.get("oid", ""))
			var short_oid: String = str(d.get("short_oid", oid.left(4))).left(4)
			_preview_commit_oids.append(oid)
			_preview_commit_labels.append(short_oid + "'")
		else:
			var oid_str: String = str(item)
			var short_lbl: String = oid_str.left(4)
			if _commits_by_oid.has(oid_str):
				short_lbl = str(_commits_by_oid[oid_str].get("short_oid", short_lbl))
			_preview_commit_oids.append(oid_str)
			_preview_commit_labels.append(short_lbl.left(4) + "'")
	_recompute_viewport_fit()
	queue_redraw()


## Clears any active rebase/aiming preview overlay.
func clear_preview() -> void:
	if _preview_target_oid.is_empty() and _preview_commit_oids.is_empty():
		return
	_preview_target_oid = ""
	_preview_commit_oids.clear()
	_preview_commit_labels.clear()
	_preview_accent = FuiThemeBuilder.ACCENT_ACTION
	_recompute_viewport_fit()
	queue_redraw()



## Highlights clickable target commits when the player enters Click-to-Target mode.
func set_target_candidates(oids: Array[String], accent: Color = Color("ff5e1a")) -> void:
	_target_candidate_oids.clear()
	_target_mode_accent = accent
	for oid: String in oids:
		if not oid.is_empty():
			_target_candidate_oids[oid] = true
	queue_redraw()


func clear_target_candidates() -> void:
	if _target_candidate_oids.is_empty():
		return
	_target_candidate_oids.clear()
	queue_redraw()


func has_target_candidates() -> bool:
	return not _target_candidate_oids.is_empty()


func get_commit_primary_ref(oid: String) -> String:
	var commit_dict: Dictionary = _commits_by_oid.get(oid, {})
	var short_oid: String = str(commit_dict.get("short_oid", oid.left(7))).left(7)
	return _pick_primary_ref_for_oid(oid, short_oid)

## Phase 3 Bisect API: highlights known GOOD commits (cyan), BAD commits (crimson),
## current bisect probe commit (Signal Orange reticle + BISECT PROBE tag), and culprit if found.
func set_bisect_state(bisect: Dictionary) -> void:
	_bisect_active = bool(bisect.get("active", false))
	_bisect_good_oids.clear()
	_bisect_bad_oids.clear()
	_bisect_current_oid = str(bisect.get("current_oid", ""))
	_bisect_culprit_oid = str(bisect.get("culprit_oid", ""))
	_bisect_remaining = int(bisect.get("remaining_candidates", 0))

	var raw_good: Variant = bisect.get("good_oids", [])
	if raw_good is Array:
		for item: Variant in raw_good:
			var oid_str: String = str(item)
			if not oid_str.is_empty():
				_bisect_good_oids[oid_str] = true

	var raw_bad: Variant = bisect.get("bad_oids", [])
	if raw_bad is Array:
		for item: Variant in raw_bad:
			var oid_str: String = str(item)
			if not oid_str.is_empty():
				_bisect_bad_oids[oid_str] = true

	queue_redraw()


## Clears any active Bisect highlight overlay on the DAG.
func clear_bisect_state() -> void:
	if (
		not _bisect_active
		and _bisect_good_oids.is_empty()
		and _bisect_bad_oids.is_empty()
		and _bisect_current_oid.is_empty()
		and _bisect_culprit_oid.is_empty()
		and _bisect_remaining == 0
	):
		return
	_bisect_active = false
	_bisect_good_oids.clear()
	_bisect_bad_oids.clear()
	_bisect_current_oid = ""
	_bisect_culprit_oid = ""
	_bisect_remaining = 0
	queue_redraw()


func is_bisect_active() -> bool:
	return _bisect_active


func get_bisect_summary() -> Dictionary:
	return {
		"active": _bisect_active,
		"good_count": _bisect_good_oids.size(),
		"bad_count": _bisect_bad_oids.size(),
		"current_oid": _bisect_current_oid,
		"culprit_oid": _bisect_culprit_oid,
		"remaining_candidates": _bisect_remaining,
	}

## Finds the nearest commit node within `radius` pixels of `global_pos`.
## Returns `{ oid, short_oid, ref_name, global_pos }` or `{}` if none hit.
func find_commit_at_global_pos(global_pos: Vector2, radius: float = 44.0) -> Dictionary:
	var canvas_rect: Rect2 = get_global_rect()
	if not canvas_rect.grow(radius).has_point(global_pos):
		return {}
	var local_pos: Vector2 = get_global_transform_with_canvas().affine_inverse() * global_pos
	var best_oid: String = ""
	var best_dist_sq: float = radius * radius
	for c: Dictionary in _commits:
		var oid: String = str(c.get("oid", ""))
		if oid.is_empty():
			continue
		var logical_pos: Vector2 = _node_positions.get(oid, Vector2(float(c.get("x", 0.0)), float(c.get("y", 0.0))))
		var p: Vector2 = _to_canvas(logical_pos)
		var d2: float = local_pos.distance_squared_to(p)
		if d2 <= best_dist_sq:
			best_dist_sq = d2
			best_oid = oid
	if best_oid.is_empty():
		return {}
	var commit_dict: Dictionary = _commits_by_oid.get(best_oid, {})
	var short_oid: String = str(commit_dict.get("short_oid", best_oid.left(4))).left(7)
	var ref_name: String = _pick_primary_ref_for_oid(best_oid, short_oid)
	return {
		"oid": best_oid,
		"short_oid": short_oid,
		"ref_name": ref_name,
		"global_pos": get_commit_global_pos(best_oid),
	}


## Returns the global canvas position of commit `oid`, or Vector2.ZERO if unknown.
func get_commit_global_pos(oid: String) -> Vector2:
	if not _commits_by_oid.has(oid):
		return Vector2.ZERO
	var c: Dictionary = _commits_by_oid[oid]
	var logical_pos: Vector2 = _node_positions.get(oid, Vector2(float(c.get("x", 0.0)), float(c.get("y", 0.0))))
	var local_pos: Vector2 = _to_canvas(logical_pos)
	return get_global_transform_with_canvas() * local_pos


## Triggers a crisp 120ms horizontal glitch jitter on a commit node (e.g. merge conflict burst).
## Strictly Tween-driven and bracketed by FrameRateGuard; zero idle _process().
func trigger_conflict_jitter(oid: String) -> void:
	var target_oid: String = oid
	if target_oid.is_empty():
		target_oid = _head_commit_oid
	if target_oid.is_empty() or not _commits_by_oid.has(target_oid):
		return
	if not is_inside_tree():
		return
	_stop_jitter_tween()
	_jitter_oid = target_oid
	var guard: Node = _get_frame_rate_guard()
	if guard != null:
		guard.call("begin_activity", &"dag_conflict_jitter")
		_jitter_activity_active = true
	var tw: Tween = create_tween()
	_jitter_tween = tw
	tw.tween_method(_set_jitter_offset_x, 0.0, 6.0, 0.03)
	tw.tween_method(_set_jitter_offset_x, 6.0, -5.0, 0.03)
	tw.tween_method(_set_jitter_offset_x, -5.0, 3.0, 0.03)
	tw.tween_method(_set_jitter_offset_x, 3.0, 0.0, 0.03)
	tw.finished.connect(_on_jitter_finished)


func _set_jitter_offset_x(val: float) -> void:
	_jitter_offset_x = val
	queue_redraw()


func _on_jitter_finished() -> void:
	_jitter_tween = null
	_jitter_oid = ""
	_jitter_offset_x = 0.0
	if _jitter_activity_active:
		_jitter_activity_active = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"dag_conflict_jitter")
	queue_redraw()


func _stop_jitter_tween() -> void:
	if _jitter_tween != null and is_instance_valid(_jitter_tween):
		_jitter_tween.kill()
	_jitter_tween = null
	_jitter_oid = ""
	_jitter_offset_x = 0.0
	if _jitter_activity_active:
		_jitter_activity_active = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"dag_conflict_jitter")


func _pick_primary_ref_for_oid(oid: String, fallback_short_oid: String) -> String:
	var refs_for_commit: Array = _refs_by_oid.get(oid, [])
	var local_candidate: String = ""
	for item: Variant in refs_for_commit:
		if not (item is Dictionary):
			continue
		var ref_dict: Dictionary = item
		var short_name: String = str(ref_dict.get("short_name", ""))
		var kind: String = str(ref_dict.get("kind", ""))
		if short_name.is_empty():
			continue
		if kind == "remote_branch":
			return short_name
		if local_candidate.is_empty():
			local_candidate = short_name
	if not local_candidate.is_empty():
		return local_candidate
	return fallback_short_oid


func get_commit_count() -> int:
	return _commits.size()


func get_selected_oid() -> String:
	return _selected_oid


func has_active_preview() -> bool:
	return not _preview_target_oid.is_empty()

func _start_position_tween(
	start_positions: Dictionary[String, Vector2],
	end_positions: Dictionary[String, Vector2]
) -> void:
	_stop_active_tween()
	var guard: Node = _get_frame_rate_guard()
	if guard != null:
		guard.call("begin_activity", &"dag_tween")
		_tween_activity_active = true

	var tw: Tween = create_tween()
	_active_tween = tw
	tw.set_trans(Tween.TRANS_CUBIC)
	tw.set_ease(Tween.EASE_OUT)
	tw.tween_method(
		_apply_interpolated_positions.bind(start_positions, end_positions),
		0.0,
		1.0,
		TWEEN_DURATION
	)
	tw.finished.connect(_on_tween_finished)


func _apply_interpolated_positions(
	t: float,
	start_positions: Dictionary[String, Vector2],
	end_positions: Dictionary[String, Vector2]
) -> void:
	for oid: String in end_positions.keys():
		var a: Vector2 = start_positions.get(oid, end_positions[oid])
		var b: Vector2 = end_positions[oid]
		_node_positions[oid] = a.lerp(b, t)
	queue_redraw()


func _on_tween_finished() -> void:
	_node_positions = _copy_pos_map(_target_positions)
	_active_tween = null
	if _tween_activity_active:
		_tween_activity_active = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"dag_tween")
	queue_redraw()


func _stop_active_tween() -> void:
	if _active_tween != null and is_instance_valid(_active_tween):
		_active_tween.kill()
	_active_tween = null
	if _tween_activity_active:
		_tween_activity_active = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"dag_tween")


func _copy_pos_map(source: Dictionary[String, Vector2]) -> Dictionary[String, Vector2]:
	var out: Dictionary[String, Vector2] = {}
	for oid: String in source.keys():
		out[oid] = source[oid]
	return out


func _get_frame_rate_guard() -> Node:
	if not is_inside_tree():
		return null
	return get_tree().root.get_node_or_null("FrameRateGuard")


func _on_resized() -> void:
	_recompute_viewport_fit()
	queue_redraw()


func _on_mouse_exited() -> void:
	if not _hovered_oid.is_empty():
		_hovered_oid = ""
		mouse_default_cursor_shape = Control.CURSOR_ARROW
		queue_redraw()


func _recompute_viewport_fit() -> void:
	var canvas_size: Vector2 = size
	if canvas_size.x <= 1.0 or canvas_size.y <= 1.0:
		_content_scale = 1.0
		_content_offset = Vector2.ZERO
		return

	# Calculate logical bounding box including left rail labels, top tags, and right preview space.
	var min_x: float = 20.0
	var max_x: float = 680.0
	var min_y: float = 48.0
	var max_y: float = 420.0

	if not _target_positions.is_empty():
		var node_max_x: float = 0.0
		var node_max_y: float = 0.0
		var node_min_y: float = 1e6
		for pos: Vector2 in _target_positions.values():
			node_max_x = maxf(node_max_x, pos.x)
			node_max_y = maxf(node_max_y, pos.y)
			node_min_y = minf(node_min_y, pos.y)
		# Reserve room for preview ghost nodes to the right if previewing or standard margin.
		var extra_right: float = 160.0 if _preview_commit_oids.is_empty() else (140.0 + float(_preview_commit_oids.size()) * 124.0)
		max_x = maxf(540.0, node_max_x + extra_right)
		min_y = minf(52.0, node_min_y - 84.0)
		max_y = maxf(300.0, node_max_y + 68.0)

	for ly: float in _lane_y_logical:
		min_y = minf(min_y, ly - 84.0)
		max_y = maxf(max_y, ly + 62.0)

	var logical_w: float = maxf(1.0, max_x - min_x)
	var logical_h: float = maxf(1.0, max_y - min_y)

	var pad_x: float = 18.0
	var pad_y: float = 14.0
	var avail_w: float = maxf(64.0, canvas_size.x - pad_x * 2.0)
	var avail_h: float = maxf(64.0, canvas_size.y - pad_y * 2.0)

	# Keep natural 1:1 sharpness when the viewport fits, scale down cleanly on compact windows (1280x720).
	var fit_scale: float = minf(avail_w / logical_w, avail_h / logical_h)
	_content_scale = clampf(fit_scale, 0.55, 1.15)

	var drawn_h: float = logical_h * _content_scale
	var offset_y: float = pad_y + maxf(0.0, (avail_h - drawn_h) * 0.5) - min_y * _content_scale
	var offset_x: float = pad_x - min_x * _content_scale
	_content_offset = Vector2(offset_x, offset_y)


func _to_canvas(logical_pos: Vector2) -> Vector2:
	return logical_pos * _content_scale + _content_offset


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		var hit: String = _hit_test_commit(mm.position)
		if hit != _hovered_oid:
			_hovered_oid = hit
			mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if not hit.is_empty() else Control.CURSOR_ARROW
			queue_redraw()
		return

	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if not mb.pressed:
			return
		var hit_oid: String = _hit_test_commit(mb.position)
		if hit_oid.is_empty():
			return
		var commit_dict: Dictionary = _commits_by_oid.get(hit_oid, {})
		var short_oid: String = str(commit_dict.get("short_oid", hit_oid.left(4)))
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_selected_oid = hit_oid
			commit_selected.emit(hit_oid, short_oid)
			queue_redraw()
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			_selected_oid = hit_oid
			commit_hash_requested.emit(short_oid)
			queue_redraw()
			accept_event()


func _hit_test_commit(canvas_pos: Vector2) -> String:
	var best_oid: String = ""
	var best_dist_sq: float = (HIT_RADIUS * _content_scale) * (HIT_RADIUS * _content_scale)
	for c: Dictionary in _commits:
		var oid: String = str(c.get("oid", ""))
		var logical_pos: Vector2 = _node_positions.get(oid, Vector2(float(c.get("x", 0.0)), float(c.get("y", 0.0))))
		var p: Vector2 = _to_canvas(logical_pos)
		var d2: float = canvas_pos.distance_squared_to(p)
		if d2 <= best_dist_sq:
			best_dist_sq = d2
			best_oid = oid
	return best_oid


func _draw() -> void:
	var rect := Rect2(Vector2.ZERO, size)
	if rect.size.x <= 1.0 or rect.size.y <= 1.0:
		return

	var font: Font = get_theme_default_font()
	var base_font_size: int = maxi(10, int(round(11.0 * _content_scale)))

	# 1. Subtle calibration dot/crosshair grid
	_draw_calibration_grid(rect)

	# 2. Horizontal swimlane rails & labels
	_draw_swimlanes(rect, font, base_font_size)

	# 3. 45-degree chamfered orthogonal metro edges
	_draw_edges()

	# 4. Phase 1 Rebase preview projection (drawn behind or alongside nodes cleanly)
	if not _preview_target_oid.is_empty():
		_draw_rebase_preview(font, base_font_size)

	# 5. Commit nodes + stencil ref tags
	_draw_commit_nodes(font, base_font_size)


func _draw_calibration_grid(rect: Rect2) -> void:
	var step: float = 80.0 * _content_scale
	if step < 32.0:
		step = 32.0
	var x: float = fmod(_content_offset.x, step)
	if x < 0.0:
		x += step
	while x < rect.size.x:
		draw_line(Vector2(x, 0.0), Vector2(x, rect.size.y), COL_BG_GRID, 1.0)
		x += step

	var y: float = fmod(_content_offset.y, step)
	if y < 0.0:
		y += step
	while y < rect.size.y:
		draw_line(Vector2(0.0, y), Vector2(rect.size.x, y), COL_BG_GRID, 1.0)
		y += step

	# Registration crosshairs at grid intersections
	var gx: float = fmod(_content_offset.x, step)
	if gx < 0.0:
		gx += step
	while gx < rect.size.x:
		var gy: float = fmod(_content_offset.y, step)
		if gy < 0.0:
			gy += step
		while gy < rect.size.y:
			draw_line(Vector2(gx - 3.0, gy), Vector2(gx + 3.0, gy), COL_GRID_CROSS, 1.0)
			draw_line(Vector2(gx, gy - 3.0), Vector2(gx, gy + 3.0), COL_GRID_CROSS, 1.0)
			gy += step
		gx += step


func _draw_swimlanes(rect: Rect2, font: Font, font_size: int) -> void:
	var label_x: float = _to_canvas(Vector2(24.0, 0.0)).x
	var rail_start_x: float = _to_canvas(Vector2(118.0, 0.0)).x
	var rail_end_x: float = maxf(rail_start_x + 40.0, rect.size.x - 16.0)

	for i: int in range(_lane_labels.size()):
		var label_text: String = _lane_labels[i]
		var ly: float = _lane_y_logical[i] if i < _lane_y_logical.size() else (130.0 + float(i) * 104.0)
		var cy: float = _to_canvas(Vector2(0.0, ly)).y

		var is_upstream: bool = label_text.begins_with("upstream/")
		var is_remote: bool = label_text.begins_with("origin/")
		var is_reflog: bool = label_text == "reflog"
		var is_active: bool = (not _head_branch_name.is_empty() and label_text == _head_branch_name)
		var is_main: bool = (label_text == "main" or label_text == "master")

		var text_col: Color = FuiThemeBuilder.TEXT_SECONDARY
		var rail_col: Color = COL_RAIL_MAIN
		var dashed: bool = false
		var dash_len: float = 4.0
		var gap_len: float = 4.0

		if is_upstream:
			text_col = FuiThemeBuilder.ACCENT_SYSTEM
			rail_col = COL_RAIL_UPSTREAM
			dashed = true
			dash_len = 5.0
			gap_len = 4.0
		elif is_remote:
			text_col = FuiThemeBuilder.ACCENT_DANGER
			rail_col = COL_RAIL_REMOTE
			dashed = true
			dash_len = 5.0
			gap_len = 4.0
		elif is_reflog:
			text_col = Color("4e5866")
			rail_col = COL_RAIL_REFLOG
			dashed = true
			dash_len = 2.0
			gap_len = 4.0
		elif is_active:
			text_col = FuiThemeBuilder.TEXT_PRIMARY
			rail_col = COL_RAIL_ACTIVE
		elif is_main:
			text_col = FuiThemeBuilder.TEXT_SECONDARY
			rail_col = COL_RAIL_MAIN

		if font != null:
			var clamped_label: String = label_text if label_text.length() <= 13 else (label_text.left(12) + "…")
			draw_string(
				font,
				Vector2(label_x, cy + float(font_size) * 0.35),
				clamped_label,
				HORIZONTAL_ALIGNMENT_LEFT,
				maxf(40.0, rail_start_x - label_x - 8.0),
				font_size,
				text_col
			)

		var p_start := Vector2(rail_start_x, cy)
		var p_end := Vector2(rail_end_x, cy)
		if dashed:
			_draw_dashed_line(p_start, p_end, rail_col, 1.0, dash_len, gap_len)
		else:
			draw_line(p_start, p_end, rail_col, 1.0)


func _draw_edges() -> void:
	for c: Dictionary in _commits:
		var oid: String = str(c.get("oid", ""))
		var parents_val: Variant = c.get("parents", [])
		if not (parents_val is Array):
			continue
		var child_logical: Vector2 = _node_positions.get(oid, Vector2(float(c.get("x", 0.0)), float(c.get("y", 0.0))))
		var child_pos: Vector2 = _to_canvas(child_logical)
		var is_dangling: bool = bool(c.get("is_dangling", false))
		var child_lane: int = int(c.get("lane", 0))
		var child_lane_label: String = _lane_labels[child_lane] if (child_lane >= 0 and child_lane < _lane_labels.size()) else ""
		var is_upstream_lane: bool = child_lane_label.begins_with("upstream/") or _upstream_oids.has(oid)
		var is_remote_lane: bool = (not is_upstream_lane) and (child_lane_label.begins_with("origin/") or _remote_oids.has(oid))
		var is_active_lane: bool = (not _head_branch_name.is_empty() and child_lane_label == _head_branch_name)

		var base_edge_color: Color = COL_EDGE_MAIN
		var base_edge_width: float = maxf(1.5, 2.3 * _content_scale)
		var base_dashed: bool = false
		var dash_len: float = 6.0
		var gap_len: float = 3.0

		if is_dangling:
			base_edge_color = COL_EDGE_GHOST
			base_edge_width = maxf(1.2, 1.5 * _content_scale)
			base_dashed = true
			dash_len = 3.0
			gap_len = 3.0
		elif is_upstream_lane:
			base_edge_color = COL_EDGE_UPSTREAM
			base_dashed = true
			dash_len = 6.0
			gap_len = 3.0
		elif is_remote_lane:
			base_edge_color = COL_EDGE_REMOTE
			base_dashed = true
			dash_len = 6.0
			gap_len = 3.0
		elif is_active_lane:
			base_edge_color = COL_EDGE_ACTIVE
		elif child_lane_label == "main" or child_lane_label == "master":
			base_edge_color = COL_EDGE_MAIN
		else:
			base_edge_color = COL_EDGE_BASE

		var parents_arr: Array = parents_val as Array
		var total_parents: int = parents_arr.size()
		for p_idx: int in range(total_parents):
			var parent_oid: String = str(parents_arr[p_idx])
			if not _commits_by_oid.has(parent_oid):
				continue
			var parent_dict: Dictionary = _commits_by_oid[parent_oid]
			var parent_logical: Vector2 = _node_positions.get(
				parent_oid,
				Vector2(float(parent_dict.get("x", 0.0)), float(parent_dict.get("y", 0.0)))
			)
			var parent_pos: Vector2 = _to_canvas(parent_logical)
			var edge_color: Color = base_edge_color
			var edge_width: float = base_edge_width
			var dashed: bool = base_dashed
			if total_parents >= 2 and p_idx >= 1 and not is_dangling:
				var p_lane: int = int(parent_dict.get("lane", 0))
				var p_label: String = _lane_labels[p_lane] if (p_lane >= 0 and p_lane < _lane_labels.size()) else ""
				if p_label.begins_with("upstream/") or _upstream_oids.has(parent_oid):
					edge_color = COL_EDGE_UPSTREAM
					dashed = true
				elif p_label.begins_with("origin/") or _remote_oids.has(parent_oid):
					edge_color = COL_EDGE_REMOTE
					dashed = true
				elif total_parents >= 3:
					edge_color = COL_EDGE_UPSTREAM if (p_idx % 2 == 1) else COL_EDGE_MERGE_FAN
					edge_width = maxf(1.4, 2.0 * _content_scale)
				else:
					edge_color = COL_EDGE_MERGE_FAN
					edge_width = maxf(1.4, 2.0 * _content_scale)

			var pts: PackedVector2Array = _build_metro_polyline(parent_pos, child_pos, p_idx, total_parents)
			if dashed:
				_draw_dashed_polyline(pts, edge_color, edge_width, dash_len, gap_len)
			else:
				draw_polyline(pts, edge_color, edge_width, true)


## Builds a 45-degree chamfered orthogonal metro path from parent (left) to child (right).
## For multi-parent merges (2, 3, 4+ parents such as Linux Octopus Merge), staggers each
## incoming fan-in bend horizontally so diagonal tracks never overlap each other.
func _build_metro_polyline(
	from_pt: Vector2,
	to_pt: Vector2,
	parent_index: int = 0,
	total_parents: int = 1
) -> PackedVector2Array:
	var pts := PackedVector2Array()
	var dy: float = to_pt.y - from_pt.y
	if absf(dy) < 1.5:
		pts.append(from_pt)
		pts.append(to_pt)
		return pts

	var dx: float = to_pt.x - from_pt.x
	var abs_dx: float = absf(dx)
	var dir_x: float = 1.0 if dx >= 0.0 else -1.0
	var chamfer: float = minf(absf(dy), maxf(12.0 * _content_scale, abs_dx * 0.42))
	var bend_start_x: float = from_pt.x + dir_x * maxf(12.0 * _content_scale, (abs_dx - chamfer) * 0.35)
	var bend_end_x: float = bend_start_x + dir_x * chamfer

	if total_parents >= 2 and parent_index >= 1:
		# Fan-in stagger: place each secondary parent's 45-degree chamfer cleanly separated near child.
		var fan_chamfer: float = minf(absf(dy) * 0.85, maxf(14.0 * _content_scale, abs_dx * 0.32))
		var rank: int = parent_index - 1
		var tail_clearance: float = (18.0 + float(rank) * 14.0) * _content_scale
		var target_end_x: float = to_pt.x - dir_x * minf(tail_clearance, maxf(8.0 * _content_scale, abs_dx * 0.45))
		bend_end_x = target_end_x
		bend_start_x = bend_end_x - dir_x * fan_chamfer
		if dir_x > 0.0:
			var min_start: float = from_pt.x + 10.0 * _content_scale
			if bend_start_x < min_start:
				bend_start_x = min_start
				bend_end_x = minf(to_pt.x, bend_start_x + fan_chamfer)
		else:
			var max_start: float = from_pt.x - 10.0 * _content_scale
			if bend_start_x > max_start:
				bend_start_x = max_start
				bend_end_x = maxf(to_pt.x, bend_start_x - fan_chamfer)
	else:
		# Clamp bend_end_x so we never overshoot target horizontally.
		if dir_x > 0.0 and bend_end_x > to_pt.x:
			bend_end_x = to_pt.x
			bend_start_x = maxf(from_pt.x, to_pt.x - chamfer)
		elif dir_x < 0.0 and bend_end_x < to_pt.x:
			bend_end_x = to_pt.x
			bend_start_x = minf(from_pt.x, to_pt.x + chamfer)

	pts.append(from_pt)
	pts.append(Vector2(bend_start_x, from_pt.y))
	pts.append(Vector2(bend_end_x, to_pt.y))
	pts.append(to_pt)
	return pts


func _draw_rebase_preview(font: Font, font_size: int) -> void:
	if not _commits_by_oid.has(_preview_target_oid):
		return

	var target_dict: Dictionary = _commits_by_oid[_preview_target_oid]
	var target_logical: Vector2 = _node_positions.get(
		_preview_target_oid,
		Vector2(float(target_dict.get("x", 0.0)), float(target_dict.get("y", 0.0)))
	)
	var target_pos: Vector2 = _to_canvas(target_logical)
	var accent: Color = _preview_accent
	var is_cli_cyan: bool = (accent.b > accent.r)
	var fill_base: Color = Color("0d171c") if is_cli_cyan else COL_PREVIEW_FILL
	var fill_head: Color = Color("0f2026") if is_cli_cyan else COL_PREVIEW_HEAD_FILL
	var text_col: Color = Color("b8f4fa") if is_cli_cyan else COL_PREVIEW_TEXT
	var tag_bg: Color = Color("0d1b20") if is_cli_cyan else Color("1c120d")
	var sub_col: Color = accent if is_cli_cyan else Color("ff8f5e")

	# 4-corner optical reticle brackets around target commit
	_draw_reticle_brackets(target_pos, 31.0 * _content_scale, 13.0 * _content_scale, accent, 2.0)

	# Lock status text below target
	if font != null:
		var lock_caption: String = "CLI TARGET" if is_cli_cyan else "LOCKED // 松手执行"
		_draw_centered_string(
			font,
			target_pos + Vector2(0.0, 48.0 * _content_scale),
			lock_caption,
			maxi(9, font_size - 1),
			accent
		)

	# Draw hexagonal projected ghost nodes replayed after target commit
	if _preview_commit_oids.is_empty():
		return

	var step_x: float = 124.0 * _content_scale
	var hex_r: float = 20.0 * _content_scale
	var prev_center: Vector2 = target_pos

	# Optional dashed transfer vector from active HEAD to first projected ghost
	if not _head_commit_oid.is_empty() and _node_positions.has(_head_commit_oid):
		var head_pos: Vector2 = _to_canvas(_node_positions[_head_commit_oid])
		var first_ghost: Vector2 = target_pos + Vector2(step_x, 0.0)
		var transfer_pts := PackedVector2Array([
			head_pos + Vector2(HEAD_NODE_RADIUS * _content_scale, 0.0),
			Vector2(head_pos.x + 48.0 * _content_scale, head_pos.y),
			first_ghost + Vector2(0.0, hex_r),
		])
		_draw_dashed_polyline(transfer_pts, Color(accent, 0.55), 1.5, 4.0, 3.0)

	for idx: int in range(_preview_commit_oids.size()):
		var ghost_center: Vector2 = target_pos + Vector2(step_x * float(idx + 1), 0.0)

		# Dashed replay rail
		var line_start: Vector2 = prev_center + Vector2((24.0 if idx == 0 else hex_r) * _content_scale, 0.0)
		var line_end: Vector2 = ghost_center - Vector2(hex_r, 0.0)
		_draw_dashed_line(line_start, line_end, accent, 2.0, 5.0, 3.0)

		# Hexagon body
		var is_last: bool = (idx == _preview_commit_oids.size() - 1)
		var fill_col: Color = fill_head if is_last else fill_base
		var hex_pts: PackedVector2Array = _make_hexagon(ghost_center, hex_r)
		draw_colored_polygon(hex_pts, fill_col)
		var closed_hex: PackedVector2Array = hex_pts.duplicate()
		closed_hex.append(hex_pts[0])
		_draw_dashed_polyline(closed_hex, accent, 1.8 if is_last else 1.5, 4.0, 2.0)

		# Projected short OID with prime tick
		var short_label: String = _preview_commit_labels[idx] if idx < _preview_commit_labels.size() else (_preview_commit_oids[idx].left(4) + "'")
		if font != null:
			_draw_centered_string(
				font,
				ghost_center + Vector2(0.0, float(font_size) * 0.35),
				short_label,
				font_size,
				text_col
			)
			if is_last and not _head_branch_name.is_empty():
				var tag_text: String = _head_branch_name + "'"
				_draw_stencil_tag(
					font,
					ghost_center + Vector2(0.0, -36.0 * _content_scale),
					tag_text,
					tag_bg,
					accent,
					sub_col,
					maxi(9, font_size - 1),
					true
				)
		prev_center = ghost_center

	if font != null:
		var mid_x: float = target_pos.x + step_x * (float(_preview_commit_oids.size()) * 0.5 + 0.5)
		var prefix_txt: String = "CLI PREVIEW" if is_cli_cyan else "PREVIEW"
		var summary_txt: String = "%s // REPLAY %d COMMITS" % [prefix_txt, _preview_commit_oids.size()]
		_draw_centered_string(
			font,
			Vector2(mid_x, target_pos.y + 40.0 * _content_scale),
			summary_txt,
			maxi(9, font_size - 1),
			sub_col
		)

func _draw_commit_nodes(font: Font, font_size: int) -> void:
	for c: Dictionary in _commits:
		var oid: String = str(c.get("oid", ""))
		var short_oid: String = str(c.get("short_oid", oid.left(4))).left(4)
		var summary: String = str(c.get("summary", ""))
		var is_dangling: bool = bool(c.get("is_dangling", false))
		var is_head: bool = (oid == _head_commit_oid and not _head_commit_oid.is_empty())
		var is_upstream: bool = _upstream_oids.has(oid)
		var is_remote: bool = _remote_oids.has(oid)
		var parents_val_node: Variant = c.get("parents", [])
		var parent_count: int = (parents_val_node as Array).size() if parents_val_node is Array else 0
		var is_hovered: bool = (oid == _hovered_oid)
		var is_selected: bool = (oid == _selected_oid)

		var logical_pos: Vector2 = _node_positions.get(oid, Vector2(float(c.get("x", 0.0)), float(c.get("y", 0.0))))
		var center: Vector2 = _to_canvas(logical_pos)
		if not _jitter_oid.is_empty() and oid == _jitter_oid:
			center.x += _jitter_offset_x
		var radius: float = NODE_RADIUS * _content_scale
		var fill_col: Color = COL_NODE_FILL
		var stroke_col: Color = Color("6f7a8a")
		var stroke_w: float = 2.0
		var oid_text_col: Color = FuiThemeBuilder.TEXT_PRIMARY
		var summary_col: Color = FuiThemeBuilder.TEXT_SECONDARY

		if is_head:
			radius = HEAD_NODE_RADIUS * _content_scale
			fill_col = COL_NODE_HEAD_FILL
			stroke_col = Color.WHITE
			stroke_w = 2.2
			oid_text_col = FuiThemeBuilder.BG_CANVAS
			summary_col = FuiThemeBuilder.TEXT_PRIMARY
		elif is_dangling:
			radius = GHOST_NODE_RADIUS * _content_scale
			fill_col = COL_NODE_GHOST_FILL
			stroke_col = Color("465060")
			stroke_w = 1.5
			oid_text_col = FuiThemeBuilder.TEXT_MUTED
			summary_col = FuiThemeBuilder.TEXT_MUTED
		elif is_upstream:
			radius = 20.5 * _content_scale
			fill_col = COL_NODE_UPSTREAM_FILL
			stroke_col = FuiThemeBuilder.ACCENT_SYSTEM
			stroke_w = 2.4
			oid_text_col = Color("d8fbff")
			summary_col = FuiThemeBuilder.TEXT_SECONDARY
		elif is_remote:
			radius = 20.5 * _content_scale
			fill_col = COL_NODE_REMOTE_FILL
			stroke_col = FuiThemeBuilder.ACCENT_DANGER
			stroke_w = 2.4
			oid_text_col = Color("fff0f2")
			summary_col = FuiThemeBuilder.TEXT_SECONDARY
		else:
			var lane_idx: int = int(c.get("lane", 0))
			var lane_label: String = _lane_labels[lane_idx] if (lane_idx >= 0 and lane_idx < _lane_labels.size()) else ""
			if lane_label == _head_branch_name and not _head_branch_name.is_empty():
				stroke_col = FuiThemeBuilder.TEXT_PRIMARY
			elif int(c.get("column", 0)) == 0:
				fill_col = COL_NODE_OLD_FILL
				stroke_col = Color("4e5866")
				oid_text_col = Color("8c96a6")
				summary_col = FuiThemeBuilder.TEXT_MUTED
			else:
				stroke_col = Color("cfd6e0")

		# Hover / selection crisp industrial reticle (no glow!)
		if is_selected and oid != _preview_target_oid:
			_draw_reticle_brackets(center, radius + 9.0 * _content_scale, 9.0 * _content_scale, FuiThemeBuilder.ACCENT_SYSTEM, 1.6)
		elif is_hovered and oid != _preview_target_oid:
			_draw_reticle_brackets(center, radius + 8.0 * _content_scale, 8.0 * _content_scale, Color(1.0, 1.0, 1.0, 0.55), 1.3)
		elif _target_candidate_oids.has(oid) and oid != _preview_target_oid:
			_draw_reticle_brackets(center, radius + 10.0 * _content_scale, 9.0 * _content_scale, _target_mode_accent, 2.0)
			_draw_dashed_circle(center, radius + 4.5 * _content_scale, Color(_target_mode_accent, 0.78), 1.4, 14)

		# Node circle body
		draw_circle(center, radius, fill_col)
		if is_dangling:
			_draw_dashed_circle(center, radius, stroke_col, stroke_w, 16)
		else:
			draw_arc(center, radius, 0.0, TAU, 36, stroke_col, stroke_w, true)
		if parent_count >= 3 and not is_dangling:
			draw_arc(center, radius - 3.6 * _content_scale, 0.0, TAU, 32, FuiThemeBuilder.ACCENT_SYSTEM if not is_head else FuiThemeBuilder.ACCENT_ACTION, 1.4, true)
		elif parent_count == 2 and not is_dangling:
			draw_arc(center, radius - 3.6 * _content_scale, 0.0, TAU, 32, Color(stroke_col, 0.55), 1.1, true)

		# Phase 3 Bisect rings & optical probe reticle (zero glow, crisp vector geometry)
		var is_bisect_good: bool = _bisect_good_oids.has(oid)
		var is_bisect_bad: bool = _bisect_bad_oids.has(oid)
		var is_bisect_culprit: bool = (not _bisect_culprit_oid.is_empty() and oid == _bisect_culprit_oid)
		var is_bisect_probe: bool = (_bisect_active and not _bisect_current_oid.is_empty() and oid == _bisect_current_oid)
		if is_bisect_good:
			draw_arc(center, radius + 5.0 * _content_scale, 0.0, TAU, 36, FuiThemeBuilder.ACCENT_SYSTEM, 2.2, true)
		if is_bisect_bad or is_bisect_culprit:
			draw_arc(center, radius + 5.0 * _content_scale, 0.0, TAU, 36, FuiThemeBuilder.ACCENT_DANGER, 2.4, true)
		if is_bisect_probe and oid != _preview_target_oid:
			_draw_reticle_brackets(center, radius + 11.0 * _content_scale, 10.0 * _content_scale, FuiThemeBuilder.ACCENT_ACTION, 2.0)
		if font != null:
			# Short OID centered inside node
			_draw_centered_string(
				font,
				center + Vector2(0.0, float(font_size) * 0.36),
				short_oid,
				font_size,
				oid_text_col
			)

			# Commit summary below node (or to the right for dangling reflog ghost nodes)
			var short_summary: String = summary if summary.length() <= 16 else (summary.left(15) + "…")
			if is_dangling:
				var ghost_text: String = "%s · reflog" % short_summary if not short_summary.is_empty() else "幽灵提交 · reflog"
				draw_string(
					font,
					center + Vector2(radius + 10.0 * _content_scale, float(font_size) * 0.35),
					ghost_text,
					HORIZONTAL_ALIGNMENT_LEFT,
					-1,
					maxi(9, font_size - 1),
					summary_col
				)
			elif not short_summary.is_empty():
				_draw_centered_string(
					font,
					center + Vector2(0.0, radius + 16.0 * _content_scale),
					short_summary,
					maxi(9, font_size - 1),
					summary_col
				)

			# Branch / ref stencil tags stacked above node (0px sharp rectangles)
			var tag_y: float = center.y - radius - 18.0 * _content_scale
			var tag_step: float = 24.0 * _content_scale
			var refs_for_commit: Array = _refs_by_oid.get(oid, [])
			for ref_item: Variant in refs_for_commit:
				if not (ref_item is Dictionary):
					continue
				var ref_dict: Dictionary = ref_item
				var ref_name: String = str(ref_dict.get("short_name", ""))
				var ref_kind: String = str(ref_dict.get("kind", ""))
				if ref_name.is_empty():
					continue
				var tag_bg: Color = COL_TAG_BG
				var tag_border: Color = Color("6f7a8a")
				var tag_text: Color = FuiThemeBuilder.TEXT_PRIMARY
				if ref_kind == "remote_branch":
					if ref_name.begins_with("upstream/"):
						tag_bg = COL_TAG_UPSTREAM_BG
						tag_border = COL_TAG_UPSTREAM_BG
						tag_text = FuiThemeBuilder.BG_CANVAS
					else:
						tag_bg = COL_TAG_REMOTE_BG
						tag_border = COL_TAG_REMOTE_BG
						tag_text = FuiThemeBuilder.BG_CANVAS
				elif ref_name == _head_branch_name and not _head_branch_name.is_empty():
					tag_border = FuiThemeBuilder.TEXT_PRIMARY
				elif ref_kind == "tag":
					tag_border = FuiThemeBuilder.ACCENT_SYSTEM
					tag_text = FuiThemeBuilder.ACCENT_SYSTEM
				_draw_stencil_tag(font, Vector2(center.x, tag_y), ref_name, tag_bg, tag_border, tag_text, maxi(9, font_size - 1), false)
				tag_y -= tag_step

			if is_head:
				_draw_stencil_tag(
					font,
					Vector2(center.x, tag_y),
					"HEAD",
					COL_TAG_HEAD_BG,
					COL_TAG_HEAD_BG,
					FuiThemeBuilder.BG_CANVAS,
					maxi(9, font_size - 1),
					false
				)
				tag_y -= tag_step
			if is_bisect_good:
				_draw_stencil_tag(
					font,
					Vector2(center.x, tag_y),
					"GOOD",
					Color("0c1c20"),
					FuiThemeBuilder.ACCENT_SYSTEM,
					FuiThemeBuilder.ACCENT_SYSTEM,
					maxi(9, font_size - 1),
					false
				)
				tag_y -= tag_step
			if is_bisect_bad or is_bisect_culprit:
				_draw_stencil_tag(
					font,
					Vector2(center.x, tag_y),
					"CULPRIT" if is_bisect_culprit else "BAD",
					FuiThemeBuilder.ACCENT_DANGER if is_bisect_culprit else Color("231015"),
					FuiThemeBuilder.ACCENT_DANGER,
					FuiThemeBuilder.BG_CANVAS if is_bisect_culprit else FuiThemeBuilder.ACCENT_DANGER,
					maxi(9, font_size - 1),
					false
				)
				tag_y -= tag_step
			if is_bisect_probe:
				_draw_stencil_tag(
					font,
					Vector2(center.x, tag_y),
					"BISECT PROBE",
					Color("24150e"),
					FuiThemeBuilder.ACCENT_ACTION,
					FuiThemeBuilder.ACCENT_ACTION,
					maxi(9, font_size - 1),
					false
				)
				tag_y -= tag_step


func _draw_stencil_tag(
	font: Font,
	center: Vector2,
	text: String,
	bg_color: Color,
	border_color: Color,
	text_color: Color,
	font_size: int,
	dashed_border: bool
) -> void:
	var text_size: Vector2 = font.get_string_size(text, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
	var pad_x: float = 8.0 * _content_scale
	var box_w: float = maxf(44.0 * _content_scale, text_size.x + pad_x * 2.0)
	var box_h: float = 19.0 * _content_scale
	var rect := Rect2(center - Vector2(box_w * 0.5, box_h * 0.5), Vector2(box_w, box_h))
	draw_rect(rect, bg_color, true)
	if dashed_border:
		var corners := PackedVector2Array([
			rect.position,
			Vector2(rect.end.x, rect.position.y),
			rect.end,
			Vector2(rect.position.x, rect.end.y),
			rect.position,
		])
		_draw_dashed_polyline(corners, border_color, 1.1, 3.0, 2.0)
	else:
		draw_rect(rect, border_color, false, 1.1)
	_draw_centered_string(font, center + Vector2(0.0, float(font_size) * 0.35), text, font_size, text_color)


func _draw_reticle_brackets(center: Vector2, half_extent: float, arm: float, color: Color, width: float) -> void:
	var l: float = center.x - half_extent
	var r: float = center.x + half_extent
	var t: float = center.y - half_extent
	var b: float = center.y + half_extent
	# Top-left
	draw_polyline(PackedVector2Array([Vector2(l, t + arm), Vector2(l, t), Vector2(l + arm, t)]), color, width)
	# Top-right
	draw_polyline(PackedVector2Array([Vector2(r - arm, t), Vector2(r, t), Vector2(r, t + arm)]), color, width)
	# Bottom-left
	draw_polyline(PackedVector2Array([Vector2(l, b - arm), Vector2(l, b), Vector2(l + arm, b)]), color, width)
	# Bottom-right
	draw_polyline(PackedVector2Array([Vector2(r - arm, b), Vector2(r, b), Vector2(r, b - arm)]), color, width)


func _make_hexagon(center: Vector2, radius: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i: int in range(6):
		var angle: float = -PI * 0.5 + float(i) * (TAU / 6.0)
		pts.append(center + Vector2(cos(angle), sin(angle)) * radius)
	return pts


func _draw_dashed_circle(center: Vector2, radius: float, color: Color, width: float, segments: int) -> void:
	var step_angle: float = TAU / float(segments)
	for i: int in range(segments):
		if i % 2 == 0:
			var a0: float = float(i) * step_angle
			var a1: float = a0 + step_angle * 0.65
			draw_arc(center, radius, a0, a1, 4, color, width, true)


func _draw_dashed_polyline(pts: PackedVector2Array, color: Color, width: float, dash_len: float, gap_len: float) -> void:
	for i: int in range(pts.size() - 1):
		_draw_dashed_line(pts[i], pts[i + 1], color, width, dash_len, gap_len)


func _draw_dashed_line(from_pt: Vector2, to_pt: Vector2, color: Color, width: float, dash_len: float, gap_len: float) -> void:
	var diff: Vector2 = to_pt - from_pt
	var total_len: float = diff.length()
	if total_len <= 0.01:
		return
	var dir: Vector2 = diff / total_len
	var cursor: float = 0.0
	var period: float = maxf(2.0, dash_len + gap_len)
	while cursor < total_len:
		var seg_end: float = minf(total_len, cursor + dash_len)
		draw_line(from_pt + dir * cursor, from_pt + dir * seg_end, color, width, true)
		cursor += period


func _draw_centered_string(font: Font, baseline_center: Vector2, text: String, font_size: int, color: Color) -> void:
	var str_size: Vector2 = font.get_string_size(text, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
	draw_string(
		font,
		Vector2(baseline_center.x - str_size.x * 0.5, baseline_center.y),
		text,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		font_size,
		color
	)
