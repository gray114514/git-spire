class_name BattleScene
extends Control

## Phase 1 Git Spire Tactical Battle Console matching docs/art-direction-brief.md,
## docs/git-spire-mockup-v3.svg, docs/git-spire-pty-v3.svg, and docs/git-spire-conflict-v3.svg.
## Binds to Rust GDExtension `GitSpireBridge` (Phase 1 BattleEngine + real PTY + gix snapshots)
## with graceful fallback to Phase 0 / demo dictionaries when symbols are absent.
## Zero OS.execute calls; zero idle _process() polling.

const CONFLICT_MODAL_SCENE: PackedScene = preload("res://scenes/workbench/conflict_resolver_modal.tscn")
const HUNK_STAGER_SCENE: PackedScene = preload("res://scenes/workbench/hunk_stager_modal.tscn")
const REBASE_EDITOR_SCENE: PackedScene = preload("res://scenes/workbench/rebase_editor_modal.tscn")
const XRAY_OVERLAY_SCENE: PackedScene = preload("res://scenes/xray/xray_overlay.tscn")
const TUTORIAL_BRIEFING_SCENE: PackedScene = preload("res://scenes/workbench/tutorial_briefing_modal.tscn")
const GITIGNORE_MODAL_SCENE: PackedScene = preload("res://scenes/workbench/gitignore_modal.tscn")
const GLITCH_SHADER: Shader = preload("res://shaders/conflict_glitch.gdshader")
const DEFAULT_ENCOUNTER_ID: String = "act2_hotfix_beast"
const DEFAULT_SEED: int = 20261202

const RELIC_GLYPHS: Dictionary[String, String] = {
	".gitignore": "⊘",
	"rerere": "↻",
	"reflog_watch": "◷",
	"pre_commit_shield": "⛨",
	"alias_feather": "⚡",
	"bisect_compass": "⌖",
	"stash_pouch": "▤",
	"commit_template": "≡",
	"gpg_seal": "◈",
}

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
@onready var file_counter_strip: HBoxContainer = %FileCounterStrip
@onready var file_matrix_rows: VBoxContainer = %FileMatrixRows
@onready var matrix_legend_label: Label = %MatrixLegendLabel
@onready var conflict_cta_button: Button = %ConflictCtaButton
@onready var rebase_continue_button: Button = %RebaseContinueButton
@onready var inspect_diff_button: Button = %InspectDiffButton
@onready var inspect_log_button: Button = %InspectLogButton
@onready var inspect_status_button: Button = %InspectStatusButton

@onready var dag_header_label: Label = %DagHeaderLabel
@onready var timing_badge_label: Label = %TimingBadgeLabel
@onready var dag_canvas: DagCanvas = %DagCanvas
@onready var mission_guide_bar: PanelContainer = %MissionGuideBar
@onready var mission_headline_label: Label = %MissionHeadlineLabel
@onready var mission_detail_label: Label = %MissionDetailLabel
@onready var tutorial_briefing_button: Button = %TutorialBriefingButton
@onready var mission_guide_toggle_button: Button = %MissionGuideToggleButton
@onready var mission_cheat_sheet_panel: PanelContainer = %MissionCheatSheetPanel
@onready var action_toast_panel: PanelContainer = %ActionToastPanel
@onready var action_toast_label: Label = %ActionToastLabel
@onready var bisect_action_strip: PanelContainer = %BisectActionStrip
@onready var bisect_status_label: Label = %BisectStatusLabel
@onready var bisect_good_button: Button = %BisectGoodButton
@onready var bisect_bad_button: Button = %BisectBadButton
@onready var bisect_reset_button: Button = %BisectResetButton

@onready var adversary_index_label: Label = %AdversaryIndexLabel
@onready var intent_panel: PanelContainer = %IntentPanel
@onready var intent_title_label: Label = %IntentTitleLabel
@onready var intent_damage_label: Label = %IntentDamageLabel
@onready var intent_body_label: Label = %IntentBodyLabel
@onready var intent_target_label: Label = %IntentTargetLabel
@onready var boss_emblem: BossEmblem = %BossEmblem
@onready var boss_title_label: Label = %BossTitleLabel
@onready var boss_sub_label: Label = %BossSubLabel
@onready var boss_comms_label: Label = %BossCommsLabel
@onready var puzzle_origin_panel: PanelContainer = %PuzzleOriginPanel
@onready var puzzle_origin_header_label: Label = %PuzzleOriginHeaderLabel
@onready var puzzle_origin_value_label: Label = %PuzzleOriginValueLabel
@onready var branch_protection_panel: PanelContainer = %BranchProtectionPanel
@onready var branch_protection_header_label: Label = %BranchProtectionHeaderLabel
@onready var branch_protection_list_vbox: VBoxContainer = %BranchProtectionListVBox
@onready var trap_alert_panel: PanelContainer = %TrapAlertPanel
@onready var trap_alert_title_label: Label = %TrapAlertTitleLabel
@onready var trap_alert_explanation_label: Label = %TrapAlertExplanationLabel
@onready var trap_alert_fix_label: Label = %TrapAlertFixLabel
@onready var trap_undo_button: Button = %TrapUndoButton
@onready var assertions_title_label: Label = %AssertionsTitleLabel
@onready var assertions_count_label: Label = %AssertionsCountLabel
@onready var assertion_list_vbox: VBoxContainer = %AssertionListVBox

@onready var bottom_cockpit_panel: PanelContainer = %BottomCockpitPanel
@onready var ap_module_panel: PanelContainer = %ApModulePanel
@onready var ap_vbox: VBoxContainer = %ApVBox
@onready var ap_header_label: Label = %ApHeaderLabel
@onready var ap_value_label: Label = %ApValueLabel
@onready var ap_bars_hbox: HBoxContainer = %ApBarsHBox
@onready var cli_badge_label: Label = %CliBadgeLabel
@onready var pile_summary_label: Label = %PileSummaryLabel
@onready var puzzle_telemetry_vbox: VBoxContainer = %PuzzleTelemetryVBox
@onready var puzzle_steps_header_label: Label = %PuzzleStepsHeaderLabel
@onready var puzzle_steps_value_label: Label = %PuzzleStepsValueLabel
@onready var puzzle_star_preview_label: Label = %PuzzleStarPreviewLabel
@onready var puzzle_undo_button: Button = %PuzzleUndoButton
@onready var puzzle_reset_left_button: Button = %PuzzleResetLeftButton
@onready var center_deck_area: Control = %CenterDeckArea
@onready var card_hand: CardHand = %CardHand
@onready var pty_drawer: PtyDrawer = %PtyDrawer
@onready var end_turn_button: Button = %EndTurnButton
@onready var puzzle_actions_vbox: VBoxContainer = %PuzzleActionsVBox
@onready var puzzle_briefing_button: Button = %PuzzleBriefingButton
@onready var puzzle_reset_right_button: Button = %PuzzleResetRightButton
@onready var puzzle_pty_button: Button = %PuzzlePtyButton

@onready var terminal_input_bar: PanelContainer = %TerminalInputBar
@onready var terminal_status_dot: ColorRect = %TerminalStatusDot
@onready var terminal_prompt_label: Label = %TerminalPromptLabel
@onready var terminal_line_edit: LineEdit = %TerminalLineEdit
@onready var terminal_run_button: Button = %TerminalRunButton
@onready var toggle_pty_button: Button = %TogglePtyButton

@onready var aiming_overlay: AimingOverlay = %AimingOverlay
@onready var outcome_overlay: PanelContainer = %OutcomeOverlay
@onready var outcome_banner_panel: PanelContainer = %OutcomeBannerPanel
@onready var outcome_index_label: Label = %OutcomeIndexLabel
@onready var outcome_title_label: Label = %OutcomeTitleLabel
@onready var outcome_stars_label: Label = %OutcomeStarsLabel
@onready var outcome_stats_label: Label = %OutcomeStatsLabel
@onready var outcome_cli_badge: Label = %OutcomeCliBadge
@onready var outcome_case_story_panel: PanelContainer = %OutcomeCaseStoryPanel
@onready var outcome_case_header_label: Label = %OutcomeCaseHeaderLabel
@onready var outcome_case_origin_label: Label = %OutcomeCaseOriginLabel
@onready var outcome_case_body_label: Label = %OutcomeCaseBodyLabel
@onready var outcome_case_source_label: Label = %OutcomeCaseSourceLabel
@onready var outcome_archive_button: Button = %OutcomeArchiveButton
@onready var restart_encounter_button: Button = %RestartEncounterButton

var _bridge: Node = null
var _bridge_connected: bool = false
var _phase1_bridge_active: bool = false
var _last_snapshot: Dictionary = {}
var _last_battle_state: Dictionary = {}
var _command_history: Array[String] = []
var _history_cursor: int = 0
var _pty_expanded: bool = false

# Active card dragging / aiming state
var _dragging_card: CardView = null
var _locked_target_oid: String = ""
var _locked_target_ref: String = ""
var _last_preview_valid: bool = false
var _pre_drag_terminal_text: String = ""
var _suppress_cli_preview: bool = false

# Click-to-target & direct file-row drag targeting state
var _pending_target_card: CardView = null
var _file_row_controls: Dictionary[String, Control] = {}
var _file_bucket_rows: Array[Dictionary] = [] # [{ "panel": PanelContainer, "path": String, "bucket": String, "file_dict": Dictionary }]
var _file_row_data: Dictionary[String, Dictionary] = {}
var _file_bucket_counts: Dictionary[String, int] = {"conflict": 0, "wd": 0, "idx": 0, "head": 0, "ignored": 0}
var _hovered_drag_file_path: String = ""
var _hovered_drag_bucket: String = ""
var _last_guidance: Dictionary = {}
# Floating non-blocking action toast tween state (bracketed by FrameRateGuard)
var _toast_tween: Tween = null
var _toast_activity: bool = false

# Conflict / Hunk / Rebase / X-Ray modal tracking
var _active_conflict_modal: ConflictResolverModal = null
var _active_hunk_modal: HunkStagerModal = null
var _active_rebase_modal: RebaseEditorModal = null
var _active_xray_overlay: XRayOverlay = null
var _active_tutorial_briefing: TutorialBriefingModal = null
var _active_gitignore_modal: GitignoreModal = null
var _last_briefed_lesson_key: String = ""
var _current_tutorial_meta: Dictionary = {}
var _current_puzzle_meta: Dictionary = {}
var _is_tool_dock_mode: bool = false
var _recorded_puzzle_clear_key: String = ""
var skip_auto_briefing: bool = false
var _pending_hunk_ap_cost: int = 1
var _pending_rebase_ap_cost: int = 2
var _first_conflicted_path: String = ""
var _had_conflicts_last_snapshot: bool = false
var _last_outcome_announced: String = "ongoing"
var _current_seed: int = DEFAULT_SEED
var _using_director_bridge: bool = false

# 120ms screen-space conflict glitch overlay (strictly 0.0 idle; zero _process)
var _glitch_rect: ColorRect = null
var _glitch_mat: ShaderMaterial = null
var _glitch_tween: Tween = null
var _glitch_activity: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = FuiThemeBuilder.build_theme()

	_apply_fui_styling()
	_setup_conflict_glitch_overlay()
	_connect_ui_signals()
	_set_pty_expanded(false)
	outcome_overlay.visible = false

	var director: Node = _get_game_director()
	if director != null and bool(director.call("is_battle_managed")):
		_bind_director_bridge(director)
	elif ClassDB.class_exists(&"GitSpireBridge"):
		_init_rust_bridge()
	else:
		_load_fallback_demo_mode("GitSpireBridge dylib not loaded — rendering fallback Act 2 demo state.")

	# Guarantee non-null initial focus without trapping keyboard shortcuts in TerminalLineEdit
	# (unless explicitly running in Pure CLI mode).
	_apply_initial_battle_focus()


func _exit_tree() -> void:
	_stop_glitch_tween()
	_stop_toast_tween()
	if _using_director_bridge:
		var director: Node = _get_game_director()
		if director != null:
			_disconnect_director_signals(director)


func _unhandled_input(event: InputEvent) -> void:
	if _pending_target_card != null and event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT:
			_cancel_pending_target_mode(true)
			get_viewport().set_input_as_handled()
func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key_event: InputEventKey = event
	if not key_event.pressed or key_event.echo:
		return

	# Do not steal shortcuts when a ScreenStack modal or outcome banner is active.
	var stack: Node = _get_screen_stack()
	if stack != null and bool(stack.call("is_modal_open")):
		return
	if outcome_overlay.visible:
		return

	if key_event.keycode == KEY_ESCAPE:
		if terminal_line_edit.has_focus():
			terminal_line_edit.release_focus()
			_apply_initial_battle_focus()
			get_viewport().set_input_as_handled()
			return
		if _pending_target_card != null:
			_cancel_pending_target_mode(true)
			get_viewport().set_input_as_handled()
			return
		return

	if terminal_line_edit.has_focus():
		return

	if key_event.keycode == KEY_QUOTELEFT:
		set_pty_expanded(not _pty_expanded)
		get_viewport().set_input_as_handled()
		return

	if key_event.keycode == KEY_SPACE:
		if not _is_tool_dock_mode:
			_on_end_turn_pressed()
			get_viewport().set_input_as_handled()
		return

	if key_event.keycode == KEY_Z and (key_event.meta_pressed or key_event.ctrl_pressed):
		if not undo_button.disabled:
			_on_undo_pressed()
			get_viewport().set_input_as_handled()
		return

	if key_event.keycode >= KEY_1 and key_event.keycode <= KEY_9:
		var slot_idx: int = int(key_event.keycode - KEY_1)
		var card: CardView = card_hand.get_card_at_index(slot_idx)
		if card != null:
			_on_card_clicked(card)
			get_viewport().set_input_as_handled()
	elif key_event.keycode == KEY_0:
		var tenth_card: CardView = card_hand.get_card_at_index(9)
		if tenth_card != null:
			_on_card_clicked(tenth_card)
			get_viewport().set_input_as_handled()

func get_bridge() -> Node:
	return _bridge


func is_bridge_active() -> bool:
	return _bridge_connected and _bridge != null


func is_phase1_bridge_active() -> bool:
	return _phase1_bridge_active and _bridge != null


func get_dag_canvas() -> DagCanvas:
	return dag_canvas


func get_card_hand() -> CardHand:
	return card_hand


func get_pty_drawer() -> PtyDrawer:
	return pty_drawer


func is_pty_expanded() -> bool:
	return _pty_expanded


func set_pty_expanded(expanded: bool) -> void:
	_set_pty_expanded(expanded)


func get_last_battle_state() -> Dictionary:
	return _last_battle_state


func get_last_snapshot() -> Dictionary:
	return _last_snapshot



func get_pending_target_card() -> CardView:
	return _pending_target_card


func get_last_guidance() -> Dictionary:
	return _last_guidance



func get_file_bucket_counts() -> Dictionary:
	return _file_bucket_counts.duplicate(true)


func get_file_bucket_rows() -> Array[Dictionary]:
	return _file_bucket_rows


func is_tool_dock_mode() -> bool:
	return _is_tool_dock_mode

func trigger_card_click(card: CardView) -> void:
	_on_card_clicked(card)


func show_action_toast(message: String, is_error: bool = false) -> void:
	if action_toast_panel == null or action_toast_label == null:
		return
	var trimmed: String = message.strip_edges()
	if trimmed.is_empty():
		return
	var accent: Color = FuiThemeBuilder.ACCENT_DANGER if is_error else FuiThemeBuilder.ACCENT_SYSTEM
	var bg_col: Color = Color("1e1014") if is_error else Color("12161c")
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(bg_col, Color(accent, 0.72), 1, 14, 7)
	sb.border_width_left = 3
	sb.border_color = accent
	action_toast_panel.add_theme_stylebox_override("panel", sb)
	action_toast_label.text = trimmed
	action_toast_label.add_theme_color_override("font_color", Color("ffd6db") if is_error else FuiThemeBuilder.TEXT_PRIMARY)
	action_toast_panel.visible = true
	action_toast_panel.modulate = Color(1.0, 1.0, 1.0, 1.0)

	_stop_toast_tween()
	if not is_inside_tree():
		return
	var guard: Node = get_tree().root.get_node_or_null("FrameRateGuard")
	if guard != null:
		guard.call("begin_activity", &"action_toast")
		_toast_activity = true

	var tw: Tween = create_tween()
	_toast_tween = tw
	tw.tween_interval(2.2)
	tw.tween_property(action_toast_panel, "modulate:a", 0.0, 0.4)
	tw.finished.connect(_on_toast_finished)

func open_conflict_modal_for_path(rel_path: String) -> void:
	var target_path: String = rel_path.strip_edges()
	if target_path.is_empty():
		target_path = _first_conflicted_path
	if target_path.is_empty():
		target_path = "auth.ts"

	if is_phase1_bridge_active() and _bridge.has_method(&"request_conflict_file"):
		_bridge.call("request_conflict_file", target_path)
	else:
		_show_conflict_modal(_build_fallback_conflict_data(target_path))


func _connect_ui_signals() -> void:
	inspect_diff_button.pressed.connect(_dispatch_git_command.bind("git diff --stat"))
	inspect_log_button.pressed.connect(_dispatch_git_command.bind("git log --oneline --graph --all -n 10"))
	inspect_status_button.pressed.connect(_dispatch_git_command.bind("git status -sb"))
	conflict_cta_button.pressed.connect(func() -> void: open_conflict_modal_for_path(_first_conflicted_path))
	rebase_continue_button.pressed.connect(_dispatch_git_command.bind("git rebase --continue"))

	bisect_good_button.pressed.connect(_dispatch_git_command.bind("git bisect good"))
	bisect_bad_button.pressed.connect(_dispatch_git_command.bind("git bisect bad"))
	bisect_reset_button.pressed.connect(_dispatch_git_command.bind("git bisect reset"))
	mission_guide_toggle_button.toggled.connect(_on_mission_guide_toggled)
	tutorial_briefing_button.pressed.connect(_on_tutorial_briefing_pressed)
	toggle_pty_button.pressed.connect(_on_toggle_pty_pressed)
	pty_drawer.collapse_requested.connect(_set_pty_expanded.bind(false))
	pty_drawer.macro_requested.connect(_on_pty_macro_requested)
	pty_drawer.completion_accepted.connect(_on_pty_completion_accepted)

	cli_mode_button.toggled.connect(_on_cli_mode_toggled)
	x_ray_button.toggled.connect(_on_xray_toggled)
	undo_button.pressed.connect(_on_undo_pressed)
	map_button.pressed.connect(_on_map_pressed)
	deck_button.pressed.connect(_on_deck_pressed)
	end_turn_button.pressed.connect(_on_end_turn_pressed)
	restart_encounter_button.pressed.connect(_on_restart_encounter_pressed)
	puzzle_undo_button.pressed.connect(_on_undo_pressed)
	puzzle_reset_left_button.pressed.connect(_on_reset_puzzle_pressed)
	puzzle_reset_right_button.pressed.connect(_on_reset_puzzle_pressed)
	puzzle_briefing_button.pressed.connect(_on_puzzle_briefing_pressed)
	puzzle_pty_button.pressed.connect(_on_toggle_pty_pressed)
	trap_undo_button.pressed.connect(_on_undo_pressed)
	outcome_archive_button.pressed.connect(_on_outcome_archive_pressed)

	terminal_line_edit.text_submitted.connect(_on_terminal_submitted)
	terminal_line_edit.text_changed.connect(_on_terminal_text_changed)
	terminal_line_edit.gui_input.connect(_on_terminal_line_gui_input)
	terminal_run_button.pressed.connect(_on_terminal_run_button_pressed)

	dag_canvas.commit_selected.connect(_on_commit_selected)
	dag_canvas.commit_hash_requested.connect(_on_commit_hash_requested)

	card_hand.card_drag_started.connect(_on_card_drag_started)
	card_hand.card_drag_moved.connect(_on_card_drag_moved)
	card_hand.card_drag_released.connect(_on_card_drag_released)
	card_hand.card_clicked.connect(_on_card_clicked)
	card_hand.card_hovered.connect(_on_card_hovered)


