extends Node
## Holt Sprüche aus einer Kette von Quellen. Die erste nicht-leere Antwort gewinnt,
## also erst LLM, dann JSON als Fallback.
## Merkt sich die letzten Sprüche und gibt sie als context["recent_lines"] mit.

const HISTORY_SIZE := 10

var recent: Array = []
var last_source := ""

var _providers: Array = []


func add_provider(provider) -> void:
	_providers.append(provider)


func get_line(key: String, context: Dictionary = {}) -> String:
	var ctx := context.duplicate()
	ctx["recent_lines"] = recent.duplicate()
	for provider in _providers:
		if not provider.is_available() or not provider.handles(key):
			continue
		var line: String = await provider.get_line(key, ctx)
		if not line.is_empty():
			last_source = provider.provider_name()
			recent.append(line)
			while recent.size() > HISTORY_SIZE:
				recent.pop_front()
			return line
	last_source = ""
	return ""
