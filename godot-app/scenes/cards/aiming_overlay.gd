class_name AimingOverlay
extends Control

## Full-rect transparent overlay rendering the v3 Industrial Minimalist FUI
## 45-degree elbow dashed precision aiming vector (zero neon bloom).

const COL_AIM_ACTION := Color("ff5e1a")
const COL_AIM_SYSTEM := Color("36c2cf")
const COL_AIM_INVALID := Color("ff3b4e")

var _active: bool = false
var _origin_global: Vector2 = Vector2.ZERO
var _target_global: Vector2 = Vector2.ZERO
var _accent: Color = COL_AIM_ACTION
var _locked: bool = false
var _tag_text: String = ""
var _drop_zone_active: bool = false
var _drop_zone_rect_global: Rect2 = Rect2()
var _drop_zone_label: String = ""
var _drop_zone_accent: Color = COL_AIM_SYSTEM


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	z_index = 40


func show_aim(
	origin_global: Vector2,
	target_global: Vector2,
	locked: bool = false,
	accent: Color = COL_AIM_ACTION,
	tag_text: String = ""
) -> void:
	_active = true
	_origin_global = origin_global
	_target_global = target_global
	_locked = locked
	_accent = accent
	_tag_text = tag_text
	queue_redraw()



func show_drop_zone(rect: Rect2, label: String, accent: Color = COL_AIM_SYSTEM) -> void:
	_drop_zone_active = true
	_drop_zone_rect_global = rect
	_drop_zone_label = label
	_drop_zone_accent = accent
	queue_redraw()


func hide_drop_zone() -> void:
	if not _drop_zone_active:
		return
	_drop_zone_active = false
	_drop_zone_label = ""
	queue_redraw()


func is_drop_zone_visible() -> bool:
	return _drop_zone_active
func clear_aim() -> void:
	if not _active and not _drop_zone_active:
		return
	_active = false
	_tag_text = ""
	_drop_zone_active = false
	_drop_zone_label = ""
	queue_redraw()

func is_aiming() -> bool:
	return _active


