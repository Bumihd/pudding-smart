extends SceneTree
## Chat ohne Fenster testen:  Q="Deine Frage" Godot --headless --path pet -s res://tools/chat_cli.gd
var c
var t0 := 0
func _initialize() -> void:
	c = load("res://scripts/chat/chat_client.gd").new()
	root.add_child(c)
	c.delta.connect(func(p): printraw(p))
	c.finished.connect(func(full): print("\n--- fertig nach %d ms, Copy: %s" % [Time.get_ticks_msec() - t0, JSON.stringify(c.copy_text(full))]); quit())
	c.failed.connect(func(r): print("FEHLER ", r); quit())
	await process_frame
	t0 = Time.get_ticks_msec()
	var q := OS.get_environment("Q")
	c.ask([{"role": "user", "content": q}])