func _init_rust_bridge() -> void:
	var instance: Variant = ClassDB.instantiate(&"GitSpireBridge")
	if not (instance is Node):
		_load_fallback_demo_mode("Failed to instantiate GitSpireBridge — using fallback demo state.")
		return

	_bridge = instance as Node
	_bridge.name = "GitSpireBridge"
	add_child(_bridge)
	_bridge.connect("snapshot_ready", _on_bridge_snapshot_ready)
	_bridge.connect("command_finished", _on_bridge_command_finished)
	_bridge.connect("bridge_error", _on_bridge_error)
	_bridge_connected = true

	var base_dir: String = OS.get_user_data_dir().path_join("sandboxes")
	if _bridge.has_method(&"start_encounter"):
		_phase1_bridge_active = true
		if _bridge.has_signal(&"battle_state_changed"):
			_bridge.connect("battle_state_changed", _on_bridge_battle_state_changed)
		if _bridge.has_signal(&"conflict_data_ready"):
			_bridge.connect("conflict_data_ready", _on_bridge_conflict_data_ready)
		if _bridge.has_signal(&"diff_data_ready"):
			_bridge.connect("diff_data_ready", _on_bridge_diff_data_ready)
		if _bridge.has_signal(&"completions_ready"):
			_bridge.connect("completions_ready", _on_bridge_completions_ready)
		if _bridge.has_signal(&"xray_graph_ready"):
			_bridge.connect("xray_graph_ready", _on_bridge_xray_graph_ready)
		if _bridge.has_signal(&"rebase_plan_ready"):
			_bridge.connect("rebase_plan_ready", _on_bridge_rebase_plan_ready)
		if _bridge.has_signal(&"bisect_state_ready"):
			_bridge.connect("bisect_state_ready", _on_bridge_bisect_state_ready)

		var data_dir: String = ProjectSettings.globalize_path("res://data")
		var repo_path: Variant = _bridge.call(
			"start_encounter",
			base_dir,
			data_dir,
			DEFAULT_ENCOUNTER_ID,
			_current_seed,
			false
		)
		pty_drawer.append_system_line("Encounter '%s' initialized: %s" % [DEFAULT_ENCOUNTER_ID, str(repo_path)])
	else:
		# Graceful fallback when Phase 0 dylib is loaded without Phase 1 BattleEngine symbols.
		var repo_path: Variant = _bridge.call("init_demo_sandbox", base_dir)
		_apply_battle_state_dict(_build_fallback_battle_state())
		pty_drawer.append_system_line("Phase 0 sandbox initialized (fallback deck active): %s" % str(repo_path))


func _bind_director_bridge(director: Node) -> void:
	_using_director_bridge = true
	_bridge = director.call("ensure_bridge") as Node
	_bridge_connected = (_bridge != null)
	_phase1_bridge_active = (_bridge != null and _bridge.has_method(&"start_encounter"))

	director.connect(&"battle_snapshot_updated", _apply_snapshot_dict)
	director.connect(&"battle_state_updated", _apply_battle_state_dict)
	director.connect(&"bridge_command_finished", _on_director_command_finished)
	director.connect(&"bridge_conflict_ready", _show_conflict_modal)
	director.connect(&"bridge_diff_ready", _handle_diff_data_dict)
	director.connect(&"bridge_xray_ready", _show_xray_overlay)
	director.connect(&"bridge_rebase_plan_ready", _show_rebase_editor_modal)
	director.connect(&"bridge_error_received", _on_bridge_error)
	if director.has_signal(&"bridge_bisect_ready"):
		director.connect(&"bridge_bisect_ready", apply_bisect_state_dict)

	var snap: Variant = director.call("get_cached_snapshot")
	if snap is Dictionary and not (snap as Dictionary).is_empty():
		_apply_snapshot_dict(snap as Dictionary)
	elif not _bridge_connected:
		_apply_snapshot_dict(_build_fallback_demo_snapshot())

	var state: Variant = director.call("get_cached_battle_state")
	if state is Dictionary and not (state as Dictionary).is_empty():
		_apply_battle_state_dict(state as Dictionary)
	elif not _bridge_connected:
		_apply_battle_state_dict(_build_fallback_battle_state())
	if director.has_method(&"get_cached_bisect_state"):
		var bisect_cached: Variant = director.call("get_cached_bisect_state")
		if bisect_cached is Dictionary and not (bisect_cached as Dictionary).is_empty():
			apply_bisect_state_dict(bisect_cached as Dictionary)


func _disconnect_director_signals(director: Node) -> void:
	if director.is_connected(&"battle_snapshot_updated", _apply_snapshot_dict):
		director.disconnect(&"battle_snapshot_updated", _apply_snapshot_dict)
	if director.is_connected(&"battle_state_updated", _apply_battle_state_dict):
		director.disconnect(&"battle_state_updated", _apply_battle_state_dict)
	if director.is_connected(&"bridge_command_finished", _on_director_command_finished):
		director.disconnect(&"bridge_command_finished", _on_director_command_finished)
	if director.is_connected(&"bridge_conflict_ready", _show_conflict_modal):
		director.disconnect(&"bridge_conflict_ready", _show_conflict_modal)
	if director.is_connected(&"bridge_diff_ready", _handle_diff_data_dict):
		director.disconnect(&"bridge_diff_ready", _handle_diff_data_dict)
	if director.is_connected(&"bridge_xray_ready", _show_xray_overlay):
		director.disconnect(&"bridge_xray_ready", _show_xray_overlay)
	if director.is_connected(&"bridge_rebase_plan_ready", _show_rebase_editor_modal):
		director.disconnect(&"bridge_rebase_plan_ready", _show_rebase_editor_modal)
	if director.is_connected(&"bridge_error_received", _on_bridge_error):
		director.disconnect(&"bridge_error_received", _on_bridge_error)
	if director.has_signal(&"bridge_bisect_ready") and director.is_connected(&"bridge_bisect_ready", apply_bisect_state_dict):
		director.disconnect(&"bridge_bisect_ready", apply_bisect_state_dict)


func _on_director_command_finished(out: Dictionary) -> void:
	pty_drawer.append_command_output(out)
	_announce_command_result_toast(out)
func _load_fallback_demo_mode(reason: String) -> void:
	var fallback_snap: Dictionary = _build_fallback_demo_snapshot()
	var fallback_state: Dictionary = _build_fallback_battle_state()
	_apply_snapshot_dict(fallback_snap)
	_apply_battle_state_dict(fallback_state)
	pty_drawer.append_system_line(reason)


func _on_bridge_snapshot_ready(snapshot_json: String) -> void:
	var parsed: Variant = JSON.parse_string(snapshot_json)
	if not (parsed is Dictionary):
		_append_pty_error("Failed to parse snapshot_ready JSON payload.")
		return
	_apply_snapshot_dict(parsed as Dictionary)


func _on_bridge_battle_state_changed(state_json: String) -> void:
	var parsed: Variant = JSON.parse_string(state_json)
	if not (parsed is Dictionary):
		_append_pty_error("Failed to parse battle_state_changed JSON payload.")
		return
	_apply_battle_state_dict(parsed as Dictionary)


func _on_bridge_command_finished(output_json: String) -> void:
	var parsed: Variant = JSON.parse_string(output_json)
	if not (parsed is Dictionary):
		_append_pty_error("Failed to parse command_finished JSON payload.")
		return
	var out: Dictionary = parsed as Dictionary
	pty_drawer.append_command_output(out)
	_announce_command_result_toast(out)

	# In Phase 0 bridge mode (no BattleEngine), manually request snapshot after command.
	if is_bridge_active() and not _phase1_bridge_active and _bridge.has_method(&"request_snapshot"):
		_bridge.call("request_snapshot")

func _on_bridge_conflict_data_ready(conflict_json: String) -> void:
	var parsed: Variant = JSON.parse_string(conflict_json)
	if not (parsed is Dictionary):
		_append_pty_error("Failed to parse conflict_data_ready JSON payload.")
		return
	_show_conflict_modal(parsed as Dictionary)


func _on_bridge_diff_data_ready(diff_json: String) -> void:
	var parsed: Variant = JSON.parse_string(diff_json)
	if not (parsed is Dictionary):
		return
	_handle_diff_data_dict(parsed as Dictionary)


func _handle_diff_data_dict(diff_dict: Dictionary) -> void:
	var hunks_val: Variant = diff_dict.get("hunks", [])
	var hunks: Array = hunks_val if hunks_val is Array else []
	if not hunks.is_empty():
		_show_hunk_stager_modal(diff_dict, _pending_hunk_ap_cost)
		_pending_hunk_ap_cost = 1
		return

	var path: String = str(diff_dict.get("path", ""))
	_set_pty_expanded(true)
	pty_drawer.append_system_line("DIFF %s (0 hunks)" % path)


func _on_bridge_xray_graph_ready(xray_json: String) -> void:
	var parsed: Variant = JSON.parse_string(xray_json)
	if parsed is Dictionary:
		_show_xray_overlay(parsed as Dictionary)


func _on_bridge_rebase_plan_ready(plan_json: String) -> void:
	var parsed: Variant = JSON.parse_string(plan_json)
	if parsed is Dictionary:
		_show_rebase_editor_modal(parsed as Dictionary)


func _on_bridge_bisect_state_ready(bisect_json: String) -> void:
	var parsed: Variant = JSON.parse_string(bisect_json)
	if parsed is Dictionary:
		apply_bisect_state_dict(parsed as Dictionary)


func apply_bisect_state_dict(bisect: Dictionary) -> void:
	var active: bool = bool(bisect.get("active", false))
	var remaining: int = int(bisect.get("remaining_candidates", 0))
	var current_oid: String = str(bisect.get("current_oid", ""))
	var culprit_oid: String = str(bisect.get("culprit_oid", ""))
	if active:
		dag_canvas.set_bisect_state(bisect)
		bisect_action_strip.visible = true
		if not culprit_oid.is_empty():
			bisect_status_label.text = "BISECT LOCATED · 罪魁提交 %s · 剩余候选 %d" % [culprit_oid.left(7), remaining]
		elif not current_oid.is_empty():
			bisect_status_label.text = "BISECT ACTIVE · 剩余候选 %d · PROBE %s" % [remaining, current_oid.left(7)]
		else:
			bisect_status_label.text = "BISECT ACTIVE · 剩余候选 %d" % remaining
	else:
		dag_canvas.clear_bisect_state()
		bisect_action_strip.visible = false
func _on_bridge_completions_ready(_completions_json: String) -> void:
	# Synchronous return value of request_completions handles immediate Tab UX cleanly.
	pass


func _on_bridge_error(message: String) -> void:
	pty_drawer.append_error_line(message)
	show_action_toast("! %s" % message, true)

func _apply_battle_state_dict(state: Dictionary) -> void:
	_last_battle_state = state

	var hp: int = int(state.get("hp", 80))
	var max_hp: int = maxi(1, int(state.get("max_hp", 80)))
	_build_stability_gauge(hp, max_hp)

	var tutorial_val: Variant = state.get("tutorial", null)
	var is_tutorial: bool = (tutorial_val is Dictionary and not (tutorial_val as Dictionary).is_empty())
	_current_tutorial_meta = (tutorial_val as Dictionary).duplicate(true) if is_tutorial else {}

	var puzzle_val: Variant = state.get("puzzle", null)
	var has_puzzle: bool = (puzzle_val is Dictionary and not (puzzle_val as Dictionary).is_empty())
	_current_puzzle_meta = (puzzle_val as Dictionary).duplicate(true) if has_puzzle else {}
	_is_tool_dock_mode = bool(state.get("is_tool_dock_mode", false)) or (has_puzzle and bool(_current_puzzle_meta.get("tool_mode", false)))

	tutorial_briefing_button.visible = is_tutorial or has_puzzle
	tutorial_briefing_button.text = "[ 📖 本关原理 ]" if has_puzzle else "[ 📖 本课讲解 ]"

	var act_num: int = int(state.get("act", 2))
	var floor_num: int = int(state.get("floor", 6))
	var turn_num: int = int(state.get("turn", 1))
	var par_turns: int = int(state.get("par_turns", 4))
	var steps_taken: int = int(state.get("steps_taken", 0))
	var par_steps: int = maxi(1, int(state.get("par_steps", _current_puzzle_meta.get("par_steps", par_turns))))
	var star_rating: int = int(state.get("star_rating", _compute_star_rating(steps_taken, par_steps)))

	if has_puzzle:
		var ch_no: int = int(_current_puzzle_meta.get("chapter", 1))
		var ord_no: int = int(_current_puzzle_meta.get("order_in_chapter", 1))
		run_meta_code.text = "PUZZLE // CH.%02d-%02d // STEPS %d / PAR %d" % [ch_no, ord_no, steps_taken, par_steps]
	elif is_tutorial:
		var lesson_no: int = int(_current_tutorial_meta.get("lesson_number", 1))
		var total_lessons: int = maxi(1, int(_current_tutorial_meta.get("total_lessons", 6)))
		run_meta_code.text = "ACADEMY // LESSON %02d/%02d // TURN.%02d" % [lesson_no, total_lessons, turn_num]
	else:
		run_meta_code.text = "ACT.%02d // FL.%02d // TURN.%02d/%02d" % [act_num, floor_num, turn_num, par_turns]
	var enc_title: String = str(state.get("title", "分叉巨兽 · 凌晨热修事故"))
	run_meta_title.text = enc_title
	boss_title_label.text = enc_title

	var enemy_name: String = str(state.get("enemy_name", "AI 队友 origin"))
	var enemy_subtitle: String = str(state.get("enemy_subtitle", "")).strip_edges()
	if enemy_subtitle.is_empty():
		if has_puzzle:
			enemy_subtitle = "开源拓扑解谜 · 零抽牌工具箱"
		else:
			enemy_subtitle = "新手学院交互教具" if is_tutorial else _infer_enemy_subtitle(act_num)
	var enemy_dialogue: String = str(state.get("enemy_dialogue", ""))
	boss_sub_label.text = "%s // %s" % [enemy_name, enemy_subtitle]
	if not enemy_dialogue.is_empty():
		boss_comms_label.text = "“%s”" % enemy_dialogue

	# Next adversary intent (calm cyan header when next_intent is absent or in puzzle tool mode)
	var next_intent_val: Variant = state.get("next_intent", null)
	var has_intent: bool = (next_intent_val is Dictionary and not (next_intent_val as Dictionary).is_empty())
	if has_intent and not _is_tool_dock_mode:
		var intent: Dictionary = next_intent_val as Dictionary
		var intent_title: String = str(intent.get("title", "待机"))
		var intent_desc: String = str(intent.get("desc", ""))
		var dmg: int = int(intent.get("damage", 0))
		var intent_turn: int = int(intent.get("turn", turn_num))
		var target_label: String = str(intent.get("target_label", "")).strip_edges()
		if target_label.is_empty():
			target_label = _infer_intent_target_label(act_num)
		_apply_intent_panel_style(false)
		intent_title_label.text = "NEXT INTENT (T%d) // %s" % [intent_turn, intent_title]
		intent_damage_label.text = ("-%d" % dmg) if dmg > 0 else "0"
		intent_body_label.text = intent_desc
		intent_target_label.text = target_label if target_label.begins_with("TARGET:") else ("TARGET: %s" % target_label)
	elif _is_tool_dock_mode or has_puzzle:
		_apply_intent_panel_style(true)
		adversary_index_label.text = "03 // TOPOLOGY PUZZLE"
		intent_title_label.text = "解谜工具箱 · 零抽牌自由试错"
		intent_damage_label.text = _format_stars(star_rating)
		intent_body_label.text = "无限免费撤销与重置，鼓励主动踩坑观察 Git 真实行为"
		intent_target_label.text = "STEPS: %d / PAR %d" % [steps_taken, par_steps]
	elif is_tutorial:
		_apply_intent_panel_style(true)
		intent_title_label.text = "训练模式 · 本课无敌方扣血"
		intent_damage_label.text = "0"
		intent_body_label.text = "放心尝试每个操作，观察左侧三区与中央轨道变化"
		intent_target_label.text = "MODE: 安全实操沙盒"
	else:
		_apply_intent_panel_style(true)
		intent_title_label.text = "NEXT INTENT // 稳定监视"
		intent_damage_label.text = "0"
		intent_body_label.text = "本轮暂无新增干扰，完成右侧击破条件即可获胜。"
		intent_target_label.text = "TARGET: ALL ASSERTIONS"

	# Right-column Puzzle Metadata: Open-source origin badge, Branch Protection rules, Live Trap Diagnostics
	_update_puzzle_right_column(state)

	var relics_val: Variant = state.get("relics", [])
	if relics_val is Array:
		_build_relic_rail_from_state(relics_val as Array)

	# AP & Deck counters vs Persistent Tool-Dock Puzzle Telemetry
	var ap: int = int(state.get("ap", 3))
	var max_ap: int = maxi(1, int(state.get("max_ap", 3)))
	var effective_ap: int = 99 if _is_tool_dock_mode else ap
	_build_ap_bars(ap, max_ap)

	ap_vbox.visible = not _is_tool_dock_mode
	puzzle_telemetry_vbox.visible = _is_tool_dock_mode
	end_turn_button.visible = not _is_tool_dock_mode
	puzzle_actions_vbox.visible = _is_tool_dock_mode

	if _is_tool_dock_mode:
		puzzle_steps_value_label.text = "%d / PAR %d" % [steps_taken, par_steps]
		puzzle_star_preview_label.text = _format_stars(star_rating)
		var star_col: Color = FuiThemeBuilder.ACCENT_ACTION if star_rating >= 3 else (FuiThemeBuilder.ACCENT_SYSTEM if star_rating == 2 else FuiThemeBuilder.TEXT_SECONDARY)
		puzzle_star_preview_label.add_theme_color_override("font_color", star_col)
		assertions_title_label.text = "GOALS // 过关目标"
	else:
		assertions_title_label.text = "ASSERTIONS // 击破条件"

	var draw_count: int = int(state.get("draw_pile_count", 0))
	var discard_count: int = int(state.get("discard_pile_count", 0))
	var exhaust_count: int = int(state.get("exhaust_pile_count", 0))
	var hand_val: Variant = state.get("hand", [])
	var hand_arr: Array = hand_val if hand_val is Array else []
	pile_summary_label.text = "牌库 %d · 弃牌 %d · 消耗 %d" % [draw_count, discard_count, exhaust_count]
	deck_button.text = ("TOOLS %d" % hand_arr.size()) if _is_tool_dock_mode else ("DECK %d" % (draw_count + discard_count + hand_arr.size()))

	# Sync CardHand stably by instance_id (straight persistent tool dock in puzzle mode)
	card_hand.set_tool_dock_mode(_is_tool_dock_mode)
	card_hand.sync_hand(hand_arr, effective_ap, true)
	if _pending_target_card != null and (not is_instance_valid(_pending_target_card) or card_hand.get_card_by_id(_pending_target_card.instance_id) == null):
		_cancel_pending_target_mode(false)

	# Pure CLI badge & Undo availability
	var pure_cli_intact: bool = bool(state.get("pure_cli_intact", true))
	var pure_cli_mode: bool = bool(state.get("pure_cli_mode", false))
	var can_undo: bool = bool(state.get("can_undo", false))
	var undo_locked: bool = (not can_undo and _phase1_bridge_active) or (pure_cli_mode and not _is_tool_dock_mode)
	undo_button.disabled = undo_locked
	undo_button.text = "↺ 禁用" if (pure_cli_mode and not _is_tool_dock_mode) else "↺ UNDO"
	puzzle_undo_button.disabled = (not can_undo and _phase1_bridge_active)
	trap_undo_button.disabled = (not can_undo and _phase1_bridge_active)

	var early_onboarding: bool = (act_num <= 1 and floor_num <= 2 and not pure_cli_mode)
	if early_onboarding:
		cli_badge_label.text = "点击卡牌或向上拖出执行"
		cli_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		cli_mode_button.text = "CLI 终端"
	elif pure_cli_intact:
		cli_badge_label.text = "★ PURE CLI INTACT"
		cli_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
		cli_mode_button.text = "★ CLI · 0牌"
	else:
		cli_badge_label.text = "HYBRID // 卡牌+CLI"
		cli_badge_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		cli_mode_button.text = "CLI 模式"

	if pure_cli_mode and is_inside_tree():
		terminal_line_edit.grab_focus()
	elif is_inside_tree():
		var vp: Viewport = get_viewport()
		if vp != null and vp.gui_get_focus_owner() == null:
			_apply_initial_battle_focus()

	# Assertions from BattleEngine (authoritative when present)
	var assertions_val: Variant = state.get("assertions", [])
	if assertions_val is Array and not (assertions_val as Array).is_empty():
		_rebuild_assertions_from_list(assertions_val as Array)

	# Reactive live MissionGuideBar & recommended card highlight
	_refresh_mission_guidance()

	# Outcome banner handling
	var outcome: String = str(state.get("outcome", "ongoing")).to_lower()
	_update_outcome_overlay(outcome, turn_num, hp, max_hp, pure_cli_intact)

	# Auto-open v3 Concept Briefing overlay once per tutorial lesson arrival (not for puzzle cases unless explicitly clicked or tutorial-only)
	if is_tutorial and not has_puzzle and outcome == "ongoing":
		var lesson_key: String = "%s#%d" % [str(state.get("encounter_id", "")), int(_current_tutorial_meta.get("lesson_number", 0))]
		if lesson_key != _last_briefed_lesson_key:
			_last_briefed_lesson_key = lesson_key
			if not skip_auto_briefing:
				call_deferred(&"open_tutorial_briefing")
func _apply_snapshot_dict(snapshot: Dictionary) -> void:
	_last_snapshot = snapshot
	dag_canvas.apply_snapshot(snapshot)

	var head_val: Variant = snapshot.get("head", {})
	var branch_display: String = "DETACHED"
	var head_oid: String = ""
	if head_val is Dictionary:
		var head_dict: Dictionary = head_val
		var mode: String = str(head_dict.get("mode", ""))
		var target: String = str(head_dict.get("target", ""))
		head_oid = str(head_dict.get("commit_oid", ""))
		if mode == "detached":
			branch_display = "DETACHED@%s" % head_oid.left(4)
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

	# Trigger 120ms conflict glitch jitter + shader burst + SFX when new conflicts appear.
	var has_conflicts_now: bool = not _first_conflicted_path.is_empty()
	if has_conflicts_now and not _had_conflicts_last_snapshot:
		dag_canvas.trigger_conflict_jitter(head_oid)
		_trigger_conflict_glitch_burst()
		_play_sfx(&"play_conflict_glitch")
	_had_conflicts_last_snapshot = has_conflicts_now
	# Auto-refresh or clear Bisect UI whenever snapshot repo_state transitions.
	var snap_repo_state: String = str(snapshot.get("repo_state", "clean")).to_lower()
	if snap_repo_state == "bisecting":
		if _bridge != null and _bridge.has_method(&"request_bisect_state"):
			_bridge.call("request_bisect_state")
	elif bisect_action_strip.visible:
		dag_canvas.clear_bisect_state()
		bisect_action_strip.visible = false
	# Only synthesize fallback assertions when BattleEngine hasn't delivered authoritative ones.
	var engine_assertions: Variant = _last_battle_state.get("assertions", [])
	if not (engine_assertions is Array) or (engine_assertions as Array).is_empty():
		_rebuild_assertions_from_snapshot(snapshot)
	_refresh_mission_guidance()
	if not _last_battle_state.is_empty():
		var act_num_snap: int = int(_last_battle_state.get("act", 2))
		var raw_sub: String = str(_last_battle_state.get("enemy_subtitle", "")).strip_edges()
		if raw_sub.is_empty():
			var ename: String = str(_last_battle_state.get("enemy_name", "AI 队友 origin"))
			boss_sub_label.text = "%s // %s" % [ename, _infer_enemy_subtitle(act_num_snap)]
		var ni_val: Variant = _last_battle_state.get("next_intent", null)
		if ni_val is Dictionary:
			var raw_tlabel: String = str((ni_val as Dictionary).get("target_label", "")).strip_edges()
			if raw_tlabel.is_empty():
				intent_target_label.text = _infer_intent_target_label(act_num_snap)


func _rebuild_file_matrix(snapshot: Dictionary) -> void:
	for child: Node in file_matrix_rows.get_children():
		child.queue_free()
	_file_row_controls.clear()
	_file_bucket_rows.clear()
	_file_row_data.clear()

	var raw_files: Variant = snapshot.get("files", [])
	var files_arr: Array = raw_files if raw_files is Array else []

	var conflict_files: Array[Dictionary] = []
	var wd_files: Array[Dictionary] = []
	var idx_files: Array[Dictionary] = []
	var head_files: Array[Dictionary] = []
	var ignored_files: Array[Dictionary] = []
	_first_conflicted_path = ""

	for item: Variant in files_arr:
		if not (item is Dictionary):
			continue
		var f: Dictionary = item
		var status: String = str(f.get("status", "clean")).to_lower()
		var rel_path: String = str(f.get("path", ""))
		if not rel_path.is_empty():
			_file_row_data[rel_path] = f.duplicate(true)
		match status:
			"conflicted":
				conflict_files.append(f)
				if _first_conflicted_path.is_empty():
					_first_conflicted_path = rel_path
			"untracked", "modified", "deleted":
				wd_files.append(f)
			"staged":
				idx_files.append(f)
			"staged_and_modified":
				# Partial staging: render in BOTH Orange Working Tree AND Cyan Staging Index!
				wd_files.append(f)
				idx_files.append(f)
			"ignored":
				ignored_files.append(f)
			_:
				head_files.append(f)

	_file_bucket_counts = {
		"conflict": conflict_files.size(),
		"wd": wd_files.size(),
		"idx": idx_files.size(),
		"head": head_files.size(),
		"ignored": ignored_files.size(),
	}

	# Header split counter pills strip (Crimson 冲突 / Signal Orange 未add / Cyan 已暂存 / 全部已提交 ✓)
	_rebuild_file_counter_strip(conflict_files.size(), wd_files.size(), idx_files.size())

	# Bucket 1: ! 合并冲突 (only shown when conflicts > 0)
	if not conflict_files.is_empty():
		file_matrix_rows.add_child(_create_file_bucket(
			"conflict",
			"! 合并冲突 (%d)" % conflict_files.size(),
			"必须先解决冲突标记再暂存",
			FuiThemeBuilder.ACCENT_DANGER,
			Color("210e13"),
			conflict_files,
			false
		))

	# Bucket 2: 未暂存 · 工作区 (WD)
	file_matrix_rows.add_child(_create_file_bucket(
		"wd",
		"未暂存 · 工作区 (WD) · %d" % wd_files.size(),
		"尚未 add · 磁盘改动",
		FuiThemeBuilder.ACCENT_ACTION,
		Color("1c130e"),
		wd_files,
		false
	))

	# Bucket 3: 已暂存 · 暂存区 (IDX)
	file_matrix_rows.add_child(_create_file_bucket(
		"idx",
		"已暂存 · 暂存区 (IDX) · %d" % idx_files.size(),
		"已 add · 待 commit",
		FuiThemeBuilder.ACCENT_SYSTEM,
		Color("0e1a20"),
		idx_files,
		false
	))

	# Bucket 4: 已提交 · HEAD 快照
	file_matrix_rows.add_child(_create_file_bucket(
		"head",
		"已提交 · HEAD 快照 · %d" % head_files.size(),
		"已安全固化在当前提交中",
		Color("4e5866"),
		Color("0e1116"),
		head_files,
		false
	))

	# Bucket 5: 已忽略 · .gitignore
	file_matrix_rows.add_child(_create_file_bucket(
		"ignored",
		"已忽略 · .gitignore · %d" % ignored_files.size(),
		"命中规则 · Git 自动跳过",
		Color("363f4d"),
		Color("0a0c10"),
		ignored_files,
		true
	))

	var repo_state: String = str(snapshot.get("repo_state", "clean")).to_lower()
	var strip_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), Color("242b35"), 1, 10, 4)
	strip_box.border_width_left = 3
	if not conflict_files.is_empty():
		strip_box.border_color = FuiThemeBuilder.ACCENT_DANGER
		repo_state_badge.text = "冲突 %d" % conflict_files.size()
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
	elif repo_state != "clean":
		strip_box.border_color = FuiThemeBuilder.ACCENT_ACTION
		repo_state_badge.text = repo_state.to_upper()
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	elif not wd_files.is_empty():
		strip_box.border_color = FuiThemeBuilder.ACCENT_ACTION
		repo_state_badge.text = "未add %d" % wd_files.size()
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	elif not idx_files.is_empty():
		strip_box.border_color = FuiThemeBuilder.ACCENT_SYSTEM
		repo_state_badge.text = "已暂存 %d" % idx_files.size()
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	else:
		strip_box.border_color = FuiThemeBuilder.ACCENT_SYSTEM
		repo_state_badge.text = "全部已提交 ✓"
		repo_state_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	branch_strip_panel.add_theme_stylebox_override("panel", strip_box)

	# Conflict resolution CTA vs Rebase Continue quick-action button
	conflict_cta_button.visible = not conflict_files.is_empty()
	if not conflict_files.is_empty():
		conflict_cta_button.text = "! 解决冲突 // MERGE TOOL (%d)" % conflict_files.size()
	rebase_continue_button.visible = (repo_state == "rebasing" and conflict_files.is_empty())

	_refresh_file_row_target_highlights()


func _rebuild_file_counter_strip(conflict_count: int, wd_count: int, idx_count: int) -> void:
	if file_counter_strip == null:
		return
	for child: Node in file_counter_strip.get_children():
		child.queue_free()

	if conflict_count == 0 and wd_count == 0 and idx_count == 0:
		file_counter_strip.add_child(_make_counter_pill("全部已提交 ✓", FuiThemeBuilder.ACCENT_SYSTEM, Color("0d1c20"), true))
		return

	if conflict_count > 0:
		file_counter_strip.add_child(_make_counter_pill("冲突 %d" % conflict_count, FuiThemeBuilder.ACCENT_DANGER, Color("240e14"), false))
	if wd_count > 0:
		file_counter_strip.add_child(_make_counter_pill("未add %d" % wd_count, FuiThemeBuilder.ACCENT_ACTION, Color("21130c"), false))
	if idx_count > 0:
		file_counter_strip.add_child(_make_counter_pill("已暂存 %d" % idx_count, FuiThemeBuilder.ACCENT_SYSTEM, Color("0d1b20"), false))


func _make_counter_pill(text: String, accent: Color, bg: Color, expand: bool) -> PanelContainer:
	var pill := PanelContainer.new()
	if expand:
		pill.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(bg, Color(accent, 0.72), 1, 7, 3)
	sb.border_width_left = 3
	sb.border_color = accent
	pill.add_theme_stylebox_override("panel", sb)
	var lbl := Label.new()
	lbl.text = text
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.add_theme_font_size_override("font_size", 10)
	lbl.add_theme_color_override("font_color", accent)
	pill.add_child(lbl)
	return pill


func _create_file_bucket(
	bucket_id: String,
	title: String,
	subtitle: String,
	accent: Color,
	surface_bg: Color,
	files: Array[Dictionary],
	show_gitignore_btn: bool
) -> PanelContainer:
	var bucket_panel := PanelContainer.new()
	bucket_panel.name = "Bucket_%s" % bucket_id
	bucket_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var border_col: Color = Color(accent, 0.55) if (bucket_id == "conflict" or bucket_id == "wd" or bucket_id == "idx") else Color("232a35")
	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(surface_bg, border_col, 1, 7, 5)
	sb.border_width_left = 3
	sb.border_color = accent
	bucket_panel.add_theme_stylebox_override("panel", sb)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 4)
	bucket_panel.add_child(vbox)

	# Bucket header
	var hdr_hbox := HBoxContainer.new()
	hdr_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_hbox.add_theme_constant_override("separation", 4)
	vbox.add_child(hdr_hbox)

	var hdr_text_vbox := VBoxContainer.new()
	hdr_text_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_text_vbox.add_theme_constant_override("separation", 0)
	hdr_hbox.add_child(hdr_text_vbox)

	var title_lbl := Label.new()
	title_lbl.text = title
	title_lbl.clip_text = true
	title_lbl.add_theme_font_size_override("font_size", 10)
	var hdr_col: Color = accent if (bucket_id == "conflict" or bucket_id == "wd" or bucket_id == "idx") else FuiThemeBuilder.TEXT_SECONDARY
	title_lbl.add_theme_color_override("font_color", hdr_col)
	hdr_text_vbox.add_child(title_lbl)

	if not subtitle.is_empty():
		var sub_lbl := Label.new()
		sub_lbl.text = subtitle
		sub_lbl.clip_text = true
		sub_lbl.add_theme_font_size_override("font_size", 9)
		sub_lbl.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
		hdr_text_vbox.add_child(sub_lbl)

	if show_gitignore_btn:
		var gi_btn := Button.new()
		gi_btn.name = "AddGitignoreRuleButton"
		gi_btn.text = "[+ .gitignore]"
		gi_btn.custom_minimum_size = Vector2(82.0, 22.0)
		gi_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		gi_btn.add_theme_font_size_override("font_size", 9)
		var gi_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("111820"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 5, 2)
		gi_btn.add_theme_stylebox_override("normal", gi_sb)
		gi_btn.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM, Color.WHITE))
		gi_btn.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		gi_btn.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)
		gi_btn.pressed.connect(open_gitignore_modal)
		hdr_hbox.add_child(gi_btn)

	if files.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "（空）"
		empty_lbl.add_theme_font_size_override("font_size", 9)
		empty_lbl.add_theme_color_override("font_color", Color("454f5e"))
		vbox.add_child(empty_lbl)
		return bucket_panel

	for f: Dictionary in files:
		var row_ctrl: PanelContainer = _create_file_bucket_row(f, bucket_id)
		var rel_path: String = str(f.get("path", ""))
		if not rel_path.is_empty():
			_file_bucket_rows.append({
				"panel": row_ctrl,
				"path": rel_path,
				"bucket": bucket_id,
				"file_dict": f.duplicate(true),
			})
			if not _file_row_controls.has(rel_path):
				_file_row_controls[rel_path] = row_ctrl
		vbox.add_child(row_ctrl)

	return bucket_panel


func _create_file_bucket_row(file_dict: Dictionary, bucket_id: String) -> PanelContainer:
	var path: String = str(file_dict.get("path", ""))
	var status: String = str(file_dict.get("status", "clean")).to_lower()
	var ignored_rule: String = str(file_dict.get("ignored_rule", "")).strip_edges()

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.set_meta("file_status", status)
	panel.set_meta("file_bucket", bucket_id)
	panel.set_meta("file_path", path)
	var path_col: Color = _apply_file_row_style(panel, path, status, bucket_id, false, false)

	var hbox := HBoxContainer.new()
	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_theme_constant_override("separation", 4)
	panel.add_child(hbox)

	if bucket_id != "ignored":
		var path_btn := Button.new()
		path_btn.text = path
		path_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		path_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		path_btn.clip_text = true
		path_btn.flat = true
		path_btn.add_theme_font_size_override("font_size", 11)
		path_btn.add_theme_color_override("font_color", path_col)
		path_btn.add_theme_color_override("font_hover_color", Color.WHITE)
		path_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		if bucket_id == "conflict":
			path_btn.tooltip_text = "点击打开三方冲突解决器 (0 AP)"
		elif bucket_id == "wd":
			path_btn.tooltip_text = "工作区(WD)未暂存改动：点击拆块暂存，或先点选文件卡再点此行"
		elif bucket_id == "idx":
			path_btn.tooltip_text = "已进入暂存区(IDX)：等待 commit，或先点【撤出暂存】再点此行"
		else:
			path_btn.tooltip_text = "已提交文件(HEAD)：可配合【剥离追踪】【溯源透镜】等文件卡点选"
		path_btn.pressed.connect(_on_file_row_clicked.bind(path))
		hbox.add_child(path_btn)
	else:
		var path_lbl := Label.new()
		path_lbl.text = path
		path_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		path_lbl.clip_text = true
		path_lbl.add_theme_font_size_override("font_size", 11)
		path_lbl.add_theme_color_override("font_color", path_col)
		hbox.add_child(path_lbl)

	# Bucket-specific explicit Chinese badges & inline actions
	if bucket_id == "conflict":
		hbox.add_child(_make_status_tag("冲突 !", FuiThemeBuilder.ACCENT_DANGER))
		var resolve_btn := Button.new()
		resolve_btn.text = "[解决冲突]"
		resolve_btn.flat = true
		resolve_btn.add_theme_font_size_override("font_size", 9)
		resolve_btn.add_theme_color_override("font_color", Color("ff808e"))
		resolve_btn.add_theme_color_override("font_hover_color", Color.WHITE)
		resolve_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		resolve_btn.pressed.connect(open_conflict_modal_for_path.bind(path))
		hbox.add_child(resolve_btn)
	elif bucket_id == "wd":
		var wd_badge_txt: String = "未add · 已改"
		var wd_badge_col: Color = FuiThemeBuilder.ACCENT_ACTION
		if status == "untracked":
			wd_badge_txt = "未add · 新建"
		elif status == "deleted":
			wd_badge_txt = "未add · 已删"
			wd_badge_col = FuiThemeBuilder.ACCENT_DANGER
		elif status == "staged_and_modified":
			wd_badge_txt = "部分未暂存"
		hbox.add_child(_make_status_tag(wd_badge_txt, wd_badge_col))
		if status == "modified" or status == "staged_and_modified":
			var hunk_btn := Button.new()
			hunk_btn.text = "[拆块]"
			hunk_btn.flat = true
			hunk_btn.tooltip_text = "打开 Hunk Stager 拆块暂存器 (git add -p)"
			hunk_btn.add_theme_font_size_override("font_size", 9)
			hunk_btn.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
			hunk_btn.add_theme_color_override("font_hover_color", Color.WHITE)
			hunk_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			hunk_btn.pressed.connect(_on_file_row_diff_requested.bind(path))
			hbox.add_child(hunk_btn)
	elif bucket_id == "idx":
		var idx_txt: String = "部分已暂存" if status == "staged_and_modified" else "已暂存 · 待commit"
		hbox.add_child(_make_status_tag(idx_txt, FuiThemeBuilder.ACCENT_SYSTEM))
	elif bucket_id == "head":
		hbox.add_child(_make_status_tag("已提交 ✓", Color("667282")))
	elif bucket_id == "ignored":
		var ign_txt: String = ("已忽略 · %s" % ignored_rule) if not ignored_rule.is_empty() else "已忽略"
		hbox.add_child(_make_status_tag(ign_txt, Color("5a6474")))

	return panel


func _make_status_tag(text: String, color: Color) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lbl.add_theme_font_size_override("font_size", 9)
	lbl.add_theme_color_override("font_color", color)
	return lbl


func _on_file_row_clicked(rel_path: String) -> void:
	if _pending_target_card != null and is_instance_valid(_pending_target_card):
		if _card_requires_file_target(_pending_target_card):
			var fdict: Dictionary = _file_row_data.get(rel_path, {"path": rel_path, "status": "clean"})
			if _is_file_valid_for_card(_pending_target_card.card_id, fdict):
				var chosen_card: CardView = _pending_target_card
				_cancel_pending_target_mode(false)
				_execute_play_card(chosen_card, rel_path)
				return
			var cname: String = str(_pending_target_card.card_data.get("name", _pending_target_card.card_id))
			show_action_toast("! 文件 %s 不适用于【%s】，请点击左侧高亮目标文件" % [rel_path, cname], true)
			return

	var file_dict: Dictionary = _file_row_data.get(rel_path, {})
	var status: String = str(file_dict.get("status", "clean")).to_lower()
	if status == "conflicted":
		open_conflict_modal_for_path(rel_path)
	elif status == "modified" or status == "staged_and_modified":
		_on_file_row_diff_requested(rel_path)
	elif status == "staged":
		show_action_toast("ℹ %s 已在暂存区(IDX)：打出【固化快照】提交，或先点【撤出暂存】再点此文件" % rel_path, false)
	elif status == "untracked":
		show_action_toast("ℹ %s 为未追踪文件(WD)：打出【暂存变更 git add .】即可加入暂存区" % rel_path, false)
	else:
		show_action_toast("ℹ %s 与最新提交(HEAD)一致，无未提交改动" % rel_path, false)
func _on_file_row_diff_requested(rel_path: String) -> void:
	_pending_hunk_ap_cost = 1
	_play_sfx(&"play_ui_click")
	if is_phase1_bridge_active() and _bridge.has_method(&"request_file_diff"):
		_bridge.call("request_file_diff", rel_path)
	else:
		_show_hunk_stager_modal(_build_fallback_diff_data(rel_path), 1)

# ==================== CARD DRAG / TARGETING / PLAY WORKFLOW ====================

func _on_card_drag_started(card: CardView) -> void:
	if card == null or card.is_unplayable:
		return
	if _pending_target_card != null and _pending_target_card != card:
		_cancel_pending_target_mode(false)
	_dragging_card = card
	_locked_target_oid = ""
	_locked_target_ref = ""
	_hovered_drag_file_path = ""
	_last_preview_valid = false
	_pre_drag_terminal_text = terminal_line_edit.text
	pty_drawer.hide_completions()
	dag_canvas.clear_preview()

	if _card_requires_file_target(card):
		_refresh_file_row_target_highlights()
	elif card.requires_commit_target():
		dag_canvas.set_target_candidates(_collect_candidate_commit_oids(card), FuiThemeBuilder.ACCENT_ACTION)
	else:
		var cmd_preview: String = str(card.card_data.get("command_template", "")).strip_edges()
		var dz_rect: Rect2 = _compute_center_drop_zone_rect()
		var dz_accent: Color = card.get_semantic_accent() if card.is_affordable else FuiThemeBuilder.ACCENT_DANGER
		var dz_label: String = ("松手执行：$ %s" % cmd_preview) if card.is_affordable else ("行动点不足：需要 %d AP" % card.ap_cost)
		aiming_overlay.show_drop_zone(dz_rect, dz_label, dz_accent)

func _on_card_drag_moved(card: CardView, global_pos: Vector2) -> void:
	if _dragging_card != card or card == null:
		return

	var origin_global: Vector2 = card.get_aim_origin_global()
	var needs_commit: bool = card.requires_commit_target()
	var needs_file: bool = _card_requires_file_target(card)

	if needs_commit:
		var hit: Dictionary = dag_canvas.find_commit_at_global_pos(global_pos, 48.0)
		if not hit.is_empty():
			var oid: String = str(hit.get("oid", ""))
			var ref_name: String = str(hit.get("ref_name", hit.get("short_oid", "")))
			var snap_pos: Vector2 = hit.get("global_pos", global_pos)
			if oid != _locked_target_oid:
				_locked_target_oid = oid
				_locked_target_ref = ref_name
				_play_sfx(&"play_target_lock")
				_update_card_target_preview(card, oid, ref_name)
			var aim_col: Color = FuiThemeBuilder.ACCENT_ACTION if _last_preview_valid else FuiThemeBuilder.ACCENT_DANGER
			card.set_locked_target(ref_name)
			aiming_overlay.show_aim(origin_global, snap_pos, true, aim_col, ref_name)
		else:
			if not _locked_target_oid.is_empty():
				_locked_target_oid = ""
				_locked_target_ref = ""
				_last_preview_valid = false
				dag_canvas.clear_preview()
				_set_terminal_preview_echo(_pre_drag_terminal_text)
			card.set_locked_target("")
			aiming_overlay.show_aim(origin_global, global_pos, false, card.get_semantic_accent(), "")
	elif needs_file:
		var hit_info: Dictionary = _hit_test_file_bucket_row(global_pos)
		var hovered_file: String = str(hit_info.get("path", ""))
		var hovered_bucket: String = str(hit_info.get("bucket", ""))
		var target_file: String = ""
		var invalid_reason: String = "无适用文件"
		if not hovered_file.is_empty():
			var hf_dict: Dictionary = _file_row_data.get(hovered_file, {})
			if _is_file_valid_for_card(card.card_id, hf_dict):
				target_file = hovered_file
			else:
				invalid_reason = "%s 不适用" % hovered_file
		elif _is_above_hand_zone(global_pos):
			target_file = _pick_best_file_for_card(card.card_id)

		if _hovered_drag_file_path != hovered_file or _hovered_drag_bucket != hovered_bucket:
			_hovered_drag_file_path = hovered_file
			_hovered_drag_bucket = hovered_bucket
			_refresh_file_row_target_highlights()

		var valid_drop: bool = (not hovered_file.is_empty() or _is_above_hand_zone(global_pos)) and not target_file.is_empty() and card.is_affordable
		_locked_target_ref = target_file if valid_drop else ""
		_last_preview_valid = valid_drop
		card.set_locked_target(target_file if valid_drop else "")
		aiming_overlay.show_aim(
			origin_global,
			global_pos,
			valid_drop,
			FuiThemeBuilder.ACCENT_ACTION if valid_drop else FuiThemeBuilder.ACCENT_DANGER,
			target_file if valid_drop else (invalid_reason if card.is_affordable else "AP 不足")
		)
		if valid_drop:
			_set_terminal_preview_echo(str(card.card_data.get("command_template", "git add {target}")).replace("{target}", target_file))
		else:
			_set_terminal_preview_echo(_pre_drag_terminal_text)
	else:
		# Non-targeted card: show center stage drop zone & validate affordability + live Rust guard.
		var above_hand: bool = _is_above_hand_zone(global_pos)
		var cmd_preview: String = str(card.card_data.get("command_template", "")).strip_edges()
		var preview_info: Dictionary = _query_non_targeted_card_preview(card)
		var preview_ok: bool = bool(preview_info.get("valid", card.is_affordable))
		var preview_reason: String = str(preview_info.get("reason", ""))
		_last_preview_valid = above_hand and card.is_affordable and preview_ok

		var dz_rect: Rect2 = _compute_center_drop_zone_rect()
		var dz_accent: Color = (FuiThemeBuilder.ACCENT_ACTION if above_hand else card.get_semantic_accent()) if (card.is_affordable and preview_ok) else FuiThemeBuilder.ACCENT_DANGER
		var dz_label: String = "松手执行：$ %s" % cmd_preview
		if not card.is_affordable:
			dz_label = "行动点不足：需要 %d AP" % card.ap_cost
		elif not preview_ok and not preview_reason.is_empty():
			dz_label = preview_reason
		aiming_overlay.show_drop_zone(dz_rect, dz_label, dz_accent)

		card.set_locked_target("松手执行" if _last_preview_valid else "")
		aiming_overlay.show_aim(
			origin_global,
			global_pos,
			_last_preview_valid,
			dz_accent,
			("$ %s" % cmd_preview) if _last_preview_valid else (preview_reason if not preview_ok else "")
		)
		if _last_preview_valid:
			_set_terminal_preview_echo(cmd_preview)
		else:
			_set_terminal_preview_echo(_pre_drag_terminal_text)

func _on_card_drag_released(card: CardView, global_pos: Vector2) -> void:
	if _dragging_card != card:
		return

	var cancelled: bool = (global_pos.x < -1000.0 or global_pos.y < -1000.0)
	var needs_commit: bool = card.requires_commit_target()
	var needs_file: bool = _card_requires_file_target(card)
	var should_play: bool = false
	var final_target: String = ""

	if not cancelled and not card.is_unplayable:
		if needs_commit:
			if not _locked_target_ref.is_empty() and _last_preview_valid:
				should_play = true
				final_target = _locked_target_ref
		elif needs_file:
			if _last_preview_valid and not _locked_target_ref.is_empty():
				should_play = true
				final_target = _locked_target_ref
		else:
			if _is_above_hand_zone(global_pos):
				if not card.is_affordable:
					var cur_ap: int = int(_last_battle_state.get("ap", 0))
					show_action_toast("! 行动点(AP)不足：需要 %d AP，当前剩余 %d AP" % [card.ap_cost, cur_ap], true)
				else:
					should_play = true
					final_target = ""

	_dragging_card = null
	_locked_target_oid = ""
	_locked_target_ref = ""
	_hovered_drag_file_path = ""
	_hovered_drag_bucket = ""
	_last_preview_valid = false
	card.set_locked_target("")
	aiming_overlay.clear_aim()
	dag_canvas.clear_preview()
	dag_canvas.clear_target_candidates()
	_refresh_file_row_target_highlights()
	_set_terminal_preview_echo(_pre_drag_terminal_text)

	if should_play:
		_execute_play_card(card, final_target)


func _on_card_clicked(card: CardView) -> void:
	if card == null:
		return
	if card.card_kind == "curse":
		var linked: String = str(card.card_data.get("linked_file", _first_conflicted_path))
		if not linked.is_empty():
			open_conflict_modal_for_path(linked)
		else:
			show_action_toast("! 诅咒牌不可直接打出：%s" % str(card.card_data.get("description", "请先消除对应异常状态")), true)
		return

	if not card.is_affordable:
		var cur_ap: int = int(_last_battle_state.get("ap", 0))
		show_action_toast("! 行动点(AP)不足：需要 %d AP，当前剩余 %d AP（可点右下角【结束回合】补充 AP）" % [card.ap_cost, cur_ap], true)
		return

	var needs_commit: bool = card.requires_commit_target()
	var needs_file: bool = _card_requires_file_target(card)
	if not needs_commit and not needs_file:
		if _pending_target_card != null:
			_cancel_pending_target_mode(false)
		_execute_play_card(card, "")
		return

	# Clicking the already-selected targeted card cancels targeting cleanly.
	if _pending_target_card == card:
		_cancel_pending_target_mode(true)
		return

	# Enter active Click-to-Target mode with explicit highlights + prompt.
	_enter_pending_target_mode(card, needs_file, needs_commit)
func _on_card_hovered(_card: CardView, _hovered: bool) -> void:
	pass


func _update_card_target_preview(card: CardView, target_oid: String, target_ref: String) -> void:
	if is_phase1_bridge_active() and _bridge.has_method(&"preview_card_target"):
		var raw_json: String = str(_bridge.call("preview_card_target", card.instance_id, target_oid))
		var parsed: Variant = JSON.parse_string(raw_json)
		if parsed is Dictionary:
			var p: Dictionary = parsed as Dictionary
			_last_preview_valid = bool(p.get("valid", false))
			var cmd_preview: String = str(p.get("command_preview", ""))
			var projected_val: Variant = p.get("projected_commits", [])
			var projected: Array = projected_val if projected_val is Array else []
			if _last_preview_valid:
				dag_canvas.set_preview_from_dict(target_oid, projected, FuiThemeBuilder.ACCENT_ACTION)
				_set_terminal_preview_echo(cmd_preview)
			else:
				dag_canvas.set_preview_from_dict(target_oid, [], FuiThemeBuilder.ACCENT_DANGER)
				var reason: String = str(p.get("reason", "目标无效"))
				_set_terminal_preview_echo("# %s" % reason)
			return

	# Fallback preview when Rust BattleEngine is unavailable
	_last_preview_valid = card.is_affordable
	var cmd_tpl: String = str(card.card_data.get("command_template", "git rebase {target}"))
	_set_terminal_preview_echo(cmd_tpl.replace("{target}", target_ref))
	var projected_fallback: Array = _compute_fallback_projected_commits()
	dag_canvas.set_preview_from_dict(target_oid, projected_fallback, FuiThemeBuilder.ACCENT_ACTION)


func _execute_play_card(card: CardView, target_ref: String) -> void:
	_play_sfx(&"play_card_play")
	var ui_interceptor: String = str(card.card_data.get("ui_interceptor", "")).strip_edges().to_lower()
	if card.card_id == "gitignore_add" or ui_interceptor == "gitignore_modal" or ui_interceptor == "gitignore_editor":
		open_gitignore_modal()
		return

	var cmd_tpl: String = str(card.card_data.get("command_template", "")).strip_edges()
	if cmd_tpl.begins_with("git add -p"):
		_pending_hunk_ap_cost = 0
	elif cmd_tpl.begins_with("git rebase -i"):
		_pending_rebase_ap_cost = 0

	if is_phase1_bridge_active() and _bridge.has_method(&"play_card"):
		_bridge.call("play_card", card.instance_id, target_ref)
		# If upgraded interactive rebase card wasn't auto-handled by an older bridge, request plan directly.
		if cmd_tpl.begins_with("git rebase -i") and not _bridge.has_method(&"execute_interactive_rebase"):
			open_rebase_editor_for_ref(target_ref if not target_ref.is_empty() else "origin/main", 0)
	else:
		if cmd_tpl.begins_with("git add -p"):
			var fpath: String = target_ref if not target_ref.is_empty() else _pick_default_dirty_file()
			_show_hunk_stager_modal(_build_fallback_diff_data(fpath if not fpath.is_empty() else "ui.ts"), 0)
		elif cmd_tpl.begins_with("git rebase -i"):
			open_rebase_editor_for_ref(target_ref if not target_ref.is_empty() else "origin/main", 0)
		elif card.card_id == "merge_octopus":
			_dispatch_git_command("git merge --no-edit topic-audio topic-net topic-fs")
		else:
			var cmd: String = cmd_tpl.replace("{target}", target_ref).strip_edges()
			if not cmd.is_empty():
				_dispatch_git_command(cmd)


func _is_above_hand_zone(global_pos: Vector2) -> bool:
	var cockpit_rect: Rect2 = bottom_cockpit_panel.get_global_rect()
	return global_pos.y < (cockpit_rect.position.y + 8.0)

func _card_requires_file_target(card: CardView) -> bool:
	if card == null:
		return false
	return card.requires_file_target()


func _is_file_valid_for_card(card_id: String, file_dict: Dictionary) -> bool:
	var status: String = str(file_dict.get("status", "clean")).to_lower()
	var in_head: bool = bool(file_dict.get("in_head", false))
	var in_index: bool = bool(file_dict.get("in_index", false))
	if status == "ignored":
		return false
	match card_id:
		"restore_staged":
			return status == "staged" or status == "staged_and_modified"
		"rm_cached":
			return status == "staged" or status == "staged_and_modified" or in_index or in_head
		"restore_wd":
			return (status == "modified" or status == "staged_and_modified" or status == "deleted") and (in_head or in_index)
		"add_patch":
			return status == "modified" or status == "staged_and_modified" or status == "untracked" or status == "deleted" or status == "conflicted"
		"blame_lens":
			return in_head
		_:
			return status != "clean"


func _pick_best_file_for_card(card_id: String) -> String:
	var raw_files: Variant = _last_snapshot.get("files", [])
	if raw_files is Array:
		var fallback_path: String = ""
		for item: Variant in raw_files:
			if not (item is Dictionary):
				continue
			var f: Dictionary = item
			var p: String = str(f.get("path", ""))
			if p.is_empty():
				continue
			if _is_file_valid_for_card(card_id, f):
				# Prioritize sensitive/high-signal targets like .env when unstaging/untracking.
				if (card_id == "restore_staged" or card_id == "rm_cached") and (p == ".env" or p.ends_with(".env")):
					return p
				if fallback_path.is_empty():
					fallback_path = p
		return fallback_path
	return ""


func _pick_default_dirty_file() -> String:
	var raw_files: Variant = _last_snapshot.get("files", [])
	if raw_files is Array:
		for item: Variant in raw_files:
			if item is Dictionary:
				var f: Dictionary = item
				var st: String = str(f.get("status", "clean"))
				if st == "modified" or st == "untracked" or st == "staged_and_modified" or st == "conflicted" or st == "staged":
					return str(f.get("path", ""))
	return ""


func _pick_default_target_hint(card: CardView) -> String:
	if _card_requires_file_target(card):
		var df: String = _pick_best_file_for_card(card.card_id)
		return df if not df.is_empty() else "ui.ts"
	var raw_refs: Variant = _last_snapshot.get("refs", [])
	if raw_refs is Array:
		for item: Variant in raw_refs:
			if item is Dictionary and str((item as Dictionary).get("short_name", "")) == "origin/main":
				return "origin/main"
	return "main"

func _set_terminal_preview_echo(text: String) -> void:
	_suppress_cli_preview = true
	terminal_line_edit.text = text
	terminal_line_edit.caret_column = text.length()
	_suppress_cli_preview = false


# ==================== CONFLICT RESOLUTION MODAL FLOW ====================

func _show_conflict_modal(conflict_data: Dictionary) -> void:
	var modal: ConflictResolverModal = null
	if _active_conflict_modal != null and is_instance_valid(_active_conflict_modal):
		modal = _active_conflict_modal
	else:
		var inst: Node = CONFLICT_MODAL_SCENE.instantiate()
		if not (inst is ConflictResolverModal):
			_append_pty_error("Failed to instantiate ConflictResolverModal.")
			return
		modal = inst as ConflictResolverModal
		_active_conflict_modal = modal
		modal.resolution_submitted.connect(_on_conflict_resolution_submitted)
		modal.file_selected.connect(_on_conflict_modal_file_selected)
		modal.closed.connect(_on_conflict_modal_closed)

		var stack: Node = _get_screen_stack()
		if stack != null and stack.has_method(&"push_modal"):
			stack.call("push_modal", modal, self)
		else:
			add_child(modal)

	var files_val: Variant = _last_snapshot.get("files", [])
	if files_val is Array:
		modal.set_file_queue(files_val as Array)
	modal.load_conflict_data(conflict_data)


func _on_conflict_modal_file_selected(rel_path: String) -> void:
	open_conflict_modal_for_path(rel_path)


func _on_conflict_modal_closed() -> void:
	_active_conflict_modal = null


func _on_conflict_resolution_submitted(rel_path: String, resolved_content: String, stage_with_git_add: bool) -> void:
	_active_conflict_modal = null
	if stage_with_git_add:
		# Trigger visual shatter animation on any linked conflict curse card in fallback mode
		# (in live mode BattleEngine removes the curse and CardHand.sync_hand plays shatter automatically).
		if not _phase1_bridge_active:
			for c: CardView in card_hand.get_all_cards():
				if c.card_kind == "curse":
					var linked: String = str(c.card_data.get("linked_file", ""))
					if linked.is_empty() or linked == rel_path:
						c.play_purge_animation()
						break

	if is_phase1_bridge_active() and _bridge.has_method(&"resolve_conflict_file"):
		_bridge.call("resolve_conflict_file", rel_path, resolved_content, stage_with_git_add)
	else:
		pty_drawer.append_system_line(
			"Resolved %s (%s) — offline fallback preview."
			% [rel_path, "saved + git add" if stage_with_git_add else "saved to workdir"]
		)


# ==================== TERMINAL / PTY / TAB COMPLETION ====================

func _dispatch_git_command(cmd_line: String) -> void:
	var trimmed: String = cmd_line.strip_edges()
	if trimmed.is_empty():
		return
	if _command_history.is_empty() or _command_history[_command_history.size() - 1] != trimmed:
		_command_history.append(trimmed)
	_history_cursor = _command_history.size()

	pty_drawer.hide_completions()
	dag_canvas.clear_preview()
	_set_pty_expanded(true)
	if is_bridge_active():
		_bridge.call("run_command_async", trimmed)
	else:
		pty_drawer.append_system_line("[offline preview] $ %s (GitSpireBridge dylib not loaded)" % trimmed)


func _on_terminal_submitted(text: String) -> void:
	if pty_drawer.is_completions_visible():
		var accepted: String = pty_drawer.accept_selected()
		if not accepted.is_empty():
			terminal_line_edit.text = accepted
			terminal_line_edit.caret_column = accepted.length()
			return
	var trimmed: String = text.strip_edges()
	terminal_line_edit.clear()
	if trimmed.is_empty():
		return
	_dispatch_git_command(trimmed)


func _on_terminal_run_button_pressed() -> void:
	_on_terminal_submitted(terminal_line_edit.text)
	terminal_line_edit.grab_focus()


func _on_terminal_text_changed(new_text: String) -> void:
	if _suppress_cli_preview or _dragging_card != null:
		return
	_update_live_cli_dag_preview(new_text)


func _update_live_cli_dag_preview(cmd_text: String) -> void:
	var trimmed: String = cmd_text.strip_edges()
	if not trimmed.begins_with("git rebase ") and not trimmed.begins_with("git cherry-pick "):
		dag_canvas.clear_preview()
		return
	var parts: PackedStringArray = trimmed.split(" ", false)
	if parts.size() < 3:
		dag_canvas.clear_preview()
		return
	var ref_arg: String = parts[parts.size() - 1]
	if ref_arg.begins_with("-"):
		dag_canvas.clear_preview()
		return
	var target_oid: String = _resolve_ref_to_oid(ref_arg)
	if target_oid.is_empty():
		dag_canvas.clear_preview()
		return
	var projected: Array = _compute_fallback_projected_commits() if parts[1] == "rebase" else [target_oid]
	dag_canvas.set_preview_from_dict(target_oid, projected, FuiThemeBuilder.ACCENT_SYSTEM)


func _on_terminal_line_gui_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key_ev: InputEventKey = event
	if not key_ev.pressed:
		return

	if key_ev.keycode == KEY_TAB:
		_handle_terminal_tab()
		terminal_line_edit.accept_event()
		return

	if key_ev.keycode == KEY_ESCAPE and pty_drawer.is_completions_visible():
		pty_drawer.hide_completions()
		terminal_line_edit.accept_event()
		return

	if pty_drawer.is_completions_visible():
		if key_ev.keycode == KEY_UP:
			pty_drawer.move_selection(-1)
			terminal_line_edit.accept_event()
			return
		elif key_ev.keycode == KEY_DOWN:
			pty_drawer.move_selection(1)
			terminal_line_edit.accept_event()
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


func _handle_terminal_tab() -> void:
	if pty_drawer.is_completions_visible():
		var accepted: String = pty_drawer.accept_selected()
		if not accepted.is_empty():
			terminal_line_edit.text = accepted
			terminal_line_edit.caret_column = accepted.length()
			_update_live_cli_dag_preview(accepted)
		return

	var items: Array = _fetch_completions(terminal_line_edit.text)
	if items.is_empty():
		return
	if items.size() == 1 and items[0] is Dictionary:
		var single: Dictionary = items[0]
		var ins: String = str(single.get("insert_text", single.get("label", "")))
		if not ins.is_empty():
			terminal_line_edit.text = ins
			terminal_line_edit.caret_column = ins.length()
			_update_live_cli_dag_preview(ins)
		return
	_set_pty_expanded(true)
	pty_drawer.show_completions(items)


func _fetch_completions(prefix: String) -> Array:
	if is_phase1_bridge_active() and _bridge.has_method(&"request_completions"):
		var raw_json: String = str(_bridge.call("request_completions", prefix))
		var parsed: Variant = JSON.parse_string(raw_json)
		if parsed is Array:
			return parsed as Array

	# Offline fallback completions from current snapshot
	var fallback: Array = []
	var refs_val: Variant = _last_snapshot.get("refs", [])
	if refs_val is Array:
		for item: Variant in refs_val:
			if item is Dictionary:
				var r: Dictionary = item
				var sname: String = str(r.get("short_name", ""))
				if not sname.is_empty():
					fallback.append({
						"insert_text": prefix + sname,
						"label": sname,
						"detail": str(r.get("target_oid", "")).left(4),
						"kind": str(r.get("kind", "branch")),
					})
	return fallback


func _on_pty_macro_requested(cmd: String) -> void:
	terminal_line_edit.text = cmd
	terminal_line_edit.caret_column = cmd.length()
	terminal_line_edit.grab_focus()
	_update_live_cli_dag_preview(cmd)


func _on_pty_completion_accepted(insert_text: String) -> void:
	if insert_text.is_empty():
		return
	terminal_line_edit.text = insert_text
	terminal_line_edit.caret_column = insert_text.length()
	terminal_line_edit.grab_focus()
	_update_live_cli_dag_preview(insert_text)


# ==================== TOP & COCKPIT CONTROLS ====================

func _on_toggle_pty_pressed() -> void:
	_set_pty_expanded(not _pty_expanded)


func _set_pty_expanded(expanded: bool) -> void:
	_pty_expanded = expanded
	pty_drawer.visible = expanded
	card_hand.visible = not expanded
	if not expanded:
		pty_drawer.hide_completions()
	toggle_pty_button.text = "[ ` ] 收起 PTY ▾" if expanded else "[ ` ] 展开 PTY ▴"
	terminal_status_dot.color = FuiThemeBuilder.ACCENT_SYSTEM if expanded else FuiThemeBuilder.ACCENT_ACTION
	if is_inside_tree():
		if expanded:
			terminal_line_edit.grab_focus()
		else:
			var vp: Viewport = get_viewport()
			if vp != null and (vp.gui_get_focus_owner() == null or vp.gui_get_focus_owner() == terminal_line_edit):
				_apply_initial_battle_focus()


func _on_cli_mode_toggled(toggled_on: bool) -> void:
	_set_pty_expanded(toggled_on)


func _on_xray_toggled(toggled_on: bool) -> void:
	_play_sfx(&"play_ui_click")
	if not toggled_on:
		if _active_xray_overlay != null and is_instance_valid(_active_xray_overlay):
			_active_xray_overlay.call("_close_overlay")
		return
	open_xray_overlay()


func _on_undo_pressed() -> void:
	_play_sfx(&"play_ui_click")
	if is_phase1_bridge_active() and _bridge.has_method(&"undo_step"):
		_bridge.call("undo_step")
	else:
		_dispatch_git_command("git reflog -n 5")


func _on_map_pressed() -> void:
	_play_sfx(&"play_ui_click")
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"is_in_puzzle_mode") and bool(director.call("is_in_puzzle_mode")):
		director.call("open_puzzle_archive")
	elif director != null and bool(director.call("is_in_campaign_run")):
		director.call("goto_map")
	elif director != null and bool(director.call("is_battle_managed")):
		director.call("goto_title")
	else:
		pty_drawer.append_system_line("独立演练模式未绑定战役路线图；从主菜单启动战役或扩展模式。")

func _on_deck_pressed() -> void:
	_play_sfx(&"play_ui_click")
	var cards_to_show: Array = []
	var director: Node = _get_game_director()
	if director != null and bool(director.call("is_in_campaign_run")):
		var run_st: Variant = director.call("get_cached_run_state")
		if run_st is Dictionary:
			var d_val: Variant = (run_st as Dictionary).get("deck", [])
			if d_val is Array:
				cards_to_show = d_val as Array
	if cards_to_show.is_empty():
		var hand_val: Variant = _last_battle_state.get("hand", [])
		if hand_val is Array:
			cards_to_show = hand_val as Array
	var modal := DeckViewerModal.new()
	var stack: Node = _get_screen_stack()
	if stack != null and stack.has_method(&"push_modal"):
		stack.call("push_modal", modal, self)
	else:
		add_child(modal)
	modal.load_deck(cards_to_show)


func _on_end_turn_pressed() -> void:
	_play_sfx(&"play_turn_end")
	_cancel_pending_target_mode(false)
	dag_canvas.clear_preview()
	aiming_overlay.clear_aim()
	if is_phase1_bridge_active() and _bridge.has_method(&"end_turn"):
		_bridge.call("end_turn")
	else:
		pty_drawer.append_system_line("END PHASE signaled (offline fallback mode).")
		show_action_toast("✓ 回合已结束，正在补充 AP 并抽牌", false)

func _on_restart_encounter_pressed() -> void:
	_play_sfx(&"play_ui_click")
	outcome_overlay.visible = false
	var is_victory: bool = (str(_last_battle_state.get("outcome", "")).to_lower() == "victory")
	var director: Node = _get_game_director()
	var has_puzzle: bool = not _current_puzzle_meta.is_empty()
	var is_tutorial: bool = not _current_tutorial_meta.is_empty()

	if has_puzzle and is_victory:
		var next_case: String = str(_current_puzzle_meta.get("next_case_id", "")).strip_edges()
		if director != null and director.has_method(&"advance_puzzle_case"):
			director.call("advance_puzzle_case", next_case)
			return
		elif not next_case.is_empty() and is_phase1_bridge_active() and _bridge.has_method(&"start_puzzle_case"):
			var base_dir_p: String = OS.get_user_data_dir().path_join("sandboxes")
			var data_dir_p: String = ProjectSettings.globalize_path("res://data")
			var cli_p: bool = bool(_last_battle_state.get("pure_cli_mode", false))
			_bridge.call("start_puzzle_case", base_dir_p, data_dir_p, next_case, cli_p)
			return

	if is_tutorial and not has_puzzle and is_victory:
		var next_id: String = str(_current_tutorial_meta.get("next_encounter_id", "")).strip_edges()
		if director != null and director.has_method(&"advance_tutorial_or_campaign"):
			director.call("advance_tutorial_or_campaign", next_id)
			return
		elif not next_id.is_empty() and is_phase1_bridge_active() and _bridge.has_method(&"start_encounter"):
			var base_dir_tut: String = OS.get_user_data_dir().path_join("sandboxes")
			var data_dir_tut: String = ProjectSettings.globalize_path("res://data")
			_bridge.call("start_encounter", base_dir_tut, data_dir_tut, next_id, _current_seed, false)
			return

	if director != null and bool(director.call("is_in_campaign_run")):
		var hp: int = int(_last_battle_state.get("hp", 0))
		var pure_cli: bool = bool(_last_battle_state.get("pure_cli_intact", false))
		director.call("complete_current_battle", is_victory, hp, pure_cli)
		return

	if has_puzzle:
		_on_reset_puzzle_pressed()
		return

	var enc_to_restart: String = str(_last_battle_state.get("encounter_id", DEFAULT_ENCOUNTER_ID)).strip_edges()
	if enc_to_restart.is_empty():
		enc_to_restart = DEFAULT_ENCOUNTER_ID
	_current_seed += 1
	if is_phase1_bridge_active() and _bridge.has_method(&"start_encounter"):
		var base_dir: String = OS.get_user_data_dir().path_join("sandboxes")
		var data_dir: String = ProjectSettings.globalize_path("res://data")
		_bridge.call("start_encounter", base_dir, data_dir, enc_to_restart, _current_seed, false)
	else:
		_load_fallback_demo_mode("Restarted fallback Act 2 demo encounter.")
	_apply_initial_battle_focus()
func _on_commit_selected(oid: String, short_oid: String) -> void:
	if _pending_target_card != null and is_instance_valid(_pending_target_card) and _pending_target_card.requires_commit_target():
		var chosen_card: CardView = _pending_target_card
		var target_ref: String = dag_canvas.get_commit_primary_ref(oid)
		if target_ref.is_empty():
			target_ref = short_oid
		_cancel_pending_target_mode(false)
		_execute_play_card(chosen_card, target_ref)
		return
	pty_drawer.append_system_line("Selected commit %s (%s)" % [short_oid, oid.left(12)])
func _on_commit_hash_requested(short_oid: String) -> void:
	var cur: String = terminal_line_edit.text
	var separator: String = "" if (cur.is_empty() or cur.ends_with(" ")) else " "
	terminal_line_edit.text = cur + separator + short_oid
	terminal_line_edit.caret_column = terminal_line_edit.text.length()
	terminal_line_edit.grab_focus()


func _append_pty_error(msg: String) -> void:
	pty_drawer.append_error_line(msg)
	show_action_toast("! %s" % msg, true)

# ==================== TELEMETRY WIDGET BUILDERS ====================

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
		elif i == filled - 1 and filled > 0:
			seg.color = FuiThemeBuilder.ACCENT_ACTION
		else:
			seg.color = Color("1d222b")
		stability_segments.add_child(seg)
	stability_value_label.text = "%d/%d" % [current_hp, max_hp]


func _build_relic_rail_from_state(relics: Array) -> void:
	for child: Node in relic_slots.get_children():
		child.queue_free()
	var rendered: int = 0
	for item: Variant in relics:
		if not (item is Dictionary):
			continue
		var r: Dictionary = item
		var rid: String = str(r.get("id", ""))
		var rname: String = str(r.get("name", rid))
		var rdesc: String = str(r.get("desc", ""))
		var triggered: int = int(r.get("triggered_count", 0))
		var is_charged: bool = triggered > 0 or rid == "reflog_watch"

		var slot := PanelContainer.new()
		slot.custom_minimum_size = Vector2(26.0, 26.0)
		slot.tooltip_text = "%s\n%s" % [rname, rdesc]
		var border_col: Color = FuiThemeBuilder.ACCENT_ACTION if is_charged else FuiThemeBuilder.BORDER_FOCUS
		slot.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color("13171d"), border_col, 1, 2, 1))
		var lbl := Label.new()
		lbl.text = RELIC_GLYPHS.get(rid, "◇")
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION if is_charged else Color("cfd6e0"))
		slot.add_child(lbl)
		relic_slots.add_child(slot)
		rendered += 1

	var empty_sockets: int = maxi(0, 6 - rendered)
	for _i: int in range(empty_sockets):
		var empty_slot := PanelContainer.new()
		empty_slot.custom_minimum_size = Vector2(26.0, 26.0)
		empty_slot.add_theme_stylebox_override("panel", FuiThemeBuilder.make_box(Color.TRANSPARENT, Color("222831"), 1, 2, 1))
		relic_slots.add_child(empty_slot)


func _build_ap_bars(current_ap: int, max_ap: int) -> void:
	for child: Node in ap_bars_hbox.get_children():
		child.queue_free()
	var is_unlimited: bool = max_ap >= 50
	ap_value_label.text = "∞" if is_unlimited else ("%d/%d" % [current_ap, max_ap])
	var visual_bars: int = 5 if is_unlimited else clampi(max_ap, 1, 10)
	for i: int in range(visual_bars):
		var bar := ColorRect.new()
		bar.custom_minimum_size = Vector2(0.0, 6.0)
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bar.color = FuiThemeBuilder.ACCENT_SYSTEM if is_unlimited else (FuiThemeBuilder.ACCENT_ACTION if i < current_ap else Color("232a35"))
		ap_bars_hbox.add_child(bar)


func _rebuild_assertions_from_list(assertions: Array) -> void:
	for child: Node in assertion_list_vbox.get_children():
		child.queue_free()
	var passed_count: int = 0
	for item: Variant in assertions:
		if not (item is Dictionary):
			continue
		var a: Dictionary = item
		var passed: bool = bool(a.get("passed", false))
		var label_txt: String = str(a.get("label", ""))
		if passed:
			passed_count += 1
		assertion_list_vbox.add_child(_make_assertion_card(passed, label_txt))
	assertions_count_label.text = "%d / %d" % [passed_count, assertions.size()]


func _rebuild_assertions_from_snapshot(snapshot: Dictionary) -> void:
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

	var has_conflict: bool = not _first_conflicted_path.is_empty()
	var is_rebased: bool = false
	if has_origin_main and not head_oid.is_empty() and not has_conflict:
		is_rebased = _is_ancestor_in_snapshot(snapshot, origin_oid, head_oid)

	_rebuild_assertions_from_list([
		{"label": "已拉取远端 origin/main 提交", "passed": has_origin_main},
		{"label": "feat/auth 线性变基至 origin/main 且无冲突", "passed": is_rebased},
	])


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
	mark.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM if passed else FuiThemeBuilder.ACCENT_ACTION)
	hbox.add_child(mark)

	var text_lbl := Label.new()
	text_lbl.text = description
	text_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text_lbl.add_theme_font_size_override("font_size", 11)
	text_lbl.add_theme_color_override("font_color", Color("b7d8dc") if passed else FuiThemeBuilder.TEXT_PRIMARY)
	hbox.add_child(text_lbl)
	return panel


func _update_outcome_overlay(outcome: String, turns: int, hp: int, max_hp: int, pure_cli_intact: bool) -> void:
	if outcome != "victory" and outcome != "defeat":
		_last_outcome_announced = "ongoing"
		_recorded_puzzle_clear_key = ""
		outcome_overlay.visible = false
		return

	var is_victory: bool = (outcome == "victory")
	if _last_outcome_announced != outcome:
		_last_outcome_announced = outcome
		if is_victory:
			_play_sfx(&"play_victory_chord")
		else:
			_play_sfx(&"play_conflict_glitch")

	var accent: Color = FuiThemeBuilder.ACCENT_SYSTEM if is_victory else FuiThemeBuilder.ACCENT_DANGER
	var has_puzzle: bool = not _current_puzzle_meta.is_empty()
	var is_tutorial: bool = not _current_tutorial_meta.is_empty()
	var director: Node = _get_game_director()
	var in_campaign: bool = (director != null and bool(director.call("is_in_campaign_run")))

	outcome_stars_label.visible = false
	outcome_case_story_panel.visible = false
	outcome_archive_button.visible = false

	if has_puzzle and is_victory:
		var steps_taken: int = int(_last_battle_state.get("steps_taken", turns))
		var par_steps: int = maxi(1, int(_last_battle_state.get("par_steps", _current_puzzle_meta.get("par_steps", 2))))
		var star_rating: int = int(_last_battle_state.get("star_rating", _compute_star_rating(steps_taken, par_steps)))
		var ch_no: int = int(_current_puzzle_meta.get("chapter", 1))
		var ord_no: int = int(_current_puzzle_meta.get("order_in_chapter", 1))
		var next_case: String = str(_current_puzzle_meta.get("next_case_id", "")).strip_edges()
		var enc_id: String = str(_last_battle_state.get("encounter_id", "")).strip_edges()

		# Record persistent puzzle clear atomically via Rust bridge once per victory
		var clear_key: String = "%s#%d#%d" % [enc_id, steps_taken, star_rating]
		if not enc_id.is_empty() and _recorded_puzzle_clear_key != clear_key:
			_recorded_puzzle_clear_key = clear_key
			if _bridge != null and _bridge.has_method(&"record_puzzle_clear"):
				var save_dir: String = director.call("get_save_dir") if (director != null and director.has_method(&"get_save_dir")) else OS.get_user_data_dir().path_join("saves")
				_bridge.call("record_puzzle_clear", save_dir, enc_id, steps_taken, star_rating, pure_cli_intact)

		outcome_index_label.text = "✓ 第 %d 章 · 案例 %02d 通关 // TOPOLOGY SOLVED" % [ch_no, ord_no]
		outcome_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		outcome_title_label.text = str(_last_battle_state.get("title", "拓扑解谜已收口"))
		outcome_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)

		outcome_stars_label.visible = true
		outcome_stars_label.text = _format_stars(star_rating)
		outcome_stars_label.add_theme_color_override(
			"font_color",
			FuiThemeBuilder.ACCENT_ACTION if star_rating >= 3 else FuiThemeBuilder.ACCENT_SYSTEM
		)
		outcome_stats_label.text = "用时 %d 步 · Par %d 步" % [steps_taken, par_steps]
		outcome_cli_badge.visible = pure_cli_intact
		outcome_cli_badge.text = "★ 纯 CLI 专家"

		var origin_str: String = str(_current_puzzle_meta.get("open_source_origin", "")).strip_edges()
		var story_str: String = str(_current_puzzle_meta.get("real_world_story", "")).strip_edges()
		var source_url: String = str(_current_puzzle_meta.get("source_url", "")).strip_edges()
		if not origin_str.is_empty() or not story_str.is_empty():
			outcome_case_story_panel.visible = true
			outcome_case_origin_label.text = origin_str
			outcome_case_body_label.text = story_str
			outcome_case_source_label.text = ("SOURCE: %s" % source_url) if not source_url.is_empty() else ""
			outcome_case_source_label.visible = not source_url.is_empty()

		outcome_archive_button.visible = true
		restart_encounter_button.text = "进入下一关 ▸" if not next_case.is_empty() else "全部通关 · 返回目录 ▸"
	elif is_tutorial and is_victory:
		var lesson_no: int = int(_current_tutorial_meta.get("lesson_number", 1))
		var total_lessons: int = maxi(1, int(_current_tutorial_meta.get("total_lessons", 6)))
		var next_id: String = str(_current_tutorial_meta.get("next_encounter_id", "")).strip_edges()
		var takeaway: String = str(_current_tutorial_meta.get("command_explained", "")).strip_edges()
		outcome_index_label.text = "✓ 第 %d/%d 课已完成 // LESSON COMPLETE" % [lesson_no, total_lessons]
		outcome_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		outcome_title_label.text = "✓ 第 %d/%d 课掌握：%s" % [lesson_no, total_lessons, str(_current_tutorial_meta.get("concept_title", "核心概念"))]
		outcome_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
		outcome_stats_label.text = takeaway if not takeaway.is_empty() else ("用时回合: %d   ·   剩余稳定度: %d/%d" % [turns, hp, max_hp])
		outcome_cli_badge.visible = false
		if not next_id.is_empty():
			restart_encounter_button.text = "进入下一课 (第 %d/%d 课) ▸" % [lesson_no + 1, total_lessons]
		else:
			restart_encounter_button.text = "毕业！开启第一幕正式战役 ▸"
	else:
		outcome_index_label.text = "ENCOUNTER RESOLVED // VICTORY" if is_victory else "ENCOUNTER FAILED // REPOSITORY COLLAPSED"
		outcome_index_label.add_theme_color_override("font_color", accent)
		outcome_title_label.text = "事故已收口 · 全部击破条件已达成" if is_victory else "仓库稳定度归零 · 事故失控"
		outcome_title_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
		outcome_stats_label.text = "用时回合: %d   ·   剩余稳定度: %d/%d" % [turns, hp, max_hp]
		outcome_cli_badge.visible = is_victory and pure_cli_intact
		outcome_cli_badge.text = "★ PURE CLI MASTER"

		if in_campaign:
			restart_encounter_button.text = "继续爬塔 · 领取奖励 ▸" if is_victory else "返回高塔结算 ▸"
		elif has_puzzle:
			outcome_archive_button.visible = true
			restart_encounter_button.text = "重置本关再试 ▸"
		elif is_tutorial:
			restart_encounter_button.text = "重练本课 ▸"
		else:
			restart_encounter_button.text = "重新挑战 ▸"

	var banner_sb: StyleBoxFlat = FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, accent, 1, 24, 20)
	banner_sb.border_width_top = 4
	outcome_banner_panel.add_theme_stylebox_override("panel", banner_sb)

	outcome_overlay.visible = true
	restart_encounter_button.grab_focus()

func _resolve_ref_to_oid(ref_arg: String) -> String:
	var raw_refs: Variant = _last_snapshot.get("refs", [])
	if raw_refs is Array:
		for item: Variant in raw_refs:
			if item is Dictionary:
				var r: Dictionary = item
				if str(r.get("short_name", "")) == ref_arg or str(r.get("full_name", "")) == ref_arg:
					return str(r.get("target_oid", ""))
	var raw_commits: Variant = _last_snapshot.get("commits", [])
	if raw_commits is Array:
		for item: Variant in raw_commits:
			if item is Dictionary:
				var c: Dictionary = item
				var oid: String = str(c.get("oid", ""))
				if oid == ref_arg or str(c.get("short_oid", "")) == ref_arg or oid.begins_with(ref_arg):
					return oid
	return ""


