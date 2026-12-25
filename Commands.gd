class_name Commands
extends RefCounted
# Lớp LỆNH: mọi thao tác của người chơi đi qua run(team, cmd).
# cmd chỉ chứa dữ liệu thuần (chuỗi, số, Vector2) + id → gửi được qua mạng.
# run() trả "" nếu làm được, ngược lại trả câu báo lỗi (có thể rỗng nghĩa: bỏ qua = "ignored").

const IGNORED := "ignored"
static var puppet := false   # true = máy KHÁCH: không tự tính trận, chỉ hiển thị theo host

var game                    # Builder
var _nodes := {}            # id -> Node (lính, nhà, resource)
var _next_id := 1

func reset() -> void:
	_nodes.clear()
	_next_id = 1

func register(node: Node) -> int:
	var id := _next_id
	_next_id += 1
	_nodes[id] = node
	node.set_meta("net_id", id)
	return id

func set_next_id(id: int) -> void:   # máy khách tạo vật mới đúng id của host
	_next_id = id

func id_of(node) -> int:
	return int(node.get_meta("net_id", 0)) if is_instance_valid(node) else 0

func ids_of(nodes: Array) -> Array:
	var out: Array = []
	for n in nodes:
		if is_instance_valid(n): out.append(id_of(n))
	return out

func node_of(id) -> Node:
	var n = _nodes.get(int(id))
	if n == null or not is_instance_valid(n) or n.is_queued_for_deletion(): return null
	return n

func run(team: int, cmd: Dictionary) -> String:
	if game._match_over: return IGNORED
	match str(cmd.get("type", "")):
		"move": return _move(team, cmd)
		"attack": return _attack(team, cmd)
		"gather": return _gather(team, cmd)
		"work": return _work(team, cmd)
		"garrison": return _garrison(team, cmd)
		"place": return _place(team, cmd)
		"train": return _train(team, cmd)
		"cancel": return _cancel(team, cmd)
		"destroy": return _destroy(team, cmd)
		"zone": return _zone(team, cmd)
	return IGNORED

# Lính CÒN SỐNG của đúng phe (id lạ / lính địch bị bỏ qua).
func _units(team: int, cmd: Dictionary, kind := "") -> Array:
	var out: Array = []
	for id in cmd.get("units", []):
		var u = node_of(id)
		if u is Fighter and u.team == team and not u.is_dead() and (kind == "" or u.kind == kind):
			out.append(u)
	return out

func _own_building(team: int, id) -> Building:
	var b = node_of(id)
	if b is Building and b.team == team: return b   # đang xây có hp 0, nhà đã nổ thì node_of đã loại
	return null

# Cả nhóm đi tới quanh điểm theo ĐỘI HÌNH lưới (lệch nhau ~0.9 ô) để ko dồn 1 chỗ.
func _move(team: int, cmd: Dictionary) -> String:
	var units := _units(team, cmd)
	if units.is_empty(): return IGNORED
	var w: Vector2 = cmd["pos"]
	var cols: int = int(ceil(sqrt(float(units.size()))))
	var rows: int = int(ceil(float(units.size()) / cols))
	for i in range(units.size()):
		var off: Vector2 = Vector2(i % cols - (cols - 1) * 0.5, i / cols - (rows - 1) * 0.5) * 0.9 * game.PPU
		units[i].command_move(w + off)
	return ""

# Tấn công / phòng thủ một vùng: mỗi lính một chỗ đứng trong đội hình quanh tâm.
func _zone(team: int, cmd: Dictionary) -> String:
	var mode := str(cmd.get("mode", ""))
	if not mode in ["attack", "defend"] or not cmd.get("pos") is Vector2: return IGNORED
	var units := _units(team, cmd)
	if units.is_empty(): return IGNORED
	var w: Vector2 = cmd["pos"]
	var cols: int = int(ceil(sqrt(float(units.size()))))
	var rows: int = int(ceil(float(units.size()) / cols))
	for i in range(units.size()):
		var off: Vector2 = Vector2(i % cols - (cols - 1) * 0.5, i / cols - (rows - 1) * 0.5) * 0.9 * game.PPU
		units[i].command_zone(mode, w, w + off.limit_length((Fighter.zone_radius(mode) - 1.0) * game.PPU) * Vector2(1.0, Fighter.ZONE_TILT))
	return ""

