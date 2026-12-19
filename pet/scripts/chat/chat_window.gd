extends Control
## Chat mit Pudding: kleines Sprechblasen-Fenster direkt über dem Hund (ca. 320 x 220 pt).
## Arbeitet in echten Fensterpixeln (unskaliert) wie die Sprechblase, damit Schrift scharf bleibt.
##
## Enter = senden, Shift+Enter = neue Zeile, Esc oder Klick daneben = schließen.
## Verlauf: letzte 6 Nachrichten; wird gelöscht, wenn das Fenster 5 min zu ist.

signal opened
signal closed
signal thinking_changed(on: bool)
signal copied
signal command(text: String)    # "/rolle" usw.

const ChatClient := preload("res://scripts/chat/chat_client.gd")

const BG := Color(1.0, 1.0, 0.96)
const BORDER := Color8(74, 48, 8)
const TEXT := Color8(40, 28, 8)
const MUTED := Color8(150, 118, 60)
const USER_BG := Color8(255, 234, 140)
const PUP_BG := Color(1, 1, 1)
const CODE_BG := Color8(250, 243, 222)
const SIZE_PT := Vector2(320, 220)
const GAP_PT := 12.0
const CONNECTION_ERRORS := ["keine Verbindung", "Timeout beim Verbinden", "LLM abgeschaltet"]

var ui_scale := 1.0
var bounds_size := Vector2(1000, 800)    # Fenstergröße in Pixeln
var client

var _history: Array = []        # [{"role", "content", "node", "context"}]
var _anchor := Vector2.ZERO     # Kopf des Hundes (Pixel)
var _panel: PanelContainer
var _scroll: ScrollContainer
var _list: VBoxContainer
var _entry: TextEdit
var _hint: Label
var _tail := PackedVector2Array()
var _clear_timer := -1.0
var _pending: Dictionary = {}   # Antwort, die gerade gestreamt wird
var _dots_time := 0.0
var _mono: SystemFont
var _clip_icon: ImageTexture


func _ready() -> void:
	visible = false
	z_index = 20
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var u := ui_scale

	_mono = SystemFont.new()
	_mono.font_names = PackedStringArray(["Menlo", "Monaco", "Courier New", "monospace"])
	_clip_icon = _make_clip_icon(int(round(2 * u)))

	client = ChatClient.new()
	add_child(client)
	client.delta.connect(_on_delta)
	client.finished.connect(_on_finished)
	client.failed.connect(_on_failed)

	_panel = PanelContainer.new()
	_panel.add_theme_stylebox_override("panel", _box(BG, BORDER, 3, 3, Vector4(8, 8, 8, 7)))
	_panel.size = SIZE_PT * u
	_panel.custom_minimum_size = SIZE_PT * u
	add_child(_panel)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", int(5 * u))
	_panel.add_child(col)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(_scroll)

	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", int(6 * u))
	_scroll.add_child(_list)

	_entry = TextEdit.new()
	_entry.placeholder_text = "Frag Pudding etwas …"
	_entry.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_entry.custom_minimum_size.y = 40 * u
	_entry.scroll_fit_content_height = false
	_entry.add_theme_font_size_override("font_size", int(13 * u))
	_entry.add_theme_color_override("font_color", TEXT)
	_entry.add_theme_color_override("font_placeholder_color", MUTED)
	_entry.add_theme_color_override("caret_color", BORDER)
	_entry.add_theme_color_override("selection_color", Color(USER_BG, 0.8))
	_entry.add_theme_stylebox_override("normal", _box(PUP_BG, BORDER, 2, 2, Vector4(6, 6, 4, 4)))
	_entry.add_theme_stylebox_override("focus", _box(PUP_BG, BORDER, 2, 2, Vector4(6, 6, 4, 4)))
	_entry.gui_input.connect(_on_input_key)
	col.add_child(_entry)

	_hint = Label.new()
	_hint.text = "Enter senden · Shift+Enter Zeile · Esc schließen"
	_hint.add_theme_font_size_override("font_size", int(10 * u))
	_hint.add_theme_color_override("font_color", MUTED)
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_hint)


# ---- Öffnen / Schließen ---------------------------------------------------------------------

func is_open() -> bool:
	return visible


func open_chat() -> void:
	if visible:
		return
	_clear_timer = -1.0
	visible = true
	_layout()
	_entry.grab_focus()
	_scroll_to_end()
	opened.emit()


func close_chat() -> void:
	if not visible:
		return
	if client.is_busy():
		client.cancel()
		_settle_pending("*gähnt* (abgebrochen)")
	visible = false
	_entry.release_focus()
	_clear_timer = float(client.chat["clear_after_close_s"])
	closed.emit()


func follow(anchor_px: Vector2) -> void:
	_anchor = anchor_px


## Liegt der Punkt (Fensterpixel) im Chat, samt Spitze?
func contains_point(p: Vector2) -> bool:
	return visible and (_panel.get_global_rect().grow(2.0).has_point(p) or Geometry2D.is_point_in_polygon(p, _tail))


