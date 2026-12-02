class_name BattleScene
extends Control

## Phase 0 Git Spire Tactical Battle Console matching docs/art-direction-brief.md
## and docs/git-spire-mockup-v3.svg / docs/git-spire-pty-v3.svg.
## Binds cleanly to Rust GDExtension `GitSpireBridge` when loaded, and falls back to an
## accurate Act 2 demo snapshot dictionary otherwise. Zero OS.execute calls, zero idle _process.

const STABILITY_MAX: int = 80
const STABILITY_CURRENT: int = 72
const AP_MAX: int = 3
const AP_CURRENT: int = 2

const PLACEHOLDER_CARDS: Array[Dictionary] = [
	{
		"cost": "1",
		"title": "精准手术刀",
		"kind": "SKILL // HUNK",
		"cmd": "$ git add -p",
		"accent": Color("36c2cf"),
		"preset_cmd": "git status -sb",
	},
	{
		"cost": "1",
		"title": "时空储物箱",
		"kind": "SKILL // RETAIN",
		"cmd": "$ git stash -u",
		"accent": Color("36c2cf"),
		"preset_cmd": "git stash list",
	},
	{
		"cost": "2",
		"title": "时空嫁接 · 变基",
		"kind": "ATTACK // REWRITE",
		"cmd": "$ git rebase [ref]",
		"accent": Color("ff5e1a"),
		"preset_cmd": "git rebase origin/main",
		"preview_rebase": true,
	},
	{
		"cost": "0",
		"title": "时间回溯眼",
		"kind": "POWER // EXHAUST",
		"cmd": "$ git reflog",
		"accent": Color("eef2f6"),
		"preset_cmd": "git reflog -n 8",
	},
	{
		"cost": "✕",
		"title": "冲突诅咒",
		"kind": "CURSE // LOCKED",
		"cmd": "<<<<<<< HEAD",
		"accent": Color("ff3b4e"),
		"preset_cmd": "git diff",
	},
]

const RELIC_SPECS: Array[Dictionary] = [
	{"glyph": "⊘", "tip": ".gitignore 护符：自动免疫日志/构建产物垃圾状态牌", "charged": false},
	{"glyph": "↻", "tip": "rerere 印记：同类冲突第二次出现时自动套用历史解法", "charged": false},
	{"glyph": "◷", "tip": "reflog 怀表：免费显影并打捞被 reset --hard 抛弃的幽灵提交", "charged": true},
	{"glyph": "⛨", "tip": "pre-commit 护盾：拦截含密钥或语法错误的提交", "charged": false},
]

@onready var top_telemetry_bar: PanelContainer = %TopTelemetryBar
@onready var stability_segments: HBoxContainer = %StabilitySegments
@onready var stability_value_label: Label = %StabilityValueLabel
@onready var run_meta_code: Label = %RunMetaCode
@onready var run_meta_title: Label = %RunMetaTitle
@onready var relic_slots: HBoxContainer = %RelicSlots
@onready var x_ray_button: Button = %XRayButton
@onready var cli_mode_button: Button = %CliModeButton
@onready var undo_button: Button = %UndoButton
@onready var map_button: Button = %MapButton
@onready var deck_button: Button = %DeckButton

@onready var branch_strip_panel: PanelContainer = %BranchStripPanel
@onready var active_branch_label: Label = %ActiveBranchLabel
@onready var repo_state_badge: Label = %RepoStateBadge
@onready var file_matrix_rows: VBoxContainer = %FileMatrixRows
@onready var inspect_diff_button: Button = %InspectDiffButton
@onready var inspect_log_button: Button = %InspectLogButton
@onready var inspect_status_button: Button = %InspectStatusButton

@onready var dag_header_label: Label = %DagHeaderLabel
@onready var timing_badge_label: Label = %TimingBadgeLabel
@onready var dag_canvas: DagCanvas = %DagCanvas

@onready var adversary_index_label: Label = %AdversaryIndexLabel
@onready var intent_panel: PanelContainer = %IntentPanel
@onready var intent_title_label: Label = %IntentTitleLabel
@onready var intent_damage_label: Label = %IntentDamageLabel
@onready var intent_target_label: Label = %IntentTargetLabel
@onready var boss_emblem: BossEmblem = %BossEmblem
@onready var boss_sub_label: Label = %BossSubLabel
@onready var boss_comms_label: Label = %BossCommsLabel
@onready var assertions_title_label: Label = %AssertionsTitleLabel
@onready var assertions_count_label: Label = %AssertionsCountLabel
@onready var assertion_list_vbox: VBoxContainer = %AssertionListVBox

@onready var bottom_cockpit_panel: PanelContainer = %BottomCockpitPanel
@onready var ap_module_panel: PanelContainer = %ApModulePanel
@onready var ap_header_label: Label = %ApHeaderLabel
@onready var ap_value_label: Label = %ApValueLabel
@onready var ap_bars_hbox: HBoxContainer = %ApBarsHBox
@onready var pile_summary_label: Label = %PileSummaryLabel

