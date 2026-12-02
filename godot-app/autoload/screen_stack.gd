extends CanvasLayer

## Modal Screen Stack autoload enforcing Godot 4.5+ recursive focus & mouse trapping.
## Follows docs/art-direction-brief.md (#050608 @ 72% scrim) and game-ui-ux stack rules.

signal modal_pushed(modal: Control)
signal modal_popped(modal: Control)
signal stack_emptied()

const SCRIM_COLOR := Color(0.0196078, 0.0235294, 0.0313726, 0.72)
const MODAL_LAYER: int = 30

# Each entry: {
#   "modal": Control,
#   "backdrop": Control,
#   "host_layer": CanvasLayer (nullable; created only for foreign SubViewports),
#   "wrapper": Control,
#   "prev_focus": Control,
# }
var _stack: Array[Dictionary] = []


func _ready() -> void:
	layer = MODAL_LAYER
	process_mode = Node.PROCESS_MODE_ALWAYS


func _input(event: InputEvent) -> void:
	if _stack.is_empty():
		return
	if event is InputEventKey:
		var key_ev: InputEventKey = event
		if key_ev.pressed and not key_ev.echo and key_ev.keycode == KEY_ESCAPE:
			var top_entry: Dictionary = _stack[_stack.size() - 1]
			var top_modal: Control = top_entry.get("modal") as Control
			if top_modal != null and is_instance_valid(top_modal) and top_modal.has_method(&"on_escape_pressed"):
				var consumed: bool = bool(top_modal.call("on_escape_pressed"))
				if consumed:
					get_viewport().set_input_as_handled()
					return
			pop_modal()
			var vp: Viewport = _get_entry_viewport(top_entry)
			if vp != null:
				vp.set_input_as_handled()


func push_modal(modal: Control, backdrop_parent: Control = null) -> void:
	if modal == null:
		return

	var target_vp: Viewport = get_viewport()
	if backdrop_parent != null and backdrop_parent.is_inside_tree():
		target_vp = backdrop_parent.get_viewport()

	var prev_focus: Control = target_vp.gui_get_focus_owner() if target_vp != null else null

	# Disable previous top modal or backdrop subtree recursively.
	if not _stack.is_empty():
		var prev_entry: Dictionary = _stack[_stack.size() - 1]
		var prev_modal: Control = prev_entry.get("modal") as Control
		if prev_modal != null and is_instance_valid(prev_modal):
			_set_subtree_interactive(prev_modal, false)
	if backdrop_parent != null and is_instance_valid(backdrop_parent):
		_set_subtree_interactive(backdrop_parent, false)

	var wrapper := Control.new()
	wrapper.name = "ModalWrapper_%d" % _stack.size()
	wrapper.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	wrapper.mouse_filter = Control.MOUSE_FILTER_STOP

	var scrim := ColorRect.new()
	scrim.name = "Scrim"
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	scrim.color = SCRIM_COLOR
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	wrapper.add_child(scrim)

	if modal.get_parent() != null:
		modal.get_parent().remove_child(modal)
	wrapper.add_child(modal)
	_set_subtree_interactive(modal, true)

	var host_layer: CanvasLayer = null
	if target_vp != null and target_vp != get_viewport():
		host_layer = CanvasLayer.new()
		host_layer.name = "ModalHostLayer_%d" % _stack.size()
		host_layer.layer = MODAL_LAYER + _stack.size()
		target_vp.add_child(host_layer)
		host_layer.add_child(wrapper)
	else:
		add_child(wrapper)

	var entry: Dictionary = {
		"modal": modal,
		"backdrop": backdrop_parent,
		"host_layer": host_layer,
		"wrapper": wrapper,
		"prev_focus": prev_focus,
	}
	_stack.append(entry)

	_focus_modal_default(modal)
	modal_pushed.emit(modal)


