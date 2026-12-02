extends Node

## Manages low-power idle sleep vs 60fps interactive bursts on fanless laptops (M1 Air baseline).
## When active animation/interaction count is 0, OS.low_processor_usage_mode stays enabled.

signal activity_changed(active_count: int)

const IDLE_SLEEP_USEC: int = 33000

var _active_tags: Dictionary[StringName, int] = {}
var _total_active: int = 0


func _ready() -> void:
	_apply_power_mode()


func begin_activity(tag: StringName = &"generic") -> void:
	var prev: int = _active_tags.get(tag, 0)
	_active_tags[tag] = prev + 1
	_total_active += 1
	_apply_power_mode()
	activity_changed.emit(_total_active)


func end_activity(tag: StringName = &"generic") -> void:
	var prev: int = _active_tags.get(tag, 0)
	if prev <= 0:
		return
	if prev == 1:
		_active_tags.erase(tag)
	else:
		_active_tags[tag] = prev - 1
	_total_active = maxi(0, _total_active - 1)
	_apply_power_mode()
	activity_changed.emit(_total_active)


func is_idle() -> bool:
	return _total_active == 0


func get_active_count() -> int:
	return _total_active


func _apply_power_mode() -> void:
	if _total_active > 0:
		OS.low_processor_usage_mode = false
	else:
		OS.low_processor_usage_mode = true
		OS.low_processor_usage_mode_sleep_usec = IDLE_SLEEP_USEC
