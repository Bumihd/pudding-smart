extends Control
## Diagnose-Fenster (⌃⌥⌘D oder Rechtsklick-Menü): zeigt live, was Kamera und Mikrofon erkennen,
## wie weit jedes Label bis zum Event ist, und was der Hund daraus gemacht hat.
## Nur Anzeige: liegt außerhalb des Klickbereichs, Klicks gehen also durch.
## Schreibt nichts auf die Platte.

const BG := Color(1.0, 1.0, 0.96, 0.94)
const BORDER := Color8(74, 48, 8)
const TEXT := "#281c08"
const DIM := "#8a7a5a"
const OK := "#2e7d32"
const BAD := "#b23a1e"
const WARN := "#b8860b"
const WIDTH := 410.0
const MAX_NOTES := 9

var ui_scale := 1.0
var bounds_size := Vector2(1000, 800)
var hotkey := "ctrl+alt+cmd+d"
var dog: Node = null
var speech_left := 0.0               # Sekunden bis Pudding wieder sprechen darf (von main.gd)

var _panel: PanelContainer
var _label: RichTextLabel
var _frame: Dictionary = {}
var _frame_time := -1.0e9
var _voice_level: Dictionary = {}
var _voice_last: Dictionary = {}
var _voice_time := -1.0e9
var _notes: Array[String] = []
var _refresh := 0.0


func _ready() -> void:
	visible = false
	z_index = 25
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var u := ui_scale
	_panel = PanelContainer.new()
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var box := StyleBoxFlat.new()
	box.bg_color = BG
	box.border_color = BORDER
	box.set_border_width_all(int(2 * u))
	box.set_corner_radius_all(int(3 * u))
	box.set_content_margin_all(6 * u)
	_panel.add_theme_stylebox_override("panel", box)
	add_child(_panel)
	_label = RichTextLabel.new()
	_label.bbcode_enabled = true
	_label.fit_content = true
	_label.scroll_active = false
	_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.custom_minimum_size = Vector2(WIDTH * u, 0)
	var mono := SystemFont.new()
	mono.font_names = PackedStringArray(["Menlo", "SF Mono", "Monaco", "monospace"])
	_label.add_theme_font_override("normal_font", mono)
	var bold := SystemFont.new()
	bold.font_names = mono.font_names
	bold.font_weight = 700
	_label.add_theme_font_override("bold_font", bold)
	for k in ["normal_font_size", "bold_font_size"]:
		_label.add_theme_font_size_override(k, int(10.5 * u))
	_label.add_theme_color_override("default_color", Color(TEXT))
	_panel.add_child(_label)


func show_diag(on: bool) -> void:
	visible = on
	if on:
		_render()


func update_vision(frame: Dictionary) -> void:
	_frame = frame
	_frame_time = _now()


func update_voice(data: Dictionary) -> void:
	var status := str(data.get("status", ""))
	if status == "Pegel":
		_voice_level = data
		return
	_voice_last = data
	_voice_time = _now()


func note(text: String) -> void:
	var line := "%s %s" % [Time.get_time_string_from_system(), text]
	_notes.push_front(line)
	if _notes.size() > MAX_NOTES:
		_notes.resize(MAX_NOTES)


func _process(delta: float) -> void:
	if not visible:
		return
	_refresh -= delta
	if _refresh <= 0.0:
		_refresh = 0.25
		_render()


func _render() -> void:
	var t: PackedStringArray = []
	t.append("[b]DIAGNOSE[/b]  [color=%s](%s schließt)[/color]" % [DIM, _hotkey_text()])
	t.append("")
	_render_camera(t)
	t.append("")
	_render_voice(t)
	t.append("")
	_render_dog(t)
	_label.text = "\n".join(t)
	_place()


func _render_camera(t: PackedStringArray) -> void:
	var age := _now() - _frame_time
	if age > 2.5:
		t.append("[b]KAMERA[/b]  [color=%s]keine Daten – läuft der Vision-Service?[/color]" % BAD)
		return
	if not _frame.get("camera", true):
		t.append("[b]KAMERA[/b]  [color=%s]aus (⌃⌥⌘M)[/color]" % WARN)
		return
	var fps := float(_frame.get("fps", 0))
	t.append("[b]KAMERA[/b]  %.1f Bilder/s · Hand %s · Zeigefinger %s" % [fps,
		_yes(_frame.get("hand", false)), _yes(_frame.get("pointing", false))])
	var tracks: Dictionary = _frame.get("tracks", {})

	var gest: Array = _frame.get("gestures", [])
	if gest.is_empty():
		t.append(" Geste:  [color=%s]–[/color]" % DIM)
	for g in gest:
		var name := str(g[0])
		var sc := float(g[1])
		var col := OK if sc >= 0.6 and name != "None" else DIM
		t.append(" Geste:  [color=%s]%-12s %3d %%[/color]%s" % [col, name, roundi(sc * 100), _track_text(tracks.get(name, {}))])

	var circ := float(_frame.get("circle", 0))
	t.append(" Kreis:  %s %3d %%  [color=%s]%s[/color]" % [_bar(circ, 10), roundi(circ * 100), DIM, _frame.get("circle_why", "")])

	var objs: Array = _frame.get("objects", [])
	if objs.is_empty():
		t.append(" Objekte: [color=%s]nichts über 20 %%[/color]" % DIM)
	else:
		t.append(" Objekte:")
	var shown := {}
	for c in objs:
		var label := str(c.get("label", ""))
		if shown.has(label):           # pro Klasse nur der beste Treffer
			continue
		shown[label] = true
		var ok: bool = c.get("ok", false)
		var mark := "[color=%s]✓[/color]" % OK if ok else "[color=%s]✗[/color]" % BAD
		var info := "%-10s %3d %% %5.1f %%" % [label, roundi(float(c.get("conf", 0)) * 100), float(c.get("area", 0))]
		var why: String = _track_text(tracks.get(label, {})) if ok else "  [color=%s]%s[/color]" % [BAD, c.get("why", "")]
		t.append("  %s %s%s" % [mark, info, why])