@onready var pty_drawer_panel: PanelContainer = %PtyDrawerPanel
@onready var pty_header_label: Label = %PtyHeaderLabel
@onready var pty_close_button: Button = %PtyCloseButton
@onready var pty_output_log: RichTextLabel = %PtyOutputLog
@onready var card_dock_panel: PanelContainer = %CardDockPanel
@onready var card_dock_hbox: HBoxContainer = %CardDockHBox
@onready var end_turn_button: Button = %EndTurnButton

@onready var terminal_input_bar: PanelContainer = %TerminalInputBar
@onready var terminal_status_dot: ColorRect = %TerminalStatusDot
@onready var terminal_prompt_label: Label = %TerminalPromptLabel
@onready var terminal_line_edit: LineEdit = %TerminalLineEdit
@onready var terminal_run_button: Button = %TerminalRunButton
@onready var toggle_pty_button: Button = %TogglePtyButton

var _bridge: Node = null
var _bridge_connected: bool = false
var _last_snapshot: Dictionary = {}
var _command_history: Array[String] = []
var _history_cursor: int = 0
var _pty_expanded: bool = false
var _preview_card_active: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_build_stability_gauge(STABILITY_CURRENT, STABILITY_MAX)
	_build_relic_rail()
	_build_ap_bars(AP_CURRENT, AP_MAX)
	_build_placeholder_cards()
	_connect_ui_signals()
	_set_pty_expanded(false)

	# Initialize Rust GDExtension bridge if registered, otherwise load fallback Act 2 demo snapshot.
	if ClassDB.class_exists(&"GitSpireBridge"):
		_init_rust_bridge()
	else:
		var fallback: Dictionary = _build_fallback_demo_snapshot()
		_apply_snapshot_dict(fallback)
		_append_pty_system("GitSpireBridge dylib not loaded — rendering fallback Act 2 demo snapshot.")

	# Guarantee non-null initial focus for keyboard / gamepad navigation.
	terminal_line_edit.grab_focus()


func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key_event: InputEventKey = event
	if not key_event.pressed or key_event.echo:
		return
	if key_event.keycode == KEY_QUOTELEFT:
		_set_pty_expanded(not _pty_expanded)
		get_viewport().set_input_as_handled()


func get_bridge() -> Node:
	return _bridge


func is_bridge_active() -> bool:
	return _bridge_connected and _bridge != null


func get_dag_canvas() -> DagCanvas:
	return dag_canvas


func _apply_fui_styling() -> void:
	# Bars & container frames (strict 0px corners)
	top_telemetry_bar.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, Color.TRANSPARENT, 0, 14, 6)
	)
	bottom_cockpit_panel.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 14, 10)
	)
	terminal_input_bar.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 14, 8)
	)

	# Muted telemetry labels
	run_meta_code.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	run_meta_title.add_theme_color_override("font_color", Color("cfd6e0"))
	dag_header_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	timing_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	adversary_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
	boss_sub_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	boss_comms_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	assertions_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	ap_header_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	pile_summary_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	pty_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	terminal_prompt_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)

	# Branch strip panel
	var branch_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), Color("242b35"), 1, 10, 4)
	branch_box.border_width_left = 3
	branch_box.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	branch_strip_panel.add_theme_stylebox_override("panel", branch_box)

	# Right adversary crimson intent box
	var intent_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("160d10"), FuiThemeBuilder.ACCENT_DANGER, 1, 10, 7)
	intent_box.border_width_left = 4
	intent_panel.add_theme_stylebox_override("panel", intent_box)
	intent_title_label.add_theme_color_override("font_color", Color("ff7381"))
	intent_damage_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
	intent_target_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	# Left AP module with 3px Signal Orange top bar
	var ap_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("10141a"), Color("2a323e"), 1, 12, 8)
	ap_box.border_width_top = 3
	ap_box.border_color = FuiThemeBuilder.ACCENT_ACTION
	ap_module_panel.add_theme_stylebox_override("panel", ap_box)

	# Card dock & PTY drawer frames
	var dock_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0b0e13"), Color("1e242d"), 1, 8, 6)
	card_dock_panel.add_theme_stylebox_override("panel", dock_box)
	var pty_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0b0e12"), Color("2a3340"), 1, 10, 6)
	pty_box.border_width_top = 2
	pty_box.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	pty_drawer_panel.add_theme_stylebox_override("panel", pty_box)

	# Signal Orange End Turn switch
	end_turn_button.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION)
	)
	end_turn_button.add_theme_stylebox_override(
		"hover",
		FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE)
	)
	end_turn_button.add_theme_stylebox_override(
		"pressed",
		FuiThemeBuilder.make_accent_button_box(Color("d94a0f"), Color.WHITE)
	)
	end_turn_button.add_theme_stylebox_override(
		"focus",
		FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE)
	)
	end_turn_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	end_turn_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
	end_turn_button.add_theme_color_override("font_pressed_color", FuiThemeBuilder.BG_CANVAS)
	end_turn_button.add_theme_color_override("font_focus_color", FuiThemeBuilder.BG_CANVAS)

	# CLI challenge button accent border
	var cli_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("1a1410"), FuiThemeBuilder.ACCENT_ACTION, 1, 8, 4)
	cli_box.border_width_left = 3
	cli_mode_button.add_theme_stylebox_override("normal", cli_box)
	cli_mode_button.add_theme_color_override("font_color", Color("ff8f5e"))

	# Cyan terminal execute & PTY toggle buttons
	terminal_run_button.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM)
	)
	terminal_run_button.add_theme_stylebox_override(
		"hover",
		FuiThemeBuilder.make_accent_button_box(Color("52d4e0"), Color.WHITE)
	)
	terminal_run_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	terminal_run_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	toggle_pty_button.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.ACCENT_SYSTEM, 1, 10, 4)
	)


