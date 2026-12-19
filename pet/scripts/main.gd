extends Node2D
## Einstieg: Fenster einrichten und Hund, Sprechblase, Vision-Client und Sprüche verdrahten.
##
## Alle Events laufen über _handle(key, extra). Keys: "gesture:Thumb_Up", "object:cup",
## "pet:click", "idle:chatter", "action:app", "system:connected", ... Was der Hund dabei tut,
## steht in data/reactions.json, was er sagt in data/lines.json (bzw. kommt von einem
## LineProvider). Er spricht höchstens alle speech.min_interval_s Sekunden (config.json),
## sonst bleibt es bei der Animation.
##
## Gesten mit Aktion (config.json → gestures) laufen über _run_action: Screenshot, App öffnen,
## "Komm her". Screenshot und App-Gesten lassen sich per Hotkey abschalten (dog-desktop).

const DogScript := preload("res://scripts/dog.gd")
const BubbleScript := preload("res://scripts/speech_bubble.gd")
const VisionClientScript := preload("res://scripts/vision_client.gd")
const LineServiceScript := preload("res://scripts/lines/line_service.gd")
const JsonLineProvider := preload("res://scripts/lines/json_line_provider.gd")
const LlmLineProvider := preload("res://scripts/lines/llm_line_provider.gd")
const EventStats := preload("res://scripts/lines/event_stats.gd")
const ChatWindowScript := preload("res://scripts/chat/chat_window.gd")
const SoundScript := preload("res://scripts/sound_player.gd")
const TrailScript := preload("res://scripts/rainbow_trail.gd")
const MenuScript := preload("res://scripts/pet_menu.gd")
const DiagScript := preload("res://scripts/diag_panel.gd")

const VISION_URL := "ws://127.0.0.1:8765"
const DESKTOP_URL := "ws://127.0.0.1:8766"   # Fensterkanten, siehe vision/dog_vision/desktop.py
const DRAG_START := 5.0               # Punkte Mausweg, ab dem aus Klick Hochheben wird
const HOLD_START := 0.3               # oder so lange gedrückt halten
const CONFIG_PATH := "res://../config.json"
const APP_ACTIONS := ["screenshot", "open_app"]   # per Hotkey abschaltbar
const ALWAYS_SPEAK := ["system:bye", "system:shortcuts_on", "system:shortcuts_off", "action:app_missing",
	"system:sensors_on", "system:sensors_off", "trick:ignored", "trick:praised", "trick:roll", "pause:ball", "pause:thanks", "food:eat",
	"system:sound_on", "system:sound_off"]
const VOICE_COOLDOWN := 3.0           # Sekunden zwischen zwei gleichen Sprachkommandos
const CHATTER_MIN := 150.0            # Sekunden zwischen spontanen Sprüchen
const CHATTER_MAX := 330.0
const NO_VISION_HINT_AFTER := 12.0
const DOUBLE_CLICK := 0.32            # Sekunden: zweiter Klick öffnet den Chat

var ui_scale := 1.0
var world: Node2D
var dog
var bubble
var vision
var desktop
var lines
var reactions: Dictionary = {}
var stats = EventStats.new()

var _line_request := 0
var _last_hit := Rect2()
var _chatter_timer := 0.0
var _ever_connected := false
var _no_vision_timer := NO_VISION_HINT_AFTER
var _quitting := false
var _origin_pt := Vector2.ZERO        # linke obere Fensterecke in macOS-Punkten (Hauptbildschirm)
var _pressing := false
var _press_pos := Vector2.ZERO
var _press_time := 0.0
var _grab_offset := Vector2.ZERO
var _hold_velocity := Vector2.ZERO
var config: Dictionary = {}
var shortcuts_enabled := true
var sensors_enabled := true
var _speech_interval := 180.0
var _last_speech := -1.0e9
var _action_times: Dictionary = {}    # Label -> Zeitpunkt, zweite Sperre gegen Doppel-Öffnen
var _capture_pid := -1
var chat
var _pending_click := 0.0             # einfacher Klick wartet kurz, ob ein Doppelklick folgt
var _front_app := ""                  # zuletzt aktive App (vom Desktop-Helper), bekommt den Fokus zurück
var sound
var trail
var menu
var _bone: Sprite2D                   # Knochen am Mauszeiger (Füttern) oder am Boden
var _bone_state := ""                 # "" | "drag" (folgt der Maus) | "ground" (liegt, Hund kommt)
var _bone_armed := 0.0                # Knochen erst nach kurzer Zeit per Klick ablegen
var _daypart_timer := 0.0
var _rainbow_timer := 0.0
var diag                              # Diagnose-Fenster (⌃⌥⌘D), nur Anzeige, schreibt nichts


