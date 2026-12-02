class_name FuiThemeBuilder
extends RefCounted

## Single source of truth for the locked Git Spire v3 Industrial Minimalist FUI Theme.
## Palette and border geometry strictly follow docs/art-direction-brief.md.

const BG_CANVAS := Color("0b0d10")
const BG_BAR := Color("0d1014")
const BG_TERMINAL := Color("090b0e")
const SURFACE_CARD := Color("12161c")
const SURFACE_ELEVATED := Color("161a22")
const BORDER_DEFAULT := Color("252c36")
const BORDER_FOCUS := Color("303845")
const HAIRLINE := Color(1.0, 1.0, 1.0, 0.12)

const TEXT_PRIMARY := Color("eef2f6")
const TEXT_SECONDARY := Color("9aa5b4")
const TEXT_MUTED := Color("5e6878")

const ACCENT_ACTION := Color("ff5e1a")   # Signal Orange
const ACCENT_DANGER := Color("ff3b4e")   # Alert Crimson
const ACCENT_SYSTEM := Color("36c2cf")   # Instrument Cyan


static func build_theme() -> Theme:
	var theme := Theme.new()
	theme.default_font_size = 14

	# Labels
	theme.set_color("font_color", "Label", TEXT_PRIMARY)

	# Panels (0px sharp corners, 1px hairline border)
	theme.set_stylebox("panel", "PanelContainer", make_box(BG_BAR, BORDER_DEFAULT, 1, 8))

	# Buttons (sharp hardware switches with explicit focus outline distinct from hover)
	theme.set_stylebox("normal", "Button", make_box(SURFACE_CARD, BORDER_DEFAULT, 1, 8))
	theme.set_stylebox("hover", "Button", make_box(SURFACE_ELEVATED, TEXT_SECONDARY, 1, 8))
	theme.set_stylebox("pressed", "Button", make_box(BG_TERMINAL, ACCENT_ACTION, 2, 8))
	theme.set_stylebox("focus", "Button", make_box(SURFACE_ELEVATED, ACCENT_ACTION, 2, 8))
	theme.set_stylebox("disabled", "Button", make_box(BG_TERMINAL, Color("1e242d"), 1, 8))
	theme.set_color("font_color", "Button", TEXT_PRIMARY)
	theme.set_color("font_hover_color", "Button", Color.WHITE)
	theme.set_color("font_pressed_color", "Button", ACCENT_ACTION)
	theme.set_color("font_focus_color", "Button", Color.WHITE)
	theme.set_color("font_disabled_color", "Button", TEXT_MUTED)

	# LineEdit (PTY native IME command input)
	theme.set_stylebox("normal", "LineEdit", make_box(Color("10151d"), BORDER_DEFAULT, 1, 8))
	theme.set_stylebox("focus", "LineEdit", make_box(Color("10151d"), ACCENT_SYSTEM, 2, 8))
	theme.set_color("font_color", "LineEdit", TEXT_PRIMARY)
	theme.set_color("font_placeholder_color", "LineEdit", TEXT_MUTED)
	theme.set_color("caret_color", "LineEdit", ACCENT_ACTION)
	theme.set_color("selection_color", "LineEdit", Color(ACCENT_SYSTEM, 0.35))

	# RichTextLabel (PTY console buffer)
	theme.set_stylebox("normal", "RichTextLabel", make_box(BG_TERMINAL, BORDER_DEFAULT, 1, 10))
	theme.set_color("default_color", "RichTextLabel", TEXT_PRIMARY)

	return theme


static func make_box(
	bg: Color,
	border: Color,
	border_width: int = 1,
	pad_h: int = 8,
	pad_v: int = 6
) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(0) # Strict 0px sharp industrial corners
	sb.content_margin_left = pad_h
	sb.content_margin_right = pad_h
	sb.content_margin_top = pad_v
	sb.content_margin_bottom = pad_v
	return sb


static func make_accent_button_box(fill: Color, border: Color = Color.TRANSPARENT) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	sb.set_border_width_all(1 if border.a > 0.0 else 0)
	sb.set_corner_radius_all(0)
	sb.content_margin_left = 12
	sb.content_margin_right = 12
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb
