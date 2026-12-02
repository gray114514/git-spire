extends Node

## Procedural Tactile FUI Audio Manager for Git Spire.
## Synthesizes restrained, hardware-grade mechanical clicks, relays, glitch tears,
## and clean harmonic chimes directly into AudioStreamWAV PCM buffers at startup
## (zero external licensed audio assets, zero idle _process(), safe under --headless Dummy audio).

const SAMPLE_RATE: int = 22050
const SFX_BUS: StringName = &"SFX"
const AMBIENCE_BUS: StringName = &"Ambience"

var _streams: Dictionary[StringName, AudioStreamWAV] = {}
var _sfx_player: AudioStreamPlayer = null
var _ui_player: AudioStreamPlayer = null
var _chord_player: AudioStreamPlayer = null
var _muted: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_ensure_buses_exist()
	_synthesize_all_sfx()
	_setup_players()


func _ensure_buses_exist() -> void:
	if AudioServer.get_bus_index(SFX_BUS) == -1:
		var idx: int = AudioServer.get_bus_count()
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, SFX_BUS)
		AudioServer.set_bus_send(idx, &"Master")
	if AudioServer.get_bus_index(AMBIENCE_BUS) == -1:
		var idx: int = AudioServer.get_bus_count()
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, AMBIENCE_BUS)
		AudioServer.set_bus_send(idx, &"Master")


func _setup_players() -> void:
	_sfx_player = AudioStreamPlayer.new()
	_sfx_player.name = "SfxPlayer"
	_sfx_player.bus = SFX_BUS
	_sfx_player.max_polyphony = 6
	add_child(_sfx_player)

	_ui_player = AudioStreamPlayer.new()
	_ui_player.name = "UiPlayer"
	_ui_player.bus = SFX_BUS
	_ui_player.max_polyphony = 4
	add_child(_ui_player)

	_chord_player = AudioStreamPlayer.new()
	_chord_player.name = "ChordPlayer"
	_chord_player.bus = SFX_BUS
	_chord_player.max_polyphony = 2
	add_child(_chord_player)


func set_bus_volume(bus_name: StringName, slider_0_to_1: float) -> void:
	var idx: int = AudioServer.get_bus_index(bus_name)
	if idx == -1:
		return
	var gain: float = clampf(slider_0_to_1, 0.0, 1.0)
	AudioServer.set_bus_mute(idx, gain <= 0.0)
	if gain > 0.0:
		AudioServer.set_bus_volume_linear(idx, gain * gain)


func set_muted(muted: bool) -> void:
	_muted = muted
	var master_idx: int = AudioServer.get_bus_index(&"Master")
	if master_idx != -1:
		AudioServer.set_bus_mute(master_idx, muted)


func is_muted() -> bool:
	return _muted


func has_sound(sound_id: StringName) -> bool:
	return _streams.has(sound_id)


func play_card_hover() -> void:
	_play_stream(&"card_hover", _ui_player, randf_range(0.97, 1.04), -10.0)


func play_card_play() -> void:
	_play_stream(&"card_play", _sfx_player, randf_range(0.96, 1.04), -4.0)


func play_target_lock() -> void:
	_play_stream(&"target_lock", _ui_player, randf_range(0.98, 1.03), -6.5)


func play_conflict_glitch() -> void:
	_play_stream(&"conflict_glitch", _sfx_player, randf_range(0.94, 1.05), -3.5)


func play_curse_purge() -> void:
	_play_stream(&"curse_purge", _sfx_player, 1.0, -4.0)


func play_turn_end() -> void:
	_play_stream(&"turn_end", _sfx_player, 1.0, -5.0)


func play_victory_chord() -> void:
	_play_stream(&"victory_chord", _chord_player, 1.0, -4.5)


func play_ui_click() -> void:
	_play_stream(&"ui_click", _ui_player, randf_range(0.97, 1.03), -9.0)


func _play_stream(
	sound_id: StringName,
	player: AudioStreamPlayer,
	pitch: float,
	vol_db: float
) -> void:
	if _muted or player == null or not is_inside_tree():
		return
	var stream: AudioStreamWAV = _streams.get(sound_id, null)
	if stream == null:
		return
	player.stream = stream
	player.pitch_scale = pitch
	player.volume_db = vol_db
	player.play()


