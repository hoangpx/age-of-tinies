class_name NetSync
extends Node
# Đồng bộ 1v1: máy HOST (Xanh) tính toàn bộ trận; máy KHÁCH (Đỏ) gửi lệnh và hiển thị.
# Gói tin = var_to_bytes(Dictionary) qua WebSocket (không nhận object).
#   khách → host : {t:"hello"} (vào lại) | {t:"cmd", c}
#   host → khách : {t:"resync", spawned} sau khi có người vào lại
#   host → khách : {t:"start", map} | {t:"snap", ...} | {t:"msg", m} | {t:"reject", m}

const SNAP_DT := 0.1
# tiếng mà máy khách tự phát được (theo diễn biến) hoặc tiếng của UI → không chuyển tiếp
const LOCAL_SFX := ["explode", "death", "fire", "build_done", "coin", "click", "victory", "defeat"]

var game                        # Builder
var link: Online
var is_host := false
var started := false            # đã vào trận (đã dựng map chung)
var _snap_t := 0.0
var _events: Array = []
var _map := 0

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS   # menu Settings pause cây → mạng vẫn chạy

# Sảnh báo trận bắt đầu. side 0 = host.
func begin(online: Online, side: int) -> void:
	link = online
	is_host = side == 0
	link.packet.connect(_on_bytes)
	if is_host:
		var map: int = game._gen_count
		_map = map
		_send({"t": "start", "map": map})
		game.start_online(map, 0)
		_events.clear()
		started = true

func send_final() -> void:
	if started: _send(snapshot())

func hello() -> void:          # máy khách: xin lại trạng thái
	_send({"t": "hello"})

func resync() -> void:         # máy tính trận: gửi lại những gì máy kia có thể đã lỡ
	if not is_host or not started: return
	_send({"t": "resync", "spawned": game._spawned})
	_send(snapshot())

func shutdown() -> void:
	started = false
	if link != null and link.packet.is_connected(_on_bytes): link.packet.disconnect(_on_bytes)

func _send(d: Dictionary) -> void:
	link.send_bytes(var_to_bytes(d))

func send_cmd(cmd: Dictionary) -> void:
	_send({"t": "cmd", "c": cmd})

func event(e: Array) -> void:   # host: việc chỉ để hiển thị, gửi kèm snapshot kế tiếp
	if is_host and started: _events.append(e)

func _process(delta: float) -> void:
	if not is_host or not started: return
	_snap_t -= delta / maxf(Engine.time_scale, 0.001)   # 10 lần mỗi giây THẬT
	if _snap_t <= 0.0:
		_snap_t = SNAP_DT
		_send(snapshot())

func _on_bytes(bytes: PackedByteArray) -> void:
	var d = bytes_to_var(bytes)
	if not d is Dictionary: return
	var t := str(d.get("t", ""))
	if is_host:
		if t == "hello" and started:
			_send({"t": "start", "map": _map})
			resync()
		elif t == "cmd" and started and not game.net_hold and d.get("c") is Dictionary:
			var err: String = game.cmds.run(1, d["c"])
			if err != "" and err != Commands.IGNORED: _send({"t": "msg", "m": err})
	else:
		match t:
			"start":
				if not started:
					game.start_online(int(d["map"]), 1)
					started = true
			"resync":
				if started:
					for e in d["spawned"]:
						if game.cmds.node_of(e[0]) == null:
							game.cmds.set_next_id(e[0])
							game.spawn_resource(e[1], e[2])
			"snap":
				if started: apply(d)
			"msg": game._show_msg(str(d["m"]))

