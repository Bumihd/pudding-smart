extends SceneTree
## Schickt Beispiel-Events durch dieselbe Spruch-Kette wie das Pet (LLM -> JSON-Fallback)
## und gibt die Sprüche aus.
##
##   ./start.sh --test-llm
##   godot --headless --path pet -s res://tools/test_llm.gd
##
## Umgebungsvariablen: DOG_LLM_MODEL / DOG_LLM_URL / DOG_LLM_TIMEOUT (überschreiben llm.json),
## DOG_TEST_TSV=1 (Ausgabe als TSV für compare_llm.sh), DOG_TEST_WARMUP=1 (eine
## ungezählte Anfrage vorweg, damit Modell-Laden nicht in die Zeit eingeht).

const LineServiceScript := preload("res://scripts/lines/line_service.gd")
const JsonLineProvider := preload("res://scripts/lines/json_line_provider.gd")
const LlmLineProvider := preload("res://scripts/lines/llm_line_provider.gd")
const EventStats := preload("res://scripts/lines/event_stats.gd")

## 8 Events, mit Wiederholungen (Tasse 3x, Daumen runter 2x)
const EVENTS := [
	"object:cup", "gesture:Thumb_Down", "object:cup", "object:banana",
	"object:cat", "object:cup", "object:pizza", "gesture:Thumb_Down",
]
const TEST_STATS := "user://event_counts_test.json"


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var tsv := OS.get_environment("DOG_TEST_TSV") == "1"
	var service = LineServiceScript.new()
	root.add_child(service)
	var llm = LlmLineProvider.new(root)
	service.add_provider(llm)
	service.add_provider(JsonLineProvider.new("res://data/lines.json"))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_STATS))   # jeder Lauf beginnt bei 0
	var stats = EventStats.new(TEST_STATS)                                 # echte Zählung nicht anfassen
	var now := Time.get_datetime_dict_from_system()

	if OS.get_environment("DOG_TEST_WARMUP") == "1" and llm.is_available():
		await llm.get_line("idle:chatter", {})

	if not tsv:
		print("LLM: %s  Modell: %s  aktiv: %s\n" % [llm.config["base_url"], llm.config["model"], llm.is_available()])
	for key in EVENTS:
		var llm_was_available: bool = llm.is_available()
		var count: int = stats.count(key)
		var ctx := {
			"event": key, "label": key.get_slice(":", 1), "state": "idle",
			"hour": now.hour, "minute": "%02d" % now.minute,
			"weekday": ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"][now.weekday],
			"count_today": count,
		}
		var started := Time.get_ticks_msec()
		var line: String = await service.get_line(key, ctx)
		var ms := Time.get_ticks_msec() - started
		var source: String = service.last_source if service.last_source != "" else "-"
		var why := ""
		if source != "llm":
			why = "LLM aus oder pausiert" if not llm_was_available else "%s, roh: %s" % [llm.last_error, JSON.stringify(llm.last_raw)]
		if tsv:
			print("TSV\t%s\t%d\t%d\t%s\t%s\t%s" % [key, count, ms, source, line, why])
		else:
			print("%-20s %dx %5d ms  [%-4s] %s" % [key, count, ms, source, line])
			if why != "":
				print("%-20s              %s" % ["", why])
	quit()