func _draw() -> void:
	if not _active and not _drop_zone_active:
		return

	var inv: Transform2D = get_global_transform_with_canvas().affine_inverse()
	if _drop_zone_active:
		_draw_drop_zone(inv)
	if not _active:
		return
	var p0: Vector2 = inv * _origin_global
	var p3: Vector2 = inv * _target_global
	if p0.distance_to(p3) < 6.0:
		return
	# Clean 45-degree orthogonal precision elbow matching docs/git-spire-mockup-v3.svg:
	# vertical launch from card top-center -> crisp horizontal jog -> diagonal approach to target.
	var rise: float = clampf((p0.y - p3.y) * 0.24, 24.0, 68.0)
	var p1 := Vector2(p0.x, p0.y - rise)
	var dx: float = p3.x - p0.x
	var jog_x: float = p0.x + clampf(dx * 0.35, -72.0, 72.0)
	var p2 := Vector2(jog_x, p1.y)

	# Shorten final tip slightly when locked so arrowhead kisses the reticle border cleanly.
	var approach_dir: Vector2 = (p3 - p2).normalized()
	var tip: Vector2 = p3 - approach_dir * (26.0 if _locked else 4.0)

	var pts := PackedVector2Array([p0, p1, p2, tip])
	_draw_dashed_polyline(pts, _accent, 2.2, 6.0, 4.0)

	# Solid origin & elbow precision anchor dots
	draw_circle(p0, 4.0, _accent)
	draw_circle(p2, 2.6, _accent)

	# Crisp triangular arrowhead pointing along final vector
	var perp := Vector2(-approach_dir.y, approach_dir.x)
	var head_len: float = 11.0
	var head_w: float = 5.5
	var arrow := PackedVector2Array([
		tip,
		tip - approach_dir * head_len + perp * head_w,
		tip - approach_dir * (head_len * 0.72),
		tip - approach_dir * head_len - perp * head_w,
	])
	draw_colored_polygon(arrow, _accent)

	# Optional crisp technical callout badge near elbow
	if not _tag_text.is_empty():
		var font: Font = get_theme_default_font()
		if font != null:
			var fs: int = 10
			var sz: Vector2 = font.get_string_size(_tag_text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
			var box_pos: Vector2 = p2 + Vector2(10.0, -24.0)
			var box_rect := Rect2(box_pos, Vector2(sz.x + 14.0, 20.0))
			draw_rect(box_rect, Color("0e1217"), true)
			draw_rect(box_rect, _accent, false, 1.0)
			draw_string(font, box_pos + Vector2(7.0, 14.0), _tag_text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, _accent)



func _draw_drop_zone(inv: Transform2D) -> void:
	var tl: Vector2 = inv * _drop_zone_rect_global.position
	var br: Vector2 = inv * _drop_zone_rect_global.end
	var r := Rect2(tl, br - tl)
	if r.size.x < 32.0 or r.size.y < 32.0:
		return

	draw_rect(r, Color(_drop_zone_accent, 0.08), true)
	var corners := PackedVector2Array([
		r.position,
		Vector2(r.end.x, r.position.y),
		r.end,
		Vector2(r.position.x, r.end.y),
		r.position,
	])
	_draw_dashed_polyline(corners, Color(_drop_zone_accent, 0.85), 2.0, 8.0, 5.0)

	# Sharp corner L-brackets (0px industrial corners)
	var arm: float = 16.0
	draw_polyline(PackedVector2Array([Vector2(r.position.x, r.position.y + arm), r.position, Vector2(r.position.x + arm, r.position.y)]), _drop_zone_accent, 2.5)
	draw_polyline(PackedVector2Array([Vector2(r.end.x - arm, r.position.y), Vector2(r.end.x, r.position.y), Vector2(r.end.x, r.position.y + arm)]), _drop_zone_accent, 2.5)
	draw_polyline(PackedVector2Array([Vector2(r.position.x, r.end.y - arm), Vector2(r.position.x, r.end.y), Vector2(r.position.x + arm, r.end.y)]), _drop_zone_accent, 2.5)
	draw_polyline(PackedVector2Array([Vector2(r.end.x - arm, r.end.y), r.end, Vector2(r.end.x, r.end.y - arm)]), _drop_zone_accent, 2.5)

	if not _drop_zone_label.is_empty():
		var font: Font = get_theme_default_font()
		if font != null:
			var txt: String = "┌── %s ──┐" % _drop_zone_label
			var fs: int = 12
			var sz: Vector2 = font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, fs)
			var box_w: float = sz.x + 24.0
			var box_h: float = 28.0
			var box_pos := Vector2(r.position.x + (r.size.x - box_w) * 0.5, r.position.y + 14.0)
			var box_rect := Rect2(box_pos, Vector2(box_w, box_h))
			draw_rect(box_rect, Color("0d1218"), true)
			draw_rect(box_rect, _drop_zone_accent, false, 1.5)
			draw_string(font, box_pos + Vector2(12.0, 19.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, _drop_zone_accent)

func _draw_dashed_polyline(pts: PackedVector2Array, color: Color, width: float, dash_len: float, gap_len: float) -> void:
	for i: int in range(pts.size() - 1):
		var a: Vector2 = pts[i]
		var b: Vector2 = pts[i + 1]
		var diff: Vector2 = b - a
		var total: float = diff.length()
		if total <= 0.1:
			continue
		var dir: Vector2 = diff / total
		var cursor: float = 0.0
		var period: float = maxf(2.0, dash_len + gap_len)
		while cursor < total:
			var seg_end: float = minf(total, cursor + dash_len)
			draw_line(a + dir * cursor, a + dir * seg_end, color, width, true)
			cursor += period
