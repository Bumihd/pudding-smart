extends Node
## Streamt eine Chat-Antwort von LM Studio (OpenAI-kompatibel, "stream": true, Server-Sent Events).
## Nur lokale Adressen (wie bei den Sprüchen). Eigener Systemprompt: data/llm.json → chat.
##
##   ask(history)  → delta(text) … finished(full)   oder   failed(reason)

signal delta(text: String)
signal finished(full: String)
signal failed(reason: String)

const LlmLineProvider := preload("res://scripts/lines/llm_line_provider.gd")
const CONFIG_PATH := "res://data/llm.json"

var config := {
	"enabled": true,
	"base_url": "http://localhost:1234/v1",
	"model": "google/gemma-4-e4b",
}
var chat := {
	"temperature": 0.6,
	"max_tokens": 350,
	"reasoning_effort": "none",
	"history_messages": 6,
	"clear_after_close_s": 300,
	"connect_timeout_s": 4.0,
	"idle_timeout_s": 20.0,
	"offline_reply": "*legt Pfote auf die Tastatur* Mein Gehirn schläft. (LM Studio läuft nicht)",
	"system_prompt": "Du bist Pudding, ein gelber Hund.",
}

var _http: HTTPClient
var _phase := ""                 # "" | connecting | requesting | body
var _body := ""
var _path := ""
var _sse := PackedByteArray()    # noch nicht verarbeitete Bytes (UTF-8 erst an Zeilenenden dekodieren)
var _text := ""
var _wait := 0.0
var _got_data := false


func _ready() -> void:
	var data = JSON.parse_string(FileAccess.get_file_as_string(CONFIG_PATH))
	if data is Dictionary:
		for k in ["enabled", "base_url", "model"]:
			if data.has(k):
				config[k] = data[k]
		if data.get("chat") is Dictionary:
			chat.merge(data["chat"], true)
	if OS.get_environment("DOG_LLM") == "0":
		config["enabled"] = false
	if OS.get_environment("DOG_LLM_URL") != "":
		config["base_url"] = OS.get_environment("DOG_LLM_URL")
	if OS.get_environment("DOG_LLM_MODEL") != "":
		config["model"] = OS.get_environment("DOG_LLM_MODEL")
	if not LlmLineProvider.is_local_url(str(config["base_url"])):
		config["enabled"] = false
	set_process(false)


func is_busy() -> bool:
	return _phase != ""


## history: [{"role": "user"/"assistant", "content": ...}, ...], letzte Nachricht = Frage.
func ask(history: Array) -> void:
	cancel()
	if not bool(config["enabled"]):
		failed.emit("LLM abgeschaltet")
		return
	var url := str(config["base_url"]).strip_edges()
	var tls := url.begins_with("https://")
	var rest := url.get_slice("://", 1)
	var hostport := rest.get_slice("/", 0)
	var base_path := "/" + rest.substr(hostport.length()).trim_prefix("/").trim_suffix("/")
	var host := hostport
	var port := 443 if tls else 80
	if hostport.begins_with("["):
		host = hostport.get_slice("]", 0).trim_prefix("[")
		if hostport.contains("]:"):
			port = int(hostport.get_slice("]:", 1))
	elif hostport.contains(":"):
		host = hostport.get_slice(":", 0)
		port = int(hostport.get_slice(":", 1))
	_path = base_path.trim_suffix("/") + "/chat/completions"
	_body = JSON.stringify(build_request(history))
	_http = HTTPClient.new()
	var err := _http.connect_to_host(host, port, TLSOptions.client() if tls else null)
	if err != OK:
		_fail("keine Verbindung (%s)" % error_string(err))
		return
	_phase = "connecting"
	_sse = PackedByteArray()
	_text = ""
	_wait = 0.0
	_got_data = false
	set_process(true)


func cancel() -> void:
	if _http:
		_http.close()
	_http = null
	_phase = ""
	set_process(false)


func build_request(history: Array) -> Dictionary:
	var now := Time.get_datetime_dict_from_system()
	var days := ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"]
	var system := "%s\n\nHeute ist %s, der %02d.%02d.%d, %02d:%02d Uhr. Antworte auf Deutsch, außer der Mensch schreibt in einer anderen Sprache. Code, Befehle und Konfiguration immer in einen Markdown-Codeblock mit drei Backticks setzen." % [
		chat["system_prompt"], days[int(now.weekday)], now.day, now.month, now.year, now.hour, now.minute]
	var messages := [{"role": "system", "content": system}]
	# Beispiel-Dialoge (Few-Shot): zeigen Länge, eine Aktion, ganze Sätze und Codeblöcke
	for ex in chat.get("examples", []):
		if ex is Dictionary and ex.has("user") and ex.has("assistant"):
			messages.append({"role": "user", "content": str(ex["user"])})
			messages.append({"role": "assistant", "content": str(ex["assistant"])})
	messages.append_array(history)
	var payload := {
		"model": config["model"],
		"stream": true,
		"temperature": chat["temperature"],
		"max_tokens": chat["max_tokens"],
		"messages": messages,
	}
	if chat.has("top_p"):
		payload["top_p"] = chat["top_p"]
	if str(chat["reasoning_effort"]) != "":
		payload["reasoning_effort"] = chat["reasoning_effort"]
	return payload


