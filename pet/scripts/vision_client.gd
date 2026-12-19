extends Node
## WebSocket-Client für den Vision-Service. Verbindet sich bei Abbruch alle paar Sekunden neu.

signal event_received(event: Dictionary)
signal connection_changed(connected: bool)

const RETRY_SECONDS := 3.0

var url := "ws://127.0.0.1:8765"

var _ws := WebSocketPeer.new()
var _active := false
var _connected := false
var _retry := 0.0


func _ready() -> void:
	_try_connect()


func _try_connect() -> void:
	_ws = WebSocketPeer.new()
	_active = _ws.connect_to_url(url) == OK
	if not _active:
		_retry = RETRY_SECONDS


func _process(delta: float) -> void:
	if not _active:
		_retry -= delta
		if _retry <= 0.0:
			_try_connect()
		return

	_ws.poll()
	match _ws.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not _connected:
				_connected = true
				connection_changed.emit(true)
			while _ws.get_available_packet_count() > 0:
				var data = JSON.parse_string(_ws.get_packet().get_string_from_utf8())
				if data is Dictionary:
					event_received.emit(data)
		WebSocketPeer.STATE_CLOSED:
			if _connected:
				_connected = false
				connection_changed.emit(false)
			_active = false
			_retry = RETRY_SECONDS


func is_connected_now() -> bool:
	return _connected


## Nachricht an den Server (z.B. Menü-Befehle an den Desktop-Helper).
func send_json(data: Dictionary) -> void:
	if _connected:
		_ws.send_text(JSON.stringify(data))
