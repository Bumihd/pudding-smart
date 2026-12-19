extends RefCounted
## Zählt, wie oft ein Event heute schon kam. Wird in user:// gespeichert und um Mitternacht
## zurückgesetzt.

var _path: String
var _date := ""
var _counts: Dictionary = {}


func _init(path: String = "user://event_counts.json") -> void:
	_path = path
	var data = JSON.parse_string(FileAccess.get_file_as_string(_path)) if FileAccess.file_exists(_path) else null
	if data is Dictionary:
		_date = str(data.get("date", ""))
		_counts = data.get("counts", {})


## Zählt das Event und gibt die neue Anzahl für heute zurück.
func count(key: String) -> int:
	var today := Time.get_date_string_from_system()
	if today != _date:
		_date = today
		_counts = {}
	var n := int(_counts.get(key, 0)) + 1
	_counts[key] = n
	var f := FileAccess.open(_path, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({"date": _date, "counts": _counts}))
	return n