# ---------- HOST: chụp trạng thái ----------
func snapshot() -> Dictionary:
	var cmds: Commands = game.cmds
	var fighters: Array = []
	for f in get_tree().get_nodes_in_group("fighter"):
		if f.is_queued_for_deletion() or f.is_dead(): continue
		fighters.append([cmds.id_of(f), f.team, f.kind, f.position, f.hp, f._spr.animation, f._spr.flip_h, f.z_index, f._spr.position.y, f.task()])
	var buildings: Array = []
	for b in get_tree().get_nodes_in_group("building"):
		if b.is_queued_for_deletion(): continue
		buildings.append([cmds.id_of(b), b.team, b.btype, b.cell, b.hp, b.built, b.queue, b.prod_t, b.prod_total])
	var resources := PackedInt32Array()
	var sheep: Array = []
	for r in get_tree().get_nodes_in_group("resource"):
		if r.is_queued_for_deletion(): continue
		resources.append(cmds.id_of(r))
		if r is Sheep: sheep.append([cmds.id_of(r), r.position, r._spr.animation, r._spr.flip_h])
	var ev := _events
	_events = []
	return {"t": "snap", "f": fighters, "b": buildings, "r": resources, "s": sheep, "ev": ev,
		"res": game.team_res[1], "cap": game.team_cap[1], "time": game._match_t, "winner": game._winner, "stats": game.stats}

# ---------- KHÁCH: áp trạng thái ----------
func apply(d: Dictionary) -> void:
	var cmds: Commands = game.cmds
	game.team_res[1] = d["res"]
	game.team_cap[1] = d["cap"]
	game._match_t = d["time"]
	game.stats = d["stats"]
	# tài nguyên mới mọc phải tạo trước khi so danh sách còn sống
	for e in d["ev"]:
		if e[0] == "res" and cmds.node_of(e[1]) == null:
			cmds.set_next_id(e[1])
			game.spawn_resource(e[2], e[3])
	var seen := {}
	for row in d["b"]:
		var id: int = row[0]
		seen[id] = true
		var b = cmds.node_of(id)
		if b == null:
			cmds.set_next_id(id)
			b = game.make_building(row[2], row[3], row[1], false)
			game._world.add_child(b)
			var info: Dictionary = game.BUILD_INFO[row[2]]
			game._setup_footprint(b, row[3], int(info["w"]), int(info["h"]))
		b.apply_net(row[4], row[5], row[6], row[7], row[8])
	for b in get_tree().get_nodes_in_group("building"):
		if not b.is_queued_for_deletion() and not seen.has(cmds.id_of(b)):
			b.remove_from_group("building")
			b._destroy()
	seen.clear()
	for row in d["f"]:
		var id: int = row[0]
		seen[id] = true
		var f = cmds.node_of(id)
		if f == null:
			cmds.set_next_id(id)
			f = game._make_fighter(game._world, row[1], game.TEAM_COLOR[row[1]], row[2], Vector2i.ZERO)
			f.position = row[3]
		f.apply_net(row[3], row[4], row[5], row[6], row[7], row[8])
		f._net_task = row[9]
	for f in get_tree().get_nodes_in_group("fighter"):
		if not f.is_queued_for_deletion() and not seen.has(cmds.id_of(f)):
			f._die()
	var alive := {}
	for id in d["r"]: alive[id] = true
	for r in get_tree().get_nodes_in_group("resource"):
		if r.is_queued_for_deletion() or alive.has(cmds.id_of(r)): continue
		ResNode.spawn_dust(r.get_parent(), r.global_position)
		if r is ResNode and r.res_kind == "wood": r._to_stump()
		else:
			r.remove_from_group("resource")
			if r is ResNode: r._remove()
			else: r.queue_free()
	for row in d["s"]:
		var s = cmds.node_of(row[0])
		if s is Sheep: s.apply_net(row[1], row[2], row[3])
	for e in d["ev"]: _play(e)
	game.refresh_res_hud()
	game._update_unit_hud()
	if int(d["winner"]) >= 0 and not game._match_over:
		game.finish_match(int(d["winner"]))

func _play(e: Array) -> void:
	var cmds: Commands = game.cmds
	match e[0]:
		"sfx": game.play_sfx(e[1], e[2])
		"arrow":
			var from = cmds.node_of(e[1])
			var to = cmds.node_of(e[2])
			if from == null or to == null: return
			if from is Fighter:
				from._spr.frame = 0
				from._spr.play()
				from._shoot(to)
			else: from._tower_shoot(to)
		"heal":
			var f = cmds.node_of(e[1])
			if f != null: f._spawn_heal_fx(f)
		"hit":
			var r = cmds.node_of(e[1])
			if r != null: r.hit(e[2])
		"build": game.float_build_icon(e[1])
		"gain":
			if e[1] == game.local_team:
				game.float_gain(e[2], e[3])
				game.play_sfx("coin", e[2])
