extends "res://scripts/lines/line_provider.gd"
## Sprüche von einem lokalen LLM über eine OpenAI-kompatible API (z.B. LM Studio).
##
## Konfiguration: res://data/llm.json. Abschalten: "enabled": false oder Umgebungsvariable DOG_LLM=0.
## Liefert "" bei Timeout, Fehler oder unbrauchbarer Antwort -> LineService nimmt die JSON-Sprüche.
## Nach Verbindungsfehlern pausiert der Provider eine Weile, damit nicht jedes Event 3 s wartet.

const CONFIG_PATH := "res://data/llm.json"
const EXAMPLES_PATH := "res://data/llm_examples.json"
const BACKOFF_SECONDS := 30.0
const HARD_WORD_LIMIT := 14   # länger -> nicht kürzen, sondern Fallback

const DEFAULTS := {
	"enabled": true,
	"base_url": "http://localhost:1234/v1",
	"model": "google/gemma-4-e2b",
	"timeout_seconds": 3.0,
	"temperature": 0.7,
	"top_p": 0.9,
	"max_tokens": 24,
	"reasoning_effort": "none",   # Gemma 4 denkt sonst und verbraucht alle Tokens
	"max_words": 8,
	"history_size": 10,
	"system_prompt": "",
}

## Was passiert und was es für Pudding bedeutet, damit die Reaktion passt.
const EVENT_HINTS := {
	"gesture:Thumb_Up": "Der Mensch zeigt Daumen hoch: Er lobt dich. Du fühlst dich bestätigt und genial.",
	"gesture:Thumb_Down": "Der Mensch zeigt Daumen runter: Er ist enttäuscht von dir. Du bist zutiefst gekränkt, schmollst und bist dramatisch.",
	"gesture:Open_Palm": "Der Mensch zeigt dir die offene Hand: Hallo, Stopp oder Pfote geben. Du hoffst auf ein Leckerli darin.",
	"gesture:Closed_Fist": "Der Mensch ballt die Faust: Es wirkt bedrohlich. Du duckst dich ängstlich oder vermutest ein verstecktes Leckerli.",
	"gesture:Victory": "Der Mensch zeigt das Victory-Zeichen: Sieg oder Frieden. Du feierst mit, ohne zu wissen warum.",
	"gesture:ILoveYou": "Der Mensch zeigt das I-love-you-Handzeichen: Er liebt dich. Du bist gerührt und forderst Bauchkraulen.",
	"gesture:Pointing_Up": "Der Mensch zeigt mit dem Zeigefinger nach oben. Du verstehst es nicht, tust aber sehr klug.",
	"object:cup": "Der Mensch trinkt aus einer Tasse, vermutlich Kaffee. Du bist skeptisch oder willst probieren.",
	"object:cell phone": "Der Mensch schaut aufs Handy statt auf dich. Du bist eifersüchtig.",
	"object:banana": "Eine Banane ist zu sehen. Sie ist gelb wie du, das irritiert dich.",
	"object:scissors": "Eine Schere ist zu sehen. Du fürchtest den Hundefriseur.",
	"object:cat": "Eine Katze ist zu sehen. Rivalin! Du bist empört und eifersüchtig.",
	"object:pizza": "Pizza ist zu sehen. Du willst sie unbedingt, du bettelst.",
	"object:person": "Ein Mensch taucht vor dem Bildschirm auf. Du freust dich übertrieben.",
	"pet:click": "Der Mensch streichelt dich mit dem Mauszeiger. Du genießt es.",
	"pet:wake": "Du wirst aus dem Schlaf geweckt. Du tust, als wärst du wach gewesen.",
	"pet:sleep": "Du schläfst gerade ein, weil nichts passiert.",
	"pet:pickup": "Der Mensch hebt dich mit der Maus hoch. Du zappelst und bist empört oder begeistert.",
	"pet:drop": "Der Mensch hat dich mit der Maus fallen lassen. Du bist gelandet und tust würdevoll.",
	"pet:fell": "Du standest auf einem Fenster, das plötzlich bewegt oder geschlossen wurde. Du fällst erschrocken herunter.",
	"action:screenshot": "Der Mensch macht einen Screenshot. Du hast gebellt und versteckst dich, damit du nicht drauf bist.",
	"action:app": "Du hast dem Menschen gerade eine App apportiert wie ein Stöckchen (App-Name in Klammern). Du bist stolz und willst eine Belohnung.",
	"action:come_here": "Der Mensch hat dich mit offener Hand gerufen. Du bist hergerannt und sitzt jetzt brav.",
	"voice:name": "Der Mensch hat deinen Namen gerufen. Du schaust aufmerksam und hoffst auf Futter.",
	"voice:sit": "Der Mensch hat 'Sitz' gesagt und du sitzt. Du findest dich sehr gut darin.",
	"voice:jump": "Der Mensch hat 'Spring' gesagt. Du bist auf ein Fenster gesprungen.",
	"voice:praise": "Der Mensch sagt laut 'Braver Hund'. Du bist stolz und findest es überfällig.",
	"voice:scold": "Der Mensch sagt streng 'Nein'. Du bist gekränkt, schmollst und gibst anderen die Schuld.",
	"idle:chatter": "Nichts passiert, dir ist langweilig. Du sagst einfach etwas.",
}