func _compute_fallback_projected_commits() -> Array:
	var replay: Array = []
	var head_val: Variant = _last_snapshot.get("head", {})
	var head_oid: String = str(head_val.get("commit_oid", "")) if head_val is Dictionary else ""
	var raw_commits: Variant = _last_snapshot.get("commits", [])
	if raw_commits is Array:
		for item: Variant in raw_commits:
			if item is Dictionary:
				var c: Dictionary = item
				if not bool(c.get("is_dangling", false)) and int(c.get("lane", 0)) == 2:
					replay.append({
						"oid": str(c.get("oid", "")),
						"short_oid": str(c.get("short_oid", "")),
						"summary": str(c.get("summary", "")),
					})
	if replay.is_empty() and not head_oid.is_empty():
		replay.append({"oid": head_oid, "short_oid": head_oid.left(4), "summary": "HEAD"})
	return replay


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


func _get_screen_stack() -> Node:
	if not is_inside_tree():
		return null
	return get_tree().root.get_node_or_null("ScreenStack")


func _apply_fui_styling() -> void:
	top_telemetry_bar.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_BAR, Color.TRANSPARENT, 0, 14, 6)
	)
	bottom_cockpit_panel.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 14, 8)
	)
	terminal_input_bar.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(FuiThemeBuilder.BG_TERMINAL, Color.TRANSPARENT, 0, 14, 8)
	)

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
	terminal_prompt_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)

	matrix_legend_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)

	# Puzzle right-column panels (Open-source origin, Branch protections, Live trap diagnostics)
	var origin_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e161d"), Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.45), 1, 10, 6)
	origin_sb.border_width_left = 3
	origin_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	puzzle_origin_panel.add_theme_stylebox_override("panel", origin_sb)
	puzzle_origin_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	puzzle_origin_value_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)

	var prot_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("181012"), Color(FuiThemeBuilder.ACCENT_DANGER, 0.55), 1, 10, 6)
	prot_sb.border_width_left = 3
	prot_sb.border_color = FuiThemeBuilder.ACCENT_DANGER
	branch_protection_panel.add_theme_stylebox_override("panel", prot_sb)
	branch_protection_header_label.add_theme_color_override("font_color", Color("ff808e"))

	var trap_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("22110e"), FuiThemeBuilder.ACCENT_ACTION, 1, 10, 7)
	trap_sb.border_width_left = 4
	trap_sb.border_color = FuiThemeBuilder.ACCENT_DANGER
	trap_alert_panel.add_theme_stylebox_override("panel", trap_sb)
	trap_alert_title_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
	trap_alert_explanation_label.add_theme_color_override("font_color", Color("ffdcd0"))
	trap_alert_fix_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	trap_undo_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	trap_undo_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	trap_undo_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	trap_undo_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	# Bottom puzzle telemetry & actions styling
	puzzle_steps_header_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	puzzle_steps_value_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	puzzle_star_preview_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	puzzle_undo_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("111b22"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 8, 4))
	puzzle_undo_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	puzzle_reset_left_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("19130f"), FuiThemeBuilder.ACCENT_ACTION, 1, 8, 4))
	puzzle_reset_left_button.add_theme_color_override("font_color", Color("ffa37a"))

	puzzle_briefing_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("111b22"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 8, 6))
	puzzle_briefing_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	puzzle_reset_right_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("19130f"), FuiThemeBuilder.ACCENT_ACTION, 1, 8, 6))
	puzzle_reset_right_button.add_theme_color_override("font_color", Color("ffa37a"))
	puzzle_pty_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.BORDER_FOCUS, 1, 8, 6))
	puzzle_pty_button.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)

	var story_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e151d"), Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.48), 1, 14, 10)
	story_sb.border_width_left = 3
	story_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	outcome_case_story_panel.add_theme_stylebox_override("panel", story_sb)
	outcome_case_header_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	outcome_case_origin_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	outcome_case_body_label.add_theme_color_override("font_color", Color("cfd6e0"))
	outcome_case_source_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)
	outcome_archive_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("111b22"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 12, 8))
	outcome_archive_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	# Interactive Live MissionGuideBar (above DagCanvas)
	var guide_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e151d"), Color("22303e"), 1, 12, 7)
	guide_sb.border_width_left = 3
	guide_sb.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	mission_guide_bar.add_theme_stylebox_override("panel", guide_sb)
	mission_headline_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_PRIMARY)
	mission_detail_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)

	var toggle_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("111b24"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 8, 3)
	mission_guide_toggle_button.add_theme_stylebox_override("normal", toggle_sb)
	mission_guide_toggle_button.add_theme_stylebox_override("pressed", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM, Color.WHITE))
	mission_guide_toggle_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	mission_guide_toggle_button.add_theme_color_override("font_pressed_color", FuiThemeBuilder.BG_CANVAS)

	var brief_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("19120e"), FuiThemeBuilder.ACCENT_ACTION, 1, 8, 3)
	tutorial_briefing_button.add_theme_stylebox_override("normal", brief_sb)
	tutorial_briefing_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
	tutorial_briefing_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	tutorial_briefing_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	var cheat_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0b1016"), Color("22303e"), 1, 12, 7)
	cheat_sb.border_width_left = 3
	cheat_sb.border_color = FuiThemeBuilder.ACCENT_ACTION
	mission_cheat_sheet_panel.add_theme_stylebox_override("panel", cheat_sb)
	for child: Node in mission_cheat_sheet_panel.find_children("*", "Label", true, false):
		(child as Label).add_theme_color_override("font_color", Color("cfd6e0"))

	var toast_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("12161c"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 14, 7)
	toast_sb.border_width_left = 3
	action_toast_panel.add_theme_stylebox_override("panel", toast_sb)
	# Branch strip panel
	var branch_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("11151b"), Color("242b35"), 1, 10, 4)
	branch_box.border_width_left = 3
	branch_box.border_color = FuiThemeBuilder.ACCENT_SYSTEM
	branch_strip_panel.add_theme_stylebox_override("panel", branch_box)

	# Conflict CTA (Alert Crimson) & Rebase Continue (Instrument Cyan / Signal Orange)
	var conflict_sb: StyleBoxFlat = FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_DANGER)
	conflict_cta_button.add_theme_stylebox_override("normal", conflict_sb)
	conflict_cta_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff5768"), Color.WHITE))
	conflict_cta_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	conflict_cta_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	var rebase_cont_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0f1d22"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 10, 6)
	rebase_cont_sb.border_width_left = 3
	rebase_continue_button.add_theme_stylebox_override("normal", rebase_cont_sb)
	rebase_continue_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM, Color.WHITE))
	rebase_continue_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	rebase_continue_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	# Bisect Action Strip (top of DAG)
	var bisect_sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("16120e"), FuiThemeBuilder.ACCENT_ACTION, 1, 12, 4)
	bisect_sb.border_width_left = 3
	bisect_action_strip.add_theme_stylebox_override("panel", bisect_sb)
	bisect_status_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	bisect_good_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("0d1c20"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 8, 3))
	bisect_good_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
	bisect_bad_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("221015"), FuiThemeBuilder.ACCENT_DANGER, 1, 8, 3))
	bisect_bad_button.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
	bisect_reset_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_box(Color("141820"), FuiThemeBuilder.BORDER_FOCUS, 1, 8, 3))
	bisect_reset_button.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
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

	# Signal Orange End Turn switch
	end_turn_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	end_turn_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	end_turn_button.add_theme_stylebox_override("pressed", FuiThemeBuilder.make_accent_button_box(Color("d94a0f"), Color.WHITE))
	end_turn_button.add_theme_stylebox_override("focus", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION, Color.WHITE))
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
	terminal_run_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_SYSTEM))
	terminal_run_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("52d4e0"), Color.WHITE))
	terminal_run_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	terminal_run_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)

	toggle_pty_button.add_theme_stylebox_override(
		"normal",
		FuiThemeBuilder.make_box(FuiThemeBuilder.SURFACE_CARD, FuiThemeBuilder.ACCENT_SYSTEM, 1, 10, 4)
	)

	# Outcome scrim overlay & restart button
	outcome_overlay.add_theme_stylebox_override(
		"panel",
		FuiThemeBuilder.make_box(Color(0.0196078, 0.0235294, 0.0313726, 0.78), Color.TRANSPARENT, 0, 0, 0)
	)
	outcome_cli_badge.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
	restart_encounter_button.add_theme_stylebox_override("normal", FuiThemeBuilder.make_accent_button_box(FuiThemeBuilder.ACCENT_ACTION))
	restart_encounter_button.add_theme_stylebox_override("hover", FuiThemeBuilder.make_accent_button_box(Color("ff7338"), Color.WHITE))
	restart_encounter_button.add_theme_color_override("font_color", FuiThemeBuilder.BG_CANVAS)
	restart_encounter_button.add_theme_color_override("font_hover_color", FuiThemeBuilder.BG_CANVAS)


# ==================== FALLBACK DEMO DATA ====================

func _build_fallback_battle_state() -> Dictionary:
	return {
		"encounter_id": DEFAULT_ENCOUNTER_ID,
		"title": "分叉巨兽 · 凌晨热修事故",
		"act": 2,
		"floor": 6,
		"turn": 1,
		"par_turns": 4,
		"hp": 72,
		"max_hp": 80,
		"ap": 3,
		"max_ap": 3,
		"pure_cli_mode": false,
		"pure_cli_intact": true,
		"can_undo": false,
		"outcome": "ongoing",
		"enemy_name": "AI 队友 origin",
		"enemy_dialogue": "刚往 main 推了紧急热修，别强推覆盖！",
		"next_intent": {
			"turn": 1,
			"title": "强推袭击",
			"desc": "推送 hotfix · 修改 auth.ts 制造分叉冲突",
			"damage": 15,
			"resolved": false,
		},
		"relics": [
			{"id": ".gitignore", "name": ".gitignore 护符", "desc": "自动忽略日志与构建产物", "triggered_count": 0},
			{"id": "rerere", "name": "rerere 印记", "desc": "自动记忆冲突解法", "triggered_count": 0},
			{"id": "reflog_watch", "name": "reflog 怀表", "desc": "显影幽灵提交", "triggered_count": 1},
			{"id": "pre_commit_shield", "name": "pre-commit 护盾", "desc": "拦截突发伤害", "triggered_count": 0},
		],
		"hand": [
			{
				"instance_id": 101,
				"card_id": "fetch",
				"name": "同步远端",
				"kind": "skill",
				"cost": 1,
				"command_template": "git fetch origin",
				"target_types": ["none"],
				"preview_mode": "none",
				"description": "拉取远端 origin 最新引用。",
				"upgraded": false,
				"retain": false,
				"exhaust": false,
				"unplayable": false,
				"linked_file": "",
			},
			{
				"instance_id": 102,
				"card_id": "stash",
				"name": "时空储物箱",
				"kind": "skill",
				"cost": 1,
				"command_template": "git stash -u",
				"target_types": ["none"],
				"preview_mode": "none",
				"description": "储藏工作区与未追踪修改。",
				"upgraded": false,
				"retain": true,
				"exhaust": false,
				"unplayable": false,
				"linked_file": "",
			},
			{
				"instance_id": 103,
				"card_id": "rebase",
				"name": "时空嫁接 · 变基",
				"kind": "attack",
				"cost": 2,
				"command_template": "git rebase {target}",
				"target_types": ["commit", "branch", "remote_branch"],
				"preview_mode": "rebase_ghost",
				"description": "将当前分支线性重放至目标节点。",
				"upgraded": false,
				"retain": false,
				"exhaust": false,
				"unplayable": false,
				"linked_file": "",
			},
			{
				"instance_id": 104,
				"card_id": "reflog_eye",
				"name": "时间回溯眼",
				"kind": "power",
				"cost": 0,
				"command_template": "git reflog -n 8",
				"target_types": ["none"],
				"preview_mode": "none",
				"description": "显影 HEAD 轨迹与幽灵提交。",
				"upgraded": false,
				"retain": false,
				"exhaust": true,
				"unplayable": false,
				"linked_file": "",
			},
			{
				"instance_id": 105,
				"card_id": "conflict_curse",
				"name": "冲突诅咒",
				"kind": "curse",
				"cost": 0,
				"command_template": "<<<<<<< HEAD",
				"target_types": ["none"],
				"preview_mode": "none",
				"description": "不可打出。解决 auth.ts 并 git add 净化。",
				"upgraded": false,
				"retain": true,
				"exhaust": false,
				"unplayable": true,
				"linked_file": "auth.ts",
			},
		],
		"draw_pile_count": 5,
		"discard_pile_count": 0,
		"exhaust_pile_count": 0,
		"assertions": [
			{"label": "已拉取远端 origin/main 提交", "passed": true},
			{"label": "feat/auth 线性变基至 origin/main 且无冲突", "passed": false},
		],
	}


func _build_fallback_conflict_data(rel_path: String) -> Dictionary:
	return {
		"path": rel_path,
		"rerere_cached": false,
		"context_before": ["export function initAuth() {"],
		"context_after": ["}"],
		"blocks": [
			{
				"index": 0,
				"current_label": "HEAD (feat/auth)",
				"incoming_label": "origin/main (urgent hotfix)",
				"current_lines": [
					"  const mode = \"oauth2\";",
					"  const guard = true;",
				],
				"incoming_lines": [
					"  const mode = \"hotfix-patch\";",
					"  const rateLimit = 120;",
				],
				"base_lines": [],
				"start_line": 2,
				"end_line": 8,
			}
		],
		"full_content": "export function initAuth() {\n<<<<<<< HEAD (feat/auth)\n  const mode = \"oauth2\";\n  const guard = true;\n=======\n  const mode = \"hotfix-patch\";\n  const rateLimit = 120;\n>>>>>>> origin/main (urgent hotfix)\n}\n",
	}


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
			{"path": "debug.log", "in_head": false, "in_index": false, "in_workdir": true, "status": "ignored", "ignored_rule": "*.log", "added": 0, "removed": 0},
		],
	}


# ==================== PHASE 2: HUNK STAGER, REBASE EDITOR, X-RAY & GLITCH ====================

func open_hunk_stager_for_path(rel_path: String, ap_cost: int = 1) -> void:
	_pending_hunk_ap_cost = ap_cost
	if is_phase1_bridge_active() and _bridge.has_method(&"request_file_diff"):
		_bridge.call("request_file_diff", rel_path)
	else:
		_show_hunk_stager_modal(_build_fallback_diff_data(rel_path), ap_cost)


func open_rebase_editor_for_ref(base_ref: String, ap_cost: int = 2) -> void:
	_pending_rebase_ap_cost = ap_cost
	if is_phase1_bridge_active() and _bridge.has_method(&"request_rebase_plan"):
		_bridge.call("request_rebase_plan", base_ref)
	else:
		_show_rebase_editor_modal(_build_fallback_rebase_plan(base_ref))


func open_xray_overlay(max_commits: int = 12) -> void:
	if is_phase1_bridge_active() and _bridge.has_method(&"request_xray_graph"):
		_bridge.call("request_xray_graph", max_commits)
	else:
		_show_xray_overlay(_build_fallback_xray_graph())


func _show_hunk_stager_modal(diff_data: Dictionary, ap_cost: int = 1) -> void:
	var modal: HunkStagerModal = null
	if _active_hunk_modal != null and is_instance_valid(_active_hunk_modal):
		modal = _active_hunk_modal
	else:
		var inst: Node = HUNK_STAGER_SCENE.instantiate()
		if not (inst is HunkStagerModal):
			_append_pty_error("Failed to instantiate HunkStagerModal.")
			return
		modal = inst as HunkStagerModal
		_active_hunk_modal = modal
		modal.hunks_submitted.connect(_on_hunks_submitted)
		modal.closed.connect(func() -> void: _active_hunk_modal = null)
		var stack: Node = _get_screen_stack()
		if stack != null and stack.has_method(&"push_modal"):
			stack.call("push_modal", modal, self)
		else:
			add_child(modal)
	modal.load_diff_data(diff_data, ap_cost)


func _on_hunks_submitted(rel_path: String, selected_indices: PackedInt32Array) -> void:
	_active_hunk_modal = null
	if is_phase1_bridge_active() and _bridge.has_method(&"stage_selected_hunks"):
		_bridge.call("stage_selected_hunks", rel_path, selected_indices)
	else:
		pty_drawer.append_system_line(
			"$ git add -p %s (staged %d hunks — offline fallback)" % [rel_path, selected_indices.size()]
		)


func _show_rebase_editor_modal(plan_data: Dictionary) -> void:
	var ap_cost: int = _pending_rebase_ap_cost
	_pending_rebase_ap_cost = 2
	var modal: RebaseEditorModal = null
	if _active_rebase_modal != null and is_instance_valid(_active_rebase_modal):
		modal = _active_rebase_modal
	else:
		var inst: Node = REBASE_EDITOR_SCENE.instantiate()
		if not (inst is RebaseEditorModal):
			_append_pty_error("Failed to instantiate RebaseEditorModal.")
			return
		modal = inst as RebaseEditorModal
		_active_rebase_modal = modal
		modal.rebase_submitted.connect(_on_interactive_rebase_submitted)
		modal.closed.connect(func() -> void: _active_rebase_modal = null)
		var stack: Node = _get_screen_stack()
		if stack != null and stack.has_method(&"push_modal"):
			stack.call("push_modal", modal, self)
		else:
			add_child(modal)
	modal.load_rebase_plan(plan_data, ap_cost)


func _on_interactive_rebase_submitted(base_ref: String, ops_json: String) -> void:
	_active_rebase_modal = null
	if is_phase1_bridge_active() and _bridge.has_method(&"execute_interactive_rebase"):
		_bridge.call("execute_interactive_rebase", base_ref, ops_json)
	else:
		pty_drawer.append_system_line(
			"$ git rebase -i %s (payload=%s — offline fallback)" % [base_ref, ops_json]
		)


func _show_xray_overlay(graph_data: Dictionary) -> void:
	var overlay: XRayOverlay = null
	if _active_xray_overlay != null and is_instance_valid(_active_xray_overlay):
		overlay = _active_xray_overlay
	else:
		var inst: Node = XRAY_OVERLAY_SCENE.instantiate()
		if not (inst is XRayOverlay):
			_append_pty_error("Failed to instantiate XRayOverlay.")
			return
		overlay = inst as XRayOverlay
		_active_xray_overlay = overlay
		overlay.inspect_command_requested.connect(_dispatch_git_command)
		overlay.closed.connect(func() -> void:
			_active_xray_overlay = null
			if x_ray_button != null:
				x_ray_button.set_pressed_no_signal(false)
		)
		var stack: Node = _get_screen_stack()
		if stack != null and stack.has_method(&"push_modal"):
			stack.call("push_modal", overlay, self)
		else:
			add_child(overlay)
	overlay.load_xray_graph(graph_data)


func _setup_conflict_glitch_overlay() -> void:
	_glitch_rect = ColorRect.new()
	_glitch_rect.name = "ConflictGlitchOverlay"
	_glitch_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_glitch_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_glitch_rect.color = Color.TRANSPARENT
	_glitch_rect.z_index = 45
	_glitch_rect.visible = false
	_glitch_mat = ShaderMaterial.new()
	_glitch_mat.shader = GLITCH_SHADER
	_glitch_mat.set_shader_parameter("intensity", 0.0)
	_glitch_mat.set_shader_parameter("time_phase", 0.0)
	_glitch_rect.material = _glitch_mat
	add_child(_glitch_rect)


func _trigger_conflict_glitch_burst() -> void:
	if _glitch_rect == null or _glitch_mat == null or not is_inside_tree():
		return
	_stop_glitch_tween()
	_glitch_rect.visible = true
	var guard: Node = get_tree().root.get_node_or_null("FrameRateGuard")
	if guard != null:
		guard.call("begin_activity", &"conflict_glitch")
		_glitch_activity = true

	var tw: Tween = create_tween()
	_glitch_tween = tw
	tw.tween_method(_set_glitch_progress, 0.0, 1.0, 0.12)
	tw.finished.connect(_on_glitch_finished)


func _set_glitch_progress(t: float) -> void:
	if _glitch_mat == null:
		return
	var amp: float = sin(t * PI)
	_glitch_mat.set_shader_parameter("intensity", amp)
	_glitch_mat.set_shader_parameter("time_phase", t * 12.0)


func _on_glitch_finished() -> void:
	_glitch_tween = null
	if _glitch_mat != null:
		_glitch_mat.set_shader_parameter("intensity", 0.0)
	if _glitch_rect != null:
		_glitch_rect.visible = false
	if _glitch_activity:
		_glitch_activity = false
		var guard: Node = get_tree().root.get_node_or_null("FrameRateGuard") if is_inside_tree() else null
		if guard != null:
			guard.call("end_activity", &"conflict_glitch")