func _ready() -> void:
	var area := _setup_window()
	reactions = _load_json("res://data/reactions.json")
	config = _load_json(ProjectSettings.globalize_path(CONFIG_PATH).simplify_path())
	shortcuts_enabled = bool(config.get("shortcuts", {}).get("enabled", true))
	_speech_interval = float(config.get("speech", {}).get("min_interval_s", 180.0))

	# Alles Pixelige liegt in "world" und wird mit dem Retina-Faktor skaliert.
	world = Node2D.new()
	world.scale = Vector2(ui_scale, ui_scale)
	add_child(world)

	dog = DogScript.new()
	world.add_child(dog)
	# Zuhause unten rechts (config.json → home, Anteile der Bildschirmbreite)
	var home: Dictionary = config.get("home", {})
	var w: float = area["bounds"].size.x
	var home_x := Vector2(w * float(home.get("from", 0.88)), w * float(home.get("to", 1.0)) - 40.0)
	dog.setup(area["bounds"], area["ground_y"], home_x)
	dog.fell_asleep.connect(func(): _handle("pet:sleep"))
	dog.falling.connect(func(_cause): _handle("pet:fell"))
	dog.landed.connect(func(cause, _impact):
		if cause == "drop":
			_handle("pet:drop"))
	dog.praise_window = float(config.get("tricks", {}).get("praise_window_s", 5.0))
	dog.trick_done.connect(func(): _handle("trick:roll"))
	dog.praise_missed.connect(func(): _handle("trick:ignored"))
	dog.reached_food.connect(_on_food_reached)
	dog.ball_delivered.connect(func(): _handle("pause:ball"))
	dog.daily.connect(func(kind): _handle("idle:" + ("night" if kind == "yawn" and dog.daypart == "night" else kind)))

	# Regenbogen-Spur liegt hinter dem Hund
	trail = TrailScript.new()
	world.add_child(trail)
	world.move_child(trail, 0)
	_bone = Sprite2D.new()
	_bone.texture = _load_texture("res://sprites/item_bone.png", 2)
	_bone.visible = false
	world.add_child(_bone)

	sound = SoundScript.new()
	sound.volume = float(config.get("sound", {}).get("volume", 0.2))
	sound.enabled = bool(config.get("sound", {}).get("enabled", true))
	add_child(sound)
	_reset_rainbow()

	# Sprechblase bleibt unskaliert, damit die Schrift scharf ist.
	bubble = BubbleScript.new()
	bubble.ui_scale = ui_scale
	bubble.bounds_width = area["bounds"].size.x * ui_scale
	add_child(bubble)

	# Chat (Doppelklick auf den Hund), ebenfalls unskaliert
	chat = ChatWindowScript.new()
	chat.ui_scale = ui_scale
	chat.bounds_size = area["bounds"].size * ui_scale
	add_child(chat)
	chat.opened.connect(_on_chat_opened)
	chat.closed.connect(_on_chat_closed)
	chat.thinking_changed.connect(func(on): dog.set_thinking(on))
	chat.copied.connect(func(): dog.chat_wag())
	chat.command.connect(_on_chat_command)

	menu = MenuScript.new()
	menu.ui_scale = ui_scale
	menu.bounds_size = area["bounds"].size * ui_scale
	add_child(menu)
	menu.picked.connect(_on_menu)
	menu.bone_grabbed.connect(_grab_bone)

	diag = DiagScript.new()
	diag.ui_scale = ui_scale
	diag.bounds_size = area["bounds"].size * ui_scale
	diag.dog = dog
	diag.hotkey = str(config.get("diagnose", {}).get("hotkey", "ctrl+alt+cmd+d"))
	add_child(diag)

	lines = LineServiceScript.new()
	add_child(lines)
	lines.add_provider(LlmLineProvider.new(self))   # LM Studio, siehe data/llm.json
	lines.add_provider(JsonLineProvider.new("res://data/lines.json"))

	vision = VisionClientScript.new()
	vision.url = VISION_URL
	add_child(vision)
	vision.event_received.connect(_on_vision_event)
	vision.connection_changed.connect(_on_connection_changed)

	desktop = VisionClientScript.new()
	desktop.url = DESKTOP_URL
	add_child(desktop)
	desktop.event_received.connect(_on_desktop)

	_reset_chatter()