func _process(delta: float) -> void:
	if _http == null:
		return
	_http.poll()
	var status := _http.get_status()
	_wait += delta
	match _phase:
		"connecting":
			if status == HTTPClient.STATUS_CONNECTED:
				var err := _http.request(HTTPClient.METHOD_POST, _path,
					PackedStringArray(["Content-Type: application/json", "Accept: text/event-stream"]), _body)
				if err != OK:
					_fail("Anfrage nicht möglich (%s)" % error_string(err))
					return
				_phase = "requesting"
				_wait = 0.0
			elif status in [HTTPClient.STATUS_CANT_CONNECT, HTTPClient.STATUS_CANT_RESOLVE,
					HTTPClient.STATUS_CONNECTION_ERROR, HTTPClient.STATUS_TLS_HANDSHAKE_ERROR]:
				_fail("keine Verbindung")
			elif _wait > float(chat["connect_timeout_s"]):
				_fail("Timeout beim Verbinden")
		"requesting":
			if status == HTTPClient.STATUS_BODY or status == HTTPClient.STATUS_CONNECTED:
				if _http.get_response_code() != 200:
					_fail("HTTP %d" % _http.get_response_code())
					return
				_phase = "body"
				_wait = 0.0
			elif status in [HTTPClient.STATUS_CONNECTION_ERROR, HTTPClient.STATUS_DISCONNECTED]:
				_fail("Verbindung abgebrochen")
			elif _wait > float(chat["idle_timeout_s"]):
				_fail("Timeout")
		"body":
			var chunk := _http.read_response_body_chunk() if status == HTTPClient.STATUS_BODY else PackedByteArray()
			if chunk.size() > 0:
				_wait = 0.0
				_sse.append_array(chunk)
				if _consume_lines():
					return
			if status != HTTPClient.STATUS_BODY:
				_finish()
			elif _wait > float(chat["idle_timeout_s"]):
				_fail("Timeout")


## Verarbeitet vollständige SSE-Zeilen. true = Stream zu Ende.
func _consume_lines() -> bool:
	while true:
		var nl := _sse.find(10)
		if nl < 0:
			break
		var line := _sse.slice(0, nl).get_string_from_utf8().strip_edges()
		_sse = _sse.slice(nl + 1)
		if not line.begins_with("data:"):
			continue
		var payload := line.substr(5).strip_edges()
		if payload == "[DONE]":
			_finish()
			return true
		var data = JSON.parse_string(payload)
		if not (data is Dictionary):
			continue
		if data.has("error"):
			_fail(str(data["error"]))
			return true
		var choices = data.get("choices", [])
		if choices.is_empty():
			continue
		var d = choices[0].get("delta", {})
		var piece := str(d.get("content", "")) if d is Dictionary and d.get("content") != null else ""
		if piece != "":
			_got_data = true
			_text += piece
			delta.emit(piece)
	return false


func _finish() -> void:
	var text := strip_thinking(_text)
	cancel()
	if text.strip_edges().is_empty():
		failed.emit("leere Antwort")
	else:
		finished.emit(text.strip_edges())


func _fail(reason: String) -> void:
	cancel()
	push_warning("Chat: " + reason)
	failed.emit(reason)


static func strip_thinking(text: String) -> String:
	return RegEx.create_from_string("(?s)<think>.*?</think>").sub(text, "", true)


## Was der Copy-Button kopiert: nur der Code, wenn es Codeblöcke gibt, sonst alles.
static func copy_text(answer: String) -> String:
	var re := RegEx.create_from_string("(?s)```[^\\n`]*\\n(.*?)```")
	var blocks := PackedStringArray()
	for m in re.search_all(answer):
		blocks.append(m.get_string(1).rstrip("\n"))
	if blocks.is_empty():
		# Einzelner Inline-Befehl wie `ls *.png | wc -l` zählt auch als Code
		var inline := RegEx.create_from_string("`([^`\n]+)`").search_all(answer)
		if inline.size() == 1 and RegEx.create_from_string("[ |()=/<>$;{}\\[\\]-]").search(inline[0].get_string(1)):
			return inline[0].get_string(1).strip_edges()
		return answer.strip_edges()
	return "\n\n".join(blocks)
