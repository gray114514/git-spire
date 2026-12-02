class_name TitleBackdropCanvas
extends Control

## Subtle Swiss-Tech architectural grid + schematic Git-DAG watermark for TitleScene.
## Pure static `_draw()`, zero `_process()` loops, zero neon bloom.


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	clip_contents = true


func _draw() -> void:
	var w: float = size.x
	var h: float = size.y
	if w < 64.0 or h < 64.0:
		return

	draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), Color("090b0f"), true)

	var grid_col := Color(1.0, 1.0, 1.0, 0.025)
	var cross_col := Color(1.0, 1.0, 1.0, 0.08)
	var gx: float = 0.0
	while gx < w:
		draw_line(Vector2(gx, 0.0), Vector2(gx, h), grid_col, 1.0)
		gx += 80.0
	var gy: float = 0.0
	while gy < h:
		draw_line(Vector2(0.0, gy), Vector2(w, gy), grid_col, 1.0)
		gy += 80.0

	# Registration crosshairs at architectural intersections
	var ix: float = 80.0
	while ix < w:
		var iy: float = 80.0
		while iy < h:
			draw_line(Vector2(ix - 3.0, iy), Vector2(ix + 3.0, iy), cross_col, 1.0)
			draw_line(Vector2(ix, iy - 3.0), Vector2(ix, iy + 3.0), cross_col, 1.0)
			iy += 160.0
		ix += 160.0

	# Right-side precision schematic branching Git DAG silhouette (matte low-contrast)
	var ox: float = w * 0.58
	var cy: float = h * 0.50
	var y_top: float = cy - 120.0
	var y_mid: float = cy
	var y_bot: float = cy + 120.0

	draw_line(Vector2(ox, y_mid), Vector2(w - 64.0, y_mid), Color(1.0, 1.0, 1.0, 0.08), 2.0)
	draw_polyline(PackedVector2Array([
		Vector2(ox + 90.0, y_mid),
		Vector2(ox + 145.0, y_mid),
		Vector2(ox + 215.0, y_top),
		Vector2(w - 96.0, y_top),
	]), Color(1.0, 0.231, 0.306, 0.26), 2.0, true)
	draw_polyline(PackedVector2Array([
		Vector2(ox + 150.0, y_mid),
		Vector2(ox + 215.0, y_bot),
		Vector2(ox + 380.0, y_bot),
		Vector2(ox + 445.0, y_mid),
	]), Color(0.212, 0.761, 0.812, 0.30), 2.0, true)

	# Stylized commit nodes
	var nodes_mid: Array[float] = [ox + 40.0, ox + 150.0, ox + 290.0, ox + 445.0]
	for nx: float in nodes_mid:
		draw_circle(Vector2(nx, y_mid), 10.0, Color("12161c"))
		draw_arc(Vector2(nx, y_mid), 10.0, 0.0, TAU, 20, Color(1.0, 1.0, 1.0, 0.28), 1.6, true)

	# HEAD solid white anchor
	var head_p := Vector2(ox + 445.0, y_mid)
	draw_circle(head_p, 14.0, Color("eef2f6"))
	# Signal Orange optical lock reticle around HEAD
	var half: float = 24.0
	var arm: float = 8.0
	for corner: Vector2 in [
		Vector2(-half, -half),
		Vector2(half, -half),
		Vector2(-half, half),
		Vector2(half, half),
	]:
		var sx: float = -1.0 if corner.x > 0.0 else 1.0
		var sy: float = -1.0 if corner.y > 0.0 else 1.0
		var p: Vector2 = head_p + corner
		draw_polyline(PackedVector2Array([p + Vector2(0, sy * arm), p, p + Vector2(sx * arm, 0)]), FuiThemeBuilder.ACCENT_ACTION, 2.0, true)

	# Remote crimson tip
	var rem_p := Vector2(ox + 340.0, y_top)
	draw_circle(rem_p, 11.0, Color("1c0d11"))
	draw_arc(rem_p, 11.0, 0.0, TAU, 20, FuiThemeBuilder.ACCENT_DANGER, 2.0, true)

	# Cyan feature tip
	var feat_p := Vector2(ox + 310.0, y_bot)
	draw_circle(feat_p, 11.0, Color("0f1e24"))
	draw_arc(feat_p, 11.0, 0.0, TAU, 20, FuiThemeBuilder.ACCENT_SYSTEM, 2.0, true)