## Ein durchsichtiges Fenster über den ganzen Hauptbildschirm (unter der Menüleiste bis ganz
## unten). Klicks gehen überall durch, außer auf dem Hund.
func _setup_window() -> Dictionary:
	var win := get_window()
	var screen := DisplayServer.get_primary_screen()
	ui_scale = maxf(1.0, DisplayServer.screen_get_scale(screen))
	var full := Rect2i(DisplayServer.screen_get_position(screen), DisplayServer.screen_get_size(screen))
	var usable := DisplayServer.screen_get_usable_rect(screen)   # ohne Dock/Menüleiste

	win.borderless = true
	win.transparent = true
	win.always_on_top = true
	win.unresizable = true
	get_viewport().transparent_bg = true
	win.size = Vector2i(full.size.x, full.end.y - usable.position.y)
	win.position = Vector2i(full.position.x, usable.position.y)
	Engine.max_fps = 30

	_origin_pt = Vector2(win.position - full.position) / ui_scale
	var size_pt := Vector2(win.size) / ui_scale
	var ground_y := float(usable.end.y - win.position.y) / ui_scale - 2.0
	return {"bounds": Rect2(Vector2.ZERO, size_pt), "ground_y": ground_y}


func _process(delta: float) -> void:
	bubble.follow(dog.get_bubble_anchor() * ui_scale)
	chat.follow(dog.get_bubble_anchor() * ui_scale)
	if _pending_click > 0.0:
		_pending_click -= delta
		if _pending_click <= 0.0:
			_on_single_click()
	_update_drag(delta)
	_update_bone(delta)
	_update_click_region()
	_watch_capture()
	_update_daypart(delta)
	if diag.visible:
		diag.speech_left = maxf(0.0, _speech_interval - (Time.get_ticks_msec() / 1000.0 - _last_speech))

	if dog.state == "fly":
		trail.add_point(dog.position + Vector2(18.0 * -dog.direction, 0.0))
	else:
		trail.fade_out(delta)
	_rainbow_timer -= delta
	if _rainbow_timer <= 0.0:
		_reset_rainbow()
		if bool(config.get("rainbow", {}).get("enabled", true)) and not chat.is_open() and dog.state != "sleep" \
				and dog.fly_across():
			_handle("rainbow:fly")

	_chatter_timer -= delta
	if _chatter_timer <= 0.0:
		_reset_chatter()
		if dog.state in ["idle", "walk", "dangle"]:
			_handle("idle:chatter")

	if not _ever_connected and _no_vision_timer > 0.0:
		_no_vision_timer -= delta
		if _no_vision_timer <= 0.0:
			_handle("system:no_vision")


## Klicks gehen durchs Fenster, außer auf dem Hund. Solange er in der Hand ist, fängt das
## Fenster alles ab, damit das Loslassen sicher ankommt.
func _update_click_region() -> void:
	# Chat offen: Fenster nimmt alle Klicks (Klick daneben schließt ihn)
	var full: bool = dog.state == "held" or chat.is_open() or menu.is_open() or _bone_state == "drag"
	var hit: Rect2 = Rect2(Vector2.ZERO, get_viewport().get_visible_rect().size / ui_scale) \
		if full else dog.get_hit_rect()
	if hit.is_equal_approx(_last_hit):
		return
	_last_hit = hit
	var r := Rect2(hit.position * ui_scale, hit.size * ui_scale)
	DisplayServer.window_set_mouse_passthrough(PackedVector2Array([
		r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y),
	]))


