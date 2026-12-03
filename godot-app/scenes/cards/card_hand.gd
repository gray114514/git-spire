class_name CardHand
extends Control

## Symmetrical fan layout container for 1-10 CardView instances.
## Syncs stably by `instance_id` (reusing nodes), runs 220ms cubic ease-out Tweens
## bracketed by FrameRateGuard, plays curse shatter on purged Curses, and guarantees
## zero viewport overflow across 1280x720..2560x1080. Zero idle _process().

signal card_drag_started(card: CardView)
signal card_drag_moved(card: CardView, global_pos: Vector2)
signal card_drag_released(card: CardView, global_pos: Vector2)
signal card_clicked(card: CardView)
signal card_hovered(card: CardView, hovered: bool)

const MAX_FAN_DEG: float = 3.5
const LAYOUT_TWEEN_DURATION: float = 0.22
const CARD_GAP_IDEAL: float = 12.0

var _cards_by_id: Dictionary[int, CardView] = {}
var _ordered_ids: Array[int] = []
var _available_ap: int = 3
var _hovered_card_id: int = -1
var _dragging_card_id: int = -1
var _selected_card_id: int = -1
var _tool_dock_mode: bool = false
var _recommended_card_id: String = ""
var _layout_tween: Tween = null
var _layout_activity: bool = false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	clip_contents = false
	resized.connect(_on_resized)


func _exit_tree() -> void:
	_kill_layout_tween()


func sync_hand(hand_list: Array, available_ap: int, animate: bool = true) -> void:
	_available_ap = available_ap
	var incoming_ids: Array[int] = []
	var incoming_set: Dictionary[int, bool] = {}

	for item: Variant in hand_list:
		if not (item is Dictionary):
			continue
		var card_dict: Dictionary = item
		var inst_id: int = int(card_dict.get("instance_id", 0))
		if inst_id <= 0:
			continue
		incoming_ids.append(inst_id)
		incoming_set[inst_id] = true

		if _cards_by_id.has(inst_id):
			var existing: CardView = _cards_by_id[inst_id]
			existing.set_tool_dock_mode(_tool_dock_mode)
			existing.setup(card_dict, _available_ap)
		else:
			var card := CardView.new()
			card.name = "Card_%d" % inst_id
			add_child(card)
			card.set_tool_dock_mode(_tool_dock_mode)
			card.setup(card_dict, _available_ap)
			card.drag_started.connect(_on_card_drag_started)
			card.drag_moved.connect(_on_card_drag_moved)
			card.drag_released.connect(_on_card_drag_released)
			card.card_clicked.connect(_on_card_clicked)
			card.card_hovered.connect(_on_card_hovered)
			# Newly dealt card spawns from left deck anchor inside hand bounds
			card.position = Vector2(0.0, maxf(0.0, size.y - CardView.CARD_HEIGHT))
			_cards_by_id[inst_id] = card

	# Remove departed cards (Curses trigger shatter animation!)
	var to_remove: Array[int] = []
	for existing_id: int in _cards_by_id.keys():
		if not incoming_set.has(existing_id):
			to_remove.append(existing_id)

	for rem_id: int in to_remove:
		var card_node: CardView = _cards_by_id[rem_id]
		_cards_by_id.erase(rem_id)
		if _hovered_card_id == rem_id:
			_hovered_card_id = -1
		if _dragging_card_id == rem_id:
			_dragging_card_id = -1
		if _selected_card_id == rem_id:
			_selected_card_id = -1
		if is_instance_valid(card_node):
			if card_node.card_kind == "curse" and animate:
				card_node.play_purge_animation()
			else:
				card_node.queue_free()

	_ordered_ids = incoming_ids
	for i: int in range(_ordered_ids.size()):
		var cid: int = _ordered_ids[i]
		if _cards_by_id.has(cid):
			_cards_by_id[cid].hand_slot_index = i
			_cards_by_id[cid].set_recommended(not _recommended_card_id.is_empty() and _cards_by_id[cid].card_id == _recommended_card_id)

	_update_focus_neighbors()
	_layout_cards(animate and is_inside_tree())


func set_available_ap(available_ap: int) -> void:
	_available_ap = available_ap
	for cid: int in _ordered_ids:
		if _cards_by_id.has(cid):
			_cards_by_id[cid].set_available_ap(available_ap)



func set_tool_dock_mode(enabled: bool) -> void:
	if _tool_dock_mode != enabled:
		_tool_dock_mode = enabled
		for cid: int in _ordered_ids:
			if _cards_by_id.has(cid):
				_cards_by_id[cid].set_tool_dock_mode(enabled)
		_layout_cards(is_inside_tree())

