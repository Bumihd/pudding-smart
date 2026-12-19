extends Node2D
## Pixelige Sprechblase. Arbeitet in echten Fensterpixeln (unskaliert), damit Text scharf bleibt.

const BG := Color(1.0, 1.0, 0.96)
const BORDER := Color8(74, 48, 8)
const TEXT := Color8(40, 28, 8)

var ui_scale := 1.0
var bounds_width := 1000.0

var _panel: PanelContainer
var _label: Label
var _tail_outline: Polygon2D
var _tail_fill: Polygon2D
var _anchor := Vector2.ZERO
var _hide_timer := 0.0
var _tween: Tween


func _ready() -> void:
	z_index = 10
	visible = false

	_tail_outline = Polygon2D.new()
	_tail_outline.color = BORDER
	add_child(_tail_outline)

	var style := StyleBoxFlat.new()
	style.bg_color = BG
	style.border_color = BORDER
	style.set_border_width_all(int(3 * ui_scale))
	style.set_corner_radius_all(int(3 * ui_scale))
	style.content_margin_left = 10 * ui_scale
	style.content_margin_right = 10 * ui_scale
	style.content_margin_top = 6 * ui_scale
	style.content_margin_bottom = 7 * ui_scale

	_panel = PanelContainer.new()
	_panel.add_theme_stylebox_override("panel", style)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_panel)

	_label = Label.new()
	_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_color_override("font_color", TEXT)
	_label.add_theme_font_size_override("font_size", int(15 * ui_scale))
	_panel.add_child(_label)

	_tail_fill = Polygon2D.new()
	_tail_fill.color = BG
	add_child(_tail_fill)


## Zeigt den Text; ohne Dauerangabe richtet sich die Zeit nach der Textlänge.
func say(text: String, seconds: float = -1.0) -> void:
	var font := _label.get_theme_font("font")
	var font_size := _label.get_theme_font_size("font_size")
	var text_w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	_label.custom_minimum_size.x = minf(text_w + 4.0, 280.0 * ui_scale)
	_label.text = text
	_hide_timer = seconds if seconds > 0.0 else clampf(2.5 + text.length() * 0.07, 3.5, 9.0)
	visible = true
	if _tween:
		_tween.kill()
	modulate.a = 0.0
	_tween = create_tween()
	_tween.tween_property(self, "modulate:a", 1.0, 0.15)


func follow(anchor_px: Vector2) -> void:
	_anchor = anchor_px


func _process(delta: float) -> void:
	if not visible:
		return
	_hide_timer -= delta
	if _hide_timer <= 0.0:
		visible = false
		return
	if _hide_timer < 0.3:
		modulate.a = _hide_timer / 0.3

	_panel.size = _panel.get_combined_minimum_size()
	var s := _panel.size
	var margin := 4.0 * ui_scale
	var gap := 12.0 * ui_scale
	var x := clampf(_anchor.x - s.x * 0.5, margin, maxf(margin, bounds_width - s.x - margin))
	var y := maxf(margin, _anchor.y - s.y - gap)
	_panel.position = Vector2(x, y)

	# Spitze Richtung Hund
	var bottom := y + s.y
	var tip_x := clampf(_anchor.x, x + 14.0 * ui_scale, x + s.x - 14.0 * ui_scale)
	var u := ui_scale
	_tail_outline.polygon = PackedVector2Array([
		Vector2(tip_x - 9 * u, bottom - 3 * u), Vector2(tip_x + 9 * u, bottom - 3 * u),
		Vector2(tip_x, bottom + gap - 1 * u),
	])
	_tail_fill.polygon = PackedVector2Array([
		Vector2(tip_x - 5 * u, bottom - 4 * u), Vector2(tip_x + 5 * u, bottom - 4 * u),
		Vector2(tip_x, bottom + gap - 6 * u),
	])
