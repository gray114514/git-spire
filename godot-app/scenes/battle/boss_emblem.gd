class_name BossEmblem
extends Control

## Abstract geometric Remote Adversary monolith matching docs/git-spire-mockup-v3.svg.
## Pure crisp vector _draw() construct: outer telemetry compass, dashed crimson ring,
## armored double-hexagon monolith, and divergent Git-fork core glyph.
## Zero cartoon faces, zero idle _process() loop.

const COL_COMPASS := Color("252c36")
const COL_TICKS := Color("3c4654")
const COL_INNER_RING := Color(1.0, 0.231, 0.306, 0.38)
const COL_MONOLITH_FILL := Color("120c0f")
const COL_MONOLITH_STROKE := Color("ff3b4e")
const COL_MONOLITH_INNER := Color(1.0, 0.231, 0.306, 0.45)
const COL_FORK_LINE := Color("eef2f6")
const COL_NODE_ORIGIN := Color("eef2f6")
const COL_NODE_REMOTE := Color("ff3b4e")
const COL_NODE_ACTION := Color("ff5e1a")


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	if custom_minimum_size == Vector2.ZERO:
		custom_minimum_size = Vector2(148.0, 148.0)


func _draw() -> void:
	var s: float = minf(size.x, size.y)
	if s <= 4.0:
		return

	var center: Vector2 = size * 0.5
	# Authoring space in SVG is a 156x156 bounding diameter (outer tick +/-78).
	var scale_f: float = s / 160.0

	# 1. Outer telemetry compass ring (r = 68)
	draw_arc(center, 68.0 * scale_f, 0.0, TAU, 48, COL_COMPASS, 1.0, true)

	# 2. Cardinal crosshair ticks (64..78)
	var t0: float = 64.0 * scale_f
	var t1: float = 78.0 * scale_f
	draw_line(center + Vector2(-t1, 0.0), center + Vector2(-t0, 0.0), COL_TICKS, 1.0)
	draw_line(center + Vector2(t0, 0.0), center + Vector2(t1, 0.0), COL_TICKS, 1.0)
	draw_line(center + Vector2(0.0, -t1), center + Vector2(0.0, -t0), COL_TICKS, 1.0)
	draw_line(center + Vector2(0.0, t0), center + Vector2(0.0, t1), COL_TICKS, 1.0)

	# 3. Dashed crimson telemetry ring (r = 56)
	var dash_count: int = 36
	var step_a: float = TAU / float(dash_count)
	for i: int in range(dash_count):
		var a0: float = float(i) * step_a
		var a1: float = a0 + step_a * 0.28
		draw_arc(center, 56.0 * scale_f, a0, a1, 3, COL_INNER_RING, 1.1, true)

	# 4. Outer armored hexagon monolith (0,-48 .. 42,24)
	var outer_hex: PackedVector2Array = _scaled_hex(center, 42.0 * scale_f, 48.0 * scale_f)
	draw_colored_polygon(outer_hex, COL_MONOLITH_FILL)
	var outer_outline: PackedVector2Array = outer_hex.duplicate()
	outer_outline.append(outer_hex[0])
	draw_polyline(outer_outline, COL_MONOLITH_STROKE, maxf(1.2, 1.8 * scale_f), true)

	# 5. Inner structural hexagon outline (0,-34 .. 30,17)
	var inner_hex: PackedVector2Array = _scaled_hex(center, 30.0 * scale_f, 34.0 * scale_f)
	var inner_outline: PackedVector2Array = inner_hex.duplicate()
	inner_outline.append(inner_hex[0])
	draw_polyline(inner_outline, COL_MONOLITH_INNER, maxf(1.0, 1.1 * scale_f), true)

	# 6. Divergent Git-fork core glyph
	var lw: float = maxf(1.5, 2.2 * scale_f)
	var p_base: Vector2 = center + Vector2(0.0, 22.0 * scale_f)
	var p_split: Vector2 = center + Vector2(0.0, 2.0 * scale_f)
	var p_left_elbow: Vector2 = center + Vector2(-16.0 * scale_f, -14.0 * scale_f)
	var p_left_tip: Vector2 = center + Vector2(-16.0 * scale_f, -22.0 * scale_f)
	var p_right_elbow: Vector2 = center + Vector2(16.0 * scale_f, -14.0 * scale_f)
	var p_right_tip: Vector2 = center + Vector2(16.0 * scale_f, -22.0 * scale_f)

	draw_line(p_base, p_split, COL_FORK_LINE, lw, true)
	draw_polyline(PackedVector2Array([p_split, p_left_elbow, p_left_tip]), COL_FORK_LINE, lw, true)
	draw_polyline(PackedVector2Array([p_split, p_right_elbow, p_right_tip]), COL_FORK_LINE, lw, true)

	# 7. Core commit tips (white root, crimson remote left, orange local right)
	var dot_r: float = maxf(2.5, 4.0 * scale_f)
	draw_circle(p_base, dot_r, COL_NODE_ORIGIN)
	draw_circle(p_left_tip, dot_r, COL_NODE_REMOTE)
	draw_circle(p_right_tip, dot_r, COL_NODE_ACTION)


func _scaled_hex(center: Vector2, half_w: float, half_h: float) -> PackedVector2Array:
	return PackedVector2Array([
		center + Vector2(0.0, -half_h),
		center + Vector2(half_w, -half_h * 0.5),
		center + Vector2(half_w, half_h * 0.5),
		center + Vector2(0.0, half_h),
		center + Vector2(-half_w, half_h * 0.5),
		center + Vector2(-half_w, -half_h * 0.5),
	])
