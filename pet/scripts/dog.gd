extends Node2D
## Der Hund: Zustandsmaschine mit einfacher Plattform-Physik.
##
## Koordinaten sind logische Punkte im Overlay-Fenster ("world"). Die Position ist der Punkt
## zwischen den Pfoten (unten mittig). Plattformen sind der Boden (Oberkante des Docks) und die
## sichtbaren Oberkanten der Fenster: {id, x1, x2, y, wx, ww}. Sie sind nur von oben begehbar.
##
## States:
##   auf einer Plattform  idle, walk, sleep, dangle, sit, happy, sad, scared, jealous, beg,
##                        cower (ducken), sulk (schmollen)
##   Shortcuts            fetch (apportiert eine App), bark (Screenshot), come_here -> sit
##   Bewegung             crouch (ausholen) -> air (springen/fallen) -> land
##   Maus                 held (hochgehoben, zappelt)
##   Tricks & Alltag      roll (Rolle) -> expect (wartet auf Lob), eat (Knochen), ball (Pause!),
##                        yawn, fly (Regenbogen-Flug quer über den Bildschirm), think (Chat)

signal fell_asleep
signal state_changed(new_state: String)
signal falling(cause: String)                  # "lost" = Fenster weg/bewegt
signal landed(cause: String, impact: float)    # cause: "jump" | "lost" | "drop"
signal trick_done                              # Rolle fertig, wartet jetzt auf Lob
signal praise_missed                           # kein Lob gekommen
signal reached_food                            # steht am Knochen und frisst
signal ball_delivered                          # sitzt mit Ball vor dir
signal daily(kind: String)                     # "yawn" | "hungry" (Tagesrhythmus)
signal flight_done

const SpriteLoader := preload("res://scripts/sprite_loader.gd")

const EMOTIONS := ["happy", "sad", "scared", "jealous", "beg"]
const STATES := ["idle", "walk", "sleep", "happy", "sad", "scared", "jealous", "beg", "cower", "sulk", "sit", "think",
	"roll", "expect", "eat", "ball", "yawn", "fly"]
const ANIM_ALIAS := {"expect": "beg"}   # State -> Animation, wenn sie anders heißt
const GROUND_ID := -1

const GRAVITY := 1500.0          # Punkte/s²
const MAX_FALL := 1500.0
const WALK_SPEED := 32.0
const FLEE_SPEED := 110.0
const FLEE_TIME := 1.2
const RUN_SPEED := 120.0         # "Komm her"
const FETCH_SPEED := 95.0
const FETCH_TIME := 1.8
const SIT_TIME := 7.0
const MAX_JUMP_UP := 2000.0      # Comic-Hund: kommt auf jedes Fenster
const MAX_JUMP_X := 900.0
const HOME_SLACK := 150.0        # so weit darf er auf Fenstern links aus seinem Zuhause
const JUMP_CLEARANCE := 38.0     # Scheitel liegt so weit über dem Ziel
const CROUCH_TIME := 0.16
const LAND_TIME := 0.31
const PLATFORM_MARGIN := 12.0    # Abstand zu Fensterecken beim Laufen
const DANGLE_OVERHANG := 6.0     # beim Baumeln sitzt die Hundemitte so weit über der Kante
const SLEEP_AFTER := 240.0       # Sekunden ohne Interaktion bis zum Nickerchen
const WALL := 16.0

var state := "idle"
var direction := 1.0
var velocity := Vector2.ZERO
var support: Dictionary = {}     # Plattform, auf der er steht (leer = in der Luft/gehalten)

var bounds := Rect2(0, 0, 800, 600)
var ground: Dictionary = {}
var platforms: Array = []        # Fensterkanten in world-Koordinaten
var home_range := Vector2(560, 800)   # sein Zuhause am Boden (unten rechts), dort schläft er auch

var _timer := 0.0
var _duration := 0.0
var _idle_time := 0.0
var _goal := ""                  # "" | "nap" | "come" | "home" | "dangle"
var _goal_x := 0.0
var _napping := false            # selbst gewähltes Nickerchen, wacht von allein auf
var _flee := false
var _air_anim := "jump"
var _air_cause := "jump"
var _jump_to := Vector2.ZERO
var _slipped_id = null           # Fenster, das ihm weggezogen wurde: darauf landet er nicht gleich wieder
var chatting := false            # Chatfenster offen: sitzt still und schaut hoch
var daypart := "day"             # "morning" | "lunch" | "day" | "night" (setzt main.gd)
var praise_window := 5.0
var _fly_t := 0.0
var _fly_from := Vector2.ZERO
var _fly_phase := 0
var _sprite: AnimatedSprite2D
var _floor_rows: Dictionary = {}