func _synthesize_all_sfx() -> void:
	# 1. card_hover: crisp 26ms keycap micro-tick (band-limited click + 1480 Hz transient)
	_streams[&"card_hover"] = _build_wav(0.026, func(t: float, dur: float, idx: int) -> float:
		var env: float = exp(-t * 145.0)
		var tone: float = sin(TAU * 1480.0 * t) * 0.42 + sin(TAU * 2960.0 * t) * 0.16
		var click: float = _pseudo_noise(idx) * exp(-t * 420.0) * 0.30
		return (tone + click) * env * _edge_fade(t, dur)
	)

	# 2. ui_click: subtle 32ms tactile anodized relay switch
	_streams[&"ui_click"] = _build_wav(0.032, func(t: float, dur: float, idx: int) -> float:
		var env: float = exp(-t * 115.0)
		var tone: float = sin(TAU * 920.0 * t) * 0.45 + sin(TAU * 1840.0 * t) * 0.22
		var snap: float = _pseudo_noise(idx + 37) * exp(-t * 360.0) * 0.25
		return (tone + snap) * env * _edge_fade(t, dur)
	)

	# 3. card_play: 110ms mechanical latch + low thunk + crisp confirmation overtone
	_streams[&"card_play"] = _build_wav(0.110, func(t: float, dur: float, idx: int) -> float:
		var freq: float = lerpf(280.0, 140.0, clampf(t / 0.06, 0.0, 1.0))
		var body: float = sin(TAU * freq * t) * exp(-t * 34.0) * 0.52
		var ping: float = sin(TAU * 1180.0 * t) * exp(-t * 48.0) * 0.24
		var snap: float = _pseudo_noise(idx + 11) * exp(-t * 260.0) * 0.22
		return (body + ping + snap) * _edge_fade(t, dur)
	)

	# 4. target_lock: 65ms dual-step optical reticle lock beep (A5 -> E6 micro-chirp)
	_streams[&"target_lock"] = _build_wav(0.065, func(t: float, dur: float, _idx: int) -> float:
		var f: float = 880.0 if t < 0.026 else 1318.5
		var local_t: float = t if t < 0.026 else (t - 0.026)
		var env: float = exp(-local_t * 68.0)
		var sig: float = sin(TAU * f * t) * 0.50 + sin(TAU * f * 2.0 * t) * 0.14
		return sig * env * _edge_fade(t, dur)
	)

	# 5. conflict_glitch: 135ms gated digital tear burst (stepped detuned square + noise)
	_streams[&"conflict_glitch"] = _build_wav(0.135, func(t: float, dur: float, idx: int) -> float:
		var gate: float = 1.0 if (int(t * 75.0) % 2 == 0 or t < 0.04) else 0.25
		var env: float = exp(-t * 16.0) * gate
		var sq1: float = 1.0 if sin(TAU * 195.0 * t) >= 0.0 else -1.0
		var sq2: float = 1.0 if sin(TAU * 211.0 * t) >= 0.0 else -1.0
		var n: float = _pseudo_noise(idx * 3 + 7)
		return (sq1 * 0.20 + sq2 * 0.18 + n * 0.28) * env * _edge_fade(t, dur)
	)

	# 6. curse_purge: 240ms crisp upward crystalline cyan discharge
	_streams[&"curse_purge"] = _build_wav(0.240, func(t: float, dur: float, idx: int) -> float:
		var sweep_f: float = lerpf(520.0, 1560.0, clampf(t / dur, 0.0, 1.0))
		var env: float = exp(-t * 11.5)
		var shimmer: float = sin(TAU * sweep_f * t) * 0.34 + sin(TAU * 1046.5 * t) * 0.22 + sin(TAU * 1568.0 * t) * 0.18
		var crack: float = _pseudo_noise(idx + 91) * exp(-t * 85.0) * 0.24
		return (shimmer + crack) * env * _edge_fade(t, dur)
	)

	# 7. turn_end: 165ms precision mechanical relay disengage (descending fifth)
	_streams[&"turn_end"] = _build_wav(0.165, func(t: float, dur: float, idx: int) -> float:
		var f: float = 523.25 if t < 0.065 else 392.0
		var lt: float = t if t < 0.065 else (t - 0.065)
		var env: float = exp(-lt * 24.0)
		var sig: float = sin(TAU * f * t) * 0.44 + sin(TAU * f * 1.5 * t) * 0.14
		var click: float = _pseudo_noise(idx + 17) * exp(-lt * 240.0) * 0.18
		return (sig + click) * env * _edge_fade(t, dur)
	)

	# 8. victory_chord: 480ms crisp Swiss-instrument staggered triad (C5 - G5 - B5 - D6)
	_streams[&"victory_chord"] = _build_wav(0.480, func(t: float, dur: float, _idx: int) -> float:
		var s: float = 0.0
		var notes: Array[float] = [523.25, 783.99, 987.77, 1174.66]
		var offsets: Array[float] = [0.0, 0.045, 0.095, 0.145]
		for i: int in range(notes.size()):
			var dt: float = t - offsets[i]
			if dt >= 0.0:
				var e: float = exp(-dt * 5.8) * minf(1.0, dt / 0.008)
				s += (sin(TAU * notes[i] * dt) * 0.24 + sin(TAU * notes[i] * 2.0 * dt) * 0.06) * e
		return s * _edge_fade(t, dur)
	)


func _build_wav(duration_sec: float, sample_fn: Callable) -> AudioStreamWAV:
	var frame_count: int = maxi(64, int(round(duration_sec * float(SAMPLE_RATE))))
	var pcm := PackedByteArray()
	pcm.resize(frame_count * 2)
	var inv_rate: float = 1.0 / float(SAMPLE_RATE)

	for i: int in range(frame_count):
		var t: float = float(i) * inv_rate
		var v: float = clampf(float(sample_fn.call(t, duration_sec, i)), -0.92, 0.92)
		var s16: int = int(round(v * 32767.0))
		pcm[i * 2] = s16 & 0xFF
		pcm[i * 2 + 1] = (s16 >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SAMPLE_RATE
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	wav.data = pcm
	return wav


func _edge_fade(t: float, dur: float) -> float:
	var attack: float = clampf(t / 0.0025, 0.0, 1.0)
	var release: float = clampf((dur - t) / 0.006, 0.0, 1.0)
	return minf(attack, release)


func _pseudo_noise(seed_idx: int) -> float:
	var x: int = (seed_idx * 1103515245 + 12345) & 0x7FFFFFFF
	return (float(x % 2001) / 1000.0) - 1.0
