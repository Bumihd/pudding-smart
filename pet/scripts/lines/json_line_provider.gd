extends "res://scripts/lines/line_provider.gd"
## Sprüche aus einer JSON-Datei: { "<key>": ["Variante 1", "Variante 2", ...] }.
## Platzhalter wie {hour} oder {weekday} werden aus dem Kontext ersetzt.
## Fehlt ein Key, wird "<typ>:*" versucht (z.B. "object:*").

var _lines: Dictionary = {}
var _last: Dictionary = {}


func _init(path: String) -> void:
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if data is Dictionary:
		_lines = data
	else:
		push_error("Sprüche konnten nicht geladen werden: %s" % path)


func provider_name() -> String:
	return "json"


func get_line(key: String, context: Dictionary) -> String:
	var variants: Array = _lines.get(key, [])
	if variants.is_empty():
		variants = _lines.get(key.get_slice(":", 0) + ":*", [])
	if variants.is_empty():
		return ""
	# nicht zweimal hintereinander denselben Spruch
	var pick := str(variants.pick_random())
	var tries := 0
	while variants.size() > 1 and pick == _last.get(key, "") and tries < 8:
		pick = str(variants.pick_random())
		tries += 1
	_last[key] = pick
	return pick.format(context)


## Alle Varianten eines Keys, z.B. als Stil-Beispiele für einen LLM-Prompt.
func examples(key: String) -> Array:
	return _lines.get(key, [])
