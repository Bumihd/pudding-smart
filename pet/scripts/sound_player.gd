extends Node
## Leise Geräusche (pet/sounds/*.wav, synthetisiert mit art/generate_sounds.py, CC0).
## Bewusst sparsam: nur "wuff wuff" bei Komm her und ein Fiepen beim Klick.
## Stumm per Hotkey/Menü (Desktop-Helper) und automatisch, solange ein Meeting läuft.

const SOUND_DIR := "res://sounds"

var volume := 0.2            # 0..1, config.json → sound.volume
var enabled := true          # Hotkey / Menü
var meeting := false         # fremdes Programm nimmt vom Mikrofon auf
var _streams := {}
var _last := {}
var _player: AudioStreamPlayer


func _ready() -> void:
	_player = AudioStreamPlayer.new()
	add_child(_player)
	for name in ["woof_woof", "yip"]:
		var path := ProjectSettings.globalize_path("%s/%s.wav" % [SOUND_DIR, name])
		if FileAccess.file_exists(path):
			_streams[name] = AudioStreamWAV.load_from_file(path)


func is_audible() -> bool:
	return enabled and not meeting and volume > 0.0


## Spielt einen Sound, höchstens alle `cooldown` Sekunden.
func play(name: String, cooldown: float = 0.0) -> void:
	if not is_audible() or not _streams.has(name):
		return
	var now := Time.get_ticks_msec() / 1000.0
	if now - float(_last.get(name, -1.0e9)) < cooldown:
		return
	_last[name] = now
	_player.stream = _streams[name]
	_player.volume_db = linear_to_db(clampf(volume, 0.001, 1.0))
	_player.play()