func pop_modal(free_top: bool = true) -> Control:
	if _stack.is_empty():
		return null

	var entry: Dictionary = _stack.pop_back()
	var modal: Control = entry.get("modal") as Control
	var backdrop: Control = entry.get("backdrop") as Control
	var wrapper: Control = entry.get("wrapper") as Control
	var host_layer: CanvasLayer = entry.get("host_layer") as CanvasLayer
	var prev_focus: Control = entry.get("prev_focus") as Control

	if modal != null and is_instance_valid(modal) and not free_top:
		if modal.get_parent() != null:
			modal.get_parent().remove_child(modal)

	if host_layer != null and is_instance_valid(host_layer):
		host_layer.queue_free()
	elif wrapper != null and is_instance_valid(wrapper):
		wrapper.queue_free()

	# Re-enable newly exposed layer below.
	if not _stack.is_empty():
		var below_entry: Dictionary = _stack[_stack.size() - 1]
		var below_modal: Control = below_entry.get("modal") as Control
		if below_modal != null and is_instance_valid(below_modal):
			_set_subtree_interactive(below_modal, true)
			if prev_focus != null and is_instance_valid(prev_focus) and prev_focus.is_visible_in_tree():
				prev_focus.grab_focus()
			else:
				_focus_modal_default(below_modal)
	else:
		if backdrop != null and is_instance_valid(backdrop):
			_set_subtree_interactive(backdrop, true)
		if prev_focus != null and is_instance_valid(prev_focus) and prev_focus.is_visible_in_tree():
			prev_focus.grab_focus()
		elif backdrop != null and is_instance_valid(backdrop):
			_focus_modal_default(backdrop)
		stack_emptied.emit()

	modal_popped.emit(modal)
	return modal


func pop_specific(modal: Control, free_modal: bool = true) -> void:
	if _stack.is_empty():
		return
	var top_entry: Dictionary = _stack[_stack.size() - 1]
	if top_entry.get("modal") == modal:
		pop_modal(free_modal)


func clear_all() -> void:
	while not _stack.is_empty():
		pop_modal(true)


func is_modal_open() -> bool:
	return not _stack.is_empty()


func get_depth() -> int:
	return _stack.size()


func get_top_modal() -> Control:
	if _stack.is_empty():
		return null
	return _stack[_stack.size() - 1].get("modal") as Control


func _set_subtree_interactive(ctrl: Control, enabled: bool) -> void:
	ctrl.focus_behavior_recursive = (
		Control.FOCUS_BEHAVIOR_INHERITED if enabled else Control.FOCUS_BEHAVIOR_DISABLED
	)
	ctrl.mouse_behavior_recursive = (
		Control.MOUSE_BEHAVIOR_INHERITED if enabled else Control.MOUSE_BEHAVIOR_DISABLED
	)


func _focus_modal_default(root_ctrl: Control) -> void:
	if root_ctrl == null or not is_instance_valid(root_ctrl):
		return
	var explicit: Node = root_ctrl.get_node_or_null("%DefaultFocus")
	if explicit is Control:
		var c: Control = explicit as Control
		if c.focus_mode != Control.FOCUS_NONE and c.is_visible_in_tree():
			c.grab_focus()
			return
	if root_ctrl.has_method(&"focus_default"):
		root_ctrl.call("focus_default")
		return
	var fallback: Control = _find_first_focusable(root_ctrl)
	if fallback != null:
		fallback.grab_focus()


func _find_first_focusable(node: Node) -> Control:
	if node is Control:
		var ctrl: Control = node as Control
		if ctrl.visible and ctrl.focus_mode != Control.FOCUS_NONE:
			if ctrl is BaseButton or ctrl is LineEdit or ctrl is TextEdit:
				return ctrl
	for child: Node in node.get_children():
		var found: Control = _find_first_focusable(child)
		if found != null:
			return found
	if node is Control:
		var fallback_ctrl: Control = node as Control
		if fallback_ctrl.visible and fallback_ctrl.focus_mode != Control.FOCUS_NONE:
			return fallback_ctrl
	return null


func _get_entry_viewport(entry: Dictionary) -> Viewport:
	var backdrop: Control = entry.get("backdrop") as Control
	if backdrop != null and is_instance_valid(backdrop) and backdrop.is_inside_tree():
		return backdrop.get_viewport()
	return get_viewport()