func _build_stability_gauge(current_hp: int, max_hp: int) -> void:
	for child: Node in stability_segments.get_children():
		child.queue_free()
	var total_segments: int = 10
	var filled: int = int(round(float(current_hp) / maxf(1.0, float(max_hp)) * float(total_segments)))
	for i: int in range(total_segments):
		var seg := ColorRect.new()
		seg.custom_minimum_size = Vector2(8.0, 12.0)
		seg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if i < filled - 1:
			seg.color = FuiThemeBuilder.TEXT_PRIMARY
		elif i == filled - 1:
			seg.color = FuiThemeBuilder.ACCENT_ACTION
		else:
			seg.color = Color("1d222b")
		stability_segments.add_child(seg)
	stability_value_label.text = "%d/%d" % [current_hp, max_hp]


func _build_relic_rail() -> void:
	for child: Node in relic_slots.get_children():
		child.queue_free()
	for spec: Dictionary in RELIC_SPECS:
		var slot := PanelContainer.new()
		slot.custom_minimum_size = Vector2(26.0, 26.0)
		slot.tooltip_text = str(spec.get("tip", ""))
		var is_charged: bool = bool(spec.get("charged", false))
		var border_col: Color = FuiThemeBuilder.ACCENT_ACTION if is_charged else FuiThemeBuilder.BORDER_FOCUS
		slot.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("13171d"), border_col, 1, 2, 1))
		var lbl := Label.new()
		lbl.text = str(spec.get("glyph", "□"))
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION if is_charged else Color("cfd6e0"))
		slot.add_child(lbl)
		relic_slots.add_child(slot)

	# 2 empty dashed-style placeholder sockets
	for _i: int in range(2):
		var empty_slot := PanelContainer.new()
		empty_slot.custom_minimum_size = Vector2(26.0, 26.0)
		empty_slot.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color.TRANSPARENT, Color("222831"), 1, 2, 1))
		relic_slots.add_child(empty_slot)


func _build_ap_bars(current_ap: int, max_ap: int) -> void:
	for child: Node in ap_bars_hbox.get_children():
		child.queue_free()
	ap_value_label.text = "%d/%d" % [current_ap, max_ap]
	for i: int in range(max_ap):
		var bar := ColorRect.new()
		bar.custom_minimum_size = Vector2(0.0, 6.0)
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bar.color = FuiThemeBuilder.ACCENT_ACTION if i < current_ap else Color("232a35")
		ap_bars_hbox.add_child(bar)


func _build_placeholder_cards() -> void:
	for child: Node in card_dock_hbox.get_children():
		child.queue_free()

	for spec: Dictionary in PLACEHOLDER_CARDS:
		var accent: Color = spec.get("accent", FuiThemeBuilder.TEXT_PRIMARY)
		var btn := Button.new()
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.size_flags_vertical = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(118.0, 108.0)
		btn.clip_text = true
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.add_theme_font_size_override("font_size", 11)

		var card_bg: Color = Color("150d10") if accent == FuiThemeBuilder.ACCENT_DANGER else FuiThemeBuilder.SURFACE_CARD
		var normal_sb: StyleBoxFlat = FuiThemeBuilder.make_box(card_bg, Color("2a3340"), 1, 8, 6)
		normal_sb.border_width_top = 3
		normal_sb.border_color = accent
		var hover_sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_ELEVATED, accent, 1, 8, 6)
		hover_sb.border_width_top = 4
		hover_sb.border_color = accent
		var focus_sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_ELEVATED, accent, 2, 8, 6)
		focus_sb.border_width_top = 4
		focus_sb.border_color = accent

		btn.add_theme_stylebox_override("normal", normal_sb)
		btn.add_theme_stylebox_override("hover", hover_sb)
		btn.add_theme_stylebox_override("focus", focus_sb)

		var cost_str: String = str(spec.get("cost", "1"))
		var title_str: String = str(spec.get("title", ""))
		var kind_str: String = str(spec.get("kind", ""))
		var cmd_str: String = str(spec.get("cmd", ""))
		btn.text = "[%s] %s\n%s\n%s" % [cost_str, title_str, kind_str, cmd_str]

		var preset_cmd: String = str(spec.get("preset_cmd", ""))
		var is_rebase_preview: bool = bool(spec.get("preview_rebase", false))
		btn.pressed.connect(_on_placeholder_card_pressed.bind(preset_cmd, is_rebase_preview))
		card_dock_hbox.add_child(btn)