func _unhandled_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb == null:
		return
	var on_dog: bool = dog.get_hit_rect().grow(4.0).has_point(mb.position / ui_scale)
	if _bone_state == "drag":
		if mb.button_index == MOUSE_BUTTON_LEFT and _bone_armed <= 0.0:
			_drop_bone()
		get_viewport().set_input_as_handled()
		return
	if menu.is_open():
		if mb.pressed and not menu.contains_point(mb.position):
			menu.close()
			_restore_focus()
			get_viewport().set_input_as_handled()
		return
	if chat.is_open():
		# Klick daneben schließt, Doppelklick auf den Hund auch
		if mb.pressed and mb.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
			if not chat.contains_point(mb.position) and (not on_dog or mb.double_click):
				chat.close_chat()
			get_viewport().set_input_as_handled()
		return
	if mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed:
		_release()
		return
	if not mb.pressed or not on_dog:
		return
	if mb.button_index == MOUSE_BUTTON_LEFT and (_pending_click > 0.0 or mb.double_click):
		_pending_click = 0.0
		_pressing = false
		chat.open_chat()
		return
	if mb.button_index == MOUSE_BUTTON_LEFT:
		_pressing = true
		_press_pos = _mouse_world()
		_press_time = 0.0
		_grab_offset = dog.position - _press_pos
	elif mb.button_index == MOUSE_BUTTON_RIGHT:
		menu.set_label("mute", "Ton an" if not sound.enabled else "Stumm")
		menu.set_label("gestures", "Gesten an" if not shortcuts_enabled else "Gesten aus")
		menu.set_label("diag", "Diagnose aus" if diag.visible else "Diagnose an")
		menu.open_at(dog.get_bubble_anchor() * ui_scale)
		DisplayServer.window_move_to_foreground()


## Gedrückt halten oder ziehen hebt den Hund hoch, kurzes Klicken streichelt.
## Maus und Taste werden direkt abgefragt, falls ein Event außerhalb des Fensters landet.
func _update_drag(delta: float) -> void:
	if not _pressing:
		return
	_press_time += delta
	var mouse := _mouse_world()
	var down := (DisplayServer.mouse_get_button_state() & MOUSE_BUTTON_MASK_LEFT) != 0
	if dog.state != "held":
		if not down:
			_release()
		elif mouse.distance_to(_press_pos) > DRAG_START or _press_time > HOLD_START:
			_hold_velocity = Vector2.ZERO
			dog.pick_up()
			_handle("pet:pickup")
		return
	var target := mouse + _grab_offset
	if delta > 0.0:
		_hold_velocity = _hold_velocity.lerp((target - dog.position) / delta, 0.4)
	dog.hold_at(target)
	if not down:
		_release()


func _release() -> void:
	if not _pressing:
		return
	_pressing = false
	if dog.state == "held":
		dog.drop(_hold_velocity)
		_restore_focus()
	elif not dog.is_busy():
		_pending_click = DOUBLE_CLICK   # erst nach kurzer Pause streicheln, sonst Doppelklick


func _on_single_click() -> void:
	if not chat.is_open():
		var cd := float(config.get("sound", {}).get("click_sound_cooldown_s", 8.0))
		if dog.praise():
			sound.play("yip")
			_handle("trick:praised")
		elif dog.state == "ball":
			sound.play("yip", cd)
			dog.react("happy", 1.5)
			_handle("pause:thanks")
		elif not dog.is_busy():
			sound.play("yip", cd)
			_handle("pet:wake" if dog.state == "sleep" else "pet:click")
	_restore_focus()


# ---- Rechtsklick-Menü, Füttern, Tagesrhythmus ------------------------------------------------

func _on_menu(id: String) -> void:
	if id in ["roll", "sit"]:
		dog.wake_up()
	match id:
		"roll":
			_command("roll")
		"sit":
			dog.react("sit", 6.0)
			_handle("voice:sit")
		"sleep":
			dog.nap()
			_handle("pet:sleep")
		"mute":
			desktop.send_json({"type": "toggle", "kind": "sound"})
			if not desktop.is_connected_now():   # ohne Helper lokal umschalten
				sound.enabled = not sound.enabled
				_handle("system:sound_on" if sound.enabled else "system:sound_off")
		"gestures":
			desktop.send_json({"type": "toggle", "kind": "shortcuts"})
		"diag":
			desktop.send_json({"type": "toggle", "kind": "diag"})
			if not desktop.is_connected_now():
				_set_diag(not diag.visible)
		"quit":
			_quit()
			return
	_restore_focus()


func _grab_bone() -> void:
	menu.close()
	_bone_state = "drag"
	_bone_armed = 0.25          # Loslassen direkt nach dem Druck auf den Eintrag zählt nicht
	_bone.visible = true
	_bone.position = _mouse_world()