func _input(event: InputEvent) -> void:
	if not visible:
		return
	var key := event as InputEventKey
	if key and key.pressed and key.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		close_chat()


func _on_input_key(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed:
		return
	if key.keycode in [KEY_ENTER, KEY_KP_ENTER] and not key.shift_pressed:
		_entry.accept_event()
		send(_entry.text)


# ---- Nachrichten ----------------------------------------------------------------------------

func send(text: String) -> void:
	text = text.strip_edges()
	if text.is_empty() or client.is_busy():
		return
	if text.begins_with("/"):          # Befehle wie /rolle gehen nicht ans Modell
		_entry.text = ""
		command.emit(text.to_lower().split(" ")[0])
		return
	_entry.text = ""
	_add("user", text)
	_pending = _add("assistant", "")
	_dots_time = 0.0
	thinking_changed.emit(true)
	var context: Array = []
	for m in _history:
		if m.get("context", true) and not str(m.content).is_empty():
			context.append({"role": m.role, "content": m.content})
	client.ask(context)


func _on_delta(_piece: String) -> void:
	if _pending.is_empty():
		return
	# Wort für Wort: nur bis zum letzten Leerzeichen/Zeilenende zeigen
	var raw: String = ChatClient.strip_thinking(client._text)
	var cut := maxi(raw.rfind(" "), raw.rfind("\n"))
	if cut > 0:
		_set_text(_pending, raw.substr(0, cut))


func _on_finished(full: String) -> void:
	_settle_pending(full)


func _on_failed(reason: String) -> void:
	var offline: bool = reason in CONNECTION_ERRORS
	var reply: String = client.chat["offline_reply"] if offline \
		else "*kratzt sich am Ohr* Da ist was schiefgelaufen. (%s)" % reason
	_settle_pending(reply, false)


func _settle_pending(text: String, for_context: bool = true) -> void:
	if _pending.is_empty():
		return
	var entry := _pending
	_pending = {}
	entry.content = text
	entry.context = for_context
	_set_text(entry, text)
	entry.copy_row.visible = true
	thinking_changed.emit(false)


## Legt eine Nachricht an und hält den Verlauf bei den letzten 6.
func _add(role: String, text: String) -> Dictionary:
	var u := ui_scale
	var entry := {"role": role, "content": text, "context": true}
	var row := VBoxContainer.new()
	row.add_theme_constant_override("separation", int(1 * u))
	var bubble := PanelContainer.new()
	var is_user := role == "user"
	bubble.add_theme_stylebox_override("panel",
		_box(USER_BG if is_user else PUP_BG, BORDER, 2, 2, Vector4(6, 6, 3, 4)))
	var label := RichTextLabel.new()
	label.bbcode_enabled = true
	label.fit_content = true
	label.scroll_active = false
	label.selection_enabled = true
	label.context_menu_enabled = true
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("normal_font_size", int(13 * u))
	label.add_theme_font_size_override("bold_font_size", int(13 * u))
	label.add_theme_font_size_override("italics_font_size", int(13 * u))
	label.add_theme_font_size_override("mono_font_size", int(12 * u))
	label.add_theme_font_override("mono_font", _mono)
	label.add_theme_color_override("default_color", TEXT)
	label.add_theme_color_override("selection_color", Color(USER_BG, 0.9))
	bubble.add_child(label)

	if is_user:
		var line := HBoxContainer.new()
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(spacer)
		line.add_child(bubble)
		row.add_child(line)
		var font := label.get_theme_font("normal_font")
		var w := 0.0
		for part in text.split("\n"):
			w = maxf(w, font.get_string_size(part, HORIZONTAL_ALIGNMENT_LEFT, -1, int(13 * u)).x)
		label.custom_minimum_size.x = minf(w + 6.0 * u, 230.0 * u)
	else:
		bubble.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(bubble)
		var copy_row := HBoxContainer.new()
		copy_row.add_theme_constant_override("separation", int(4 * u))
		var btn := Button.new()
		btn.icon = _clip_icon
		btn.flat = true
		btn.focus_mode = Control.FOCUS_NONE
		btn.tooltip_text = "Antwort kopieren (bei Code nur den Code)"
		btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		copy_row.add_child(btn)
		var done := Label.new()
		done.text = "kopiert!"
		done.visible = false
		done.add_theme_font_size_override("font_size", int(11 * u))
		done.add_theme_color_override("font_color", MUTED)
		copy_row.add_child(done)
		copy_row.visible = false
		row.add_child(copy_row)
		entry.copy_row = copy_row
		btn.pressed.connect(_copy.bind(entry, done))

	entry.node = row
	entry.label = label
	_list.add_child(row)
	_history.append(entry)
	while _history.size() > int(client.chat["history_messages"]):
		var old: Dictionary = _history.pop_front()
		old.node.queue_free()
	_set_text(entry, text)
	return entry


func _set_text(entry: Dictionary, text: String) -> void:
	entry.label.text = to_bbcode(text)
	_scroll_to_end()


func _copy(entry: Dictionary, done: Label) -> void:
	DisplayServer.clipboard_set(ChatClient.copy_text(str(entry.content)))
	done.visible = true
	get_tree().create_timer(1.6).timeout.connect(func():
		if is_instance_valid(done):
			done.visible = false)
	copied.emit()


func _clear_history() -> void:
	for m in _history:
		m.node.queue_free()
	_history.clear()


# ---- Darstellung ----------------------------------------------------------------------------

func _process(delta: float) -> void:
	if not visible:
		if _clear_timer > 0.0:
			_clear_timer -= delta
			if _clear_timer <= 0.0:
				_clear_history()
		return
	_layout()
	if not _pending.is_empty() and client._text.strip_edges().is_empty():
		_dots_time += delta
		var n := int(_dots_time * 3.0) % 3 + 1
		_pending.label.text = "[color=#%s]Pudding denkt %s[/color]" % [MUTED.to_html(false), ". ".repeat(n).strip_edges()]


func _layout() -> void:
	var u := ui_scale
	var s := SIZE_PT * u
	_panel.size = s
	var margin := 4.0 * u
	var gap := GAP_PT * u
	var x := clampf(_anchor.x - s.x * 0.5, margin, maxf(margin, bounds_size.x - s.x - margin))
	var y := clampf(_anchor.y - s.y - gap, margin, maxf(margin, bounds_size.y - s.y - margin))
	_panel.position = Vector2(x, y)
	var bottom := y + s.y
	var tip_x := clampf(_anchor.x, x + 14.0 * u, x + s.x - 14.0 * u)
	_tail = PackedVector2Array([
		Vector2(tip_x - 9 * u, bottom - 3 * u), Vector2(tip_x + 9 * u, bottom - 3 * u),
		Vector2(tip_x, bottom + gap - 1 * u),
	])
	queue_redraw()


func _draw() -> void:
	if _tail.size() != 3:
		return
	var u := ui_scale
	draw_colored_polygon(_tail, BORDER)
	var tip := _tail[2]
	var top := _tail[0].y - 1 * u
	draw_colored_polygon(PackedVector2Array([
		Vector2(tip.x - 5 * u, top), Vector2(tip.x + 5 * u, top), Vector2(tip.x, tip.y - 5 * u),
	]), BG)


func _scroll_to_end() -> void:
	await get_tree().process_frame
	if is_instance_valid(_scroll):
		_scroll.scroll_vertical = int(_scroll.get_v_scroll_bar().max_value)


## Kleines Markdown → BBCode: ```Code```, `inline`, **fett**, *Aktion*. Eckige Klammern escapen.
static func to_bbcode(text: String) -> String:
	var out := ""
	var parts := text.split("```")
	for i in parts.size():
		var part: String = parts[i].replace("[", "[lb]")
		if i % 2 == 1:   # Codeblock (erste Zeile = Sprache)
			var nl := part.find("\n")
			var code := part.substr(nl + 1) if nl >= 0 else part
			out += "[bgcolor=#%s][code]%s[/code][/bgcolor]" % [CODE_BG.to_html(false), code.rstrip("\n")]
		else:
			part = RegEx.create_from_string("`([^`\\n]+)`").sub(part, "[code]$1[/code]", true)
			part = RegEx.create_from_string("\\*\\*([^*\\n]+)\\*\\*").sub(part, "[b]$1[/b]", true)
			part = RegEx.create_from_string("\\*([^*\\n]+)\\*").sub(part, "[i]*$1*[/i]", true)
			out += part
	return out.strip_edges()


func _box(bg: Color, border: Color, border_pt: int, radius_pt: int, pad: Vector4) -> StyleBoxFlat:
	var u := ui_scale
	var b := StyleBoxFlat.new()
	b.bg_color = bg
	b.border_color = border
	b.set_border_width_all(int(border_pt * u))
	b.set_corner_radius_all(int(radius_pt * u))
	b.content_margin_left = pad.x * u
	b.content_margin_right = pad.y * u
	b.content_margin_top = pad.z * u
	b.content_margin_bottom = pad.w * u
	return b


## Pixel-Klemmbrett (10 x 12 Pixel), hochskaliert ohne Glätten.
static func _make_clip_icon(px: int) -> ImageTexture:
	var rows := [
		"...oooo...",
		"..oCCCCo..",
		"ooooCCoooo",
		"oPPPPPPPPo",
		"oPLLLLLPPo",
		"oPPPPPPPPo",
		"oPLLLLLLPo",
		"oPPPPPPPPo",
		"oPLLLLPPPo",
		"oPPPPPPPPo",
		"oPPPPPPPPo",
		"oooooooooo",
	]
	var colors := {"o": BORDER, "C": Color8(150, 118, 60), "P": Color8(255, 246, 214), "L": Color8(190, 160, 100)}
	var img := Image.create(10, 12, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for y in rows.size():
		for x in rows[y].length():
			var ch: String = rows[y][x]
			if colors.has(ch):
				img.set_pixel(x, y, colors[ch])
	img.resize(10 * maxi(1, px), 12 * maxi(1, px), Image.INTERPOLATE_NEAREST)
	return ImageTexture.create_from_image(img)