func _connect_ui_signals() -> void:
	inspect_diff_button.pressed.connect(_dispatch_git_command.bind("git diff --stat"))
	inspect_log_button.pressed.connect(_dispatch_git_command.bind("git log --oneline --graph --all -n 10"))
	inspect_status_button.pressed.connect(_dispatch_git_command.bind("git status -sb"))

	toggle_pty_button.pressed.connect(_on_toggle_pty_pressed)
	pty_close_button.pressed.connect(_set_pty_expanded.bind(false))
	cli_mode_button.toggled.connect(_on_cli_mode_toggled)
	x_ray_button.toggled.connect(_on_xray_toggled)
	undo_button.pressed.connect(_on_undo_pressed)
	map_button.pressed.connect(_on_map_pressed)
	deck_button.pressed.connect(_on_deck_pressed)
	end_turn_button.pressed.connect(_on_end_turn_pressed)

	terminal_line_edit.text_submitted.connect(_on_terminal_submitted)
	terminal_line_edit.gui_input.connect(_on_terminal_line_gui_input)
	terminal_run_button.pressed.connect(_on_terminal_run_button_pressed)

	dag_canvas.commit_selected.connect(_on_commit_selected)
	dag_canvas.commit_hash_requested.connect(_on_commit_hash_requested)


func _init_rust_bridge() -> void:
	var instance: Variant = ClassDB.instantiate(&"GitSpireBridge")
	if not (instance is Node):
		var fallback: Dictionary = _build_fallback_demo_snapshot()
		_apply_snapshot_dict(fallback)
		_append_pty_system("Failed to instantiate GitSpireBridge — using fallback demo snapshot.")
		return

	_bridge = instance as Node
	_bridge.name = "GitSpireBridge"
	add_child(_bridge)
	_bridge.connect("snapshot_ready", _on_bridge_snapshot_ready)
	_bridge.connect("command_finished", _on_bridge_command_finished)
	_bridge.connect("bridge_error", _on_bridge_error)
	_bridge_connected = true

	var base_dir: String = OS.get_user_data_dir().path_join("sandboxes")
	var repo_path: Variant = _bridge.call("init_demo_sandbox", base_dir)
	_append_pty_system("Sandbox initialized: %s" % str(repo_path))


func _on_bridge_snapshot_ready(snapshot_json: String) -> void:
	var parsed: Variant = JSON.parse_string(snapshot_json)
	if not (parsed is Dictionary):
		_append_pty_error("Failed to parse snapshot_ready JSON payload.")
		return
	var snap: Dictionary = parsed
	_apply_snapshot_dict(snap)


func _on_bridge_command_finished(output_json: String) -> void:
	var parsed: Variant = JSON.parse_string(output_json)
	if not (parsed is Dictionary):
		_append_pty_error("Failed to parse command_finished JSON payload.")
		return
	var out: Dictionary = parsed
	var cmd: String = str(out.get("command", ""))
	var exit_code: int = int(out.get("exit_code", -1))
	var screen_text: String = str(out.get("screen_text", ""))

	var exit_col: String = "#36c2cf" if exit_code == 0 else "#ff3b4e"
	var header: String = "[color=#36c2cf]$[/color] [b]%s[/b] [color=%s](exit %d)[/color]\n" % [
		_escape_bbcode(cmd),
		exit_col,
		exit_code,
	]
	pty_output_log.append_text(header)
	if not screen_text.strip_edges().is_empty():
		pty_output_log.append_text("[color=#cfd6e0]%s[/color]\n" % _escape_bbcode(screen_text.strip_edges()))
	else:
		pty_output_log.append_text("[color=#5e6878](no output)[/color]\n")

	# Refresh repository snapshot after every real command execution.
	if is_bridge_active():
		_bridge.call("request_snapshot")


func _on_bridge_error(message: String) -> void:
	_append_pty_error(message)


func _apply_snapshot_dict(snapshot: Dictionary) -> void:
	_last_snapshot = snapshot
	dag_canvas.apply_snapshot(snapshot)

	var head_val: Variant = snapshot.get("head", {})
	var branch_display: String = "DETACHED"
	if head_val is Dictionary:
		var head_dict: Dictionary = head_val
		var mode: String = str(head_dict.get("mode", ""))
		var target: String = str(head_dict.get("target", ""))
		var oid: String = str(head_dict.get("commit_oid", ""))
		if mode == "detached":
			branch_display = "DETACHED@%s" % oid.left(4)
		elif target.begins_with("refs/heads/"):
			branch_display = target.trim_prefix("refs/heads/")
		elif not target.is_empty():
			branch_display = target

	var repo_id: String = str(snapshot.get("repo_id", "yours"))
	active_branch_label.text = branch_display
	terminal_prompt_label.text = "%s:%s $" % [repo_id, branch_display]

	var us: int = int(snapshot.get("parse_and_layout_us", 0))
	var commit_count: int = dag_canvas.get_commit_count()
	timing_badge_label.text = "GIX+LAYOUT: %d us · %d COMMITS" % [us, commit_count]
	dag_header_label.text = "02 // COMMIT TOPOLOGY · REPO: ./%s · HEAD -> %s" % [repo_id.to_upper(), branch_display.to_upper()]

	_rebuild_file_matrix(snapshot)
	_rebuild_assertions(snapshot)