var config: Dictionary = DEFAULTS.duplicate()
var examples: Dictionary = {}
var last_error := ""
var last_raw := ""

var _host: Node
var _down_until_ms := 0
var _failures := 0


func _init(host: Node) -> void:
	_host = host
	var data = JSON.parse_string(FileAccess.get_file_as_string(CONFIG_PATH))
	if data is Dictionary:
		config.merge(data, true)
	if OS.get_environment("DOG_LLM") == "0":
		config["enabled"] = false
	if OS.get_environment("DOG_LLM_URL") != "":
		config["base_url"] = OS.get_environment("DOG_LLM_URL")
	if OS.get_environment("DOG_LLM_MODEL") != "":
		config["model"] = OS.get_environment("DOG_LLM_MODEL")
	if not is_local_url(str(config["base_url"])):
		push_warning("LLM-Adresse %s ist nicht lokal, LLM bleibt aus (nur localhost/127.0.0.1 erlaubt)." % config["base_url"])
		config["enabled"] = false
	if OS.get_environment("DOG_LLM_TIMEOUT") != "":
		config["timeout_seconds"] = OS.get_environment("DOG_LLM_TIMEOUT").to_float()
	var ex = JSON.parse_string(FileAccess.get_file_as_string(EXAMPLES_PATH))
	if ex is Dictionary:
		examples = ex


func provider_name() -> String:
	return "llm"


## Nur lokale Server: Sprüche und Kontext dürfen den Rechner nicht verlassen.
static func is_local_url(url: String) -> bool:
	var rest := url.strip_edges().to_lower()
	if not (rest.begins_with("http://") or rest.begins_with("https://")):
		return false
	rest = rest.get_slice("://", 1).get_slice("/", 0)
	if "@" in rest:
		return false
	var host := rest.get_slice("]", 0).trim_prefix("[") if rest.begins_with("[") else rest.get_slice(":", 0)
	return host in ["localhost", "127.0.0.1", "::1"]


func is_available() -> bool:
	return bool(config["enabled"]) and _host != null and Time.get_ticks_msec() >= _down_until_ms


## Technische Meldungen (system:*) kommen weiter aus der JSON, die sollen sofort da sein.
func handles(key: String) -> bool:
	return EVENT_HINTS.has(key)


func get_line(key: String, context: Dictionary) -> String:
	last_error = ""
	last_raw = ""
	var http := HTTPRequest.new()
	http.timeout = float(config["timeout_seconds"])
	_host.add_child(http)
	var url := str(config["base_url"]).trim_suffix("/") + "/chat/completions"
	var body := JSON.stringify(build_request(key, context))
	var err := http.request(url, PackedStringArray(["Content-Type: application/json"]), HTTPClient.METHOD_POST, body)
	if err != OK:
		http.queue_free()
		_fail("Anfrage nicht möglich (%s)" % error_string(err), true)
		return ""

	var res: Array = await http.request_completed
	http.queue_free()
	var result: int = res[0]
	var code: int = res[1]
	if result == HTTPRequest.RESULT_TIMEOUT:
		_fail("Timeout nach %.1f s" % float(config["timeout_seconds"]), false)
		return ""
	if result != HTTPRequest.RESULT_SUCCESS:
		_fail("keine Verbindung (HTTPRequest-Ergebnis %d)" % result, true)
		return ""
	if code != 200:
		_fail("HTTP %d" % code, false)
		return ""

	var data = JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8())
	if not (data is Dictionary) or not data.has("choices") or data["choices"].is_empty():
		_fail("unerwartete Antwort", false)
		return ""
	var message = data["choices"][0].get("message", {})
	last_raw = str(message.get("content", "")) if message is Dictionary else ""
	_failures = 0

	# Wiederholungen und wörtlich kopierte Beispiele verwerfen
	var forbidden: Array = context.get("recent_lines", []).duplicate()
	forbidden.append_array(examples.get(key, []))
	var line := clean(last_raw, forbidden, int(config["max_words"]))
	if line.is_empty():
		last_error = "unbrauchbar"
	return line


