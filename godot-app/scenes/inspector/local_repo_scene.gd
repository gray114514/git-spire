class_name LocalRepoScene
extends Control

## Phase 3 Read-Only Local Git Repository Inspector.
## Lets players open ANY real Git repository on their machine in strictly read-only mode
## (`gix::open`, zero writes, zero mutations) to view its deterministic swimlane DAG
## and X-Ray Commit -> Tree -> Blob deduplication graph. Zero idle `_process()` loops.

signal back_requested()
signal repo_load_requested(repo_path: String)

const DEFAULT_MAX_COMMITS: int = 40

@onready var top_bar_panel: PanelContainer = %TopBarPanel
@onready var header_index_label: Label = %HeaderIndexLabel
@onready var read_only_badge_label: Label = %ReadOnlyBadgeLabel
@onready var repo_path_line_edit: LineEdit = %RepoPathLineEdit
@onready var load_repo_button: Button = %LoadRepoButton
@onready var xray_toggle_button: Button = %XRayToggleButton
@onready var back_to_title_button: Button = %BackToTitleButton
@onready var canvas_mode_label: Label = %CanvasModeLabel
@onready var perf_telemetry_label: Label = %PerfTelemetryLabel
@onready var dag_canvas: DagCanvas = %DagCanvas
@onready var xray_canvas: XRayCanvas = %XRayCanvas
@onready var right_index_label: Label = %RightIndexLabel
@onready var status_banner_panel: PanelContainer = %StatusBannerPanel
@onready var repo_name_label: Label = %RepoNameLabel
@onready var repo_summary_label: Label = %RepoSummaryLabel
@onready var selected_commit_panel: PanelContainer = %SelectedCommitPanel
@onready var selected_header_label: Label = %SelectedHeaderLabel
@onready var commit_oid_label: Label = %CommitOidLabel
@onready var commit_author_label: Label = %CommitAuthorLabel
@onready var commit_summary_label: Label = %CommitSummaryLabel
@onready var refs_title_label: Label = %RefsTitleLabel
@onready var refs_list_vbox: VBoxContainer = %RefsListVBox
@onready var footer_hint_label: Label = %FooterHintLabel

var _snapshot: Dictionary = {}
var _xray_graph: Dictionary = {}
var _commits_by_oid: Dictionary[String, Dictionary] = {}
var _xray_mode: bool = false
var _bridge: Node = null
var _using_director_bridge: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_connect_signals()

	var default_repo: String = _detect_default_repo_path()
	repo_path_line_edit.text = default_repo

	_bind_bridge()
	if not default_repo.is_empty():
		load_local_repo(default_repo)
	else:
		_load_fallback_preview()

	repo_path_line_edit.grab_focus()


func _exit_tree() -> void:
	if _using_director_bridge:
		var director: Node = _get_game_director()
		if director != null:
			if director.has_signal(&"local_repo_updated") and director.is_connected(&"local_repo_updated", apply_local_repo_data):
				director.disconnect(&"local_repo_updated", apply_local_repo_data)
			if director.has_signal(&"bridge_error_received") and director.is_connected(&"bridge_error_received", _on_bridge_error):
				director.disconnect(&"bridge_error_received", _on_bridge_error)


func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key_ev: InputEventKey = event
		if key_ev.pressed and not key_ev.echo and key_ev.keycode == KEY_ESCAPE:
			_on_back_pressed()
			get_viewport().set_input_as_handled()


func get_dag_canvas() -> DagCanvas:
	return dag_canvas


func get_xray_canvas() -> XRayCanvas:
	return xray_canvas


func is_xray_mode() -> bool:
	return _xray_mode


func set_xray_mode(enabled: bool) -> void:
	_xray_mode = enabled
	xray_toggle_button.set_pressed_no_signal(enabled)
	dag_canvas.visible = not enabled
	xray_canvas.visible = enabled
	_refresh_mode_header()


func load_local_repo(repo_path: String) -> bool:
	var trimmed: String = repo_path.strip_edges()
	if trimmed.is_empty():
		repo_name_label.text = "ERROR · 路径为空"
		return false

	repo_path_line_edit.text = trimmed
	repo_load_requested.emit(trimmed)

	var director: Node = _get_game_director()
	if director != null and director.has_method(&"inspect_local_repo_readonly"):
		var started: bool = bool(director.call("inspect_local_repo_readonly", trimmed, DEFAULT_MAX_COMMITS))
		if started:
			repo_name_label.text = "READING // %s" % trimmed.get_file()
			return true

	if _bridge != null and _bridge.has_method(&"inspect_local_repo_readonly"):
		var ok: bool = bool(_bridge.call("inspect_local_repo_readonly", trimmed, DEFAULT_MAX_COMMITS))
		if ok:
			repo_name_label.text = "READING // %s" % trimmed.get_file()
			return true

	_load_fallback_preview()
	return false