func _update_bone(delta: float) -> void:
	if _bone_state != "drag":
		return
	_bone_armed -= delta
	_bone.position = _mouse_world()
	_bone.rotation = sin(Time.get_ticks_msec() / 150.0) * 0.15
	# Gezogen und losgelassen (Taste nicht mehr gedrückt, nach kurzer Zeit): ablegen
	var down := (DisplayServer.mouse_get_button_state() & MOUSE_BUTTON_MASK_LEFT) != 0
	if not down and _bone_armed <= 0.0 and _bone.get_meta("dragged", false):
		_drop_bone()
	elif down and _bone_armed <= 0.0:
		_bone.set_meta("dragged", true)


## Knochen ablegen: auf dem Hund = sofort fressen, sonst fällt er zu Boden und der Hund holt ihn.
func _drop_bone() -> void:
	_bone_state = "ground"
	_bone.rotation = 0.0
	_bone.set_meta("dragged", false)
	var near: bool = dog.get_hit_rect().grow(18.0).has_point(_bone.position)
	if near:
		_bone.visible = false
		_bone_state = ""
		dog.feed_at(dog.position.x)
	else:
		var floor_y: float = dog.ground.y - 5.0
		var tw := create_tween()
		tw.tween_property(_bone, "position:y", floor_y, clampf((floor_y - _bone.position.y) / 900.0, 0.1, 0.8)) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
		dog.feed_at(_bone.position.x)
	_restore_focus()


func _on_food_reached() -> void:
	_bone.visible = false
	_bone_state = ""
	_handle("food:eat")


func _update_daypart(delta: float) -> void:
	_daypart_timer -= delta
	if _daypart_timer > 0.0:
		return
	_daypart_timer = 30.0
	var d: Dictionary = config.get("daily", {})
	if not bool(d.get("enabled", true)):
		dog.daypart = "day"
		return
	var now := Time.get_datetime_dict_from_system()
	var h := float(now.hour) + float(now.minute) / 60.0
	var morning: Array = d.get("morning", [6, 10])
	var lunch: Array = d.get("lunch", [11.5, 13.5])
	var night := float(d.get("night_from", 22))
	if h >= night or h < float(morning[0]):
		dog.daypart = "night"
	elif h < float(morning[1]):
		dog.daypart = "morning"
	elif h >= float(lunch[0]) and h < float(lunch[1]):
		dog.daypart = "lunch"
	else:
		dog.daypart = "day"


# ---- Diagnose ---------------------------------------------------------------------------------

func _set_diag(on: bool) -> void:
	if on == diag.visible:
		return
	print("[pet] Diagnose ", "AN" if on else "AUS")
	diag.show_diag(on)


func _note(text: String) -> void:
	if diag and diag.visible:
		diag.note(text)


func _reset_rainbow() -> void:
	var r: Array = config.get("rainbow", {}).get("every_min", [25, 60])
	_rainbow_timer = randf_range(float(r[0]), float(r[1])) * 60.0


## Ausdrücklicher Befehl (Sprache, Menü, Chat): ist der Hund gerade mitten im Sprung,
## wird es bis zu 3 s lang erneut versucht, statt still zu scheitern.
func _command(what: String, tries: int = 12) -> void:
	var ok := false
	match what:
		"roll": ok = dog.roll()
		"fly": ok = dog.fly_across()
		"jump":
			ok = dog.jump_somewhere()
			if not ok and not dog.is_busy():
				tries = 0                # nicht warten, wenn er nur kein Fenster findet
	if ok:
		print("[pet] Befehl: ", what)
		_note("  Befehl %s ausgeführt" % what)
		if what == "fly":
			_handle("rainbow:fly")
		elif what == "jump":
			_handle("voice:jump")
	elif tries > 0:
		get_tree().create_timer(0.25).timeout.connect(func(): _command(what, tries - 1))
	elif what == "jump" and not dog.is_busy():
		_note("  kein Fenster erreichbar, springt auf der Stelle")
		dog.react("happy", 1.4)          # kein Fenster erreichbar: Freudensprung auf der Stelle
		_handle("voice:jump")
	else:
		print("[pet] Befehl ", what, " ging nicht (Zustand: ", dog.state, ")")
		_note("  Befehl %s ging nicht (Zustand %s)" % [what, dog.state])


