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
# rớt mạng giữa trận: nhớ trận để vào lại
const PING_EVERY := 3.0
const SILENT_AFTER := 10.0
const GIVE_UP := 75.0
var resume_id := ""        # trận đang chờ vào lại ("" = không)
var _resume_t := 0.0
var _left := ""            # trận mình chủ động bỏ (không vào lại)
var _ping_t := 0.0
var _rx_t := 0.0           # bao lâu rồi không nghe gì từ server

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
	_rx_t = 0.0

func close() -> void:
	if _ws != null: _ws.close()
	_ws = null
	_set_offline()

func _set_offline() -> void:
	var was := state
	connected = false
	state = "offline"
	changed.emit()
	if was == "playing" and resume_id == "":
		resume_id = match_id
		_resume_t = 0.0
		message.emit({"t": "net_down"})

func send_json(d: Dictionary) -> void:
	if _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_ws.send_text(JSON.stringify(d))

func send_bytes(b: PackedByteArray) -> void:
	if _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_ws.send(b)

func _auth() -> void:
	send_json({"t": "auth", "id": account["id"], "secret": account["secret"], "name": account["name"], "v": version, "rc": 1, "match": resume_id})

func find_match() -> void:
	if state == "idle": send_json({"t": "find"})

func cancel() -> void:
	send_json({"t": "cancel"})

func accept() -> void:
	if state == "found": send_json({"t": "accept", "match": found.get("match")})

func decline() -> void:
	send_json({"t": "decline"})

func leave() -> void:
	_left = resume_id if resume_id != "" else match_id
	resume_id = ""
	send_json({"t": "leave"})
	if state == "playing": state = "idle"

func report(winner: int) -> void:
	send_json({"t": "result", "match": match_id, "winner": winner})

func _process(delta: float) -> void:
	var real := delta / maxf(Engine.time_scale, 0.001)
	if resume_id != "":
		_resume_t += real
		if _resume_t > GIVE_UP:      # quá hạn: coi như mất trận
			resume_id = ""
			message.emit({"t": "lost"})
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
		if kicked and resume_id != "":
			resume_id = ""
			message.emit({"t": "lost"})
		return
	_rx_t += minf(real, 1.0)      # app ngủ dậy không tính cả quãng ngủ
	if _rx_t > SILENT_AFTER:      # đường truyền chết mà socket chưa biết → bỏ, nối lại
		_ws.close()
		_ws = null
		_retry = 1.0
		_set_offline()
		return
	if s != WebSocketPeer.STATE_OPEN: return
	if not connected:
		connected = true
		_auth()
	_ping_t -= real
	if _ping_t <= 0.0:
		_ping_t = PING_EVERY
		send_json({"t": "ping"})
	while _ws != null and _ws.get_available_packet_count() > 0:
		var data := _ws.get_packet()
		_rx_t = 0.0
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
			resume_id = ""
		"gone":
			resume_id = ""
		"rejoin":
			if str(m["match"]) == _left:
				send_json({"t": "leave"})
				return
			state = "playing"
			match_id = str(m["match"])
			resume_id = ""
		"error": push_warning("Lobby: " + str(m.get("m")))
	message.emit(m)
	changed.emit()