func apply_local_repo_data(snapshot: Dictionary, xray: Dictionary) -> void:
	_snapshot = snapshot
	_xray_graph = xray
	_commits_by_oid.clear()

	var raw_commits: Variant = snapshot.get("commits", [])
	if raw_commits is Array:
		for item: Variant in raw_commits:
			if item is Dictionary:
				var c: Dictionary = item
				var oid: String = str(c.get("oid", ""))
				if not oid.is_empty():
					_commits_by_oid[oid] = c

	dag_canvas.apply_snapshot(snapshot)
	xray_canvas.load_xray_graph(xray)

	var repo_id: String = str(snapshot.get("repo_id", "local-repo"))
	var head_val: Variant = snapshot.get("head", {})
	var head_label: String = "DETACHED"
	var head_oid: String = ""
	if head_val is Dictionary:
		var hd: Dictionary = head_val as Dictionary
		head_oid = str(hd.get("commit_oid", ""))
		var target: String = str(hd.get("target", ""))
		if target.begins_with("refs/heads/"):
			head_label = target.trim_prefix("refs/heads/")
		elif not target.is_empty():
			head_label = target
		elif not head_oid.is_empty():
			head_label = "DETACHED@%s" % head_oid.left(7)

	var refs_val: Variant = snapshot.get("refs", [])
	var ref_count: int = (refs_val as Array).size() if refs_val is Array else 0
	var parse_us: int = int(snapshot.get("parse_and_layout_us", 0))
	var xray_us: int = int(xray.get("parse_us", 0))
	var xray_counts: Dictionary = xray_canvas.get_counts()

	repo_name_label.text = "REPO // %s" % repo_id
	repo_summary_label.text = "HEAD: %s · %d COMMITS · %d REFS · %d BLOBS" % [
		head_label,
		_commits_by_oid.size(),
		ref_count,
		int(xray_counts.get("blobs", 0)),
	]
	perf_telemetry_label.text = "GIX+LAYOUT: %d us · X-RAY: %d us" % [parse_us, xray_us]
	_refresh_mode_header()
	_rebuild_refs_list(refs_val as Array if refs_val is Array else [])

	if not head_oid.is_empty() and _commits_by_oid.has(head_oid):
		_inspect_commit_oid(head_oid)
	elif not _commits_by_oid.is_empty():
		var first_key: String = str(_commits_by_oid.keys()[0])
		_inspect_commit_oid(first_key)


func _connect_signals() -> void:
	load_repo_button.pressed.connect(_on_load_pressed)
	repo_path_line_edit.text_submitted.connect(func(_t: String) -> void: _on_load_pressed())
	xray_toggle_button.toggled.connect(_on_xray_toggled)
	back_to_title_button.pressed.connect(_on_back_pressed)
	dag_canvas.commit_selected.connect(_on_dag_commit_selected)
	xray_canvas.object_selected.connect(_on_xray_object_selected)


func _bind_bridge() -> void:
	var director: Node = _get_game_director()
	if director != null:
		_using_director_bridge = true
		_bridge = director.call("ensure_bridge") as Node
		if director.has_signal(&"local_repo_updated"):
			director.connect(&"local_repo_updated", apply_local_repo_data)
		if director.has_signal(&"bridge_error_received"):
			director.connect(&"bridge_error_received", _on_bridge_error)
		return

	if ClassDB.class_exists(&"GitSpireBridge"):
		var inst: Variant = ClassDB.instantiate(&"GitSpireBridge")
		if inst is Node:
			_bridge = inst as Node
			_bridge.name = "InspectorGitSpireBridge"
			add_child(_bridge)
			if _bridge.has_signal(&"local_repo_ready"):
				_bridge.connect(&"local_repo_ready", _on_local_bridge_ready)
			if _bridge.has_signal(&"bridge_error"):
				_bridge.connect(&"bridge_error", _on_bridge_error)


func _on_local_bridge_ready(snapshot_json: String, xray_json: String) -> void:
	var snap_parsed: Variant = JSON.parse_string(snapshot_json)
	var xray_parsed: Variant = JSON.parse_string(xray_json)
	if snap_parsed is Dictionary and xray_parsed is Dictionary:
		apply_local_repo_data(snap_parsed as Dictionary, xray_parsed as Dictionary)