func _on_chat_command(cmd: String) -> void:
	match cmd:
		"/rolle", "/roll":
			chat.close_chat()
			get_tree().create_timer(0.3).timeout.connect(func(): _command("roll"))
		"/flieg", "/regenbogen":
			chat.close_chat()
			get_tree().create_timer(0.3).timeout.connect(func(): _command("fly"))


func _load_texture(path: String, px: int) -> Texture2D:
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	img.resize(img.get_width() * px, img.get_height() * px, Image.INTERPOLATE_NEAREST)
	var tex := ImageTexture.create_from_image(img)
	return tex


func _on_chat_opened() -> void:
	bubble.visible = false
	var center: Vector2 = chat._panel.get_global_rect().get_center() / ui_scale
	dog.start_chat(center.x)
	# Tastatur ans Chatfenster holen
	DisplayServer.window_move_to_foreground()
	get_window().grab_focus()
	chat._entry.grab_focus()


func _on_chat_closed() -> void:
	dog.end_chat()
	_restore_focus()


## Der Hund ist ein Overlay: nach Klick oder Chat bekommt die vorherige App den Fokus zurück.
func _restore_focus() -> void:
	if _front_app != "" and DisplayServer.window_is_focused():
		OS.create_process("open", ["-b", _front_app])


func _mouse_world() -> Vector2:
	return (Vector2(DisplayServer.mouse_get_position()) - Vector2(get_window().position)) / ui_scale


## Fensterkanten vom Desktop-Helper (macOS-Punkte) in Fensterkoordinaten umrechnen.
func _on_desktop(msg: Dictionary) -> void:
	if str(msg.get("type", "")) == "sensors":
		sensors_enabled = bool(msg.get("enabled", true))
		print("[pet] Kamera und Mikrofon ", "AN" if sensors_enabled else "AUS", " (", msg.get("hotkey", ""), ")")
		if msg.get("changed", false):
			_handle("system:sensors_on" if sensors_enabled else "system:sensors_off")
		return
	if str(msg.get("type", "")) == "front":
		_front_app = str(msg.get("bundle", ""))
		return
	if str(msg.get("type", "")) == "sound":
		sound.enabled = bool(msg.get("enabled", true))
		print("[pet] Ton ", "AN" if sound.enabled else "AUS", " (", msg.get("hotkey", ""), ")")
		if msg.get("changed", false):
			_handle("system:sound_on" if sound.enabled else "system:sound_off")
		return
	if str(msg.get("type", "")) == "meeting":
		sound.meeting = bool(msg.get("active", false))
		print("[pet] Meeting ", ("aktiv (%s), Ton aus" % msg.get("app", "")) if sound.meeting else "vorbei")
		return
	if str(msg.get("type", "")) == "break_reminder":
		print("[pet] Pausen-Erinnerung")
		if not chat.is_open():
			dog.bring_ball(clampf(_mouse_world().x, dog.home_range.x - 400.0, dog.home_range.y))
		return
	if str(msg.get("type", "")) == "diag":
		_set_diag(bool(msg.get("enabled", false)))
		return
	if str(msg.get("type", "")) == "shortcuts":
		shortcuts_enabled = bool(msg.get("enabled", true))
		print("[pet] App-Gesten ", "AN" if shortcuts_enabled else "AUS", " (", msg.get("hotkey", ""), ")")
		if msg.get("changed", false):
			_handle("system:shortcuts_on" if shortcuts_enabled else "system:shortcuts_off")
		return
	if str(msg.get("type", "")) != "desktop":
		return
	var list: Array = []
	for p in msg.get("platforms", []):
		list.append({
			"id": p["id"], "y": float(p["y"]) - _origin_pt.y,
			"x1": float(p["x1"]) - _origin_pt.x, "x2": float(p["x2"]) - _origin_pt.x,
			"wx": float(p["wx"]) - _origin_pt.x, "ww": float(p["ww"]),
		})
	dog.set_platforms(list)