func is_tool_dock_mode() -> bool:
	return _tool_dock_mode
func set_selected_card(instance_id: int) -> void:
	_selected_card_id = instance_id
	for cid: int in _ordered_ids:
		if _cards_by_id.has(cid):
			_cards_by_id[cid].set_selected_state(cid == instance_id)
	_layout_cards(is_inside_tree())


func clear_selection() -> void:
	if _selected_card_id != -1:
		set_selected_card(-1)



func set_recommended_card_id(card_id: String) -> void:
	_recommended_card_id = card_id.strip_edges()
	for cid: int in _ordered_ids:
		if _cards_by_id.has(cid):
			var c: CardView = _cards_by_id[cid]
			c.set_recommended(not _recommended_card_id.is_empty() and c.card_id == _recommended_card_id)


func get_card_at_index(slot_index: int) -> CardView:
	return get_card_by_slot(slot_index)
func get_card_by_slot(slot_index: int) -> CardView:
	if slot_index < 0 or slot_index >= _ordered_ids.size():
		return null
	var cid: int = _ordered_ids[slot_index]
	return _cards_by_id.get(cid, null)


func get_card_by_id(instance_id: int) -> CardView:
	return _cards_by_id.get(instance_id, null)


func get_card_count() -> int:
	return _ordered_ids.size()


func get_all_cards() -> Array[CardView]:
	var result: Array[CardView] = []
	for cid: int in _ordered_ids:
		if _cards_by_id.has(cid):
			result.append(_cards_by_id[cid])
	return result


func _on_resized() -> void:
	_layout_cards(false)


func _layout_cards(animate: bool) -> void:
	var count: int = _ordered_ids.size()
	if count == 0:
		return
	var avail_w: float = size.x
	var avail_h: float = size.y
	if avail_w <= 10.0 or avail_h <= 10.0:
		return

	# Scale cards cleanly to fit both available height and width without ever overflowing parent rect.
	var height_scale: float = clampf((avail_h - 8.0) / CardView.CARD_HEIGHT, 0.52, 1.0)
	if _tool_dock_mode and count >= 6:
		# Wide persistent tool dock: shrink scale smoothly so up to 10 tools sit cleanly side-by-side.
		var fit_w_scale: float = (avail_w - 16.0 - float(count - 1) * 6.0) / (float(count) * CardView.CARD_WIDTH)
		height_scale = minf(height_scale, clampf(fit_w_scale, 0.50, 1.0))
	var card_w: float = CardView.CARD_WIDTH * height_scale
	var card_h: float = CardView.CARD_HEIGHT * height_scale

	var ideal_gap: float = (8.0 if _tool_dock_mode else CARD_GAP_IDEAL) * height_scale
	var step_x: float = card_w + ideal_gap
	var max_total_w: float = maxf(card_w, avail_w - 16.0)
	if count > 1:
		var needed_w: float = card_w + float(count - 1) * step_x
		if needed_w > max_total_w:
			step_x = (max_total_w - card_w) / float(count - 1)

	var total_span_w: float = card_w + float(maxi(0, count - 1)) * step_x
	var start_x: float = (avail_w - total_span_w) * 0.5
	var base_y: float = maxf(4.0, (avail_h - card_h) * 0.5) if _tool_dock_mode else maxf(4.0, avail_h - card_h - 4.0)
	_kill_layout_tween()
	var tw: Tween = null
	if animate:
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("begin_activity", &"card_hand_layout")
			_layout_activity = true
		tw = create_tween().set_parallel(true)
		_layout_tween = tw
		tw.set_trans(Tween.TRANS_CUBIC)
		tw.set_ease(Tween.EASE_OUT)
		tw.finished.connect(_on_layout_tween_finished)

	var center_idx: float = float(count - 1) * 0.5
	for i: int in range(count):
		var cid: int = _ordered_ids[i]
		if not _cards_by_id.has(cid):
			continue
		var card: CardView = _cards_by_id[cid]
		var norm: float = 0.0 if count <= 1 else (float(i) - center_idx) / maxf(1.0, center_idx)
		var is_active: bool = (cid == _dragging_card_id or cid == _selected_card_id)
		var is_hov: bool = (cid == _hovered_card_id)

		# Straight tool dock in puzzle mode (0 deg); gentle <= 3.5 deg fan in roguelike deck mode.
		var target_rot_deg: float = 0.0 if (_tool_dock_mode or is_active or is_hov) else (norm * MAX_FAN_DEG)
		var arc_drop: float = 0.0 if _tool_dock_mode else (absf(norm) * 5.0 * height_scale)
		var lift: float = 0.0
		if is_active:
			lift = minf(base_y, 14.0 * height_scale)
		elif is_hov:
			lift = minf(base_y, 8.0 * height_scale)

		# Position accounts for visual scale around pivot_offset (center) so card never exits bounds.
		var hover_boost: float = 1.03 if (is_active or is_hov) else 1.0
		var target_scale_f: float = height_scale * hover_boost
		var card_unscaled_w: float = CardView.CARD_WIDTH
		var card_unscaled_h: float = CardView.CARD_HEIGHT
		card.size = Vector2(card_unscaled_w, card_unscaled_h)
		card.pivot_offset_ratio = Vector2(0.5, 0.5)
		card.pivot_offset = Vector2(card_unscaled_w * 0.5, card_unscaled_h * 0.5)
		var target_center_x: float = start_x + float(i) * step_x + card_w * 0.5
		var target_center_y: float = base_y + arc_drop - lift + card_h * 0.5
		# Clamp center strictly within CardHand rect so rotated/scaled card never triggers overflow.
		var half_drawn_w: float = card_unscaled_w * target_scale_f * 0.5
		var half_drawn_h: float = card_unscaled_h * target_scale_f * 0.5
		target_center_x = clampf(target_center_x, half_drawn_w, maxf(half_drawn_w, avail_w - half_drawn_w))
		target_center_y = clampf(target_center_y, half_drawn_h, maxf(half_drawn_h, avail_h - half_drawn_h))

		var target_pos := Vector2(
			target_center_x - card_unscaled_w * 0.5,
			target_center_y - card_unscaled_h * 0.5
		)
		var target_scale := Vector2(target_scale_f, target_scale_f)

		# Ensure hovered/active card renders above siblings cleanly.
		card.z_index = 20 if is_active else (10 if is_hov else i)

		if tw != null:
			tw.tween_property(card, "position", target_pos, LAYOUT_TWEEN_DURATION)
			tw.tween_property(card, "rotation_degrees", target_rot_deg, LAYOUT_TWEEN_DURATION)
			tw.tween_property(card, "scale", target_scale, LAYOUT_TWEEN_DURATION)
		else:
			card.position = target_pos
			card.rotation_degrees = target_rot_deg
			card.scale = target_scale