func _rebuild_file_matrix(snapshot: Dictionary) -> void:
	for child: Node in file_matrix_rows.get_children():
		child.queue_free()

	var raw_files: Variant = snapshot.get("files", [])
	var files_arr: Array = raw_files if raw_files is Array else []

	var conflict_count: int = 0
	var dirty_count: int = 0

	for item: Variant in files_arr:
		if not (item is Dictionary):
			continue
		var f: Dictionary = item
		var status: String = str(f.get("status", "clean"))
		if status == "conflicted":
			conflict_count += 1
		elif status != "clean" and status != "ignored":
			dirty_count += 1
		file_matrix_rows.add_child(_create_file_matrix_row(f))

	if files_arr.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "(working tree empty)"
		empty_lbl.add_theme_font_size_override("font_size", 11)
		empty_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		file_matrix_rows.add_child(empty_lbl)

	var repo_state: String = str(snapshot.get("repo_state", "clean"))
	var strip_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), Color("242b35"), 1, 10, 4)
	strip_box.border_width_left = 3
	if conflict_count > 0 or repo_state != "clean":
		strip_box.border_color = FuiThemeBuilder.ACCENT_DANGER
		repo_state_badge.text = ("CONFLICT x%d" % conflict_count) if conflict_count > 0 else repo_state.to_upper()
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
	elif dirty_count > 0:
		strip_box.border_color = FuiThemeBuilder.ACCENT_ACTION
		repo_state_badge.text = "DIRTY x%d" % dirty_count
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	else:
		strip_box.border_color = FuiThemeBuilder.ACCENT_SYSTEM
		repo_state_badge.text = "CLEAN TREE"
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	branch_strip_panel.add_theme_stylebox_override("panel", strip_box)


func _create_file_matrix_row(file_dict: Dictionary) -> Control:
	var path: String = str(file_dict.get("path", ""))
	var in_head: bool = bool(file_dict.get("in_head", false))
	var in_index: bool = bool(file_dict.get("in_index", false))
	var in_workdir: bool = bool(file_dict.get("in_workdir", false))
	var status: String = str(file_dict.get("status", "clean"))

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row_bg: Color = Color("11151b")
	var row_border: Color = Color("1e242d")
	var path_col: Color = Color("d9e0ea")

	if status == "conflicted":
		row_bg = Color("1b1114")
		row_border = Color(FuiThemeBuilder.ACCENT_DANGER, 0.75)
		path_col = Color("fff0f2")
	elif status == "ignored":
		row_bg = Color.TRANSPARENT
		row_border = Color("191e26")
		path_col = Color("4e5866")
	elif status == "clean":
		row_bg = Color.TRANSPARENT
		row_border = Color.TRANSPARENT
		path_col = Color("737e8f")

	panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(row_bg, row_border, 1, 6, 4))

	var hbox := HBoxContainer.new()
	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_theme_constant_override("separation", 4)
	panel.add_child(hbox)

	var path_lbl := Label.new()
	path_lbl.text = path
	path_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	path_lbl.clip_text = true
	path_lbl.add_theme_font_size_override("font_size", 11)
	path_lbl.add_theme_color_override("font_color", path_col)
	hbox.add_child(path_lbl)

	if status == "ignored":
		var ign_lbl := Label.new()
		ign_lbl.text = "IGNORED"
		ign_lbl.add_theme_font_size_override("font_size", 10)
		ign_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		hbox.add_child(ign_lbl)
		return panel

	# WD badge
	var wd_symbol: String = "—"
	var wd_col: Color = Color("363f4d")
	if status == "conflicted":
		wd_symbol = "!"
		wd_col = FuiThemeBuilder.ACCENT_DANGER
	elif status == "modified" or status == "staged_and_modified":
		wd_symbol = "M"
		wd_col = FuiThemeBuilder.ACCENT_ACTION
	elif status == "untracked":
		wd_symbol = "?"
		wd_col = FuiThemeBuilder.ACCENT_ACTION
	elif status == "deleted":
		wd_symbol = "D"
		wd_col = FuiThemeBuilder.ACCENT_DANGER
	elif not in_workdir and in_head:
		wd_symbol = "D"
		wd_col = FuiThemeBuilder.ACCENT_DANGER
	hbox.add_child(_make_zone_cell(wd_symbol, wd_col, 28.0))

	# IDX badge
	var idx_symbol: String = "—"
	var idx_col: Color = Color("363f4d")
	if status == "staged" or status == "staged_and_modified":
		idx_symbol = "+"
		idx_col = FuiThemeBuilder.ACCENT_SYSTEM
	elif status == "conflicted" and in_index:
		idx_symbol = "+"
		idx_col = FuiThemeBuilder.ACCENT_SYSTEM
	hbox.add_child(_make_zone_cell(idx_symbol, idx_col, 28.0))

	# HD badge
	var hd_symbol: String = "■" if in_head else "—"
	var hd_col: Color = Color("cfd6e0") if in_head else Color("363f4d")
	hbox.add_child(_make_zone_cell(hd_symbol, hd_col, 24.0))

	return panel