func build_request(key: String, context: Dictionary) -> Dictionary:
	var payload := {
		"model": config["model"],
		"temperature": config["temperature"],
		"max_tokens": config["max_tokens"],
		"stream": false,
		"messages": [
			{"role": "system", "content": config["system_prompt"]},
			{"role": "user", "content": build_prompt(key, context)},
		],
	}
	if config.get("top_p") != null:
		payload["top_p"] = config["top_p"]
	if str(config["reasoning_effort"]) != "":
		payload["reasoning_effort"] = config["reasoning_effort"]
	return payload


func build_prompt(key: String, context: Dictionary) -> String:
	var label := key.get_slice(":", 1)
	var count := int(context.get("count_today", 1))
	var parts := PackedStringArray()
	parts.append("Ereignis: %s (%s)" % [EVENT_HINTS.get(key, key), label])
	parts.append("Uhrzeit: %s, %s:%s Uhr." % [context.get("weekday", ""), context.get("hour", ""), context.get("minute", "")])
	if count >= 2:
		parts.append("Das passiert heute schon zum %d. Mal! Reagiere genervt, dass es schon wieder passiert." % count)
	else:
		parts.append("Das passiert heute zum ersten Mal.")

	var shots: Array = examples.get(key, [])
	if not shots.is_empty():
		parts.append("So klingst du (nur den Ton übernehmen, nicht abschreiben):")
		for line in shots:
			parts.append("- " + str(line))

	var recent: Array = context.get("recent_lines", [])
	if not recent.is_empty():
		parts.append("Das hast du zuletzt gesagt (nicht wiederholen):")
		var openers := {}
		for line in recent:
			parts.append("- " + str(line))
			var words := str(line).split(" ", false)
			if not words.is_empty():
				openers[words[0]] = true
		parts.append("Fang nicht so an wie bisher (%s)." % ", ".join(PackedStringArray(openers.keys())))
	# Ob und wo eine Aktion steht, entscheidet der Code: sonst beginnt fast jeder Spruch mit *starrt*.
	var mode := int(context.get("action_mode", randi() % 3))
	var actions := ", ".join(PackedStringArray(_pick_actions(recent)))
	match mode:
		0:
			parts.append("Diesmal OHNE Aktion: nur gesprochene Worte, keine Sternchen.")
		1:
			parts.append("Beginne mit genau einer passenden Aktion, z.B. %s. Danach nur Worte." % actions)
		_:
			parts.append("Beginne mit Worten und hänge am Ende genau eine passende Aktion an, z.B. %s." % actions)
	parts.append("Antworte nur mit deinem neuen Spruch, höchstens 8 Wörter, natürliches Deutsch.")
	return "\n".join(parts)


const ACTIONS := ["*schnüffelt*", "*seufzt dramatisch*", "*wedelt*", "*legt den Kopf schief*",
	"*knurrt leise*", "*rollt sich ein*", "*fiept*", "*schmollt*", "*sabbert*", "*bellt einmal*",
	"*spitzt die Ohren*", "*duckt sich*", "*hüpft*", "*dreht sich weg*", "*leckt sich die Schnauze*"]


## Drei zufällige Aktionen, die zuletzt nicht vorkamen.
func _pick_actions(recent: Array) -> Array:
	var used := " ".join(PackedStringArray(recent.map(func(l): return str(l))))
	var pool := ACTIONS.filter(func(a): return not used.contains(a))
	pool.shuffle()
	return pool.slice(0, 3)


