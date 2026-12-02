class_name XRayOverlay
extends Control

## X-Ray Plumbing Object Graph Overlay (`Commit -> Tree -> Blob`).
## Pushed onto ScreenStack when player toggles X-RAY in BattleScene.
## Shows real deduplicated Git objects with full SHA-1 & `git cat-file -p <oid>` inspector.

signal inspect_command_requested(command: String)
signal closed()

const COL_BACKDROP := Color(0.0196078, 0.0235294, 0.0313726, 0.78)
const COL_PANEL_BG := Color("0d1014")
const COL_HEADER_BG := Color("11151b")

@onready var backdrop_rect: ColorRect = %BackdropRect
@onready var modal_frame: PanelContainer = %ModalFrame
@onready var header_panel: PanelContainer = %HeaderPanel
@onready var header_index_label: Label = %HeaderIndexLabel
@onready var stats_label: Label = %StatsLabel
@onready var close_button: Button = %CloseButton
@onready var xray_canvas: XRayCanvas = %XRayCanvas
@onready var inspector_panel: PanelContainer = %InspectorPanel
@onready var obj_kind_badge: Label = %ObjKindBadge
@onready var obj_sha_label: Label = %ObjShaLabel
@onready var obj_detail_label: Label = %ObjDetailLabel
@onready var cat_file_button: Button = %CatFileButton

var _selected_oid: String = ""
var _is_ready: bool = false
var _pending_graph: Dictionary = {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	if theme == null:
		theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	close_button.pressed.connect(_close_overlay)
	cat_file_button.pressed.connect(_on_cat_file_pressed)
	xray_canvas.object_selected.connect(_on_object_selected)
	_is_ready = true

	var parent_node: Node = get_parent()
	if parent_node != null and parent_node.get_node_or_null("Scrim") != null:
		backdrop_rect.color = Color.TRANSPARENT
	else:
		backdrop_rect.color = COL_BACKDROP

	if not _pending_graph.is_empty():
		var copy: Dictionary = _pending_graph
		_pending_graph = {}
		load_xray_graph(copy)

	focus_default()


func focus_default() -> void:
	if not _is_ready:
		return
	if close_button != null and close_button.is_visible_in_tree():
		close_button.grab_focus()


func on_escape_pressed() -> bool:
	_close_overlay()
	return true


func load_xray_graph(graph: Dictionary) -> void:
	if not _is_ready:
		_pending_graph = graph.duplicate(true)
		return
	xray_canvas.load_xray_graph(graph)
	var counts: Dictionary = xray_canvas.get_counts()
	var parse_us: int = int(graph.get("parse_us", 0))
	stats_label.text = "%d COMMITS · %d TREES · %d UNIQUE BLOBS · %d us" % [
		int(counts.get("commits", 0)),
		int(counts.get("trees", 0)),
		int(counts.get("blobs", 0)),
		parse_us,
	]


func get_xray_canvas() -> XRayCanvas:
	return xray_canvas


func _on_object_selected(obj_node: Dictionary) -> void:
	var kind: String = str(obj_node.get("kind", "object")).to_upper()
	var oid: String = str(obj_node.get("oid", ""))
	var data: Dictionary = obj_node.get("data", {})
	_selected_oid = oid

	obj_kind_badge.text = kind
	match kind:
		"COMMIT":
			obj_kind_badge.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
			obj_detail_label.text = "SUMMARY: %s   |   TREE: %s" % [
				str(data.get("summary", "")),
				str(data.get("tree_oid", "")).left(12),
			]
		"TREE":
			obj_kind_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
			var entries_val: Variant = data.get("entries", [])
			var names: PackedStringArray = PackedStringArray()
			if entries_val is Array:
				for e_item: Variant in entries_val:
					if e_item is Dictionary:
						var e: Dictionary = e_item
						names.append("%s %s -> %s" % [
							str(e.get("mode", "100644")),
							str(e.get("name", "")),
							str(e.get("target_oid", "")).left(7),
						])
			obj_detail_label.text = "ENTRIES: " + ("  |  ".join(names) if not names.is_empty() else "(empty tree)")
		_:
			obj_kind_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
			var ref_cnt: int = int(data.get("ref_count", 1))
			var sz: int = int(data.get("size", 0))
			var prev: String = str(data.get("preview_line", ""))
			obj_detail_label.text = "SIZE: %d B  |  DEDUP REFS: ×%d  |  PREVIEW: %s" % [sz, ref_cnt, prev]

	obj_sha_label.text = "SHA-1: %s" % oid
	cat_file_button.disabled = oid.is_empty()
	cat_file_button.text = "$ git cat-file -p %s" % oid.left(7)


func _on_cat_file_pressed() -> void:
	if _selected_oid.is_empty():
		return
	var cmd: String = "git cat-file -p %s" % _selected_oid.left(12)
	_close_overlay()
	inspect_command_requested.emit(cmd)


func _close_overlay() -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(&"play_ui_click"):
		am.call("play_ui_click")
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

	header_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(COL_HEADER_BG, Color.TRANSPARENT, 0, 16, 8))
	inspector_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 16, 10))
	header_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	stats_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	obj_sha_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	obj_detail_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)

	cat_file_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("121c22"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 12, 6))
	cat_file_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
