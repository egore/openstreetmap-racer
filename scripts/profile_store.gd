class_name ProfileStore
extends RefCounted

## The player's saved records and lifetime stats, in a small ConfigFile under
## user://. Missing or unreadable files just mean a fresh profile.

const DEFAULT_PATH := "user://profile.cfg"

var path: String
var _cfg := ConfigFile.new()


func _init(p_path: String = DEFAULT_PATH) -> void:
	path = p_path
	if FileAccess.file_exists(path):
		_cfg.load(path)


func best_score(mode_key: String) -> int:
	return int(_cfg.get_value("best", mode_key, 0))


func runs(mode_key: String) -> int:
	return int(_cfg.get_value("runs", mode_key, 0))


func total_distance_m() -> float:
	return float(_cfg.get_value("stats", "distance_m", 0.0))


## Record a finished run. Returns true when it beats the previous best; a first
## run only counts as a best if it scored anything.
func submit_score(mode_key: String, score: int) -> bool:
	_cfg.set_value("runs", mode_key, runs(mode_key) + 1)
	if score <= best_score(mode_key):
		return false
	_cfg.set_value("best", mode_key, score)
	return true


## Best (lowest) time in seconds, or 0 when there is none yet.
func best_time(key: String) -> float:
	return float(_cfg.get_value("best_time", key, 0.0))


## Record a finished timed run. Returns true when it is faster than the best.
func submit_time(key: String, seconds: float) -> bool:
	_cfg.set_value("runs", key, runs(key) + 1)
	var best := best_time(key)
	if best > 0.0 and seconds >= best:
		return false
	_cfg.set_value("best_time", key, seconds)
	return true


## Take over a timed record saved under an older key: a sprint's course says
## which map it was driven on, so a record saved before records were kept per map
## belongs to the map that course is driven on now. Does nothing when `new_key`
## already has a record or there is none under `old_key`.
func adopt_time_record(old_key: String, new_key: String) -> void:
	if old_key == new_key or best_time(old_key) <= 0.0 or best_time(new_key) > 0.0:
		return
	_cfg.set_value("best_time", new_key, best_time(old_key))
	_cfg.set_value("runs", new_key, runs(old_key))
	_cfg.erase_section_key("best_time", old_key)
	_cfg.erase_section_key("runs", old_key)


## Fastest time over every record whose key `accept` (a `func(key) -> bool`)
## takes, or 0 when there is none. For "the best sprint on this map", whichever
## course it was set on.
func best_time_where(accept: Callable) -> float:
	var best := 0.0
	if not _cfg.has_section("best_time"):
		return best
	for key: String in _cfg.get_section_keys("best_time"):
		var seconds := best_time(key)
		if accept.call(key) and seconds > 0.0 and (best == 0.0 or seconds < best):
			best = seconds
	return best


## Runs over every timed record whose key `accept` takes.
func runs_where(accept: Callable) -> int:
	var total := 0
	if not _cfg.has_section("runs"):
		return total
	for key: String in _cfg.get_section_keys("runs"):
		if accept.call(key):
			total += runs(key)
	return total


func add_distance(meters: float) -> void:
	_cfg.set_value("stats", "distance_m", total_distance_m() + maxf(meters, 0.0))


func save() -> Error:
	return _cfg.save(path)