func _ready() -> void:
	_sprite = AnimatedSprite2D.new()
	_sprite.sprite_frames = SpriteLoader.build_frames()
	_sprite.centered = false
	_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	add_child(_sprite)
	_floor_rows = SpriteLoader.floor_rows()
	_enter("idle", randf_range(2.0, 4.0))


## Bereich des Overlays, Bodenhöhe und sein Zuhause (x-Bereich unten rechts).
func setup(area: Rect2, ground_y: float, home: Vector2) -> void:
	bounds = area
	home_range = home
	ground = {"id": GROUND_ID, "x1": area.position.x, "x2": area.end.x, "y": ground_y}
	if support.is_empty() or support.get("id") == GROUND_ID:
		support = ground
		position = Vector2(randf_range(home.x, home.y), ground_y) if position == Vector2.ZERO \
			else Vector2(position.x, ground_y)


## Neue Fensterkanten. Steht er auf einem Fenster, das verschoben, geschlossen oder verdeckt
## wurde, fällt er herunter.
func set_platforms(list: Array) -> void:
	platforms = list
	if support.is_empty() or support.get("id") == GROUND_ID:
		return
	for p in list:
		if p.id != support.id:
			continue
		var moved: bool = absf(p.y - support.y) > 1.0 or absf(p.get("wx", 0.0) - support.get("wx", 0.0)) > 1.0 \
			or absf(p.get("ww", 0.0) - support.get("ww", 0.0)) > 1.0
		if moved:
			break
		if position.x >= p.x1 - 2.0 and position.x <= p.x2 + 2.0 or state == "dangle" and _near_edge_of(p):
			support = p
			return
	_lose_support()


func _process(delta: float) -> void:
	_timer -= delta
	_idle_time += delta

	match state:
		"held":
			pass   # Position setzt main.gd
		"crouch":
			if _timer <= 0.0:
				_launch()
		"air":
			_air(delta)
		"land":
			if _timer <= 0.0:
				_after_landing()
		"idle":
			if _timer <= 0.0:
				_decide()
		"walk":
			_walk(delta)
		"fetch":
			_step(FETCH_SPEED * delta, false)
			if _timer <= 0.0:
				_enter("happy", 1.2)
		"roll":
			if _timer <= 0.0:
				_enter("expect", praise_window)
				trick_done.emit()
		"expect":
			if _timer <= 0.0:
				praise_missed.emit()
				_enter("sulk", 4.0)
		"eat":
			if _timer <= 0.0:
				_enter("happy", 1.2)
		"ball":
			if _timer <= 0.0:
				_enter("idle", 2.0)
		"fly":
			_fly(delta)
		"dangle":
			if _timer <= 0.0:
				direction = -direction   # zurück aufs Fenster
				position.x = clampf(position.x, support.x1 + PLATFORM_MARGIN, support.x2 - PLATFORM_MARGIN)
				_enter("idle", randf_range(1.0, 3.0))
		"sleep":
			if _napping and _timer <= 0.0:
				_napping = false
				_enter("idle", randf_range(2.0, 4.0))
		"scared":
			if _flee and _duration - _timer < FLEE_TIME:
				_step(FLEE_SPEED * delta, false)
			if _timer <= 0.0:
				_enter("idle", 2.0)
		_:
			if _timer <= 0.0:
				if chatting:
					_enter("sit", 1.0e9)
				else:
					_enter("idle", randf_range(2.0, 4.0))


## Trick: einmal über den Rücken rollen, danach wartet er `praise_window` Sekunden auf Lob.
func roll() -> bool:
	if chatting or is_busy():
		return false
	_reset_plans()
	_idle_time = 0.0
	_enter("roll", SpriteLoader.anim_length(_sprite.sprite_frames, "roll"))
	return true