func _make_zone_cell(symbol: String, color: Color, width: float) -> Label:
	var lbl := Label.new()
	lbl.custom_minimum_size = Vector2(width, 0.0)
	lbl.text = symbol
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.add_theme_font_size_override("font_size", 11)
	lbl.add_theme_color_override("font_color", color)
	return lbl


func _rebuild_assertions(snapshot: Dictionary) -> void:
	for child: Node in assertion_list_vbox.get_children():
		child.queue_free()

	var has_origin_main: bool = false
	var origin_oid: String = ""
	var raw_refs: Variant = snapshot.get("refs", [])
	if raw_refs is Array:
		for item: Variant in raw_refs:
			if item is Dictionary:
				var r: Dictionary = item
				if str(r.get("short_name", "")) == "origin/main":
					has_origin_main = true
					origin_oid = str(r.get("target_oid", ""))

	var head_oid: String = ""
	var head_val: Variant = snapshot.get("head", {})
	if head_val is Dictionary:
		head_oid = str(head_val.get("commit_oid", ""))

	var has_conflict: bool = false
	var raw_files: Variant = snapshot.get("files", [])
	if raw_files is Array:
		for item: Variant in raw_files:
			if item is Dictionary and str(item.get("status", "")) == "conflicted":
				has_conflict = true
				break

	var is_rebased: bool = false
	if has_origin_main and not head_oid.is_empty() and not has_conflict:
		is_rebased = _is_ancestor_in_snapshot(snapshot, origin_oid, head_oid)

	var passed_count: int = (1 if has_origin_main else 0) + (1 if is_rebased else 0)
	assertions_count_label.text = "%d / 2" % passed_count

	assertion_list_vbox.add_child(
		_make_assertion_card(has_origin_main, "已拉取远端 origin/main 提交")
	)
	assertion_list_vbox.add_child(
		_make_assertion_card(is_rebased, "feat/auth 线性变基至 origin/main 且无冲突")
	)


func _is_ancestor_in_snapshot(snapshot: Dictionary, ancestor_oid: String, descendant_oid: String) -> bool:
	if ancestor_oid.is_empty() or descendant_oid.is_empty():
		return false
	if ancestor_oid == descendant_oid:
		return true
	var by_oid: Dictionary[String, Dictionary] = {}
	var raw_commits: Variant = snapshot.get("commits", [])
	if raw_commits is Array:
		for item: Variant in raw_commits:
			if item is Dictionary:
				by_oid[str(item.get("oid", ""))] = item
	var queue: Array[String] = [descendant_oid]
	var visited: Dictionary[String, bool] = {}
	while not queue.is_empty():
		var cur: String = queue.pop_front()
		if visited.has(cur):
			continue
		visited[cur] = true
		if cur == ancestor_oid:
			return true
		if by_oid.has(cur):
			var parents_val: Variant = by_oid[cur].get("parents", [])
			if parents_val is Array:
				for p_val: Variant in parents_val:
					var p_oid: String = str(p_val)
					if not visited.has(p_oid):
						queue.append(p_oid)
	return false


func _make_assertion_card(passed: bool, description: String) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var bg: Color = Color("0f171a") if passed else Color("11151b")
	var border: Color = Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.55) if passed else Color("2d3542")
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(bg, border, 1, 8, 6)
	sb.border_width_left = 3
	sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM if passed else FuiThemeBuilder.ACCENT_ACTION
	panel.add_theme_stylebox_override("panel", sb)

	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	panel.add_child(hbox)

	var mark := Label.new()
	mark.text = "✓" if passed else "□"
	mark.add_theme_font_size_override("font_size", 12)
	mark.add_theme_color_override(
		"font_color",
		FuiThemeBuilder.ACCENT_SYSTEM if passed else FuiThemeBuilder.ACCENT_ACTION
	)
	hbox.add_child(mark)

	var text_lbl := Label.new()
	text_lbl.text = description
	text_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text_lbl.add_theme_font_size_override("font_size", 11)
	text_lbl.add_theme_color_override("font_color", Color("b7d8dc") if passed else FuiThemeBuilder.TEXT_PRIMARY)
	hbox.add_child(text_lbl)
	return panel