func _on_vision_event(event: Dictionary) -> void:
	var kind := str(event.get("type", ""))
	var label := str(event.get("label", ""))
	if kind == "diag_frame":
		diag.update_vision(event)
		return
	if kind == "voice_diag":
		diag.update_voice(event)
		return
	if kind == "gesture" or kind == "object":
		_note("%s %s %d %% erkannt (Hund: %s)" % ["Geste" if kind == "gesture" else "Objekt", label,
			roundi(float(event.get("confidence", 0)) * 100), dog.state])
	if kind == "voice":
		_on_voice(label, str(event.get("text", "")))
		return
	if kind == "gesture" and label == "Thumb_Up" and dog.praise():
		_note("  zählt als Lob nach der Rolle")
		sound.play("yip")
		_handle("trick:praised")
		return
	if kind == "gesture":
		var entry = config.get("gestures", {}).get(label, {})
		var action := str(entry.get("action", "react")) if entry is Dictionary else "react"
		if action != "react" and (shortcuts_enabled or not (action in APP_ACTIONS)):
			_run_action(label, action, entry, bool(event.get("demo", false)))
			return
		if action in APP_ACTIONS:
			_note("  App-Gesten sind aus (⌃⌥⌘G), nur Reaktion")
	if kind == "gesture" or kind == "object":
		_handle("%s:%s" % [kind, label], event)


## Sprachkommando aus config.json → voice.commands. Leeres Label: nur der Name wurde gerufen.
func _on_voice(label: String, text: String) -> void:
	print("[pet] gehört: \"%s\" -> %s" % [text, label if label else "Name"])
	_note("Sprache „%s“ → %s (Hund: %s)" % [text, label if label else "Name", dog.state])
	if label.is_empty():
		if dog.state == "sleep":
			_handle("pet:wake")
		else:
			dog.react("sit", 3.0)
			_handle("voice:name")
		return
	var entry = config.get("voice", {}).get("commands", {}).get(label, {})
	var action := str(entry.get("action", "")) if entry is Dictionary else ""
	if action != "nap":
		dog.wake_up()             # jeder Befehl weckt ihn zuerst
	match action:
		"sit":
			dog.react("sit", 6.0)
			_handle("voice:sit")
		"nap":
			dog.nap()
			_handle("pet:sleep")
		"jump":
			_command("jump")
		"praise":
			if dog.praise():
				sound.play("yip")
				_handle("trick:praised")
			else:
				dog.react("happy", 3.0)
				_handle("voice:praise")
		"roll":
			_command("roll")
		"fly":
			_command("fly")
		"scold":
			dog.react("sulk", 5.0)
			_handle("voice:scold")
		"come_here", "screenshot", "open_app":
			if action in APP_ACTIONS and not shortcuts_enabled:
				print("[pet] App-Gesten sind aus, ignoriere: ", label)
				return
			_run_action("voice:" + label, action, entry, false, VOICE_COOLDOWN)
		_:
			push_warning("Sprachkommando ohne bekannte Aktion in config.json: %s" % label)


## Shortcut-Geste ausführen. Im Demo-Modus nur vorspielen, nichts öffnen.
func _run_action(label: String, action: String, entry: Dictionary, demo: bool, cooldown: float = -1.0) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	if cooldown < 0.0:
		cooldown = float(config.get("shortcuts", {}).get("cooldown_s", 10.0))
	if now - float(_action_times.get(label, -1.0e9)) < cooldown:
		_note("  %s: Pause noch %d s, ignoriert" % [action, ceili(cooldown - (now - float(_action_times[label])))])
		return
	_action_times[label] = now
	_note("  Aktion %s%s" % [action, (" (%s)" % entry.get("app", "")) if entry.has("app") else ""])
	match action:
		"open_app":
			var app := str(entry.get("app", ""))
			dog.fetch()
			_handle("action:app", {"label": app})
			if demo:
				print("[pet] Demo: würde öffnen: ", app)
			else:
				_open_app(app)
		"screenshot":
			dog.bark()
			_handle("action:screenshot")
			if demo:
				print("[pet] Demo: würde Screenshot starten")
			else:
				get_tree().create_timer(0.9).timeout.connect(_start_screenshot)
		"come_here":
			dog.come_here()
			sound.play("woof_woof")
			_handle("action:come_here")
		"trick_roll":
			_command("roll")
		_:
			push_warning("Unbekannte Aktion in config.json: %s" % action)


func _open_app(app: String) -> void:
	if app.is_empty():
		return
	print("[pet] öffne ", app)
	# `open` meldet fehlende Apps nur über den Exit-Code, daher im Hintergrund abwarten
	var thread := Thread.new()
	thread.start(func():
		var code := OS.execute("open", ["-a", app])
		_app_opened.call_deferred(app, code, thread))