func _attack(team: int, cmd: Dictionary) -> String:
	var t = node_of(cmd.get("target", 0))
	if not (t is Fighter or t is Building) or t.team == team or (t is Fighter and t.is_dead()): return IGNORED
	var units := _units(team, cmd)
	if units.is_empty(): return IGNORED
	for u in units: u.command_attack(t)
	return ""

func _gather(team: int, cmd: Dictionary) -> String:
	var r = node_of(cmd.get("target", 0))
	if r == null or not r.is_in_group("resource"): return IGNORED
	var units := _units(team, cmd, "Pawn")
	if units.is_empty(): return IGNORED
	for u in units: u.command_gather(r)
	return ""

# Xây tiếp / sửa nhà phe mình.
func _work(team: int, cmd: Dictionary) -> String:
	var b := _own_building(team, cmd.get("target", 0))
	if b == null or not b.needs_work(): return IGNORED
	var units := _units(team, cmd, "Pawn")
	if units.is_empty(): return IGNORED
	for u in units: u.command_build(b)
	return ""

# Cung trèo lên chòi canh (tối đa 2).
func _garrison(team: int, cmd: Dictionary) -> String:
	var b := _own_building(team, cmd.get("target", 0))
	if b == null or b.btype != "tower" or not b.is_built(): return IGNORED
	var archers := _units(team, cmd, "Archer")
	if archers.is_empty(): return IGNORED
	b.garrison = b.garrison.filter(func(a): return is_instance_valid(a) and not a.is_dead())
	for a in archers:
		if b.garrison.size() >= 2: break
		if a in b.garrison: continue
		b.garrison.append(a)
		a.command_garrison(b, b.garrison_slot(b.garrison.size() - 1))
	return ""

func _place(team: int, cmd: Dictionary) -> String:
	var type := str(cmd.get("building", ""))
	if type == "castle" or not game.BUILD_INFO.has(type): return IGNORED
	var info: Dictionary = game.BUILD_INFO[type]
	var cell: Vector2i = cmd["cell"]
	var pawns := _units(team, cmd, "Pawn")
	if pawns.is_empty(): return IGNORED
	if not game._can_build(cell, type): return "Can't build here!"
	if game.team_res[team]["Wood"] < int(info["cost"]): return "Not enough Wood!"
	game.team_res[team]["Wood"] -= int(info["cost"])
	game.refresh_res_hud()
	var b: Building = game.make_building(type, cell, team)
	game._world.add_child(b)
	game._setup_footprint(b, cell, int(info["w"]), int(info["h"]))
	for u in pawns: u.command_build(b)   # nhiều nông dân → nhanh hơn
	return ""

func _train(team: int, cmd: Dictionary) -> String:
	var b := _own_building(team, cmd.get("building", 0))
	var kind := str(cmd.get("kind", ""))
	if b == null or not b.is_built() or not (kind in game.PROD_BY_BUILDING.get(b.btype, [])): return IGNORED
	var info: Dictionary = game.UNIT_INFO[kind]
	if game._unit_count(team) + game._total_queued(team) >= game.team_cap[team]:
		return "Population full! (build more Houses)"
	for k in info["cost"]:
		if game.team_res[team].get(k, 0) < int(info["cost"][k]):
			return "Not enough %s!" % str(game.RES_VN.get(k, k))
	for k in info["cost"]:
		game.team_res[team][k] -= int(info["cost"][k])
	game.refresh_res_hud()
	b.enqueue(kind, float(info["time"]))
	return ""

func _cancel(team: int, cmd: Dictionary) -> String:
	var b := _own_building(team, cmd.get("building", 0))
	var kind := str(cmd.get("kind", ""))
	if b == null or not game.UNIT_INFO.has(kind) or not b.cancel_one(kind): return IGNORED
	var cost: Dictionary = game.UNIT_INFO[kind]["cost"]
	for k in cost:
		game.team_res[team][k] = game.team_res[team].get(k, 0) + int(cost[k])   # hủy 1 → TRẢ resource
	game.refresh_res_hud()
	return ""

# Phá nhà mình: đang xây → HOÀN gỗ; rồi cho nổ (nhả ô đi được).
func _destroy(team: int, cmd: Dictionary) -> String:
	var b := _own_building(team, cmd.get("building", 0))
	if b == null or b.btype == "castle": return IGNORED
	if not b.is_built():
		game.team_res[team]["Wood"] += int(game.BUILD_INFO[b.btype]["cost"])
		game.refresh_res_hud()
	b.demolished = true
	b.take_damage(b.max_hp * 2.0)
	return ""
