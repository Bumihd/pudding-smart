extends RefCounted
## Lädt die Hund-Sprites aus res://sprites/.
##
## Erzeugt von art/generate_sprites.py, ersetzbar z.B. in Aseprite:
##   sprites/<state>_<n>.png   32x32, transparent, Hund schaut nach rechts,
##                             Pfoten auf Zeile 29 (Kontur auf Zeile 30)
##   sprites/animations.json   { "<state>": { "floor_row": 30, "sequence": [[frame, dauer_ms], ...] } }
##                             floor_row: Konturzeile direkt über dem Boden (Standard 30;
##                             "dangle" sitzt mit Zeile 23 auf der Kante, die Beine hängen darunter)

const SPRITE_DIR := "res://sprites"
const SIZE := 32
const PIXEL := 2                                     # 32 px -> 64 Punkte auf dem Bildschirm
const FOOT_OFFSET := Vector2(-36.0, -62.0)           # Sprite-Ecke relativ zur Hundemitte am Boden
const HIT_RECT := Rect2(-32.0, -50.0, 58.0, 50.0)   # klickbarer Bereich (stehend, nach rechts)
const HIT_RECT_SLEEP := Rect2(-32.0, -38.0, 58.0, 38.0)
const HIT_RECT_DANGLE := Rect2(-30.0, -42.0, 50.0, 56.0)
const FLOOR_ROW := 30
const ONE_SHOT := ["land", "jump", "roll", "eat", "yawn"]   # laufen einmal durch statt in Schleife


## Konturzeile über dem Boden pro Animation, siehe animations.json.
static func floor_rows() -> Dictionary:
	var out := {}
	var meta = JSON.parse_string(FileAccess.get_file_as_string(SPRITE_DIR + "/animations.json"))
	if meta is Dictionary:
		for state in meta:
			out[state] = int(meta[state].get("floor_row", FLOOR_ROW))
	return out


static func build_frames() -> SpriteFrames:
	var frames := SpriteFrames.new()
	if frames.has_animation("default"):
		frames.remove_animation("default")
	var meta = JSON.parse_string(FileAccess.get_file_as_string(SPRITE_DIR + "/animations.json"))
	if not (meta is Dictionary):
		push_error("sprites/animations.json fehlt. Erzeugen mit: uv run art/generate_sprites.py")
		return frames

	for state in meta:
		frames.add_animation(state)
		frames.set_animation_loop(state, not (state in ONE_SHOT))
		frames.set_animation_speed(state, 1000.0)   # Frame-Dauer = Millisekunden
		var cache := {}
		for step in meta[state]["sequence"]:
			var idx := int(step[0])
			if not cache.has(idx):
				cache[idx] = _load_texture("%s/%s_%d.png" % [SPRITE_DIR, state, idx])
			if cache[idx] != null:
				frames.add_frame(state, cache[idx], float(step[1]))
	return frames


static func _load_texture(path: String) -> Texture2D:
	if not FileAccess.file_exists(path):
		push_error("Sprite fehlt: %s" % path)
		return null
	# PNG direkt aus den Bytes laden (Image.load_from_file warnt bei jedem Frame im Terminal)
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK or img.is_empty():
		push_error("Sprite nicht lesbar: %s" % path)
		return null
	if img.get_width() != SIZE or img.get_height() != SIZE:
		push_warning("%s ist %dx%d statt %dx%d" % [path, img.get_width(), img.get_height(), SIZE, SIZE])
	img.resize(img.get_width() * PIXEL, img.get_height() * PIXEL, Image.INTERPOLATE_NEAREST)
	return ImageTexture.create_from_image(img)


## Länge einer Animation in Sekunden (Summe der Frame-Dauern aus animations.json).
static func anim_length(frames: SpriteFrames, anim: String) -> float:
	if not frames.has_animation(anim):
		return 0.0
	var total := 0.0
	for i in frames.get_frame_count(anim):
		total += frames.get_frame_duration(anim, i)
	return total / frames.get_animation_speed(anim)