## Säubert eine Modellantwort. "" = unbrauchbar (-> Fallback).
static func clean(text: String, recent: Array = [], max_words: int = 8) -> String:
	var t := text
	t = RegEx.create_from_string("(?s)<think>.*?</think>").sub(t, "", true)
	# erste nicht-leere Zeile
	var first := ""
	for line in t.split("\n"):
		if not line.strip_edges().is_empty():
			first = line
			break
	t = first.strip_edges()
	# Emojis und Variation Selectors entfernen
	t = RegEx.create_from_string("[\\x{1F000}-\\x{1FFFF}\\x{2600}-\\x{27BF}\\x{FE0F}\\x{200D}]").sub(t, "", true)
	# Anführungszeichen außen und Vorspann wie "Pudding:" oder "- " (auch verschachtelt)
	var quotes := "\"'„“”«»‚‘’`"
	var prefix := RegEx.create_from_string("(?i)^\\s*(?:[-•]\\s*|pudding\\s*:\\s*|spruch\\s*:\\s*)+")
	var changed := true
	while changed and t.length() > 0:
		changed = false
		t = t.strip_edges()
		var without_prefix := prefix.sub(t, "")
		if without_prefix != t:
			t = without_prefix
			changed = true
		if t.length() > 0 and quotes.contains(t[0]):
			t = t.substr(1)
			changed = true
		if t.length() > 0 and quotes.contains(t[t.length() - 1]):
			t = t.substr(0, t.length() - 1)
			changed = true
	t = RegEx.create_from_string("\\s+").sub(t, " ", true).strip_edges()
	t = _normalize_actions(t)

	if t.length() < 2 or not RegEx.create_from_string("\\p{L}").search(t):
		return ""
	# Fremde Schriftzeichen mitten im Wort ("*Schnゅüffft*") = Sampling-Ausrutscher -> Fallback
	if RegEx.create_from_string("[^\\p{Latin}\\p{N}\\p{P}\\p{S}\\s]").search(t):
		return ""

	var words := t.split(" ", false)
	var speech := _speech_words(words)
	if speech == 0 or speech > HARD_WORD_LIMIT:   # nur Aktion oder viel zu lang
		return ""
	if speech > max_words:
		t = _shorten(words, max_words)

	if t.count("*") % 2 == 1:   # halbe Aktion nach dem Kürzen schließen
		t = t.trim_suffix("…") + "*"

	for prev in recent:
		if str(prev).to_lower() == t.to_lower():
			return ""
	return t


## Aktionen vereinheitlichen: "*Starrt Tasse an.*" -> "*starrt Tasse an*", Satzzeichen direkt
## hinter der Aktion weg ("*wedelt*." -> "*wedelt*"), und nur die erste Aktion behalten.
static func _normalize_actions(text: String) -> String:
	var matches := RegEx.create_from_string("\\*([^*\\n]+)\\*[.,;:]*").search_all(text)
	if matches.is_empty():
		return text
	var t := text
	for i in range(matches.size() - 1, -1, -1):
		var m: RegExMatch = matches[i]
		var replacement := ""
		if i == 0:
			var inner := m.get_string(1).strip_edges().rstrip(".,;:")
			if inner.length() > 0:
				if inner.length() == 1 or inner[1] == inner[1].to_lower():   # "*WUFF*" bleibt
					inner = inner[0].to_lower() + inner.substr(1)
				replacement = "*" + inner + "*"
		t = t.substr(0, m.get_start()) + replacement + t.substr(m.get_end())
	return RegEx.create_from_string("\\s+").sub(t, " ", true).strip_edges()


## Gesprochene Wörter; Aktionen wie *legt den Kopf schief* zählen nicht.
static func _speech_words(words: PackedStringArray) -> int:
	var n := 0
	var in_action := false
	for w in words:
		var starts := w.begins_with("*")
		var ends := w.ends_with("*") and (w.length() > 1 or in_action)
		if not in_action and not starts:
			n += 1
		if starts and not (ends and w.length() > 1):
			in_action = true
		elif ends:
			in_action = false
	return n


## Kürzt auf max_words gesprochene Wörter: lieber an einem Satzende (mind. 3 Wörter),
## sonst hart mit "…". Aktionen bleiben ganz.
static func _shorten(words: PackedStringArray, max_words: int) -> String:
	var n := 0
	var in_action := false
	var sentence_end := -1
	for i in words.size():
		var w := words[i]
		var starts := w.begins_with("*")
		var ends := w.ends_with("*") and (w.length() > 1 or in_action)
		var spoken := not in_action and not starts
		if starts and not (ends and w.length() > 1):
			in_action = true
		elif ends:
			in_action = false
		if not spoken:
			continue
		n += 1
		if n >= 3 and (w.ends_with(".") or w.ends_with("!") or w.ends_with("?")):
			sentence_end = i
		if n == max_words:
			if sentence_end >= 0:
				return " ".join(words.slice(0, sentence_end + 1))
			return " ".join(words.slice(0, i + 1)).rstrip(",;:-–.") + "…"
	return " ".join(words)


func _fail(reason: String, connection_problem: bool) -> void:
	last_error = reason
	_failures += 1
	if connection_problem or _failures >= 2:
		_down_until_ms = Time.get_ticks_msec() + int(BACKOFF_SECONDS * 1000.0)
		_failures = 0
		push_warning("LLM pausiert %d s: %s" % [int(BACKOFF_SECONDS), reason])