func _update_focus_neighbors() -> void:
	var count: int = _ordered_ids.size()
	for i: int in range(count):
		var c: CardView = _cards_by_id.get(_ordered_ids[i], null)
		if c == null:
			continue
		if i > 0:
			var prev_c: CardView = _cards_by_id.get(_ordered_ids[i - 1], null)
			if prev_c != null:
				c.focus_neighbor_left = c.get_path_to(prev_c)
		if i < count - 1:
			var next_c: CardView = _cards_by_id.get(_ordered_ids[i + 1], null)
			if next_c != null:
				c.focus_neighbor_right = c.get_path_to(next_c)


func _on_card_hovered(card: CardView, hovered: bool) -> void:
	if hovered:
		_hovered_card_id = card.instance_id
	elif _hovered_card_id == card.instance_id:
		_hovered_card_id = -1
	_layout_cards(is_inside_tree())
	card_hovered.emit(card, hovered)


func _on_card_drag_started(card: CardView) -> void:
	_dragging_card_id = card.instance_id
	_selected_card_id = card.instance_id
	_layout_cards(is_inside_tree())
	card_drag_started.emit(card)


func _on_card_drag_moved(card: CardView, global_pos: Vector2) -> void:
	card_drag_moved.emit(card, global_pos)


func _on_card_drag_released(card: CardView, global_pos: Vector2) -> void:
	if _dragging_card_id == card.instance_id:
		_dragging_card_id = -1
	if _selected_card_id == card.instance_id:
		_selected_card_id = -1
	_layout_cards(is_inside_tree())
	card_drag_released.emit(card, global_pos)


func _on_card_clicked(card: CardView) -> void:
	card_clicked.emit(card)


func _on_layout_tween_finished() -> void:
	_layout_tween = null
	if _layout_activity:
		_layout_activity = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"card_hand_layout")


func _kill_layout_tween() -> void:
	if _layout_tween != null and is_instance_valid(_layout_tween):
		_layout_tween.kill()
	_layout_tween = null
	if _layout_activity:
		_layout_activity = false
		var guard: Node = _get_frame_rate_guard()
		if guard != null:
			guard.call("end_activity", &"card_hand_layout")


func _get_frame_rate_guard() -> Node:
	if not is_inside_tree():
		return null
	return get_tree().root.get_node_or_null("FrameRateGuard")