## Lob (Daumen hoch, Klick, "braver Hund"). true, wenn er gerade darauf gewartet hat.
func praise() -> bool:
	if state != "expect":
		return false
	_enter("happy", 1.4)
	return true


## Knochen liegt bei x (am Boden): hinlaufen und fressen. Nah dran: sofort fressen.
func feed_at(x: float) -> void:
	if chatting or state in ["held", "fly"]:
		return
	_idle_time = 0.0
	_napping = false
	if not _on_window() and absf(x - position.x) < 24.0 and not is_busy():
		_start_eating()
		return
	_reset_plans()
	_goal = "food"
	_goal_x = clampf(x, bounds.position.x + WALL, bounds.end.x - WALL)
	if not is_busy():
		_go_goal()


## Pausen-Erinnerung: bringt einen Ball Richtung x und schaut auffordernd.
func bring_ball(x: float) -> void:
	if chatting or is_busy():
		return
	_reset_plans()
	_idle_time = 0.0
	_goal = "ball"
	_goal_x = clampf(x, bounds.position.x + WALL, bounds.end.x - WALL)
	_go_goal()


func has_ball() -> bool:
	return state == "ball" or _goal == "ball"


func yawn() -> void:
	if not chatting and not is_busy() and state in ["idle", "walk", "sit"]:
		_enter("yawn", SpriteLoader.anim_length(_sprite.sprite_frames, "yawn"))


## Regenbogen-Flug: springt ab, fliegt im Bogen nach links aus dem Bild und kommt von rechts
## zurück nach Hause.
func fly_across() -> bool:
	if chatting or is_busy():      # schläft er, weckt ein Befehl ihn direkt zum Flug
		return false
	_reset_plans()
	_slipped_id = null
	support = {}
	_fly_t = 0.0
	_fly_phase = 0
	_fly_from = position
	direction = -1.0
	_enter("fly", 1.0e9)
	return true


func _fly(delta: float) -> void:
	_fly_t += delta
	var h := bounds.size.y
	if _fly_phase == 0:
		# hoch und quer nach links hinaus (4,5 s), mit Wellen
		var k := clampf(_fly_t / 4.5, 0.0, 1.0)
		var x := lerpf(_fly_from.x, bounds.position.x - 60.0, k)
		var top := bounds.position.y + h * 0.22
		var y := lerpf(_fly_from.y, top, sin(minf(k * 2.2, 1.0) * PI * 0.5)) + sin(_fly_t * 5.0) * 10.0
		position = Vector2(x, y)
		if k >= 1.0:
			_fly_phase = 1
			_fly_t = 0.0
			_goal_x = randf_range(home_range.x + 10.0, home_range.y)
	else:
		# von rechts herein und hinunter nach Hause (2,8 s)
		var k := clampf(_fly_t / 2.8, 0.0, 1.0)
		var x := lerpf(bounds.end.x + 60.0, _goal_x, k)
		var y := lerpf(bounds.position.y + h * 0.3, ground.y, k * k) + sin(_fly_t * 5.0) * 8.0 * (1.0 - k)
		position = Vector2(x, minf(y, ground.y))
		if k >= 1.0:
			position = Vector2(_goal_x, ground.y)
			support = ground
			_goal = ""
			_air_cause = "jump"
			_enter("land", LAND_TIME)
			landed.emit("jump", 300.0)
			flight_done.emit()
	_apply_facing()


func _start_eating() -> void:
	_goal = ""
	_enter("eat", SpriteLoader.anim_length(_sprite.sprite_frames, "eat"))
	reached_food.emit()


## Chat: setzt sich hin, bleibt sitzen und schaut zum Fenster (x in world-Koordinaten).
func start_chat(look_x: float) -> void:
	chatting = true
	_reset_plans()
	if absf(look_x - position.x) > 4.0:
		direction = signf(look_x - position.x)
	if not is_busy():
		_enter("sit", 1.0e9)


## Nachdenken (Ohren wackeln) an/aus, solange der Chat offen ist.
func set_thinking(on: bool) -> void:
	if chatting and not is_busy():
		_enter("think" if on else "sit", 1.0e9)


## Kurz wedeln und freuen ("kopiert!"), dann wieder sitzen.
func chat_wag() -> void:
	if chatting and not is_busy() and state != "think":
		_enter("happy", 0.9)