func _app_opened(app: String, code: int, thread: Thread) -> void:
	thread.wait_to_finish()
	if code != 0:
		push_warning("App nicht gefunden: \"%s\" (config.json → gestures)" % app)
		dog.react("sad", 3.0)
		_handle("action:app_missing", {"label": app})


## Bereich/Fenster auswählen wie mit ⌘⇧4. Der Hund versteckt sich so lange, damit er nicht
## mit aufs Bild kommt.
func _start_screenshot() -> void:
	if _capture_pid > 0 and OS.is_process_running(_capture_pid):
		return
	var folder := str(config.get("screenshot", {}).get("folder", ""))
	if folder.is_empty():
		folder = OS.get_environment("HOME").path_join("Desktop")
	folder = folder.replace("~", OS.get_environment("HOME"))
	var t := Time.get_datetime_dict_from_system()
	var file := folder.path_join("Pudding-Screenshot %04d-%02d-%02d um %02d.%02d.%02d.png" % [
		t.year, t.month, t.day, t.hour, t.minute, t.second])
	_capture_pid = OS.create_process("screencapture", ["-i", file])
	if _capture_pid > 0:
		world.visible = false
		bubble.visible = false
		print("[pet] Screenshot → ", file)


func _watch_capture() -> void:
	if _capture_pid > 0 and not OS.is_process_running(_capture_pid):
		_capture_pid = -1
		world.visible = true


func _on_connection_changed(connected: bool) -> void:
	if connected:
		_ever_connected = true
		_handle("system:connected")
	elif _ever_connected:
		_handle("system:disconnected")


## Zentrale Stelle: Reaktion (State) auslösen und Spruch holen.
func _handle(key: String, extra: Dictionary = {}) -> void:
	if chat.is_open():   # im Chat redet er nur im Chatfenster
		_note("  %s: Chat offen, keine Reaktion" % key)
		return
	var reaction: Dictionary = reactions.get(key, {})
	if reaction.has("state"):
		dog.react(str(reaction["state"]), float(reaction.get("duration", 4.0)))

	# Viele Momente bleiben stumm: höchstens ein Spruch pro Intervall
	var now := Time.get_ticks_msec() / 1000.0
	var react_txt := "keine Animation"
	if reaction.has("state"):
		react_txt = ("Zustand %s" % reaction["state"]) if dog.state == str(reaction["state"]) \
			else "wollte %s, ist aber gerade %s" % [reaction["state"], dog.state]
	if not (key in ALWAYS_SPEAK) and now - _last_speech < _speech_interval:
		_note("  %s: %s, kein Spruch (Pause)" % [key, react_txt])
		return
	_note("  %s: %s, mit Spruch" % [key, react_txt])
	_last_speech = now

	_line_request += 1
	var request_id := _line_request
	var context := _build_context(key, extra)
	context["count_today"] = stats.count(key)
	var text: String = await lines.get_line(key, context)
	# Falls inzwischen ein neueres Event kam (z.B. langsame LLM-Antwort), verwerfen.
	if request_id != _line_request or text.is_empty() or _quitting:
		return
	bubble.say(text)


func _build_context(key: String, extra: Dictionary) -> Dictionary:
	var now := Time.get_datetime_dict_from_system()
	return {
		"event": key,
		"label": str(extra.get("label", "")),
		"confidence": extra.get("confidence", 1.0),
		"state": dog.state,
		"hour": now.hour,
		"minute": "%02d" % now.minute,
		"weekday": ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"][now.weekday],
	}


func _reset_chatter() -> void:
	_chatter_timer = randf_range(CHATTER_MIN, CHATTER_MAX)


func _quit() -> void:
	if _quitting:
		return
	var text: String = await lines.get_line("system:bye", _build_context("system:bye", {}))
	_quitting = true
	bubble.say(text if not text.is_empty() else "Tschüss!", 1.5)
	dog.react("happy", 2.0)
	await get_tree().create_timer(1.3).timeout
	get_tree().quit()


func _load_json(path: String) -> Dictionary:
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if data is Dictionary:
		return data
	push_error("JSON konnte nicht geladen werden: %s" % path)
	return {}