func _dispatch_git_command(cmd_line: String) -> void:
	var trimmed: String = cmd_line.strip_edges()
	if trimmed.is_empty():
		return
	if _command_history.is_empty() or _command_history[_command_history.size() - 1] != trimmed:
		_command_history.append(trimmed)
	_history_cursor = _command_history.size()

	_set_pty_expanded(true)
	if is_bridge_active():
		_bridge.call("run_command_async", trimmed)
	else:
		_append_pty_system("[offline preview] $ %s (GitSpireBridge dylib not loaded)" % trimmed)


func _on_terminal_submitted(text: String) -> void:
	var trimmed: String = text.strip_edges()
	terminal_line_edit.clear()
	if trimmed.is_empty():
		return
	_dispatch_git_command(trimmed)


func _on_terminal_run_button_pressed() -> void:
	_on_terminal_submitted(terminal_line_edit.text)
	terminal_line_edit.grab_focus()


func _on_terminal_line_gui_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key_ev: InputEventKey = event
	if not key_ev.pressed:
		return
	if key_ev.keycode == KEY_UP and not _command_history.is_empty():
		_history_cursor = maxi(0, _history_cursor - 1)
		terminal_line_edit.text = _command_history[_history_cursor]
		terminal_line_edit.caret_column = terminal_line_edit.text.length()
		terminal_line_edit.accept_event()
	elif key_ev.keycode == KEY_DOWN and not _command_history.is_empty():
		_history_cursor = mini(_command_history.size(), _history_cursor + 1)
		if _history_cursor < _command_history.size():
			terminal_line_edit.text = _command_history[_history_cursor]
		else:
			terminal_line_edit.clear()
		terminal_line_edit.caret_column = terminal_line_edit.text.length()
		terminal_line_edit.accept_event()


func _on_toggle_pty_pressed() -> void:
	_set_pty_expanded(not _pty_expanded)


func _set_pty_expanded(expanded: bool) -> void:
	_pty_expanded = expanded
	pty_drawer_panel.visible = expanded
	card_dock_panel.visible = not expanded
	toggle_pty_button.text = "[ ` ] 收起 PTY ▾" if expanded else "[ ` ] 展开 PTY ▴"
	terminal_status_dot.color = FuiThemeBuilder.ACCENT_SYSTEM if expanded else FuiThemeBuilder.ACCENT_ACTION


func _on_cli_mode_toggled(toggled_on: bool) -> void:
	_set_pty_expanded(toggled_on)


func _on_xray_toggled(toggled_on: bool) -> void:
	_append_pty_system("X-RAY plumbing overlay: %s (Phase 3 target)" % ("ON" if toggled_on else "OFF"))


func _on_undo_pressed() -> void:
	_dispatch_git_command("git reflog -n 5")


func _on_map_pressed() -> void:
	_append_pty_system("Spire Map screen queued for Phase 2.")


func _on_deck_pressed() -> void:
	_append_pty_system("Deck viewer modal queued for Phase 1.")


func _on_end_turn_pressed() -> void:
	dag_canvas.clear_preview()
	_preview_card_active = false
	_append_pty_system("END PHASE signaled — turn loop activates in Phase 1.")


func _on_placeholder_card_pressed(preset_cmd: String, is_rebase_preview: bool) -> void:
	if is_rebase_preview:
		if _preview_card_active:
			dag_canvas.clear_preview()
			_preview_card_active = false
		else:
			_trigger_demo_rebase_preview()
			_preview_card_active = true
	if not preset_cmd.is_empty():
		terminal_line_edit.text = preset_cmd
		terminal_line_edit.caret_column = preset_cmd.length()
		terminal_line_edit.grab_focus()


func _trigger_demo_rebase_preview() -> void:
	var target_oid: String = ""
	var raw_refs: Variant = _last_snapshot.get("refs", [])
	if raw_refs is Array:
		for item: Variant in raw_refs:
			if item is Dictionary and str(item.get("short_name", "")) == "origin/main":
				target_oid = str(item.get("target_oid", ""))
				break
	if target_oid.is_empty():
		return

	var replay_oids: Array[String] = []
	var head_val: Variant = _last_snapshot.get("head", {})
	var head_oid: String = str(head_val.get("commit_oid", "")) if head_val is Dictionary else ""
	var raw_commits: Variant = _last_snapshot.get("commits", [])
	if raw_commits is Array:
		for item: Variant in raw_commits:
			if item is Dictionary:
				var c: Dictionary = item
				var oid: String = str(c.get("oid", ""))
				if not bool(c.get("is_dangling", false)) and int(c.get("lane", 0)) == 2:
					replay_oids.append(oid)
	if replay_oids.is_empty() and not head_oid.is_empty():
		replay_oids.append(head_oid)
	dag_canvas.set_rebase_preview(target_oid, replay_oids)


func _on_commit_selected(oid: String, short_oid: String) -> void:
	_append_pty_system("Selected commit %s (%s)" % [short_oid, oid.left(12)])


func _on_commit_hash_requested(short_oid: String) -> void:
	var cur: String = terminal_line_edit.text
	var separator: String = "" if (cur.is_empty() or cur.ends_with(" ")) else " "
	terminal_line_edit.text = cur + separator + short_oid
	terminal_line_edit.caret_column = terminal_line_edit.text.length()
	terminal_line_edit.grab_focus()