func end_chat() -> void:
	chatting = false
	if not is_busy():
		_enter("idle", randf_range(1.5, 3.0))


## Von außen: Gefühlsreaktion für `duration` Sekunden, danach zurück zu idle.
## In der Luft oder in der Hand ändert sich nur der Spruch, nicht der State.
func react(new_state: String, duration: float) -> void:
	if chatting:
		return
	if not (new_state in STATES):
		push_warning("Unbekannter State: %s" % new_state)
		return
	_idle_time = 0.0
	_goal = ""
	_napping = false
	if is_busy():
		return
	_flee = new_state == "scared"
	if _flee:
		direction = -direction   # umdrehen und weglaufen
	_enter(new_state, duration)


## Springt, fällt, wird gehalten oder ist mitten in einem Trick.
func is_busy() -> bool:
	return state in ["air", "crouch", "land", "held", "roll", "eat", "fly"]


# ---- Shortcuts ----------------------------------------------------------------------------

## Apportiert die eben geöffnete App: trabt mit einem Mini-Fenster im Maul los.
func fetch() -> void:
	if chatting:
		return
	if is_busy():
		return
	_reset_plans()
	_enter("fetch", FETCH_TIME)


## Bellt (Screenshot).
func bark() -> void:
	if chatting:
		return
	if is_busy():
		return
	_reset_plans()
	_enter("bark", 1.0)


## "Komm her": rennt bzw. springt zur Bildschirmmitte unten, setzt sich und wedelt.
## Ist er gerade in der Luft oder in der Hand, macht er es danach.
## Weckt ihn für einen ausdrücklichen Befehl (Sprache, Menü). Danach döst er nicht sofort weiter.
func wake_up() -> void:
	if state != "sleep":
		return
	_napping = false
	_reset_plans()
	_idle_time = 0.0
	_enter("idle", 2.0)


func come_here() -> void:
	if chatting:
		return
	_reset_plans()
	_goal = "come"
	_goal_x = bounds.position.x + bounds.size.x * 0.5
	if not is_busy():
		_go_goal()


## "Platz": legt sich zu Hause schlafen (wacht von allein wieder auf).
func nap() -> void:
	if chatting:
		return
	_reset_plans()
	_goal = "nap"
	_napping = true
	if not is_busy():
		_go_goal()


## "Spring": springt auf ein Fenster in der Nähe, wenn es eins gibt.
func jump_somewhere() -> bool:
	if chatting or is_busy():
		return false
	_reset_plans()
	return _try_jump_somewhere()


func _reset_plans() -> void:
	_goal = ""
	_napping = false
	_idle_time = 0.0


# ---- Maus ---------------------------------------------------------------------------------

func pick_up() -> void:
	if state == "fly":
		return
	_slipped_id = null
	support = {}
	velocity = Vector2.ZERO
	_goal = ""
	_napping = false
	_idle_time = 0.0
	_enter("held", 0.0)


func hold_at(feet: Vector2) -> void:
	position = feet


func drop(throw_velocity: Vector2) -> void:
	velocity = throw_velocity.limit_length(1600.0)
	if absf(velocity.x) > 40.0:
		direction = signf(velocity.x)
	_start_air("fall", "drop")


# ---- Geometrie für main.gd -------------------------------------------------------------

func get_hit_rect() -> Rect2:
	var r: Rect2 = SpriteLoader.HIT_RECT
	if state == "sleep":
		r = SpriteLoader.HIT_RECT_SLEEP
	elif state == "dangle":
		r = SpriteLoader.HIT_RECT_DANGLE
	if direction < 0.0:   # gespiegelt
		r.position.x = -(r.position.x + r.size.x)
	return Rect2(position + r.position, r.size)


func get_bubble_anchor() -> Vector2:
	var top := get_hit_rect().position.y
	return Vector2(position.x + 6.0 * direction, top + 4.0)


# ---- Entscheidungen -----------------------------------------------------------------------