func _stop_glitch_tween() -> void:
	if _glitch_tween != null and is_instance_valid(_glitch_tween):
		_glitch_tween.kill()
	_glitch_tween = null
	if _glitch_mat != null:
		_glitch_mat.set_shader_parameter("intensity", 0.0)
	if _glitch_rect != null:
		_glitch_rect.visible = false
	if _glitch_activity:
		_glitch_activity = false
		var guard: Node = get_tree().root.get_node_or_null("FrameRateGuard") if is_inside_tree() else null
		if guard != null:
			guard.call("end_activity", &"conflict_glitch")


func _get_game_director() -> Node:
	return get_tree().root.get_node_or_null("GameDirector") if is_inside_tree() else null


func _play_sfx(method_name: StringName) -> void:
	var am: Node = get_tree().root.get_node_or_null("AudioManager") if is_inside_tree() else null
	if am != null and am.has_method(method_name):
		am.call(method_name)


func _build_fallback_diff_data(rel_path: String) -> Dictionary:
	return {
		"path": rel_path,
		"status": "modified",
		"hunks": [
			{
				"index": 0,
				"header": "@@ -12,4 +12,6 @@",
				"old_start": 12,
				"old_lines": 4,
				"new_start": 12,
				"new_lines": 6,
				"lines": [
					{"kind": " ", "text": "export function bindSubmit(btn: Button) {"},
					{"kind": "+", "text": "  const guard = createDebounce(180);"},
					{"kind": "+", "text": "  btn.onClick(() => guard.run(submitForm));"},
					{"kind": "-", "text": "  btn.onClick(submitForm);"},
					{"kind": " ", "text": "}"},
				],
			},
			{
				"index": 1,
				"header": "@@ -41,3 +45,5 @@",
				"old_start": 41,
				"old_lines": 3,
				"new_start": 45,
				"new_lines": 5,
				"lines": [
					{"kind": " ", "text": "async function fetchProfile(id: string) {"},
					{"kind": "+", "text": "  console.log(\"DEBUG\", DEV_SECRET_KEY);"},
					{"kind": "+", "text": "  // TODO: remove before commit"},
					{"kind": " ", "text": "  return api.get(`/users/${id}`);"},
				],
			},
		],
	}


func _build_fallback_rebase_plan(base_ref: String) -> Dictionary:
	return {
		"base_ref": base_ref,
		"base_oid": "e82f000000000000000000000000000000000000",
		"base_short_oid": "e82f",
		"base_summary": "urgent hotfix",
		"commits": [
			{"oid": "b92a000000000000000000000000000000000000", "short_oid": "b92a", "summary": "feat(auth): add oauth2 pkce flow", "action": "pick", "diff_summary": "auth.ts (+24 -4)", "new_message": ""},
			{"oid": "a3f2000000000000000000000000000000000000", "short_oid": "a3f2", "summary": "fix: token guard edge case", "action": "squash", "diff_summary": "auth.ts (+4 -1)", "new_message": ""},
			{"oid": "d019000000000000000000000000000000000000", "short_oid": "d019", "summary": "wip: temp print .env secret", "action": "drop", "diff_summary": "debug.ts (+2 -0)", "new_message": ""},
		],
	}


func _build_fallback_xray_graph() -> Dictionary:
	return {
		"parse_us": 240,
		"commits": [
			{"oid": "a3f2000000000000000000000000000000000000", "short_oid": "a3f2", "summary": "fix: token guard", "tree_oid": "77a1000000000000000000000000000000000000", "is_head": true},
			{"oid": "b92a000000000000000000000000000000000000", "short_oid": "b92a", "summary": "feat: oauth2 pkce", "tree_oid": "66b2000000000000000000000000000000000000", "is_head": false},
		],
		"trees": [
			{
				"oid": "77a1000000000000000000000000000000000000",
				"short_oid": "77a1",
				"entries": [
					{"name": "auth.ts", "mode": "100644", "target_oid": "f101000000000000000000000000000000000000", "kind": "blob"},
					{"name": "router.ts", "mode": "100644", "target_oid": "c882000000000000000000000000000000000000", "kind": "blob"},
				],
			},
			{
				"oid": "66b2000000000000000000000000000000000000",
				"short_oid": "66b2",
				"entries": [
					{"name": "auth.ts", "mode": "100644", "target_oid": "e209000000000000000000000000000000000000", "kind": "blob"},
					{"name": "router.ts", "mode": "100644", "target_oid": "c882000000000000000000000000000000000000", "kind": "blob"},
				],
			},
		],
		"blobs": [
			{"oid": "f101000000000000000000000000000000000000", "short_oid": "f101", "size": 412, "preview_line": "export const guard = true;", "ref_count": 1},
			{"oid": "e209000000000000000000000000000000000000", "short_oid": "e209", "size": 368, "preview_line": "export const auth = \"oauth2\";", "ref_count": 1},
			{"oid": "c882000000000000000000000000000000000000", "short_oid": "c882", "size": 524, "preview_line": "export const routes = [\"/api\"];", "ref_count": 2},
		],
	}


# ==================== FTUE GUIDANCE, CLICK-TO-TARGET & TOAST HELPERS ====================

func _apply_initial_battle_focus() -> void:
	if not is_inside_tree():
		return
	if bool(_last_battle_state.get("pure_cli_mode", false)):
		terminal_line_edit.grab_focus()
		return
	var first_card: CardView = card_hand.get_card_at_index(0)
	if first_card != null and first_card.is_visible_in_tree():
		first_card.grab_focus()
	elif end_turn_button != null and end_turn_button.is_visible_in_tree():
		end_turn_button.grab_focus()
	elif puzzle_briefing_button != null and puzzle_briefing_button.is_visible_in_tree():
		puzzle_briefing_button.grab_focus()
	else:
		terminal_line_edit.grab_focus()

func _on_mission_guide_toggled(toggled_on: bool) -> void:
	_play_sfx(&"play_ui_click")
	mission_cheat_sheet_panel.visible = toggled_on
	mission_guide_toggle_button.text = "[ ✕ 收起速览 ]" if toggled_on else "[ ? 玩法速览 ]"


func open_tutorial_briefing() -> TutorialBriefingModal:
	var meta_to_show: Dictionary = _current_tutorial_meta
	if meta_to_show.is_empty() and not _current_puzzle_meta.is_empty():
		meta_to_show = {
			"lesson_number": int(_current_puzzle_meta.get("order_in_chapter", 1)),
			"total_lessons": 25,
			"concept_badge": "CH.%02d-%02d // %s" % [
				int(_current_puzzle_meta.get("chapter", 1)),
				int(_current_puzzle_meta.get("order_in_chapter", 1)),
				str(_current_puzzle_meta.get("open_source_origin", "OPEN SOURCE CASE")),
			],
			"concept_title": str(_last_battle_state.get("title", "本关原理与开源背景")),
			"why_play_cards": str(_current_puzzle_meta.get("real_world_story", "")),
			"command_explained": str(_last_battle_state.get("enemy_dialogue", "")),
			"watch_for": "左侧五区实时展示冲突/工作区(橙)/暂存区(青)/HEAD(灰)/已忽略，中央展示实时提交 DAG；支持无限免费撤销与重置。",
		}
	if meta_to_show.is_empty():
		return null
	if _active_tutorial_briefing != null and is_instance_valid(_active_tutorial_briefing):
		_active_tutorial_briefing.load_tutorial_data(meta_to_show)
		_active_tutorial_briefing.focus_default()
		return _active_tutorial_briefing
	var inst: Node = TUTORIAL_BRIEFING_SCENE.instantiate()
	if not (inst is TutorialBriefingModal):
		return null
	var modal: TutorialBriefingModal = inst as TutorialBriefingModal
	_active_tutorial_briefing = modal
	modal.load_tutorial_data(meta_to_show)
	modal.dismissed.connect(_on_tutorial_briefing_dismissed)
	var stack: Node = _get_screen_stack()
	if stack != null and stack.has_method(&"push_modal"):
		stack.call("push_modal", modal, self)
	else:
		add_child(modal)
	return modal
func get_active_tutorial_briefing() -> TutorialBriefingModal:
	return _active_tutorial_briefing if (_active_tutorial_briefing != null and is_instance_valid(_active_tutorial_briefing)) else null


func _on_tutorial_briefing_pressed() -> void:
	_play_sfx(&"play_ui_click")
	open_tutorial_briefing()


func _on_tutorial_briefing_dismissed() -> void:
	_active_tutorial_briefing = null
	_apply_initial_battle_focus()


func _apply_intent_panel_style(calm_training: bool) -> void:
	if calm_training:
		var calm_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e171d"), FuiThemeBuilder.ACCENT_SYSTEM, 1, 10, 7)
		calm_box.border_width_left = 4
		intent_panel.add_theme_stylebox_override("panel", calm_box)
		adversary_index_label.text = "03 // TRAINING LAB"
		adversary_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		intent_title_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		intent_damage_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_SYSTEM)
		intent_target_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_SECONDARY)
	else:
		var intent_box: StyleBoxFlat = FuiThemeBuilder.make_box(Color("160d10"), FuiThemeBuilder.ACCENT_DANGER, 1, 10, 7)
		intent_box.border_width_left = 4
		intent_panel.add_theme_stylebox_override("panel", intent_box)
		adversary_index_label.text = "03 // REMOTE ADVERSARY"
		adversary_index_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
		intent_title_label.add_theme_color_override("font_color", Color("ff7381"))
		intent_damage_label.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_DANGER)
		intent_target_label.add_theme_color_override("font_color", FuiThemeBuilder.TEXT_MUTED)


func _announce_command_result_toast(out: Dictionary) -> void:
	var cmd: String = str(out.get("command", "")).strip_edges()
	var exit_code: int = int(out.get("exit_code", 0))
	var stderr_txt: String = str(out.get("stderr", "")).strip_edges()
	var stdout_txt: String = str(out.get("stdout", "")).strip_edges()
	if exit_code == 0:
		if not cmd.is_empty():
			show_action_toast("✓ 已执行 $ %s" % cmd, false)
	else:
		var first_err: String = ""
		if not stderr_txt.is_empty():
			first_err = stderr_txt.split("\n", false)[0].strip_edges()
		elif not stdout_txt.is_empty():
			first_err = stdout_txt.split("\n", false)[0].strip_edges()
		if first_err.is_empty():
			show_action_toast("! 命令执行失败（退出码 %d）：$ %s" % [exit_code, cmd], true)
		else:
			show_action_toast("! 执行失败：%s" % first_err.left(96), true)


func _on_toast_finished() -> void:
	_toast_tween = null
	if action_toast_panel != null:
		action_toast_panel.visible = false
		action_toast_panel.modulate = Color(1.0, 1.0, 1.0, 1.0)
	if _toast_activity:
		_toast_activity = false
		var guard: Node = get_tree().root.get_node_or_null("FrameRateGuard") if is_inside_tree() else null
		if guard != null:
			guard.call("end_activity", &"action_toast")


func _stop_toast_tween() -> void:
	if _toast_tween != null and is_instance_valid(_toast_tween):
		_toast_tween.kill()
	_toast_tween = null
	if _toast_activity:
		_toast_activity = false
		var guard: Node = get_tree().root.get_node_or_null("FrameRateGuard") if is_inside_tree() else null
		if guard != null:
			guard.call("end_activity", &"action_toast")


func _enter_pending_target_mode(card: CardView, needs_file: bool, needs_commit: bool) -> void:
	var cname: String = str(card.card_data.get("name", card.card_id))
	if needs_file:
		var valid_files: Array[String] = _collect_valid_files_for_card(card.card_id)
		if valid_files.is_empty():
			show_action_toast("! 当前没有适用于【%s】的文件，请先检查左侧三区状态" % cname, true)
			return
		_pending_target_card = card
		card_hand.set_selected_card(card.instance_id)
		_refresh_file_row_target_highlights()
		var prompt_txt: String = "已选中【%s】：请点击左侧高亮的目标文件（按 ESC 或右键取消）" % cname
		show_action_toast("▸ %s" % prompt_txt, false)
		_render_guidance_bar({
			"headline": "点选目标文件 · 【%s】已就绪" % cname,
			"detail": prompt_txt,
			"highlight_zone": "wd",
			"recommended_card_id": card.card_id,
		})
		return

	if needs_commit:
		var candidate_oids: Array[String] = _collect_candidate_commit_oids(card)
		if candidate_oids.is_empty():
			show_action_toast("! 当前提交图中暂无适用于【%s】的节点" % cname, true)
			return
		_pending_target_card = card
		card_hand.set_selected_card(card.instance_id)
		dag_canvas.set_target_candidates(candidate_oids, FuiThemeBuilder.ACCENT_ACTION)
		var commit_prompt: String = "已选中【%s】：请点击中央提交图中橙色高亮的目标节点（按 ESC 或右键取消）" % cname
		show_action_toast("▸ %s" % commit_prompt, false)
		_render_guidance_bar({
			"headline": "点选提交节点 · 【%s】已就绪" % cname,
			"detail": commit_prompt,
			"highlight_zone": "dag",
			"recommended_card_id": card.card_id,
		})


func _cancel_pending_target_mode(announce: bool = false) -> void:
	if _pending_target_card == null:
		return
	_pending_target_card = null
	card_hand.clear_selection()
	dag_canvas.clear_target_candidates()
	_refresh_file_row_target_highlights()
	_refresh_mission_guidance()
	if announce:
		show_action_toast("已取消目标选择", false)


func _collect_valid_files_for_card(card_id: String) -> Array[String]:
	var out: Array[String] = []
	for path: String in _file_row_data.keys():
		if _is_file_valid_for_card(card_id, _file_row_data[path]):
			out.append(path)
	return out


func _collect_candidate_commit_oids(card: CardView) -> Array[String]:
	var out: Array[String] = []
	var raw_commits: Variant = _last_snapshot.get("commits", [])
	if not (raw_commits is Array):
		return out
	var head_val: Variant = _last_snapshot.get("head", {})
	var head_oid: String = str((head_val as Dictionary).get("commit_oid", "")) if head_val is Dictionary else ""
	var targets_val: Variant = card.card_data.get("target_types", [])
	var targets: Array[String] = []
	if targets_val is Array:
		for t: Variant in targets_val:
			targets.append(str(t).to_lower())

	var refs_by_oid: Dictionary[String, Array] = {}
	var raw_refs: Variant = _last_snapshot.get("refs", [])
	if raw_refs is Array:
		for r_item: Variant in raw_refs:
			if r_item is Dictionary:
				var rd: Dictionary = r_item
				var toid: String = str(rd.get("target_oid", ""))
				if not toid.is_empty():
					if not refs_by_oid.has(toid):
						refs_by_oid[toid] = []
					(refs_by_oid[toid] as Array).append(rd)

	for item: Variant in raw_commits:
		if not (item is Dictionary):
			continue
		var c: Dictionary = item
		var oid: String = str(c.get("oid", ""))
		if oid.is_empty():
			continue
		var allow_head: bool = card.card_id == "cat_file_xray" or card.card_id == "revert" or card.card_id == "revert_merge"
		if oid == head_oid and not allow_head and (raw_commits as Array).size() > 1:
			continue
		if targets.has("commit") or targets.has("dangling_commit"):
			out.append(oid)
		elif refs_by_oid.has(oid):
			out.append(oid)
	if out.is_empty():
		for item: Variant in raw_commits:
			if item is Dictionary:
				var oid: String = str((item as Dictionary).get("oid", ""))
				if not oid.is_empty():
					out.append(oid)
	return out


func _hit_test_file_bucket_row(global_pos: Vector2) -> Dictionary:
	for entry: Dictionary in _file_bucket_rows:
		var ctrl: Control = entry.get("panel") as Control
		if ctrl != null and is_instance_valid(ctrl) and ctrl.is_visible_in_tree():
			if ctrl.get_global_rect().has_point(global_pos):
				return entry
	return {}


func _hit_test_file_row(global_pos: Vector2) -> String:
	var hit: Dictionary = _hit_test_file_bucket_row(global_pos)
	return str(hit.get("path", ""))


func _compute_center_drop_zone_rect() -> Rect2:
	var dag_rect: Rect2 = dag_canvas.get_global_rect()
	if dag_rect.size.x > 80.0 and dag_rect.size.y > 80.0:
		return dag_rect.grow(-14.0)
	return Rect2(Vector2(280.0, 96.0), Vector2(480.0, 260.0))


func _query_non_targeted_card_preview(card: CardView) -> Dictionary:
	if is_phase1_bridge_active() and _bridge.has_method(&"preview_card_target"):
		var raw_json: String = str(_bridge.call("preview_card_target", card.instance_id, ""))
		var parsed: Variant = JSON.parse_string(raw_json)
		if parsed is Dictionary:
			return parsed as Dictionary
	if card.card_id == "commit":
		if _count_staged_files_in_snapshot() == 0:
			return {
				"valid": false,
				"reason": "暂存区(IDX)为空：请先打出【暂存变更 git add .】再提交快照。",
			}
	return {"valid": card.is_affordable, "reason": ""}


func _is_bucket_row_valid_for_card(card_id: String, bucket_id: String, file_dict: Dictionary) -> bool:
	if not _is_file_valid_for_card(card_id, file_dict):
		return false
	match card_id:
		"restore_wd":
			return bucket_id == "wd"
		"restore_staged":
			return bucket_id == "idx"
		"rm_cached":
			return bucket_id == "idx" or bucket_id == "head" or (bucket_id == "wd" and bool(file_dict.get("in_index", false)))
		"add_patch":
			return bucket_id == "wd" or bucket_id == "conflict"
		"blame_lens":
			return bucket_id == "head" or bool(file_dict.get("in_head", false))
		_:
			return bucket_id != "ignored"


func _refresh_file_row_target_highlights() -> void:
	var active_card: CardView = _dragging_card if _dragging_card != null else _pending_target_card
	var file_mode: bool = active_card != null and is_instance_valid(active_card) and _card_requires_file_target(active_card)
	for entry: Dictionary in _file_bucket_rows:
		var panel: PanelContainer = entry.get("panel") as PanelContainer
		if panel == null or not is_instance_valid(panel):
			continue
		var path: String = str(entry.get("path", ""))
		var bucket_id: String = str(entry.get("bucket", "head"))
		var fdict: Dictionary = entry.get("file_dict", _file_row_data.get(path, {}))
		var status: String = str(fdict.get("status", "clean")).to_lower()
		var is_valid_target: bool = file_mode and _is_bucket_row_valid_for_card(active_card.card_id, bucket_id, fdict)
		var is_drag_hover: bool = file_mode and (path == _hovered_drag_file_path) and (_hovered_drag_bucket.is_empty() or bucket_id == _hovered_drag_bucket)
		_apply_file_row_style(panel, path, status, bucket_id, is_valid_target, is_drag_hover)


func _apply_file_row_style(
	panel: PanelContainer,
	_path: String,
	status: String,
	bucket_id: String,
	highlight_target: bool,
	drag_hovered: bool
) -> Color:
	var row_bg: Color = Color("11151b")
	var row_border: Color = Color("1e242d")
	var path_col: Color = Color("d9e0ea")
	var left_bar_w: int = 1
	var left_bar_col: Color = row_border

	match bucket_id:
		"conflict":
			row_bg = Color("281016")
			row_border = Color(FuiThemeBuilder.ACCENT_DANGER, 0.72)
			path_col = Color("fff0f2")
			left_bar_w = 3
			left_bar_col = FuiThemeBuilder.ACCENT_DANGER
		"wd":
			row_bg = Color("22160f")
			row_border = Color(FuiThemeBuilder.ACCENT_ACTION, 0.42)
			path_col = Color("ffebe0")
			left_bar_w = 2
			left_bar_col = FuiThemeBuilder.ACCENT_ACTION
		"idx":
			row_bg = Color("0f1f26")
			row_border = Color(FuiThemeBuilder.ACCENT_SYSTEM, 0.45)
			path_col = Color("d8fbff")
			left_bar_w = 2
			left_bar_col = FuiThemeBuilder.ACCENT_SYSTEM
		"ignored":
			row_bg = Color("0c0e12")
			row_border = Color("1b2029")
			path_col = Color("525c6c")
		_:
			row_bg = Color("10141a")
			row_border = Color("1a2029")
			path_col = Color("8691a2")

	var bw: int = 1
	if highlight_target:
		row_bg = Color("2e190e") if drag_hovered else Color("24150e")
		row_border = FuiThemeBuilder.ACCENT_ACTION
		left_bar_col = FuiThemeBuilder.ACCENT_ACTION
		left_bar_w = 4
		path_col = Color.WHITE
		bw = 2
	elif drag_hovered:
		row_bg = Color("201014")
		row_border = FuiThemeBuilder.ACCENT_DANGER
		left_bar_col = FuiThemeBuilder.ACCENT_DANGER
		bw = 2

	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(row_bg, row_border, bw, 6, 3)
	if left_bar_w > bw:
		sb.border_width_left = left_bar_w
		sb.border_color = left_bar_col
	panel.add_theme_stylebox_override("panel", sb)
	return path_col


