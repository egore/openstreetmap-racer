class_name ReplayStore
extends RefCounted

## The best run of every record, kept on disk so it can be watched again: one
## file per record key (see RunSession.record_key), under user://replays/.
## A missing or unreadable file just means there is no replay.

const ReplayDataScript := preload("res://scripts/replay/replay_data.gd")

const EXTENSION := "orr"

## Where replays are kept. Tests point this at a scratch folder.
static var directory: String = "user://replays"


## The file a record's replay is kept in. The key is URI-encoded so a map named
## anything at all gives a distinct, legal file name.
static func path_for(key: String) -> String:
	return "%s/%s.%s" % [directory, key.uri_encode(), EXTENSION]


static func exists(key: String) -> bool:
	return FileAccess.file_exists(path_for(key))


static func save(key: String, data: ReplayDataScript) -> Error:
	var made := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory))
	if made != OK:
		push_warning("ReplayStore: cannot create %s" % directory)
		return made
	var file := FileAccess.open(path_for(key), FileAccess.WRITE)
	if file == null:
		push_warning("ReplayStore: cannot write %s" % path_for(key))
		return FileAccess.get_open_error()
	file.store_buffer(data.to_bytes())
	return OK


## The saved replay, or null when there is none or it cannot be played.
static func load_replay(key: String) -> ReplayDataScript:
	if not exists(key):
		return null
	return ReplayDataScript.from_bytes(FileAccess.get_file_as_bytes(path_for(key)))
