extends RefCounted
## Basis für Spruchquellen.
##
## Eigene Quelle: neue Datei mit `extends "res://scripts/lines/line_provider.gd"` und
## get_line() überschreiben. get_line darf eine Coroutine sein (await erlaubt, z.B. HTTP).
## Leerer String heißt "weiß nichts": dann ist die nächste Quelle in der Kette dran.
##
## key:     Event-Schlüssel, z.B. "gesture:Thumb_Up", "object:cat", "pet:click", "idle:chatter"
## context: {event, label, confidence, state, hour, minute, weekday, count_today, recent_lines}


func provider_name() -> String:
	return "base"


## false = wird übersprungen (z.B. LLM nicht konfiguriert oder offline).
func is_available() -> bool:
	return true


## false = diese Quelle ist für den Key nicht zuständig.
func handles(_key: String) -> bool:
	return true


func get_line(_key: String, _context: Dictionary) -> String:
	return ""