func _on_bridge_error(message: String) -> void:
	repo_name_label.text = "INSPECTOR ERROR"
	repo_summary_label.text = message


func _on_load_pressed() -> void:
	_play_sfx(&"play_ui_click")
	load_local_repo(repo_path_line_edit.text)


func _on_xray_toggled(toggled_on: bool) -> void:
	_play_sfx(&"play_ui_click")
	set_xray_mode(toggled_on)


func _on_back_pressed() -> void:
	_play_sfx(&"play_ui_click")
	back_requested.emit()
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"goto_title"):
		director.call("goto_title")


func _on_dag_commit_selected(oid: String, _short_oid: String) -> void:
	_inspect_commit_oid(oid)


func _inspect_commit_oid(oid: String) -> void:
	var c: Dictionary = _commits_by_oid.get(oid, {})
	if c.is_empty():
		return
	selected_header_label.text = "COMMIT OBJECT // READ-ONLY"
	commit_oid_label.text = "OID: %s" % oid
	commit_author_label.text = "AUTHOR: %s" % str(c.get("author", "unknown"))
	var parents_val: Variant = c.get("parents", [])
	var parent_count: int = (parents_val as Array).size() if parents_val is Array else 0
	commit_summary_label.text = "%s\n[parents: %d · lane: %d · col: %d]" % [
		str(c.get("summary", "(no summary)")),
		parent_count,
		int(c.get("lane", 0)),
		int(c.get("column", 0)),
	]


func _on_xray_object_selected(obj_node: Dictionary) -> void:
	var kind: String = str(obj_node.get("kind", "object")).to_upper()
	var oid: String = str(obj_node.get("oid", ""))
	var data: Dictionary = obj_node.get("data", {})
	selected_header_label.text = "X-RAY %s OBJECT" % kind
	commit_oid_label.text = "SHA-1: %s" % oid
	match kind:
		"COMMIT":
			commit_author_label.text = "TREE: %s" % str(data.get("tree_oid", "")).left(12)
			commit_summary_label.text = str(data.get("summary", ""))
		"TREE":
			var entries_val: Variant = data.get("entries", [])
			var count: int = (entries_val as Array).size() if entries_val is Array else 0
			commit_author_label.text = "TREE ENTRIES: %d" % count
			var lines: PackedStringArray = PackedStringArray()
			if entries_val is Array:
				for item: Variant in entries_val:
					if item is Dictionary:
						var e: Dictionary = item
						lines.append("%s  %s" % [str(e.get("mode", "100644")), str(e.get("name", ""))])
					if lines.size() >= 6:
						break
			commit_summary_label.text = "\n".join(lines) if not lines.is_empty() else "(empty tree)"
		_:
			commit_author_label.text = "SIZE: %d B · DEDUP ×%d" % [
				int(data.get("size", 0)),
				int(data.get("ref_count", 1)),
			]
			commit_summary_label.text = str(data.get("preview_line", "(binary or empty blob)"))


func _rebuild_refs_list(refs: Array) -> void:
	for child: Node in refs_list_vbox.get_children():
		child.queue_free()
	if refs.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "(no refs detected)"
		empty_lbl.add_theme_font_size_override("font_size", 11)
		empty_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		refs_list_vbox.add_child(empty_lbl)
		return

	for item: Variant in refs:
		if not (item is Dictionary):
			continue
		var r: Dictionary = item
		var kind: String = str(r.get("kind", "local_branch"))
		var sname: String = str(r.get("short_name", ""))
		var target_oid: String = str(r.get("target_oid", ""))
		var accent: Color = FuiThemeBuilder.ACCENT_DANGER if kind == "remote_branch" else (
			FuiThemeBuilder.ACCENT_SYSTEM if kind == "tag" else FuiThemeBuilder.TEXT_PRIMARY
		)

		var row := PanelContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_DEFAULT, 1, 8, 4)
		sb.border_width_left = 3
		sb.border_color = accent
		row.add_theme_stylebox_override("panel", sb)

		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 6)
		row.add_child(hbox)

		var name_btn := Button.new()
		name_btn.flat = true
		name_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		name_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_btn.clip_text = true
		name_btn.text = sname
		name_btn.add_theme_font_size_override("font_size", 11)
		name_btn.add_theme_color_override("font_color", accent)
		name_btn.pressed.connect(_inspect_commit_oid.bind(target_oid))
		hbox.add_child(name_btn)

		var oid_lbl := Label.new()
		oid_lbl.text = target_oid.left(7)
		oid_lbl.add_theme_font_size_override("font_size", 10)
		oid_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		hbox.add_child(oid_lbl)

		refs_list_vbox.add_child(row)