func _append_pty_system(msg: String) -> void:
	pty_output_log.append_text("[color=#5e6878]// %s[/color]\n" % _escape_bbcode(msg))


func _append_pty_error(msg: String) -> void:
	_set_pty_expanded(true)
	pty_output_log.append_text("[color=#ff3b4e][ERROR] %s[/color]\n" % _escape_bbcode(msg))


func _escape_bbcode(text: String) -> String:
	return text.replace("[", "[lb]")


func _build_fallback_demo_snapshot() -> Dictionary:
	return {
		"repo_id": "yours",
		"head": {
			"mode": "symbolic",
			"target": "refs/heads/feat/auth",
			"commit_oid": "a3f2000000000000000000000000000000000000",
		},
		"repo_state": "clean",
		"lane_labels": ["origin/main", "main", "feat/auth", "reflog"],
		"parse_and_layout_us": 420,
		"commits": [
			{
				"oid": "1a0b000000000000000000000000000000000000",
				"short_oid": "1a0b",
				"parents": [],
				"summary": "init",
				"author": "Git Spire",
				"timestamp": 1700000000,
				"is_dangling": false,
				"lane": 1,
				"column": 0,
				"x": 168.0,
				"y": 234.0,
			},
			{
				"oid": "4c8e000000000000000000000000000000000000",
				"short_oid": "4c8e",
				"parents": ["1a0b000000000000000000000000000000000000"],
				"summary": "v1.0",
				"author": "Git Spire",
				"timestamp": 1700000060,
				"is_dangling": false,
				"lane": 1,
				"column": 1,
				"x": 308.0,
				"y": 234.0,
			},
			{
				"oid": "7d10000000000000000000000000000000000000",
				"short_oid": "7d10",
				"parents": ["4c8e000000000000000000000000000000000000"],
				"summary": "router fix",
				"author": "AI Origin",
				"timestamp": 1700000120,
				"is_dangling": false,
				"lane": 1,
				"column": 2,
				"x": 448.0,
				"y": 234.0,
			},
			{
				"oid": "e82f000000000000000000000000000000000000",
				"short_oid": "e82f",
				"parents": ["7d10000000000000000000000000000000000000"],
				"summary": "urgent hotfix",
				"author": "AI Origin",
				"timestamp": 1700000180,
				"is_dangling": false,
				"lane": 0,
				"column": 3,
				"x": 588.0,
				"y": 130.0,
			},
			{
				"oid": "b92a000000000000000000000000000000000000",
				"short_oid": "b92a",
				"parents": ["4c8e000000000000000000000000000000000000"],
				"summary": "add oauth",
				"author": "Player",
				"timestamp": 1700000140,
				"is_dangling": false,
				"lane": 2,
				"column": 2,
				"x": 448.0,
				"y": 338.0,
			},
			{
				"oid": "a3f2000000000000000000000000000000000000",
				"short_oid": "a3f2",
				"parents": ["b92a000000000000000000000000000000000000"],
				"summary": "token guard",
				"author": "Player",
				"timestamp": 1700000200,
				"is_dangling": false,
				"lane": 2,
				"column": 3,
				"x": 588.0,
				"y": 338.0,
			},
			{
				"oid": "9c4e000000000000000000000000000000000000",
				"short_oid": "9c4e",
				"parents": ["4c8e000000000000000000000000000000000000"],
				"summary": "abandoned attempt",
				"author": "Player",
				"timestamp": 1700000100,
				"is_dangling": true,
				"lane": 3,
				"column": 2,
				"x": 448.0,
				"y": 442.0,
			},
		],
		"refs": [
			{
				"full_name": "refs/remotes/origin/main",
				"short_name": "origin/main",
				"kind": "remote_branch",
				"target_oid": "e82f000000000000000000000000000000000000",
			},
			{
				"full_name": "refs/heads/main",
				"short_name": "main",
				"kind": "local_branch",
				"target_oid": "7d10000000000000000000000000000000000000",
			},
			{
				"full_name": "refs/heads/feat/auth",
				"short_name": "feat/auth",
				"kind": "local_branch",
				"target_oid": "a3f2000000000000000000000000000000000000",
			},
		],
		"files": [
			{"path": "auth.ts", "in_head": true, "in_index": true, "in_workdir": true, "status": "conflicted", "added": 14, "removed": 3},
			{"path": "ui.ts", "in_head": true, "in_index": false, "in_workdir": true, "status": "modified", "added": 6, "removed": 1},
			{"path": "router.ts", "in_head": true, "in_index": false, "in_workdir": true, "status": "clean", "added": 0, "removed": 0},
			{"path": "config.toml", "in_head": true, "in_index": false, "in_workdir": true, "status": "clean", "added": 0, "removed": 0},
			{"path": "debug.log", "in_head": false, "in_index": false, "in_workdir": true, "status": "ignored", "added": 0, "removed": 0},
		],
	}