func _decide() -> void:
	if chatting:
		_enter("sit", 1.0e9)
		return
	if _idle_time >= SLEEP_AFTER and _goal != "nap":
		_goal = "nap"
		_napping = false
	if _goal in ["nap", "come", "home", "food", "ball"]:
		_go_goal()
		return
	if _daily_decide():
		return
	if not _on_window() and position.x < home_range.x - 4.0:
		_goal = "home"   # zurück nach unten rechts
		_goal_x = randf_range(home_range.x + 10.0, home_range.y)
		_go_goal()
		return

	var r := randf()
	if r < 0.35:
		direction = -1.0 if randf() < 0.5 else 1.0
		_enter("walk", randf_range(3.0, 8.0))
	elif r < 0.68 and _try_jump_somewhere():
		pass
	elif r < 0.80 and _on_window():
		# zur Kante laufen und dort die Beine baumeln lassen (linke Kante nur nahe dem Zuhause)
		_goal = "dangle"
		var left_ok: bool = support.x1 >= home_range.x - HOME_SLACK
		direction = -1.0 if left_ok and (position.x - support.x1) < (support.x2 - position.x) else 1.0
		_enter("walk", 30.0)
	elif r < 0.83:
		_goal = "nap"
		_napping = true
		_go_goal()
	else:
		_enter("idle", randf_range(2.0, 5.0))


## Tagesrhythmus: morgens verschlafen, mittags hungrig, nach 22 Uhr müde. true = entschieden.
func _daily_decide() -> bool:
	var r := randf()
	match daypart:
		"morning":
			if r < 0.12:
				yawn()
				daily.emit("yawn")
				return true
			if r < 0.20:
				_goal = "nap"
				_napping = true
				_go_goal()
				return true
		"lunch":
			if r < 0.14:
				_enter("beg", 4.0)
				daily.emit("hungry")
				return true
		"night":
			if r < 0.25:
				yawn()
				daily.emit("yawn")
				return true
			_goal = "nap"
			_napping = true
			_go_goal()
			return true
	return false


## Ziel am Boden ansteuern: erst vom Fenster herunterspringen, dann hinlaufen.
##   nap:  irgendwo über dem Dock, dort schlafen
##   come: Bildschirmmitte, hinrennen, hinsetzen und wedeln
func _go_goal() -> void:
	if _on_window():
		var dx := (_goal_x - position.x) if _goal != "nap" else direction * 90.0
		var x := clampf(position.x + clampf(dx, -320.0, 320.0), bounds.position.x + WALL, bounds.end.x - WALL)
		_jump_to_point(Vector2(x, ground.y))
		return
	if _goal in ["come", "home", "food", "ball"]:
		if absf(position.x - _goal_x) > 3.0:
			direction = signf(_goal_x - position.x)
			_enter("walk", 60.0)
			if _goal in ["come", "food", "ball"]:
				_sprite.speed_scale = 2.0   # rennen
			return
		if _goal == "food":
			_start_eating()
			return
		if _goal == "ball":
			_goal = ""
			direction = 1.0 if randf() < 0.5 else -1.0
			_enter("ball", 120.0)
			ball_delivered.emit()
			return
		if _goal == "come":
			direction = 1.0 if randf() < 0.5 else -1.0
			_enter("sit", SIT_TIME)
		else:
			_enter("idle", randf_range(1.0, 3.0))
		_goal = ""
		return
	if position.x < home_range.x or position.x > home_range.y:
		_goal_x = randf_range(home_range.x + 10.0, home_range.y - 10.0)
		direction = signf(_goal_x - position.x)
		_enter("walk", 60.0)
		return
	_goal = ""
	var nap_time := randf_range(300.0, 900.0) if daypart == "night" else randf_range(40.0, 120.0)
	_enter("sleep", nap_time if _napping else 0.0)
	if not _napping:
		fell_asleep.emit()


func _walk(delta: float) -> void:
	if _goal in ["nap", "come", "home", "food", "ball"] and not _on_window():
		var before := position.x
		var fast: bool = _goal in ["come", "food", "ball"]
		_step((RUN_SPEED if fast else WALK_SPEED * 1.4) * delta, false)
		if signf(_goal_x - before) != signf(_goal_x - position.x) or absf(position.x - _goal_x) < 2.0:
			position.x = _goal_x if fast else position.x
			_go_goal()
		return

	var hit_edge := _step(WALK_SPEED * (0.7 if daypart == "morning" else 1.0) * delta, true)
	if hit_edge:
		if _goal == "dangle":
			_start_dangle()
			return
		if _on_window() and randf() < 0.35:
			_hop_off()
			return
		direction = -direction
		_apply_facing()
	elif _goal == "" and direction < 0.0 and position.x < home_range.x - (HOME_SLACK if _on_window() else 0.0):
		direction = 1.0   # nicht zu weit vom Zuhause weg
		_apply_facing()
	if _timer <= 0.0:
		_goal = ""
		_enter("idle", randf_range(3.0, 7.0))


