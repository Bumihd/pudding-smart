extends Node2D
## Pixel-Regenbogen hinter dem fliegenden Hund (world-Koordinaten, wird mitskaliert).

const COLORS := [Color8(232, 72, 64), Color8(246, 150, 52), Color8(250, 214, 64),
	Color8(110, 196, 90), Color8(86, 156, 236), Color8(150, 100, 210)]
const BAND := 4.0            # Punkte pro Farbstreifen
const STEP := 6.0            # Abstand der Stützpunkte
const MAX_POINTS := 260

var _points: Array = []      # [Vector2, Alter]
var _fade := 1.0


func add_point(p: Vector2) -> void:
	_fade = 1.0
	if _points.is_empty() or p.distance_to(_points[-1]) >= STEP:
		_points.append(p)
		if _points.size() > MAX_POINTS:
			_points.pop_front()
		queue_redraw()


func fade_out(delta: float) -> void:
	if _points.is_empty():
		return
	_fade -= delta / 1.6
	if _fade <= 0.0:
		_points.clear()
	queue_redraw()


func _draw() -> void:
	var n := _points.size()
	for i in n:
		var p: Vector2 = _points[i]
		# hinten dünner und blasser, pixelig auf ganze Punkte gerastert
		var age := float(i) / maxf(1.0, n - 1)
		var alpha := clampf(0.5 + 0.5 * age, 0.0, 1.0) * _fade
		var top := floorf(p.y - BAND * COLORS.size() * 0.5 - 16.0)
		for c in COLORS.size():
			var col: Color = COLORS[c]
			col.a = alpha
			draw_rect(Rect2(floorf(p.x) - STEP * 0.5, top + c * BAND, STEP + 1.0, BAND), col)