# ==================== PHASE 4: GITIGNORE MODAL, PUZZLE CONTROLS & TRAP DIAGNOSTICS ====================

func open_gitignore_modal() -> GitignoreModal:
	_play_sfx(&"play_ui_click")
	if _active_gitignore_modal != null and is_instance_valid(_active_gitignore_modal):
		_active_gitignore_modal.load_context(_get_current_gitignore_rules(), _get_snapshot_files_array())
		_active_gitignore_modal.focus_default()
		return _active_gitignore_modal
	var inst: Node = GITIGNORE_MODAL_SCENE.instantiate()
	if not (inst is GitignoreModal):
		return null
	var modal: GitignoreModal = inst as GitignoreModal
	_active_gitignore_modal = modal
	modal.load_context(_get_current_gitignore_rules(), _get_snapshot_files_array())
	modal.rule_submitted.connect(_on_gitignore_rule_submitted)
	modal.closed.connect(func() -> void:
		_active_gitignore_modal = null
		_apply_initial_battle_focus()
	)
	var stack: Node = _get_screen_stack()
	if stack != null and stack.has_method(&"push_modal"):
		stack.call("push_modal", modal, self)
	else:
		add_child(modal)
	return modal


func get_active_gitignore_modal() -> GitignoreModal:
	return _active_gitignore_modal if (_active_gitignore_modal != null and is_instance_valid(_active_gitignore_modal)) else null


func _on_gitignore_rule_submitted(pattern: String) -> void:
	_active_gitignore_modal = null
	var trimmed: String = pattern.strip_edges()
	if trimmed.is_empty():
		return
	if _bridge != null and _bridge.has_method(&"append_gitignore_rule"):
		_bridge.call("append_gitignore_rule", trimmed)
	else:
		pty_drawer.append_system_line("已写入 .gitignore 规则: %s（离线预览）" % trimmed)
		show_action_toast("✓ 已写入 .gitignore 规则：%s" % trimmed, false)


func _get_current_gitignore_rules() -> Array:
	var rules_val: Variant = _last_battle_state.get("gitignore_rules", [])
	return rules_val as Array if rules_val is Array else []


func _get_snapshot_files_array() -> Array:
	var files_val: Variant = _last_snapshot.get("files", [])
	return files_val as Array if files_val is Array else []


func _on_reset_puzzle_pressed() -> void:
	_play_sfx(&"play_ui_click")
	_cancel_pending_target_mode(false)
	dag_canvas.clear_preview()
	aiming_overlay.clear_aim()
	outcome_overlay.visible = false
	if _bridge != null and _bridge.has_method(&"reset_current_encounter"):
		_bridge.call("reset_current_encounter")
		show_action_toast("↻ 本关沙盒已重置为初始状态", false)
	elif not _current_puzzle_meta.is_empty():
		var enc_id: String = str(_last_battle_state.get("encounter_id", "")).strip_edges()
		if not enc_id.is_empty() and _bridge != null and _bridge.has_method(&"start_puzzle_case"):
			var base_dir: String = OS.get_user_data_dir().path_join("sandboxes")
			var data_dir: String = ProjectSettings.globalize_path("res://data")
			_bridge.call("start_puzzle_case", base_dir, data_dir, enc_id, bool(_last_battle_state.get("pure_cli_mode", false)))
	else:
		_on_restart_encounter_pressed()


func _on_puzzle_briefing_pressed() -> void:
	_play_sfx(&"play_ui_click")
	open_tutorial_briefing()


func _on_outcome_archive_pressed() -> void:
	_play_sfx(&"play_ui_click")
	outcome_overlay.visible = false
	var director: Node = _get_game_director()
	if director != null and director.has_method(&"open_puzzle_archive"):
		director.call("open_puzzle_archive")
	elif director != null and director.has_method(&"goto_title"):
		director.call("goto_title")


func _update_puzzle_right_column(state: Dictionary) -> void:
	var origin_str: String = str(_current_puzzle_meta.get("open_source_origin", "")).strip_edges()
	puzzle_origin_panel.visible = not origin_str.is_empty()
	if not origin_str.is_empty():
		puzzle_origin_value_label.text = origin_str

	for child: Node in branch_protection_list_vbox.get_children():
		child.queue_free()
	var prot_val: Variant = _current_puzzle_meta.get("branch_protections", [])
	var prot_arr: Array = prot_val if prot_val is Array else []
	branch_protection_panel.visible = not prot_arr.is_empty()
	for item: Variant in prot_arr:
		var rule_txt: String = str(item).strip_edges()
		if rule_txt.is_empty():
			continue
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		var lock_lbl := Label.new()
		lock_lbl.text = "▪"
		lock_lbl.add_theme_font_size_override("font_size", 10)
		lock_lbl.add_theme_color_override("font_color", FuiThemeBuilder.ACCENT_ACTION)
		row.add_child(lock_lbl)
		var text_lbl := Label.new()
		text_lbl.text = rule_txt
		text_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		text_lbl.add_theme_font_size_override("font_size", 10)
		text_lbl.add_theme_color_override("font_color", Color("ffd4da"))
		row.add_child(text_lbl)
		branch_protection_list_vbox.add_child(row)

	var trap_val: Variant = state.get("active_trap_alert", null)
	if trap_val is Dictionary and not (trap_val as Dictionary).is_empty():
		var trap: Dictionary = trap_val as Dictionary
		var trap_title: String = str(trap.get("title", "经典陷阱")).strip_edges()
		var trap_exp: String = str(trap.get("explanation", "")).strip_edges()
		var trap_fix: String = str(trap.get("suggested_fix", "")).strip_edges()
		trap_alert_panel.visible = true
		trap_alert_title_label.text = "⚠ 踩坑诊断：%s" % trap_title
		trap_alert_explanation_label.text = trap_exp
		trap_alert_fix_label.text = ("建议修复：%s" % trap_fix) if not trap_fix.is_empty() else ""
		trap_alert_fix_label.visible = not trap_fix.is_empty()
	else:
		trap_alert_panel.visible = false


static func _compute_star_rating(steps_taken: int, par_steps: int) -> int:
	if steps_taken <= par_steps:
		return 3
	if steps_taken <= par_steps + 2:
		return 2
	return 1


static func _format_stars(stars: int) -> String:
	var clamped: int = clampi(stars, 1, 3)
	if clamped == 3:
		return "★★★"
	if clamped == 2:
		return "★★☆"
	return "★☆☆"
func _refresh_mission_guidance() -> void:
	if _pending_target_card != null and is_instance_valid(_pending_target_card):
		return

	var guidance: Dictionary = {}
	var raw_guidance: Variant = _last_battle_state.get("guidance", null)
	if raw_guidance is Dictionary and not str((raw_guidance as Dictionary).get("headline", "")).is_empty():
		guidance = (raw_guidance as Dictionary).duplicate(true)
	else:
		guidance = _compute_fallback_guidance()

	_last_guidance = guidance
	_render_guidance_bar(guidance)

	var rec_card_id: String = str(guidance.get("recommended_card_id", ""))
	card_hand.set_recommended_card_id(rec_card_id)


func _render_guidance_bar(guidance: Dictionary) -> void:
	if mission_guide_bar == null or mission_headline_label == null or mission_detail_label == null:
		return
	var headline: String = str(guidance.get("headline", "当前指引 · 按右侧击破条件推进"))
	var detail: String = str(guidance.get("detail", "点击下方推荐卡牌或向上拖出执行。"))
	var zone: String = str(guidance.get("highlight_zone", ""))

	mission_headline_label.text = headline
	mission_detail_label.text = detail

	var accent: Color = FuiThemeBuilder.ACCENT_SYSTEM
	if zone == "conflict":
		accent = FuiThemeBuilder.ACCENT_DANGER
	elif zone == "end_turn" or zone == "dag" or zone == "wd":
		accent = FuiThemeBuilder.ACCENT_ACTION

	var sb: StyleBoxFlat = FuiThemeBuilder.make_box(Color("0e151d"), Color(accent, 0.45), 1, 12, 7)
	sb.border_width_left = 3
	sb.border_color = accent
	mission_guide_bar.add_theme_stylebox_override("panel", sb)


func _compute_fallback_guidance() -> Dictionary:
	var outcome: String = str(_last_battle_state.get("outcome", "ongoing")).to_lower()
	if outcome == "victory":
		return {
			"step_index": 1,
			"total_steps": 1,
			"headline": "✓ 全部击破条件已达成！",
			"detail": "本次事故已成功收口，点击结算按钮继续推进。",
			"recommended_card_id": "",
			"highlight_zone": "",
		}

	var repo_state: String = str(_last_snapshot.get("repo_state", "clean")).to_lower()
	if not _first_conflicted_path.is_empty():
		return {
			"step_index": 1,
			"total_steps": 2,
			"headline": "检测到合并冲突 · 需先净化冲突文件",
			"detail": "点击左侧红色【解决冲突】按钮处理 %s 并暂存，净化手牌中的冲突诅咒。" % _first_conflicted_path,
			"recommended_card_id": "",
			"highlight_zone": "conflict",
		}
	if repo_state == "rebasing":
		return {
			"step_index": 2,
			"total_steps": 2,
			"headline": "冲突已清零 · 继续完成线性变基",
			"detail": "点击左侧【git rebase --continue】或打出【继续变基】完成剩余提交重放。",
			"recommended_card_id": "rebase_continue",
			"highlight_zone": "dag",
		}

	var ap: int = int(_last_battle_state.get("ap", 3))
	if ap <= 0:
		return {
			"step_index": 1,
			"total_steps": 1,
			"headline": "行动点(AP)已耗尽 · 准备进入下一回合",
			"detail": "点击右下角【结束回合】或按空格键 [SPACE] 补充 AP 并抽取 5 张新手牌。",
			"recommended_card_id": "",
			"highlight_zone": "end_turn",
		}

	var enc_id: String = str(_last_battle_state.get("encounter_id", ""))
	var dirty_wd: int = _count_dirty_wd_files_in_snapshot()
	var staged_idx: int = _count_staged_files_in_snapshot()

	if enc_id == "tut_01_git_add":
		return {
			"step_index": 1,
			"total_steps": 1,
			"headline": "第 1 课：点击下方【暂存变更 git add .】把 hello.ts 送进暂存区(IDX)",
			"detail": "观察左侧矩阵：hello.ts 将从 WD(?) 亮起 IDX(+)，立即完成本课！",
			"recommended_card_id": "add_all",
			"highlight_zone": "wd",
		}
	elif enc_id == "tut_02_git_commit":
		return {
			"step_index": 1,
			"total_steps": 1,
			"headline": "第 2 课：点击下方【固化快照 git commit】打包暂存区(IDX)",
			"detail": "feature.ts 已在暂存区就绪！点击卡牌即可在中央轨道生成新提交节点。",
			"recommended_card_id": "commit",
			"highlight_zone": "idx",
		}
	elif enc_id == "tut_03_three_zones":
		if dirty_wd > 0:
			return {
				"step_index": 1,
				"total_steps": 2,
				"headline": "第 3 课 (1/2)：先用【暂存变更 git add .】把工作区(WD)改动放入暂存区(IDX)",
				"detail": "点击或向上拖出【暂存变更】卡牌。",
				"recommended_card_id": "add_all",
				"highlight_zone": "wd",
			}
		if staged_idx > 0:
			return {
				"step_index": 2,
				"total_steps": 2,
				"headline": "第 3 课 (2/2)：再用【固化快照 git commit】写入提交历史(HD)",
				"detail": "点击【固化快照】把暂存区变更永久记录成历史提交！",
				"recommended_card_id": "commit",
				"highlight_zone": "idx",
			}
	elif enc_id == "tut_04_git_restore":
		return {
			"step_index": 1,
			"total_steps": 1,
			"headline": "第 4 课：点选【回滚工作区 git restore】再点击左侧高亮的 config.ts",
			"detail": "或者直接将【回滚工作区】卡牌拖到左侧 config.ts 行上松手，即可撤销错误修改。",
			"recommended_card_id": "restore_wd",
			"highlight_zone": "wd",
		}
	elif enc_id == "tut_05_git_branch":
		var active_br: String = active_branch_label.text.strip_edges()
		if active_br == "main":
			return {
				"step_index": 1,
				"total_steps": 3,
				"headline": "第 5 课 (1/3)：先打出【切换分支 git switch -c】开辟平行开发轨道",
				"detail": "点击下方【切换分支】创建并切换到新分支，不直接污染 main。",
				"recommended_card_id": "switch_create",
				"highlight_zone": "dag",
			}
		if dirty_wd > 0:
			return {
				"step_index": 2,
				"total_steps": 3,
				"headline": "第 5 课 (2/3)：已进入新分支！用【暂存变更 git add .】暂存改动",
				"detail": "点击【暂存变更】把工作区修改加入暂存区。",
				"recommended_card_id": "add_all",
				"highlight_zone": "wd",
			}
		if staged_idx > 0:
			return {
				"step_index": 3,
				"total_steps": 3,
				"headline": "第 5 课 (3/3)：打出【固化快照 git commit】在新分支泳道落下提交节点",
				"detail": "观察中央提交图从 main 分叉出第二条泳道！",
				"recommended_card_id": "commit",
				"highlight_zone": "idx",
			}
	elif enc_id == "tut_06_first_combat":
		if staged_idx > 0:
			return {
				"step_index": 2,
				"total_steps": 2,
				"headline": "第 6 课：打出【固化快照 git commit】提交已暂存的修复",
				"detail": "完成后注意观察 AP 与右侧【击破条件】，尽量在敌方出手前收口！",
				"recommended_card_id": "commit",
				"highlight_zone": "idx",
			}
		if dirty_wd > 0:
			return {
				"step_index": 1,
				"total_steps": 2,
				"headline": "第 6 课：优先处理工作区改动（暂存有效修复 / 丢弃损坏文件）",
				"detail": "观察右侧【击破条件】与左侧文件状态，合理分配行动点 AP。",
				"recommended_card_id": "add_all",
				"highlight_zone": "wd",
			}

	elif enc_id == "act1_01_first_snapshot":
		if dirty_wd > 0:
			return {
				"step_index": 1,
				"total_steps": 2,
				"headline": "第 1 步 / 共 2 步：把工作区(WD)文件送入暂存区(IDX)",
				"detail": "点击下方高亮的【暂存变更 git add .】卡牌（或向上拖出），把 app.ts 与 config.ts 加入暂存区。",
				"recommended_card_id": "add_all",
				"highlight_zone": "wd",
			}
		if staged_idx > 0:
			return {
				"step_index": 2,
				"total_steps": 2,
				"headline": "第 2 步 / 共 2 步：把暂存区(IDX)固化为提交快照(HD)",
				"detail": "点击下方高亮的【固化快照 git commit】卡牌完成提交，即可立即通关！",
				"recommended_card_id": "commit",
				"highlight_zone": "idx",
			}
	elif enc_id == "act1_02_selective_hunk":
		if staged_idx == 0 and dirty_wd > 0:
			return {
				"step_index": 1,
				"total_steps": 3,
				"headline": "第 1 步 / 共 3 步：拆块暂存正式修复",
				"detail": "点击左侧 service.ts 打开 Hunk 拆块暂存器（只勾选 retryLimit = 3 修复块，跳过调试日志）。",
				"recommended_card_id": "add_patch",
				"highlight_zone": "wd",
			}
		if staged_idx > 0:
			return {
				"step_index": 2,
				"total_steps": 3,
				"headline": "第 2 步 / 共 3 步：提交已暂存的干净修复",
				"detail": "点击下方【固化快照 git commit】固化修复块，再清理工作区残留的调试日志。",
				"recommended_card_id": "commit",
				"highlight_zone": "idx",
			}
		if dirty_wd > 0:
			return {
				"step_index": 3,
				"total_steps": 3,
				"headline": "第 3 步 / 共 3 步：丢弃工作区残留调试日志",
				"detail": "点击【回滚工作区 git restore】再点左侧 service.ts，清空工作区即可胜利。",
				"recommended_card_id": "restore_wd",
				"highlight_zone": "wd",
			}
	elif enc_id == "act1_03_unstage_mistake":
		if _file_has_staged_status(".env"):
			return {
				"step_index": 1,
				"total_steps": 2,
				"headline": "第 1 步 / 共 2 步：立刻将敏感 .env 撤出暂存区(IDX)",
				"detail": "点击【撤出暂存 git restore --staged】后再点击左侧高亮的 .env 文件（0 AP）。",
				"recommended_card_id": "restore_staged",
				"highlight_zone": "idx",
			}
		if staged_idx > 0:
			return {
				"step_index": 2,
				"total_steps": 2,
				"headline": "第 2 步 / 共 2 步：安全提交干净的 auth.ts",
				"detail": ".env 已安全隔离！点击【固化快照 git commit】完成提交即可通关。",
				"recommended_card_id": "commit",
				"highlight_zone": "hd",
			}

	if staged_idx > 0:
		return {
			"step_index": 2,
			"total_steps": 2,
			"headline": "暂存区(IDX)已有 %d 个待提交文件" % staged_idx,
			"detail": "确认左侧文件无误后，打出【固化快照 git commit】写入提交历史。",
			"recommended_card_id": "commit",
			"highlight_zone": "idx",
		}
	if dirty_wd > 0:
		return {
			"step_index": 1,
			"total_steps": 2,
			"headline": "工作区(WD)有 %d 个未暂存改动" % dirty_wd,
			"detail": "打出【暂存变更 git add .】或精准文件卡处理改动，达成右侧击破条件。",
			"recommended_card_id": "add_all",
			"highlight_zone": "wd",
		}
	return {
		"step_index": 1,
		"total_steps": 1,
		"headline": "对照右侧【击破条件】推进分支与提交",
		"detail": "点击或拖出下方卡牌执行 Git 操作；需要选目标的牌点击后再点左侧文件或中央节点。",
		"recommended_card_id": "",
		"highlight_zone": "dag",
	}


func _count_dirty_wd_files_in_snapshot() -> int:
	var cnt: int = 0
	var raw_files: Variant = _last_snapshot.get("files", [])
	if raw_files is Array:
		for item: Variant in raw_files:
			if item is Dictionary:
				var st: String = str((item as Dictionary).get("status", "clean")).to_lower()
				if st == "modified" or st == "untracked" or st == "staged_and_modified" or st == "deleted" or st == "conflicted":
					cnt += 1
	return cnt


func _count_staged_files_in_snapshot() -> int:
	var cnt: int = 0
	var raw_files: Variant = _last_snapshot.get("files", [])
	if raw_files is Array:
		for item: Variant in raw_files:
			if item is Dictionary:
				var st: String = str((item as Dictionary).get("status", "clean")).to_lower()
				if st == "staged" or st == "staged_and_modified":
					cnt += 1
	return cnt


func _file_has_staged_status(target_path: String) -> bool:
	var fdict: Dictionary = _file_row_data.get(target_path, {})
	if fdict.is_empty():
		return false
	var st: String = str(fdict.get("status", "clean")).to_lower()
	return st == "staged" or st == "staged_and_modified"


func _has_remote_ref_in_snapshot() -> bool:
	var raw_refs: Variant = _last_snapshot.get("refs", [])
	if raw_refs is Array:
		for item: Variant in raw_refs:
			if item is Dictionary and str((item as Dictionary).get("kind", "")) == "remote_branch":
				return true
	return false


func _infer_enemy_subtitle(act_num: int) -> String:
	if _has_remote_ref_in_snapshot():
		return "并发修改远端分支"
	if act_num <= 1:
		return "本地三区异常"
	return "仓库历史异常"


func _infer_intent_target_label(act_num: int) -> String:
	if _has_remote_ref_in_snapshot():
		return "TARGET: origin/main 远端分叉"
	if not _first_conflicted_path.is_empty():
		return "TARGET: %s (合并冲突)" % _first_conflicted_path
	var dirty_file: String = _pick_default_dirty_file()
	if not dirty_file.is_empty():
		return "TARGET: 本地工作区 -> %s" % dirty_file
	if act_num <= 1:
		return "TARGET: 本地三区状态"
	return "TARGET: 仓库分支拓扑"