## Fortschritt bis zum Event: "0.5/1.0 s", danach Cooldown oder "schon gemeldet".
func _track_text(tr: Dictionary) -> String:
	if tr.is_empty():
		return ""
	var held := float(tr.get("held", 0))
	var need := float(tr.get("need", 1))
	if not tr.get("armed", true):
		return "  [color=%s]gemeldet, erst wieder nach Weg-und-zurück[/color]" % DIM
	if float(tr.get("cooldown", 0)) > 0.0:
		return "  [color=%s]Pause noch %d s[/color]" % [WARN, ceili(float(tr.get("cooldown", 0)))]
	return "  %s %.1f/%.1f s" % [_bar(clampf(held / maxf(need, 0.01), 0, 1), 6), minf(held, need), need]


func _render_voice(t: PackedStringArray) -> void:
	if _voice_level.is_empty():
		t.append("[b]MIKROFON[/b]  [color=%s]keine Daten – Mikrofon aus oder Wort-Erkennung startet noch[/color]" % DIM)
	else:
		var lvl := float(_voice_level.get("level", 0))
		var thr := float(_voice_level.get("threshold", 0.01))
		var loud := lvl >= thr
		t.append("[b]MIKROFON[/b]  Pegel %s %s  [color=%s]%s[/color]" % [_bar(clampf(lvl / (thr * 2.0), 0, 1), 10),
			"laut genug" if loud else "leise", DIM, "spricht…" if _voice_level.get("speaking", false) else ""])
	if _voice_last.is_empty():
		t.append(" zuletzt: [color=%s]–[/color]" % DIM)
		return
	var ago := int(_now() - _voice_time)
	var st := str(_voice_last.get("status", ""))
	match st:
		"Befehl", "nur Name":
			var lab := str(_voice_last.get("label", ""))
			t.append(" zuletzt: [color=%s]„%s“ → %s[/color] (%.1f s, vor %d s)" % [OK, _voice_last.get("text", ""),
				lab if lab else "Name", float(_voice_last.get("secs", 0)), ago])
		"ohne Pudding verworfen":
			t.append(" zuletzt: [color=%s]%d Wörter ohne „Pudding“ verworfen[/color] (vor %d s)" % [DIM,
				int(_voice_last.get("words", 0)), ago])
		_:
			t.append(" zuletzt: [color=%s]%s[/color] (vor %d s)" % [DIM, st, ago])


func _render_dog(t: PackedStringArray) -> void:
	if dog:
		var talk := "darf sprechen" if speech_left <= 0.0 else "nächster Spruch frühestens in %d:%02d" % [int(speech_left) / 60, int(speech_left) % 60]
		t.append("[b]HUND[/b]  Zustand [b]%s[/b] · %s · %s" % [dog.state, _daypart(str(dog.daypart)), talk])
	t.append(" Entscheidungen:")
	if _notes.is_empty():
		t.append("  [color=%s]noch nichts passiert[/color]" % DIM)
	for n in _notes:
		t.append("  " + n)


func _place() -> void:
	var u := ui_scale
	_panel.size = _panel.get_combined_minimum_size()
	var s := _panel.size
	# rechts unten, über Puddings Zuhause, damit er selbst sichtbar bleibt
	_panel.position = Vector2(bounds_size.x - s.x - 12 * u, maxf(8 * u, bounds_size.y - s.y - 120 * u))


func _bar(v: float, n: int) -> String:
	var full := roundi(clampf(v, 0, 1) * n)
	return "[color=%s]%s[/color][color=%s]%s[/color]" % [OK, "█".repeat(full), DIM, "░".repeat(n - full)]


func _yes(v) -> String:
	return "[color=%s]ja[/color]" % OK if v else "[color=%s]nein[/color]" % DIM


func _daypart(p: String) -> String:
	return {"morning": "morgens", "lunch": "mittags", "night": "nachts", "day": "tagsüber"}.get(p, p)


func _hotkey_text() -> String:
	return hotkey.replace("ctrl", "⌃").replace("alt", "⌥").replace("cmd", "⌘").replace("shift", "⇧").replace("+", "").to_upper()


func _now() -> float:
	return Time.get_ticks_msec() / 1000.0
