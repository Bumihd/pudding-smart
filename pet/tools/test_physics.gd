extends SceneTree
## Headless-Test der Plattform-Physik ohne Fenster:
##   Godot --headless --path pet -s res://tools/test_physics.gd

const DogScript := preload("res://scripts/dog.gd")

var dog
var fails := 0
var events: Array = []


func _initialize() -> void:
	dog = DogScript.new()
	root.add_child(dog)


var _started := false


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run()
	return false


func _run() -> void:
	dog.setup(Rect2(0, 0, 1700, 1088), 1007.0, Vector2(500, 1200))
	dog.falling.connect(func(c): events.append("falling:" + c))
	dog.landed.connect(func(c, i): events.append("landed:%s:%d" % [c, int(i)]))
	var win := {"id": 7.0, "x1": 400.0, "x2": 900.0, "y": 700.0, "wx": 400.0, "ww": 500.0}
	dog.set_platforms([win])
	_check("startet am Boden", dog.support.id == -1 and is_equal_approx(dog.position.y, 1007.0))

	# 1) Sprung aufs Fenster
	dog.position.x = 560.0
	dog._jump_to_point(Vector2(650.0, 700.0))
	var peak := 2000.0
	for i in 120:
		dog._process(1.0 / 30.0)
		peak = minf(peak, dog.position.y)
		if dog.state == "land":
			break
	_check("landet auf dem Fenster", dog.support.get("id") == 7.0 and is_equal_approx(dog.position.y, 700.0))
	_check("Scheitel über der Kante (%d)" % int(peak), peak < 700.0 - 20.0)
	_check("Landung bei x≈650 (%d)" % int(dog.position.x), absf(dog.position.x - 650.0) < 12.0)
	_settle()

	# 2) Fenster verdeckt nur woanders: bleibt stehen
	dog.set_platforms([{"id": 7.0, "x1": 400.0, "x2": 780.0, "y": 700.0, "wx": 400.0, "ww": 500.0}])
	_check("teilweise verdeckt: bleibt", dog.state != "air")

	# 3) Fenster verschoben: fällt mit Schreck und landet am Boden
	events.clear()
	dog.set_platforms([{"id": 7.0, "x1": 420.0, "x2": 920.0, "y": 700.0, "wx": 420.0, "ww": 500.0}])
	_check("verschoben: fällt", dog.state == "air" and dog._air_anim == "fall")
	for i in 120:
		dog._process(1.0 / 30.0)
		if dog.state == "land":
			break
	_check("am Boden gelandet", dog.support.get("id") == -1 and is_equal_approx(dog.position.y, 1007.0))
	_check("Signale falling/landed: %s" % str(events), events.size() == 2 and events[0] == "falling:lost")
	for i in 30:
		dog._process(1.0 / 30.0)
	_check("nach Schreck zittert er (%s)" % dog.state, dog.state in ["scared", "idle"])

	# 4) Hochheben, werfen, landet auf einem Fenster darunter
	dog.set_platforms([win])
	dog.pick_up()
	dog.hold_at(Vector2(650.0, 400.0))
	_check("gehalten", dog.state == "held")
	dog.drop(Vector2(120.0, -100.0))
	for i in 120:
		dog._process(1.0 / 30.0)
		if dog.state == "land":
			break
	_check("Fallenlassen landet auf dem Fenster (y=%d)" % int(dog.position.y), dog.support.get("id") == 7.0)

	# 5) Fenster geschlossen
	_settle()
	dog.set_platforms([])
	_check("Fenster zu: fällt", dog.state == "air")
	for i in 120:
		dog._process(1.0 / 30.0)

	# 6) Baumeln an der Kante
	dog.set_platforms([win])
	dog.position = Vector2(850.0, 700.0)
	dog.support = win
	dog.direction = 1.0
	dog._goal = "dangle"
	dog._enter("walk", 30.0)
	for i in 120:
		dog._process(1.0 / 30.0)
		if dog.state == "dangle":
			break
	_check("baumelt an der rechten Kante (x=%d)" % int(dog.position.x), dog.state == "dangle" and dog.position.x > 900.0)
	dog.set_platforms([win])
	_check("baumelnd bleibt er sitzen", dog.state == "dangle")

	# 7) Nickerchen auf dem Fenster: springt runter, läuft zum Dock, schläft
	dog._enter("idle", 0.0)
	dog.position = Vector2(600.0, 700.0)
	dog.support = win
	dog._idle_time = 999.0
	var slept := false
	for i in 1200:
		dog._process(1.0 / 30.0)
		if dog.state == "sleep":
			slept = true
			break
	_check("schläft am Dock (x=%d, y=%d)" % [int(dog.position.x), int(dog.position.y)],
		slept and dog.support.get("id") == -1 and dog.position.x >= 500.0 and dog.position.x <= 1200.0)

	# 7b) "Komm her" vom Fenster aus: springt runter, rennt zur Mitte, sitzt
	dog._enter("idle", 5.0)
	dog.position = Vector2(500.0, 700.0)
	dog.support = win
	dog.come_here()
	var sat := false
	for i in 600:
		dog._process(1.0 / 30.0)
		if dog.state == "sit":
			sat = true
			break
	_check("Komm her: sitzt in der Mitte (x=%d, y=%d)" % [int(dog.position.x), int(dog.position.y)],
		sat and absf(dog.position.x - 850.0) < 4.0 and dog.support.get("id") == -1)

	# 7c) Apportieren und Bellen laufen ab und enden in idle
	dog.fetch()
	_check("apportiert", dog.state == "fetch")
	for i in 120:
		dog._process(1.0 / 30.0)
	dog.bark()
	_check("bellt", dog.state == "bark")
	for i in 60:
		dog._process(1.0 / 30.0)
	_check("danach wieder normal (%s)" % dog.state, dog.state in ["idle", "walk", "crouch", "air", "land", "dangle"])

	# 7d) Hohes Fenster (Oberkante knapp unter der Menüleiste) ist erreichbar
	var tall := {"id": 11.0, "x1": 900.0, "x2": 1690.0, "y": 40.0, "wx": 900.0, "ww": 790.0}
	dog.set_platforms([tall])
	dog._enter("idle", 5.0)
	dog.support = dog.ground
	dog.position = Vector2(1100.0, 1007.0)
	var jumped: bool = dog._try_jump_somewhere()
	var top := 2000.0
	for i in 200:
		dog._process(1.0 / 30.0)
		top = minf(top, dog.position.y)
		if dog.state == "land":
			break
	_check("springt aufs hohe Fenster (y=%d, Scheitel %d)" % [int(dog.position.y), int(top)],
		jumped and dog.support.get("id") == 11.0 and top >= 0.0)

	# 7e) Weit links am Boden: läuft nach Hause (unten rechts)
	dog.set_platforms([])
	dog._enter("idle", 0.0)
	dog.position = Vector2(150.0, 1007.0)
	dog.support = dog.ground
	for i in 30 * 40:
		dog._process(1.0 / 30.0)
		if dog.position.x >= 500.0 and dog.state == "idle":
			break
	_check("läuft nach Hause (x=%d)" % int(dog.position.x), dog.position.x >= 500.0)

	# 8) Zufallsverhalten läuft lange ohne Absturz und bleibt im Bild
	dog._idle_time = 0.0
	dog.react("happy", 0.5)
	var ok := true
	var states := {}
	var home_time := 0
	for i in 30 * 600:
		if i % 15 == 0:
			dog.set_platforms([win, {"id": 9.0, "x1": 1000.0, "x2": 1500.0, "y": 450.0, "wx": 1000.0, "ww": 500.0}])
		dog._process(1.0 / 30.0)
		states[dog.state] = true
		if dog.position.x >= 500.0 - 150.0:
			home_time += 1
		if dog.position.x < 0 or dog.position.x > 1700 or dog.position.y > 1008 or dog.position.y < 0:
			ok = false
	_check("10 min Zufall im Bild, States: %s" % str(states.keys()), ok)
	_check("meist nahe Zuhause: %d %%" % int(home_time * 100.0 / (30 * 600)), home_time > 30 * 600 * 0.85)

	print("\n%s" % ("ALLES OK" if fails == 0 else "%d FEHLER" % fails))
	quit(1 if fails else 0)


func _settle() -> void:
	for i in 15:
		dog._process(1.0 / 30.0)


func _check(name: String, cond: bool) -> void:
	print(("  ok   " if cond else "  FAIL ") + name)
	if not cond:
		fails += 1