## Läuft auf der aktuellen Plattform. Gibt true zurück, wenn er an einer Kante angekommen ist.
func _step(distance: float, stop_at_edge: bool) -> bool:
	var lo := maxf(support.x1 + PLATFORM_MARGIN, bounds.position.x + WALL)
	var hi := minf(support.x2 - PLATFORM_MARGIN, bounds.end.x - WALL)
	position.x += direction * distance
	var at_edge := false
	if position.x <= lo:
		position.x = lo
		at_edge = true
		if not stop_at_edge:
			direction = 1.0
	elif position.x >= hi:
		position.x = hi
		at_edge = true
		if not stop_at_edge:
			direction = -1.0
	_apply_facing()
	return at_edge


func _start_dangle() -> void:
	_goal = ""
	var edge: float = support.x2 if direction > 0.0 else support.x1
	# nur an echten Fensterecken baumeln, nicht dort, wo ein anderes Fenster die Kante verdeckt
	var room: bool = edge + 34.0 * direction > bounds.position.x and edge + 34.0 * direction < bounds.end.x
	if not room or absf(edge - (support.wx + (support.ww if direction > 0.0 else 0.0))) > 2.0:
		direction = -direction
		_enter("idle", 1.5)
		return
	position.x = edge + DANGLE_OVERHANG * direction
	_enter("dangle", randf_range(8.0, 20.0))


func _near_edge_of(p: Dictionary) -> bool:
	return absf(position.x - p.x1) < 12.0 or absf(position.x - p.x2) < 12.0


## Sucht ein erreichbares Fenster (oder den Boden) und springt hin.
func _try_jump_somewhere() -> bool:
	var options: Array = []
	for p in platforms + [ground]:
		if not support.is_empty() and p.id == support.id and absf(p.y - support.y) < 1.0:
			continue
		var up: float = position.y - p.y
		if up > MAX_JUMP_UP or p.x2 - p.x1 < 40.0:
			continue
		# nur Ziele in der Nähe seines Zuhauses (unten rechts)
		var lo: float = maxf(p.x1 + PLATFORM_MARGIN + 6.0, home_range.x - HOME_SLACK * 0.5)
		var hi: float = minf(p.x2 - PLATFORM_MARGIN - 6.0, bounds.end.x - WALL - 20.0)
		if lo > hi:
			continue
		var tx := clampf(position.x + randf_range(-80.0, 80.0), lo, hi)
		if absf(tx - position.x) > MAX_JUMP_X or (up < 0.0 and p.id == GROUND_ID and not _on_window()):
			continue
		options.append(Vector2(tx, p.y))
	if options.is_empty():
		return false
	# nach oben lieber als nach unten, nahe lieber als weit
	var scored: Array = options.map(func(t): return [_jump_score(t), t])
	scored.sort_custom(func(a, b): return a[0] > b[0])
	_jump_to_point(scored[randi() % mini(3, scored.size())][1])
	return true


func _jump_score(target: Vector2) -> float:
	var up := position.y - target.y
	return (up * 0.6 if up > 0.0 else up * 0.2) - absf(target.x - position.x) * 0.5 + randf() * 120.0


func _hop_off() -> void:
	_slipped_id = support.get("id")
	velocity = Vector2(direction * 110.0, -260.0)
	_start_air("jump", "jump")


func _jump_to_point(target: Vector2) -> void:
	_jump_to = target
	direction = 1.0 if target.x >= position.x else -1.0
	_goal = _goal if _goal in ["nap", "come", "home"] else ""
	_enter("crouch", CROUCH_TIME)
	_sprite.play("jump")
	_sprite.pause()
	_sprite.frame = 0


