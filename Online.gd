class_name Online
extends Node
# Kết nối tới sảnh chung. Tin chữ = JSON của sảnh; tin nhị phân = dữ liệu trận (NetSync).

signal changed                       # trạng thái/số liệu đổi → menu vẽ lại
signal message(m: Dictionary)
signal packet(bytes: PackedByteArray)

const DEFAULT_SERVER := "wss://age-of-tinies-lobby.dcc-phong-choi.workers.dev/ws"
const BUFFER := 4 * 1024 * 1024

var url := DEFAULT_SERVER
var account: Dictionary = {}         # {id, secret, name}
var me: Dictionary = {}              # {name, wins, losses}
var stats := {"online": 0, "queue": 0, "matches": 0}
var connected := false
var state := "offline"               # offline | idle | queued | found | playing
var found: Dictionary = {}
var match_id := ""
var _ws: WebSocketPeer
var _retry := 0.0
var _path := ""
var version := ""

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS

func setup(ver: String, profile: String) -> void:
	version = ver
	_path = "user://account%s.json" % profile
	var f := FileAccess.open(_path, FileAccess.READ)
	if f != null:
		var d = JSON.parse_string(f.get_as_text())
		if d is Dictionary: account = d
	if not account.has("id"):
		var c := Crypto.new()
		account = {"id": c.generate_random_bytes(12).hex_encode(), "secret": c.generate_random_bytes(16).hex_encode(),
			"name": "Player%d" % (randi() % 9000 + 1000)}
		_save()

func _save() -> void:
	var f := FileAccess.open(_path, FileAccess.WRITE)
	if f != null: f.store_string(JSON.stringify(account))

func set_player_name(n: String) -> void:
	n = n.strip_edges().left(16)
	if n == "" or n == account.get("name"): return
	account["name"] = n
	_save()
	if connected and state == "idle": _auth()

func open() -> void:
	close()
	_ws = WebSocketPeer.new()
	_ws.inbound_buffer_size = BUFFER
	_ws.outbound_buffer_size = BUFFER
	if _ws.connect_to_url(url) != OK: _ws = null
	_retry = 3.0

func close() -> void:
	if _ws != null: _ws.close()
	_ws = null
	_set_offline()

func _set_offline() -> void:
	var was := state
	connected = false
	state = "offline"
	changed.emit()
	if was == "playing": message.emit({"t": "lost"})

func send_json(d: Dictionary) -> void:
	if _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_ws.send_text(JSON.stringify(d))

func send_bytes(b: PackedByteArray) -> void:
	if _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_ws.send(b)

func _auth() -> void:
	send_json({"t": "auth", "id": account["id"], "secret": account["secret"], "name": account["name"], "v": version})

func find_match() -> void:
	if state == "idle": send_json({"t": "find"})

func cancel() -> void:
	send_json({"t": "cancel"})

func accept() -> void:
	if state == "found": send_json({"t": "accept", "match": found.get("match")})

func decline() -> void:
	send_json({"t": "decline"})

func leave() -> void:
	send_json({"t": "leave"})
	if state == "playing": state = "idle"

func report(winner: int) -> void:
	send_json({"t": "result", "match": match_id, "winner": winner})

func _process(delta: float) -> void:
	if _ws == null:
		if _retry > 0.0:
			_retry -= delta
			if _retry <= 0.0: open()
		return
	_ws.poll()
	var s := _ws.get_ready_state()
	if s == WebSocketPeer.STATE_CLOSED:
		var kicked := _ws.get_close_code() == 4000
		_ws = null
		_retry = 0.0 if kicked else 3.0
		_set_offline()
		return
	if s != WebSocketPeer.STATE_OPEN: return
	if not connected:
		connected = true
		_auth()
	while _ws != null and _ws.get_available_packet_count() > 0:
		var data := _ws.get_packet()
		if not _ws.was_string_packet():
			packet.emit(data)
			continue
		var m = JSON.parse_string(data.get_string_from_utf8())
		if m is Dictionary: _on_message(m)

func _on_message(m: Dictionary) -> void:
	match str(m.get("t", "")):
		"welcome":
			me = m["me"]
			state = "idle"
		"stats": stats = m
		"queued", "requeue": state = "queued"
		"idle":
			if state != "offline": state = "idle"
		"found":
			state = "found"
			found = m
		"start":
			state = "playing"
			match_id = str(m["match"])
		"rating":
			me = m["me"]
			state = "idle"
		"error": push_warning("Lobby: " + str(m.get("m")))
	message.emit(m)
	changed.emit()
