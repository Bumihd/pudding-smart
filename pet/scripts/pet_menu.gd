extends Control
## Rechtsklick-Menü am Hund, im Pixel-Sprechblasen-Stil. Arbeitet in Fensterpixeln.
## Der Knochen-Eintrag wird gezogen (oder angeklickt und dann abgelegt) zum Füttern.

signal picked(id: String)
signal bone_grabbed

const BG := Color(1.0, 1.0, 0.96)
const BORDER := Color8(74, 48, 8)
const TEXT := Color8(40, 28, 8)
const HOVER := Color8(255, 234, 140)

var ui_scale := 1.0
var bounds_size := Vector2(1000, 800)
var _panel: PanelContainer
var _list: VBoxContainer
var _labels := {}


func _ready() -> void:
	visible = false
	z_index = 30
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var u := ui_scale
	_panel = PanelContainer.new()
	var box := StyleBoxFlat.new()
	box.bg_color = BG
	box.border_color = BORDER
	box.set_border_width_all(int(3 * u))
	box.set_corner_radius_all(int(3 * u))
	box.set_content_margin_all(5 * u)
	_panel.add_theme_stylebox_override("panel", box)
	add_child(_panel)
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", int(1 * u))
	_panel.add_child(_list)

	var bone := _item("bone", "Füttern (Knochen ziehen)", _load_icon("res://sprites/item_bone.png"))
	bone.button_down.connect(func(): bone_grabbed.emit())
	for entry in [["roll", "Rolle"], ["sit", "Sitz"], ["sleep", "Schlafen"], ["mute", "Stumm"],
			["gestures", "Gesten aus"], ["diag", "Diagnose an"], ["quit", "Beenden"]]:
		var b := _item(entry[0], entry[1], null)
		b.pressed.connect(_on_pick.bind(entry[0]))


func _item(id: String, text: String, icon: Texture2D) -> Button:
	var u := ui_scale
	var b := Button.new()
	b.text = text
	b.icon = icon
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", int(13 * u))
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		b.add_theme_color_override(state, TEXT)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(0, 0, 0, 0)
	normal.set_content_margin_all(4 * u)
	normal.content_margin_left = 6 * u
	var hover := normal.duplicate()
	hover.bg_color = HOVER
	hover.set_corner_radius_all(int(2 * u))
	b.add_theme_stylebox_override("normal", normal)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", hover)
	b.add_theme_stylebox_override("focus", normal)
	b.add_theme_constant_override("h_separation", int(6 * u))
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_list.add_child(b)
	_labels[id] = b
	return b


func set_label(id: String, text: String) -> void:
	if _labels.has(id):
		_labels[id].text = text


func open_at(anchor_px: Vector2) -> void:
	visible = true
	_panel.size = _panel.get_combined_minimum_size()
	var s := _panel.size
	var m := 4.0 * ui_scale
	var x := clampf(anchor_px.x - s.x - 8.0 * ui_scale, m, bounds_size.x - s.x - m)
	var y := clampf(anchor_px.y - s.y, m, bounds_size.y - s.y - m)
	_panel.position = Vector2(x, y)


func close() -> void:
	visible = false


func is_open() -> bool:
	return visible


func contains_point(p: Vector2) -> bool:
	return visible and _panel.get_global_rect().has_point(p)


func _on_pick(id: String) -> void:
	close()
	picked.emit(id)


func _load_icon(path: String) -> Texture2D:
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	img.resize(img.get_width() * int(2 * ui_scale), img.get_height() * int(2 * ui_scale), Image.INTERPOLATE_NEAREST)
	return ImageTexture.create_from_image(img)