func _refresh_mode_header() -> void:
	if _xray_mode:
		canvas_mode_label.text = "01 // X-RAY PLUMBING GRAPH · COMMIT → TREE → DEDUPLICATED BLOBS"
	else:
		canvas_mode_label.text = "01 // SWIMLANE DAG · ZERO-FORK GIX READ-ONLY SNAPSHOT"


func _detect_default_repo_path() -> String:
	var project_root: String = ProjectSettings.globalize_path("res://").simplify_path()
	var candidate: String = project_root.get_base_dir()
	if DirAccess.dir_exists_absolute(candidate.path_join(".git")):
		return candidate
	if DirAccess.dir_exists_absolute(project_root.path_join(".git")):
		return project_root
	return candidate


func _load_fallback_preview() -> void:
	var snap: Dictionary = {
		"repo_id": "git-spire (preview)",
		"head": {"mode": "symbolic", "target": "refs/heads/main", "commit_oid": "c3000000"},
		"repo_state": "clean",
		"lane_labels": ["main"],
		"parse_and_layout_us": 240,
		"commits": [
			{"oid": "c1000000", "short_oid": "c100", "parents": [], "summary": "init workspace", "author": "Git Spire", "timestamp": 100, "is_dangling": false, "lane": 0, "column": 0, "x": 168.0, "y": 130.0},
			{"oid": "c2000000", "short_oid": "c200", "parents": ["c1000000"], "summary": "feat: rust gix core", "author": "Git Spire", "timestamp": 200, "is_dangling": false, "lane": 0, "column": 1, "x": 308.0, "y": 130.0},
			{"oid": "c3000000", "short_oid": "c300", "parents": ["c2000000"], "summary": "feat: phase 3 inspector", "author": "Git Spire", "timestamp": 300, "is_dangling": false, "lane": 0, "column": 2, "x": 448.0, "y": 130.0},
		],
		"refs": [
			{"full_name": "refs/heads/main", "short_name": "main", "kind": "local_branch", "target_oid": "c3000000"},
		],
		"files": [],
	}
	var xray: Dictionary = {
		"parse_us": 120,
		"commits": [
			{"oid": "c3000000", "short_oid": "c300", "summary": "feat: phase 3 inspector", "tree_oid": "t3000000", "is_head": true},
			{"oid": "c2000000", "short_oid": "c200", "summary": "feat: rust gix core", "tree_oid": "t2000000", "is_head": false},
		],
		"trees": [
			{"oid": "t3000000", "short_oid": "t300", "entries": [{"name": "README.md", "mode": "100644", "target_oid": "b1000000", "kind": "blob"}]},
			{"oid": "t2000000", "short_oid": "t200", "entries": [{"name": "README.md", "mode": "100644", "target_oid": "b1000000", "kind": "blob"}]},
		],
		"blobs": [
			{"oid": "b1000000", "short_oid": "b100", "size": 512, "preview_line": "# Git Spire", "ref_count": 2},
		],
	}
	apply_local_repo_data(snap, xray)


func _apply_fui_styling() -> void:
	top_bar_panel.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, Color.TRANSPARENT, 0, 14, 8))
	header_index_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	read_only_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	canvas_mode_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	perf_telemetry_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	right_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	refs_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	footer_hint_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	var status_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), FuiThemeBuilder.BORDER_DEFAULT, 1, 10, 8)
	status_sb.border_width_left = 3
	status_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	status_banner_panel.add_theme_stylebox_override("panel", status_sb)
	repo_summary_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)

	var sel_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), FuiThemeBuilder.BORDER_DEFAULT, 1, 10, 8)
	sel_sb.border_width_left = 3
	sel_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	selected_commit_panel.add_theme_stylebox_override("panel", sel_sb)
	selected_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	commit_oid_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	commit_author_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)

	load_repo_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	load_repo_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	load_repo_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	load_repo_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	xray_toggle_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("101b20"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 10, 6))
	xray_toggle_button.add_theme_stylebox_override("pressed", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM))
	xray_toggle_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	xray_toggle_button.add_theme_color_override("font_pressed_color", FuiThemeBuilder.BG_CANVAS)


func _get_game_director() -> Node:
	return get_tree().root.get_node_or_null("GameDirector") if is_inside_tree() else null


func _play_sfx(method: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method):
		am.call(method)