func _launch() -> void:
	var up := position.y - _jump_to.y               # > 0: Ziel liegt höher
	if up < -1.0 and not support.is_empty():
		_slipped_id = support.get("id")             # nach unten: nicht gleich wieder aufs eigene Fenster
	# Scheitel knapp über dem Ziel, aber nicht über den oberen Rand hinaus
	var apex_y := maxf(minf(position.y, _jump_to.y) - JUMP_CLEARANCE, bounds.position.y + 4.0)
	var h := maxf(position.y - apex_y, 4.0)
	up = minf(up, h - 1.0)
	var t := sqrt(2.0 * h / GRAVITY) + sqrt(2.0 * (h - up) / GRAVITY)
	velocity = Vector2((_jump_to.x - position.x) / t, -sqrt(2.0 * GRAVITY * h))
	_start_air("jump", "jump")


# ---- Luft ---------------------------------------------------------------------------------

func _lose_support() -> void:
	_slipped_id = support.get("id")
	velocity = Vector2(0.0, 30.0)
	_start_air("fall", "lost")
	falling.emit("lost")


func _start_air(anim: String, cause: String) -> void:
	support = {}
	_air_anim = anim
	_air_cause = cause
	_enter("air", 0.0)
	_sprite.play(anim)
	if anim == "jump":
		_sprite.pause()
		_sprite.frame = 1
	_apply_facing()


func _air(delta: float) -> void:
	var prev := position
	velocity.y = minf(velocity.y + GRAVITY * delta, MAX_FALL)
	position += velocity * delta

	# Bildschirmränder: abprallen
	if position.x < bounds.position.x + WALL:
		position.x = bounds.position.x + WALL
		velocity.x = absf(velocity.x) * 0.4
	elif position.x > bounds.end.x - WALL:
		position.x = bounds.end.x - WALL
		velocity.x = -absf(velocity.x) * 0.4

	if _air_anim == "jump":
		_sprite.frame = 2 if velocity.y < -220.0 else (3 if velocity.y < 220.0 else 4)

	if velocity.y <= 0.0:
		return
	# Landen: Plattform von oben durchquert (nur von oben begehbar)
	var best: Dictionary = {}
	for p in platforms + [ground]:
		if p.id == _slipped_id:
			continue
		if prev.y <= p.y + 0.5 and position.y >= p.y and position.x >= p.x1 + 4.0 and position.x <= p.x2 - 4.0:
			if best.is_empty() or p.y < best.y:
				best = p
	if position.y >= ground.y and best.is_empty():
		best = ground
	if not best.is_empty():
		_land(best)


func _land(p: Dictionary) -> void:
	var impact := velocity.y
	_slipped_id = null
	position.y = p.y
	support = p
	velocity = Vector2.ZERO
	_enter("land", LAND_TIME)
	landed.emit(_air_cause, impact)


func _after_landing() -> void:
	if chatting and _air_cause == "jump":
		_enter("sit", 1.0e9)
	elif _goal in ["nap", "come", "home", "food", "ball"]:
		_go_goal()
	elif _air_cause != "jump":
		_flee = false
		_enter("scared", 1.0)    # kurz zittern nach dem Schreck
		_air_cause = "jump"
	else:
		_enter("idle", randf_range(1.5, 4.0))


# ---- Hilfen -------------------------------------------------------------------------------

func _on_window() -> bool:
	return not support.is_empty() and support.get("id") != GROUND_ID


func _enter(new_state: String, duration: float) -> void:
	var changed := new_state != state
	state = new_state
	_timer = duration
	_duration = duration
	_sprite.speed_scale = 1.0
	var anim: String = ANIM_ALIAS.get(new_state, new_state)
	if _sprite.sprite_frames.has_animation(anim):
		_sprite.play(anim)
	_apply_facing()
	if changed:
		state_changed.emit(new_state)


## Die Hundemitte liegt nicht in der Bildmitte, daher beim Spiegeln den Offset mitspiegeln.
## Die Höhe hängt von der Animation ab (beim Baumeln sitzt er tiefer auf der Kante).
func _apply_facing() -> void:
	var flipped := direction < 0.0
	var width := float(SpriteLoader.SIZE * SpriteLoader.PIXEL)
	var row: int = _floor_rows.get(String(_sprite.animation), SpriteLoader.FLOOR_ROW)
	_sprite.flip_h = flipped
	_sprite.offset = Vector2(
		-(width + SpriteLoader.FOOT_OFFSET.x) if flipped else SpriteLoader.FOOT_OFFSET.x,
		-float((row + 1) * SpriteLoader.PIXEL))
