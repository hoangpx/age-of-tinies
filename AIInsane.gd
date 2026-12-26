extends RefCounted
# Máy mức Insane. Khác Hard ở 4 điểm: mở đầu tham lam không kẹt chỗ ở, đâm xong lùi khỏi tầm giáo,
# tụ quân trước castle khi giữ nhà (nông dân phụ đánh + sửa castle), đi xa theo bản đồ loang sẵn.
# Chỉ dùng LỆNH như người chơi. Số đo và thử nghiệm: arena/notes_I.md

var game
var vis                        # tầm nhìn (sương mù)
var team := 1
var level := 2
var submit: Callable

var _t := 0.0
var _vol := {}
var _trap_t := 0.0
var _need_bow := false    # castle địch bị bịt hai hông → phải có cung
var _def_t := -99.0       # lần cuối phải giữ nhà
var _fields := {}         # "foe"/"home" -> {ô: số bước tới castle}
var _fq := {}             # loang dở: tên -> [dict, hàng đợi, đầu]
var _field_at := {}
var _wp := {}
var _militia := {}
var _eco_at := 0.0
var _order := {}          # id -> [khóa lệnh, mốc giờ]
var _push := false
var _hurt := {}
var _spots_bad := {}
var rng := RandomNumberGenerator.new()
var _depot = null
var _depot_at := 0.0
var _job := {}
var _site_prog := {}
var _bad_cells: Array = []
var game_home := Vector2.ZERO
var foe_fighters: Array = []
var _res_bad := {}

const PPU := 64.0
const POWER := {"Pawn": 0.25, "Warrior": 0.7, "Lancer": 1.5, "Archer": 0.8, "Monk": 1.2}

# tham số chỉnh
var P := {
	"pawns": 24,          # số nông dân tối đa
	"barracks": [7, 11, 17, 20],   # mốc nông dân để dựng nhà lính thứ 1,2,3...
	"monk": [15],
	"monk_ratio": 0.18,
	"tower": 0,
	"max_house": 14,
	"guard_r": 22.0,
	"pawn_r": 9.0,
	"anchor_x": 2.0,
	"big_k": 0.5,
	"hold_r": 8.0,
	"pawn_k": 0.7,
	"fixers": 6,
	"hit_first": true,
	"pull": 0.45,
	"pull_r": 8.0,
	"monk_back": 1.5,
	"monk_flee": 2.2,
	"guard_k": 1.1,
	"sticky": 1.5,
	"float_m": 20,
	"need_busy": true,
	"free_a": 2,
	"free_b": 5,
	"pawn_hold": 14,
	"meat_res": 15,
	"depot_far": 9.0,
	"depot_min": 2.5,
	"push_min": 14,
	"push_ratio": 1.3,
	# kinh tế nhanh
	"gather_k": 0.65,     # chừng này phần quân tới nơi mới xông vào
	"conv": 60,           # kho dư chừng này lúc đầy dân số → cho bớt nông dân đi đánh, nhường chỗ cho lính
	"keep": 14,
	"wall": 25.0,
	"siege_k": 0.5,
	"calm": 0.3,          # nhịp khi chưa chạm địch
	"dt": 0.1,             # nhịp điều quân (kinh tế vẫn 0.4 giây)
	"dance": 1.0,         # lính còn dưới tỉ lệ máu này: đâm xong lùi khỏi tầm giáo trong lúc chờ nhịp
	"dance_cd": 0.2,
	"dance_r": 2,
	"cdw": 1.0,           # giáo địch còn lâu mới đâm được thì bớt sợ
	"vol": true,          # chia hỏa lực: đứa nào đã đủ nhát để chết thì thôi
	"boom": true,
	"b1": 13,             # số nông dân thì dựng nhà lính đầu (sớm hơn nếu địch đã có quân)
	"b1_react": 9,        # địch có nhà lính/quân: dựng ngay khi có chừng này nông dân
	"look0": 3,
	"dep_np": 18,          # đủ chừng này nông dân mới xây thêm nhà chỉ để làm kho
	"b2_np": 11,
	"look": 5,            # còn trống ít hơn chừng này chỗ ở thì xây nhà dân
	"train_max": 6,
	"sites": 2,
	"gw": 25,
	"gm": 65,
	"far_pen": 1.0,
}

func setup(g, t: int, lv := 2) -> void:
	game = g; team = t; level = lv
	rng.seed = 517 + t * 37
	submit = func(cmd): return game.cmds.run(team, cmd)

func tick(delta: float) -> void:
	_t -= delta
	if _t > 0.0 or game._match_over: return
	var s := _sense()
	_t = P.calm
	if s.castle == null: return
	if _contact(s): _t = P.dt
	for id in _militia.keys():
		var p = game.cmds.node_of(id)
		if p == null or p.is_dead(): _militia.erase(id)
		else: s.pawns.erase(p); s.militia.append(p)
	vis.scout(s, submit)
	if game._match_t >= _eco_at:
		_eco_at = game._match_t + 0.4
		_economy(s)
		_free_trapped(s)
	_spread("foe", s.foe_castle)
	_spread("home", s.castle)
	_military(s)

# Có quân hai bên ở gần nhau không? (chỉ khi đó mới cần điều quân từng nhịp ngắn)
func _contact(s: Dictionary) -> bool:
	for f in s.foe_army:
		for u in s.army:
			if f.position.distance_squared_to(u.position) < 64.0 * PPU * PPU: return true
	return false

# ---------- nhìn tình hình ----------
func _sense() -> Dictionary:
	if vis == null: vis = load("res://AIVision.gd").new(game, team)
	vis.update()
	var s := {"castle": null, "foe_castle": null, "pawns": [], "army": [], "militia": [], "foes": [], "foe_army": [], "foe_pawns": [],
		"built": {}, "sites": [], "mine": [], "foe_blds": [], "queued": 0, "queued_kind": {}, "res": [], "depots": []}
	for f in game.get_tree().get_nodes_in_group("fighter"):
		if f.is_queued_for_deletion() or f.is_dead(): continue
		if f.team == team:
			if f.kind == "Pawn": s.pawns.append(f)
			else: s.army.append(f)
		elif vis.lit(f.position):
			vis.note_enemy(f)
			s.foes.append(f)
			if f.kind == "Pawn": s.foe_pawns.append(f)
			else: s.foe_army.append(f)
	for b in vis.enemy_buildings():
		s.foe_blds.append(b)
		if b.btype == "castle": s.foe_castle = b
	for b in game.get_tree().get_nodes_in_group("building"):
		if b.is_queued_for_deletion() or b.team != team: continue
		s.mine.append(b)
		if b.btype == "castle": s.castle = b
		if b.built:
			if not s.built.has(b.btype): s.built[b.btype] = []
			s.built[b.btype].append(b)
			if b.btype == "castle" or b.btype == "house": s.depots.append(b.position)
			for it in b.queue:
				s.queued += 1
				s.queued_kind[it["kind"]] = s.queued_kind.get(it["kind"], 0) + 1
		else:
			s.sites.append(b)
	for r in game.get_tree().get_nodes_in_group("resource"):
		if not r.is_queued_for_deletion() and vis.knows_resource(r): s.res.append(r)
	# luật mới: phải phá hết nhà. Mất castle thì lấy nhà khác làm chỗ về; castle địch đổ thì nhắm nhà còn lại
	if s.castle == null:
		for b in s.mine:
			if b.built: s.castle = b; break
	if s.foe_castle == null and s.castle != null:
		var bd := INF
		for b in s.foe_blds:
			var d: float = b.position.distance_squared_to(s.castle.position)
			if d < bd: bd = d; s.foe_castle = b
	return s

func _count(s: Dictionary, type: String) -> int:
	var n: int = s.built.get(type, []).size()
	for b in s.sites:
		if b.btype == type: n += 1
	return n

func _res(k: String) -> int: return int(game.team_res[team].get(k, 0))

func _afford(cost: Dictionary) -> bool:
	for k in cost:
		if _res(k) < int(cost[k]): return false
	return true

func _do(cmd: Dictionary) -> void:
	submit.call(cmd)

func _id(n) -> int: return game.cmds.id_of(n)

func _command(u, key: String, cmd: Dictionary, again := 4.0) -> void:
	var id := _id(u)
	var o = _order.get(id)
	var now: float = game._match_t
	if o != null and o[0] == key and (now - o[1] < again or u.task()[0] != "idle"): return
	_order[id] = [key, now]
	cmd["units"] = [id]
	_do(cmd)

func _attack(u, target) -> void:
	_command(u, "a%d" % _id(target), {"type": "attack", "target": _id(target)}, 3.0)

func _go(u, pos: Vector2, key := "m", slack := 1.5) -> void:
	if u.position.distance_to(pos) < slack * PPU: return
	_command(u, "%s%d,%d" % [key, int(pos.x / 128), int(pos.y / 128)], {"type": "move", "pos": pos})

func _halt(u) -> void:    # đứng lại (để Monk bắt đầu hồi máu)
	if u.task()[0] == "idle": return
	_order.erase(_id(u))
	_do({"type": "move", "pos": u.position, "units": [_id(u)]})

# ---------- đường đi xa ----------
# Tìm đường của lính bỏ cuộc khi quá xa → tự loang bản đồ một lần rồi ra lệnh đi từng chặng.
func _spread(name: String, castle) -> void:
	if castle == null: return
	if not _fq.has(name):
		if _fields.has(name) and game._match_t < _field_at.get(name, 0.0): return
		var d := {}; var q: Array = []
		for dx in range(-4, 5):
			for dy in range(-4, 4):
				var c: Vector2i = castle.cell + Vector2i(dx, dy)
				if game.hmap.walkable.get(c, false) and (absi(dx) <= 3 and dy <= 1): d[c] = 0; q.append(c)
		_fq[name] = [d, q, 0]
	var st: Array = _fq[name]
	var d: Dictionary = st[0]; var q: Array = st[1]; var h: int = st[2]
	var n := 0
	while h < q.size() and n < 500:
		var c: Vector2i = q[h]; h += 1; n += 1
		var v: int = d[c] + 1
		for o in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1)]:
			var nb: Vector2i = c + o
			if d.has(nb) or not game.hmap.step_ok(nb, c): continue
			if o.x != 0 and o.y != 0 and not (game.hmap.step_ok(nb, Vector2i(c.x, nb.y)) and game.hmap.step_ok(nb, Vector2i(nb.x, c.y))): continue
			d[nb] = v; q.append(nb)
	st[2] = h
	if h >= q.size():
		_fields[name] = d; _field_at[name] = game._match_t + 25.0
		_fq.erase(name)

func _steps(name: String, pos: Vector2) -> float:
	var d = _fields.get(name)
	if d == null: return -1.0
	var c: Vector2i = game.hmap.cell_of(pos)
	var v := 99999
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			v = mini(v, d.get(c + Vector2i(dx, dy), 99999))
	return float(v)

# Đi về phía castle (địch hoặc nhà) theo bản đồ đã loang. false = không biết đường.
func _travel(u, name: String) -> bool:
	var d = _fields.get(name)
	if d == null: return false
	var id := _id(u)
	var w = _wp.get(id)
	if w != null and w[0] == name and u.task()[0] == "move" and u.position.distance_to(w[1]) > 3.0 * PPU: return true
	var c: Vector2i = game.hmap.cell_of(u.position)
	if not d.has(c):
		var bv := 99999; var bc := c
		for dx in range(-2, 3):
			for dy in range(-2, 3):
				var v: int = d.get(c + Vector2i(dx, dy), 99999)
				if v < bv: bv = v; bc = c + Vector2i(dx, dy)
		if bv == 99999: return false
		c = bc
	for i in 12:
		var bn := c
		for o in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1)]:
			var nb: Vector2i = c + o
			if d.get(nb, 99999) < d[bn] and game.hmap.step_ok(c, nb): bn = nb
		if bn == c: break
		c = bn
	var at: Vector2 = game.hmap.center(c)
	_wp[id] = [name, at]
	_order.erase(id)
	_do({"type": "move", "pos": at, "units": [id]})
	return true

# Về nhà: xa thì đi từng chặng, gần thì tới đúng chỗ.
func _return(u, pos: Vector2, key: String) -> void:
	if u.position.distance_to(pos) > 14.0 * PPU and _travel(u, "home"): return
	_go(u, pos, key)

# ---------- kinh tế ----------
func _economy(s: Dictionary) -> void:
	var cap: int = game.team_cap[team]
	var pop: int = s.pawns.size() + s.army.size() + s.militia.size() + s.queued
	var pawns_total: int = s.pawns.size() + s.queued_kind.get("Pawn", 0)
	var goal: int = P.pawns
	if P.conv > 0 and cap >= 50 and pop >= 47 and _push and _res("Meat") >= P.conv and _res("Gold") >= P.conv and s.pawns.size() > P.keep:
		var l: Array = s.pawns.filter(func(p): return not p.ai_carrying() and p.task()[0] != "build")
		for p in l.slice(0, s.pawns.size() - P.keep): _militia[_id(p)] = true
	if not _militia.is_empty():
		goal = P.keep
		if _res("Meat") < P.conv / 3 or _res("Gold") < P.conv / 3: goal = P.pawns
	# nông dân
	var makers: int = s.built.get("barracks", []).size()
	var trainers: Array = s.built.get("castle", []) + s.built.get("house", [])
	var training_pawns := 0
	for b in trainers: training_pawns += b.queue.size()
	for b in trainers:
		if pawns_total >= goal or pop >= cap: break
		if pawns_total >= P.pawn_hold and _count(s, "barracks") == 0: break
		if training_pawns >= (P.train_max if P.boom else 4): break
		if b.queue.size() > 0 or _res("Meat") < 5: continue
		# đã có nhà lính và đủ kha khá nông dân: chừa thịt cho lính
		if pawns_total >= 13 and makers > 0 and s.army.size() < pawns_total * 0.6 and _res("Meat") < P.meat_res: break
		_do({"type": "train", "building": _id(b), "kind": "Pawn"})
		pawns_total += 1; pop += 1; training_pawns += 1

	_train_army(s, pop)
	var want := _plan_build(s)
	_workers(s, want)

func _plan_build(s: Dictionary) -> String:
	var cap: int = game.team_cap[team]
	var pop: int = s.pawns.size() + s.army.size() + s.militia.size() + s.queued
	var np: int = s.pawns.size()
	# công trường không nhúc nhích lâu (thợ không tới được) → hủy, lấy lại gỗ, đừng đặt chỗ đó nữa
	for b in s.sites.duplicate():
		var id := _id(b)
		var m = _site_prog.get(id)
		if m == null or b.hp > m[0] + 0.5: _site_prog[id] = [b.hp, game._match_t]
		elif game._match_t - m[1] > 45.0 and _foes_near(s, b.position, 6.0).is_empty():
			_bad_cells.append(b.cell)
			_do({"type": "destroy", "building": id})
			s.sites.erase(b); s.mine.erase(b)
			_depot_at = 0.0
	var want := ""
	var house_sites := 0
	for b in s.sites:
		if b.btype == "house": house_sites += 1
	var other_sites: int = s.sites.size() - house_sites
	var max_house := 2 if np >= 14 else 1
	var nb := _count(s, "barracks")
	var nm := _count(s, "monk")
	var idle_barracks := 0
	for b in s.built.get("barracks", []):
		if b.queue.is_empty(): idle_barracks += 1
	var floating: bool = _res("Meat") >= P.float_m and _res("Gold") >= P.float_m and (idle_barracks == 0 or not P.need_busy)
	if P.boom:
		return _plan_boom(s, cap, pop, np, nb, nm, house_sites, other_sites, floating)
	if nb == 0 and np >= P.barracks[0]: want = "barracks"
	elif cap < 50 and cap - pop <= (P.free_a if np < 12 else P.free_b) and house_sites < max_house: want = "house"
	elif other_sites < 2 and nb >= 1 and nb < P.barracks.size() and np >= P.barracks[nb] and (nb < 2 or floating): want = "barracks"
	elif other_sites < 2 and nm < P.monk.size() and np >= P.monk[nm] and nb >= 2 and s.army.size() >= 3 + nm * 8: want = "monk"
	elif house_sites == 0 and np >= 9 and _count(s, "house") < P.max_house and _res("Wood") >= 10 and _depot_spot(s) != null:
		want = "house"
	elif other_sites == 0 and _count(s, "tower") < P.tower and np >= 16: want = "tower"
	if want != "":
		var cost: int = game.BUILD_INFO[want]["cost"]
		if _res("Wood") >= cost: _build(s, want)
	return want

# Mở đầu tham lam: không bao giờ kẹt chỗ ở, nhà dân nào cũng đặt sát tài nguyên.
func _plan_boom(s: Dictionary, cap: int, pop: int, np: int, nb: int, nm: int, house_sites: int, other_sites: int, floating: bool) -> String:
	var foe_mil: bool = not s.foe_army.is_empty()
	for b in s.foe_blds:
		if b.btype == "barracks" or b.btype == "archer": foe_mil = true
	var first: int = P.b1_react if foe_mil else P.b1
	var room: int = cap + house_sites * 5 - pop
	var look: int = 2 if np < 8 else (P.look0 if np < 15 else P.look)
	var wants: Array = []
	if cap + house_sites * 5 < 50 and room <= look and house_sites < P.sites: wants.append("house")
	if nb == 0 and np >= first: wants.append("barracks")
	elif _need_bow and _count(s, "archer") == 0: wants.append("archer")
	elif other_sites < 2 and nb >= 1 and nb < P.barracks.size() and np >= (P.b2_np if nb == 1 else P.barracks[nb]) and (nb < 2 or floating): wants.append("barracks")
	elif other_sites < 2 and nm < P.monk.size() and np >= P.monk[nm] and nb >= 2 and s.army.size() >= 3 + nm * 8: wants.append("monk")
	elif house_sites == 0 and np >= P.dep_np and _count(s, "house") < P.max_house and _res("Wood") >= 10 and _depot_spot(s) != null: wants.append("house")
	elif other_sites == 0 and _count(s, "tower") < P.tower and np >= 16: wants.append("tower")
	if wants.is_empty(): return ""
	var want: String = wants[0]
	if _res("Wood") >= int(game.BUILD_INFO[want]["cost"]): _build(s, want)
	return want

# Chỗ đặt nhà dân tiết kiệm được nhiều đường đi nhất cho thợ.
func _house_spot(s: Dictionary):
	var nodes: Array = []
	var early: bool = s.pawns.size() < 12
	for r in s.res:
		var p: Vector2 = r.global_position
		var far: float = p.distance_to(s.castle.position) / PPU
		if far > 30.0 or _enemy_side(s, p): continue
		var danger := false
		for f in s.foe_army:
			if f.position.distance_squared_to(p) < 100.0 * PPU * PPU: danger = true; break
		if danger: continue
		var w: float = {"Knife": 3.0, "Axe": 1.0, "Pickaxe": 0.4 if early else 1.2}.get(str(r.get_meta("tool", "")), 0.0)
		nodes.append([p, w, minf(_near_depot(s, p), 12.0), far])
	var best = null; var bs := 4.0
	for a in nodes:
		if a[2] < 4.0: continue
		var near: Array = nodes.filter(func(o): return a[0].distance_squared_to(o[0]) < 64.0 * PPU * PPU)
		var base: Vector2i = game.hmap.cell_of(a[0])
		for off in [Vector2i(0, 3), Vector2i(2, 2), Vector2i(-2, 2), Vector2i(3, 0), Vector2i(-3, 0), Vector2i(0, -2), Vector2i(3, 3), Vector2i(-3, 3)]:
			var c: Vector2i = base + off
			var at := Vector2(c.x + 0.5, c.y + 0.5) * PPU
			var sc: float = -a[3] * P.far_pen
			for o in near: sc += o[1] * maxf(0.0, o[2] - maxf(1.5, at.distance_to(o[0]) / PPU))
			if sc > bs and _spot_ok(s, c, "house") and _open_after(c, "house"): bs = sc; best = c
	return best

func _near_depot(s: Dictionary, pos: Vector2) -> float:
	var d := INF
	for p in s.depots: d = minf(d, pos.distance_to(p))
	for b in s.sites:
		if b.btype == "house": d = minf(d, pos.distance_to(b.position))
	return d / PPU

func _enemy_side(s: Dictionary, p: Vector2) -> bool:
	var foe: Vector2 = s.foe_castle.position if s.foe_castle != null else vis.guess(s.castle.position)
	return p.distance_to(s.castle.position) > p.distance_to(foe) * 0.9

func _spot_ok(s: Dictionary, cc: Vector2i, type: String) -> bool:
	if not game._can_build(cc, type): return false
	for bc in _bad_cells:
		if absi(bc.x - cc.x) <= 3 and absi(bc.y - cc.y) <= 3: return false
	for b in s.mine:
		var gap := 5 if b.btype == "castle" else 4
		if absi(b.cell.x - cc.x) < gap and absi(b.cell.y - cc.y) < 4: return false
	# không đặt nhà ngay chỗ địch đang đứng (đặt nhà sẽ xô lính ra)
	var at := Vector2(cc.x + 0.5, cc.y + 0.5) * PPU
	for f in s.foes:
		if f.position.distance_squared_to(at) < 36.0 * PPU * PPU: return false
	# đừng đè lên cừu (đặt nhà là xóa mất thịt)
	var foot := 0 if (type == "house" or type == "tower") else 1
	for r in s.res:
		if str(r.get_meta("tool", "")) != "Knife": continue
		var rc: Vector2i = game.hmap.cell_of(r.global_position)
		if rc.y <= cc.y + 1 and rc.y > cc.y - 4 and absi(rc.x - cc.x) <= foot + 1: return false
	return true

# Đặt nhà ở đây có bịt kín lối đi quanh nó không? (lính ra lò mà bị nhốt thì coi như mất)
func _open_after(cc: Vector2i, type: String) -> bool:
	var info: Dictionary = game.BUILD_INFO[type]
	var foot: int = maxi(0, int((float(info["w"]) / PPU - 1.0) / 2.0))
	var rows: int = clampi(int(float(info["h"]) / PPU) - 1, 1, 3)
	var ring: Array = []
	for dy in range(-rows, 2):
		for dx in range(-foot - 1, foot + 2):
			var c := cc + Vector2i(dx, dy)
			if (absi(dx) == foot + 1 or dy == -rows or dy == 1) and game.hmap.walkable.get(c, false): ring.append(c)
	if ring.is_empty(): return false
	var front := cc + Vector2i(0, 1)      # cửa phía nam phải thoáng
	if not game.hmap.walkable.get(front, false): return false
	var home = _fields.get("home")
	if home != null and not home.has(front): return false
	var seen := {front: true}
	var q: Array = [front]; var h := 0; var edge := false
	while h < q.size():
		var c: Vector2i = q[h]; h += 1
		for o in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var nb: Vector2i = c + o
			if seen.has(nb): continue
			var rel := nb - cc
			if absi(rel.x) <= foot and rel.y <= 0 and rel.y > -rows: continue
			if absi(rel.x) > 9 or absi(rel.y) > 9: edge = true; continue
			if not game.hmap.step_ok(c, nb): continue
			seen[nb] = true; q.append(nb)
	if not edge: return false
	for c in ring:
		if not seen.has(c): return false
	return true

# Lính bị nhốt (cây mọc bịt lối...) → tự phá căn nhà gần nhất để mở đường.
func _free_trapped(s: Dictionary) -> void:
	if not _fields.has("home"): return
	var stuck: Array = []
	for u in s.army:
		if u.task()[0] != "attack" and _steps("home", u.position) >= 9999.0: stuck.append(u)
	if stuck.size() < 2: _trap_t = game._match_t; return
	if game._match_t - _trap_t < 30.0: return
	_trap_t = game._match_t
	var b = _nearest(s.mine.filter(func(x): return x.btype != "castle"), stuck[0].position)
	if b != null and s.mine.size() > 1:
		_bad_cells.append(b.cell)
		_do({"type": "destroy", "building": _id(b)})
		_field_at["home"] = 0.0; _field_at["foe"] = 0.0

# Chỗ đặt nhà dân làm KHO gần đám cừu/vàng ở xa (null nếu không đáng).
func _depot_spot(s: Dictionary):
	if game._match_t < _depot_at: return _depot
	_depot_at = game._match_t + 5.0
	_depot = null
	var far: Array = []
	for r in s.res:
		var tool := str(r.get_meta("tool", ""))
		var p: Vector2 = r.global_position
		if _enemy_side(s, p) or p.distance_to(s.castle.position) > 40.0 * PPU: continue
		if _near_depot(s, p) < P.depot_far: continue
		var danger := false
		for f in s.foe_army:
			if f.position.distance_squared_to(p) < 100.0 * PPU * PPU: danger = true; break
		if not danger: far.append([p, 2.0 if tool == "Knife" else (1.0 if tool == "Pickaxe" else 0.6)])
	var best_score: float = P.depot_min
	for c in far:
		var score := 0.0
		for o in far:
			var d: float = c[0].distance_to(o[0]) / PPU
			if d < 7.0: score += o[1] * (1.0 - d / 10.0)
		score -= c[0].distance_to(s.castle.position) / PPU * 0.03
		if score <= best_score: continue
		var base: Vector2i = game.hmap.cell_of(c[0])
		for off in [Vector2i(0, 3), Vector2i(2, 2), Vector2i(-2, 2), Vector2i(2, 0), Vector2i(-2, 0), Vector2i(0, -2), Vector2i(3, 3), Vector2i(-3, 3)]:
			if _spot_ok(s, base + off, "house"):
				best_score = score; _depot = base + off
				break
	return _depot

func _build(s: Dictionary, type: String) -> void:
	if game._match_t < _spots_bad.get(type, 0.0): return
	var c: Vector2i = s.castle.cell
	var front := 1 if (s.foe_castle.cell.x if s.foe_castle != null else -c.x) > c.x else -1
	var best = null
	if type == "house": best = _house_spot(s) if P.boom else _depot_spot(s)
	if best != null and not _spot_ok(s, best, type): best = null
	if best == null:
		var cands: Array = []
		for dy in range(-14, 17):
			for dx in range(-18, 19):
				var score := -Vector2(dx, dy - 3).length()
				if type == "tower": score = -Vector2(dx - front * 6, dy - 2).length()
				elif score < -16.0: continue
				cands.append([score, Vector2i(c.x + dx, c.y + dy)])
		cands.sort_custom(func(a, b): return a[0] > b[0])
		for cd in cands:
			if _spot_ok(s, cd[1], type) and _open_after(cd[1], type): best = cd[1]; break
	if best == null:
		_spots_bad[type] = game._match_t + 20.0
		return
	var at := Vector2(best.x + 0.5, best.y + 0.5) * PPU
	var builders: Array = s.pawns.filter(func(p): return p.task()[0] != "build")
	if P.boom:
		var free: Array = builders.filter(func(p): return not p.ai_carrying())
		if free.size() >= 3: builders = free
	if builders.is_empty(): return
	builders.sort_custom(func(a, b): return a.position.distance_squared_to(at) < b.position.distance_squared_to(at))
	var n := 2 if type == "house" else 3
	_do({"type": "place", "building": type, "cell": best, "units": game.cmds.ids_of(builders.slice(0, n))})
	_depot_at = 0.0

func _workers(s: Dictionary, want: String) -> void:
	var early: bool = s.army.size() + s.built.get("barracks", []).size() == 0
	var monks: int = s.built.get("monk", []).size()
	var goal := {"Wood": 25, "Meat": 60, "Gold": 8 if early else 45}
	if game.team_cap[team] < 45: goal["Wood"] += 10
	if P.boom and _count(s, "barracks") == 0:
		goal = {"Wood": P.gw, "Meat": P.gm, "Gold": 0 if s.pawns.size() < P.b1 - 2 else 15}
	if want != "" and want != "house": goal["Wood"] += 25
	if monks > 0: goal["Wood"] += 15
	var weight := {}
	var total := 0.0
	for k in goal:
		weight[k] = maxf(float(goal[k] - _res(k)), 4.0 if goal[k] > 0 else 0.01)
		total += weight[k]
	var have := {"Axe": 0, "Pickaxe": 0, "Knife": 0}
	var idle: Array = []
	var gatherers: Array = []
	for p in s.pawns:
		var t: Array = p.task()
		if t[0] == "gather" and have.has(t[2]):
			have[t[2]] += 1; gatherers.append(p)
		elif t[0] == "idle" or (t[0] == "attack" and game._match_t - _def_t > 2.0): idle.append(p)   # đánh xong thì về làm

	# công trường thiếu thợ, nhà hỏng cần sửa
	var jobs: Array = s.sites.duplicate()
	for b in s.mine:
		if b.built and b.hp < b.max_hp * 0.85 and _foes_near(s, b.position, 7.0).is_empty(): jobs.append(b)
	for b in jobs:
		var on := 0
		for p in s.pawns:
			var t: Array = p.task()
			if t[0] == "build" and t[1] == _id(b): on += 1
		var need := (2 if b.btype == "house" else 3) - on
		while need > 0:
			var p = _nearest(idle if not idle.is_empty() else gatherers.filter(func(x): return not x.ai_carrying()), b.position)
			if p == null: break
			idle.erase(p); gatherers.erase(p)
			_command(p, "w%d" % _id(b), {"type": "work", "target": _id(b)}, 6.0)
			need -= 1

	var workers: int = have.Axe + have.Pickaxe + have.Knife + idle.size()
	var tools := {"Wood": "Axe", "Gold": "Pickaxe", "Meat": "Knife"}
	# người rảnh → loại đang thiếu nhất
	for p in idle:
		var j = _job.get(_id(p))        # vừa giao đã rảnh = kẹt đường → tránh node đó một lúc
		if j != null and game._match_t - j[1] < 8.0: _res_bad[j[0]] = game._match_t + 90.0
		_job.erase(_id(p))
	for p in idle:
		var bk := "Wood"; var bs := -INF
		for k in goal:
			var miss: float = workers * weight[k] / total - have[tools[k]]
			if miss > bs: bs = miss; bk = k
		if _gather(s, p, tools[bk]): have[tools[bk]] += 1
		elif _gather(s, p, "Axe"): have.Axe += 1
	# lệch quá thì chuyển 1 người
	for k in goal:
		var tool: String = tools[k]
		if have[tool] >= int(workers * weight[k] / total) - 1: continue
		var done := false
		for k2 in goal:
			var t2: String = tools[k2]
			if t2 == tool or have[t2] <= int(ceil(workers * weight[k2] / total)): continue
			for p in gatherers:
				if p.ai_gather_tool() == t2 and not p.ai_carrying():
					if _gather(s, p, tool): done = true
					break
			if done: break
		if done: return
	# có nhà kho mới gần hơn → chuyển thợ đang đi xa sang chỗ gần (mỗi lượt 1 người)
	for p in gatherers:
		if p.ai_carrying(): continue
		var node = game.cmds.node_of(p.task()[1])
		if node == null: continue
		var cur := _near_depot_built(s, node.global_position)
		if cur < 6.0: continue
		var best = _pick_node(s, p, p.ai_gather_tool())
		if best != null and _near_depot_built(s, best.global_position) < cur - 3.0:
			_do({"type": "gather", "target": _id(best), "units": [_id(p)]})
			return

func _near_depot_built(s: Dictionary, pos: Vector2) -> float:
	var d := INF
	for p in s.depots: d = minf(d, pos.distance_to(p))
	return d / PPU

func _pick_node(s: Dictionary, p, tool: String):
	var best = null; var bd := INF
	var foes: Array = s.foe_army
	for r in s.res:
		if str(r.get_meta("tool", "")) != tool: continue
		var pos: Vector2 = r.global_position
		if _res_bad.get(_id(r), 0.0) > game._match_t: continue
		if tool != "Knife":      # phía thợ sẽ đứng phải đi được
			var side := 1.0 if p.position.x >= pos.x else -1.0
			if not game.hmap.walkable.get(game.hmap.cell_of(pos + Vector2(side * 0.6, -0.25) * PPU), false): continue
		var d: float = _near_depot_built(s, pos) + pos.distance_to(p.position) / PPU * 0.15 + rng.randf()
		if s.foe_castle != null and pos.distance_to(s.foe_castle.position) < pos.distance_to(s.castle.position): d += 40.0
		if d >= bd: continue
		for f in foes:
			if f.position.distance_squared_to(pos) < 36.0 * PPU * PPU: d += 60.0; break
		if d < bd: bd = d; best = r
	return best

func _gather(s: Dictionary, p, tool: String) -> bool:
	var best = _pick_node(s, p, tool)
	if best == null: return false
	_job[_id(p)] = [_id(best), game._match_t]
	_do({"type": "gather", "target": _id(best), "units": [_id(p)]})
	return true

# ---------- quân sự ----------
func _foes_near(s: Dictionary, pos: Vector2, cells: float) -> Array:
	var r2 := cells * cells * PPU * PPU
	return s.foes.filter(func(f): return f.position.distance_squared_to(pos) <= r2)

func _nearest(list: Array, pos: Vector2):
	var best = null; var bd := INF
	for n in list:
		var d: float = pos.distance_squared_to(n.position)
		if d < bd: bd = d; best = n
	return best

func _power(list: Array) -> float:
	var p := 0.0
	for u in list: p += POWER.get(u.kind, 1.0) * (0.3 + 0.7 * clampf(u.hp / u.max_hp, 0.0, 1.0))
	return p

# Dồn hỏa lực: gần + ít máu + đã có đồng đội đánh; thầy tu trước.
func _best_target(u, candidates: Array, focus: Dictionary):
	var best = null; var score := INF
	if P.hit_first:          # đánh ngay đứa đang trong tầm đâm (ít máu nhất), khỏi mất công đi
		for f in candidates:
			if not _hittable(u, f): continue
			var left: float = f.hp - (30.0 if f.kind == "Monk" else 0.0)
			if P.vol and f.hp - _vol.get(f, 0.0) <= 0.0: left += 500.0
			if left < score: score = left; best = f
		if best != null:
			if P.vol and u._cd <= 0.15: _vol[best] = _vol.get(best, 0.0) + u.dmg
			return best
	var cur: Array = u.task()
	for f in candidates:
		var dist: float = u.position.distance_to(f.position) / PPU
		var sc: float = dist * 1.3 + f.hp / 30.0
		match f.kind:
			"Monk": sc -= 4.0
			"Lancer": sc -= 1.5
			"Archer": sc -= 1.5
			"Pawn": sc += 3.0
		if cur[0] == "attack" and cur[1] == _id(f): sc -= P.sticky
		var n: int = focus.get(f, 0)
		if n > 0 and n < 5: sc -= 1.0
		elif n >= 6: sc += 3.0
		if sc < score: score = sc; best = f
	if best != null: focus[best] = focus.get(best, 0) + 1
	return best

# Đánh nhau: đang chờ nhịp đâm mà đứng trong tầm nhiều giáo địch thì bước ra chỗ ít nguy hiểm hơn.
func _engage(s: Dictionary, u, near: Array, focus: Dictionary) -> void:
	if u.hp < u.max_hp * P.dance and u._cd > P.dance_cd and u.kind != "Archer":
		var cur := _danger(near, u.position)
		if cur > 0:
			var best = null; var bs: float = cur - 0.5
			var c: Vector2i = game.hmap.cell_of(u.position)
			for dx in range(-P.dance_r, P.dance_r + 1):
				for dy in range(-P.dance_r, P.dance_r + 1):
					var cc := c + Vector2i(dx, dy)
					if (dx == 0 and dy == 0) or not game.hmap.step_ok(c, cc): continue
					var at: Vector2 = game.hmap.center(cc)
					var d: float = _danger(near, at) + at.distance_to(game_home) / PPU * 0.02
					if d < bs: bs = d; best = at
			if best != null:
				_order.erase(_id(u))
				_do({"type": "move", "pos": best, "units": [_id(u)]})
				return
	var t = _best_target(u, near, focus)
	if t != null: _attack(u, t)

func _danger(foes: Array, at: Vector2) -> float:
	var n := 0.0
	for f in foes:
		if f.kind == "Monk": continue
		var d: Vector2 = f.position - at
		if d.length() <= 1.3 * PPU or (f.kind == "Lancer" and absf(d.y) < 0.8 * PPU and absf(d.x) <= 2.15 * PPU): n += 1.0 - P.cdw * clampf(f._cd - 0.3, 0.0, 0.7)
	return n

func _hittable(u, f) -> bool:
	var d: Vector2 = f.position - u.position
	if u.kind == "Lancer":
		return d.length() <= 1.15 * PPU or (absf(d.y) < 0.65 * PPU and absf(d.x) <= 2.0 * PPU)
	return d.length() <= u.atk_range * PPU

func _train_army(s: Dictionary, pop: int) -> void:
	var cap: int = game.team_cap[team]
	var monks: int = s.queued_kind.get("Monk", 0)
	var fighters: int = s.queued_kind.get("Lancer", 0) + s.queued_kind.get("Warrior", 0)
	for u in s.army:
		if u.kind == "Monk": monks += 1
		else: fighters += 1
	for b in s.built.get("monk", []):
		if pop >= cap or b.queue.size() > 0: continue
		if monks >= int(fighters * P.monk_ratio) or not _afford(game.UNIT_INFO["Monk"]["cost"]): continue
		_do({"type": "train", "building": _id(b), "kind": "Monk"})
		monks += 1; pop += 1
	if _need_bow:
		for b in s.built.get("archer", []):
			if pop >= cap or b.queue.size() > 0 or not _afford(game.UNIT_INFO["Archer"]["cost"]): continue
			_do({"type": "train", "building": _id(b), "kind": "Archer"})
			pop += 1
	for b in s.built.get("barracks", []):
		if pop >= cap or b.queue.size() > 0: continue
		var kind := "Lancer"
		if not _afford(game.UNIT_INFO[kind]["cost"]):
			# thiếu vàng mà dư thịt, hoặc đang bị đánh: ra Warrior cho kịp
			if _res("Meat") >= 40 or (_res("Meat") >= 10 and fighters < 3): kind = "Warrior"
			if not _afford(game.UNIT_INFO[kind]["cost"]): continue
		_do({"type": "train", "building": _id(b), "kind": kind})
		fighters += 1; pop += 1

func _military(s: Dictionary) -> void:
	var home: Vector2 = s.castle.position
	game_home = home
	foe_fighters = s.foe_army
	var front := 1.0 if (s.foe_castle.position.x if s.foe_castle != null else -home.x) > home.x else -1.0
	var rally: Vector2 = home + Vector2(front * 6.0, 3.0) * PPU
	var monks: Array = []
	var army: Array = []
	for u in s.army:
		if u.kind == "Monk": monks.append(u)
		else: army.append(u)
	var focus := {}
	_vol = {}

	var threats: Array = []
	for f in s.foes:
		if f.position.distance_to(home) < 13.0 * PPU: threats.append(f); continue
		for b in s.mine:
			if f.position.distance_to(b.position) >= 6.0 * PPU: continue
			# nhà kho ở xa: chỉ ra cứu khi đủ mạnh, đừng để bị dụ ra lẻ
			if b.position.distance_to(home) > P.guard_r * PPU and _power(s.army) < _power(s.foe_army) * P.guard_k: continue
			threats.append(f); break
	var threat_power := _power(threats)

	# đang đánh mà nhà bị vài tên quấy: không quay về nếu chủ lực địch nhỏ
	var defend: bool = not threats.is_empty()
	if defend and _push and threat_power < _power(s.army) * 0.25: defend = false

	# lính yếu máu rút về chỗ Monk
	for u in army.duplicate():
		var id := _id(u)
		var ratio: float = u.hp / u.max_hp
		var m = _nearest(monks, u.position)
		var safe: bool = threats.is_empty() or (m != null and u.position.distance_to(m.position) < P.pull_r * PPU)
		if ratio < P.pull and m != null and safe: _hurt[id] = true
		elif ratio > 0.8 or m == null or not safe: _hurt.erase(id)
		if _hurt.has(id):
			var back: Vector2 = m.position + (home - m.position).limit_length(1.5 * PPU)
			_go(u, back, "h", 1.5)
			army.erase(u)

	if defend:
		_push = false
		_def_t = game._match_t
		_defend(s, army, monks, threats, threat_power, front, focus)
		return

	var mine := _power(army) + _power(monks)
	var theirs := maxf(_power(s.foe_army), vis.known_power(POWER))
	for b in s.foe_blds:
		if b.built and b.btype == "tower": theirs += 2.0
	var full: bool = game.team_cap[team] >= 45 and s.pawns.size() + s.army.size() >= game.team_cap[team] - 2
	var n: int = army.size() + monks.size()
	if not _push and n >= 8 and ((n >= P.push_min and mine > theirs * P.push_ratio + 2.0) or mine > theirs * 2.5 + 6.0 or (full and mine > theirs * 0.9) or (game._match_t > 1000.0 and mine > theirs * 0.9)) or (not _push and n >= 3 and theirs < 1.0 and game._match_t > 420.0):
		_push = true
	elif _push and ((n < 5 and theirs >= 1.0) or (mine < theirs * 0.7 and not full)):
		_push = false

	if not _push or threats.size() > 3:
		for p in s.militia:
			_militia.erase(_id(p)); _go(p, home, "x")
	elif not army.is_empty(): army.append_array(s.militia)
	if s.foe_castle == null and game._match_t > 420.0 and army.size() >= 3:   # đập hết nhà đã thấy → đi lùng nốt
		var from: Vector2 = army[army.size() / 2].position
		for u in army + monks: _go(u, vis.hunt(from, u.position), "q")
		return
	if _push and s.foe_castle != null and not army.is_empty():
		_strike(s, army, monks, focus)
		return

	for u in army:
		var near: Array = _foes_near(s, u.position, 6.0)
		if not near.is_empty() and _power(near) <= mine and u.position.distance_to(home) < 18.0 * PPU:
			_engage(s, u, near, focus)
		elif u.position.distance_to(rally) > 3.5 * PPU: _return(u, rally, "r")
	_monks(monks, army, rally + Vector2(-front * 1.0, 0) * PPU)

# Giữ nhà: địch đông thì tụ quân trước castle rồi cùng xông ra, địch ít thì ra dẹp luôn.
func _defend(s: Dictionary, army: Array, monks: Array, threats: Array, threat_power: float, front: float, focus: Dictionary) -> void:
	var home: Vector2 = s.castle.position
	var mine := _power(army) + _power(monks)
	var anchor: Vector2 = home + Vector2(front * P.anchor_x, 3.0) * PPU
	var big: bool = threat_power > mine * P.big_k
	var first = _nearest(threats, anchor)
	var hold: bool = big and first.position.distance_to(anchor) > P.hold_r * PPU
	for u in army:
		var near: Array = threats.filter(func(f): return f.position.distance_squared_to(u.position) < 25.0 * PPU * PPU)
		if hold:
			if u.position.distance_to(anchor) > 3.5 * PPU: _return(u, anchor, "d")
			elif not near.is_empty(): _engage(s, u, near, focus)
		elif not near.is_empty(): _engage(s, u, near, focus)
		else:
			var t = _best_target(u, threats, focus)
			if t != null: _attack(u, t)
	_monks(monks, army, anchor)
	if threat_power < mine * 0.5: return
	# nông dân: vài người sửa castle, còn lại cầm dao phụ khi trận đánh ngay trước nhà
	var fixers := 0
	var close: bool = not hold and threat_power > mine * P.pawn_k
	var l: Array = s.pawns.duplicate()
	l.sort_custom(func(a, b): return a.position.distance_squared_to(home) < b.position.distance_squared_to(home))
	for p in l:
		var d: float = p.position.distance_to(home) / PPU
		if s.castle.hp < s.castle.max_hp * 0.9 and fixers < P.fixers and d < 14.0:
			fixers += 1
			_command(p, "w%d" % _id(s.castle), {"type": "work", "target": _id(s.castle)}, 6.0)
			continue
		var near: Array = threats.filter(func(f): return f.position.distance_squared_to(p.position) < 25.0 * PPU * PPU)
		if close and d < P.pawn_r:
			var t = _nearest(threats.filter(func(f): return f.position.distance_to(home) < 9.0 * PPU), p.position)
			if t != null: _attack(p, t); continue
		if not near.is_empty() and _power(near) > 1.0 and not close:
			_go(p, home + Vector2(-front * 3.0, 2.0) * PPU, "f")

# Monk: bám sau quân; đến gần thì ĐỨNG YÊN để tự hồi máu (không bao giờ ra lệnh đánh).
func _monks(monks: Array, army: Array, fallback: Vector2) -> void:
	for m in monks:
		var hurt_near := false
		for u in army:
			if u.hp < u.max_hp - 8.0 and u.position.distance_to(m.position) < 6.5 * PPU: hurt_near = true; break
		var buddy = _nearest(army, m.position)
		var goal: Vector2 = fallback if buddy == null else buddy.position
		var back: Vector2 = (game_home - goal).limit_length(P.monk_back * PPU)
		goal += back
		var far: float = m.position.distance_to(goal) / PPU
		var close = _nearest(foe_fighters, m.position)
		if close != null and m.position.distance_to(close.position) < P.monk_flee * PPU:
			_go(m, m.position + (m.position - close.position).normalized() * 2.5 * PPU, "e", 0.5)
		elif hurt_near: _halt(m)
		elif far > 2.5:
			if far > 14.0 and _travel(m, "foe" if _push else "home"): continue
			_go(m, goal, "k", 2.0)

# Hai bên hông nhà có chỗ đứng đánh không? (lính giáp lá cà chỉ đánh nhà từ hai ô này)
func _open_side(b) -> bool:
	return game.hmap.walkable.get(Vector2i(b.cell.x - b.foot - 1, b.cell.y), false) or game.hmap.walkable.get(Vector2i(b.cell.x + b.foot + 1, b.cell.y), false)

# Castle bị cây/nhà bịt cả hai hông thì giáo không chạm tới: phá căn nhà đang bịt trước, không có thì cần cung.
func _siege_goal(s: Dictionary):
	var c = s.foe_castle
	_need_bow = false
	if c != null: return c       # giờ lính đánh nhà từ mọi phía, không cần phá đường
	if _open_side(c): return c
	var best = null; var bd := INF
	for b in s.foe_blds:
		if b == c or not _open_side(b) or b.position.distance_to(c.position) > 12.0 * PPU: continue
		var d: float = b.position.distance_to(c.position)
		for side in [-1, 1]:
			var at := Vector2i(c.cell.x + side * (c.foot + 1), c.cell.y)
			if absi(at.x - b.cell.x) <= b.foot and at.y <= b.cell.y and at.y >= b.cell.y - 3: d -= 5000.0
		if d < bd: bd = d; best = b
	_need_bow = bd > 0.0
	return best if best != null else c

# Nhà địch nên đập: gần lính nhất, ưu tiên castle một chút.
func _hit_for(s: Dictionary, u, main):
	var best = main; var bd: float = u.position.distance_to(main.position) - 3.0 * PPU
	for b in s.foe_blds:
		var d: float = u.position.distance_to(b.position)
		if d < bd: bd = d; best = b
	return best

# Đòn quyết định: đi cả khối, chờ đủ người rồi mới vào, gặp quân địch thì đánh, còn lại đập castle.
func _strike(s: Dictionary, army: Array, monks: Array, focus: Dictionary) -> void:
	var goal = s.foe_castle
	var hit = _siege_goal(s)
	var known: bool = _fields.has("foe")
	var dist := {}
	for u in army:
		var st: float = _steps("foe", u.position) if known else -1.0
		dist[u] = st if st >= 0.0 and st < 9999.0 else u.position.distance_to(goal.position) / PPU
	var order: Array = army.duplicate()
	order.sort_custom(func(a, b): return dist[a] < dist[b])
	var lead = order[order.size() / 3]
	var ld: float = dist[lead]
	# đủ người chưa?
	var here := 0; var alive := 0
	for u in army:
		if u.position.distance_to(game_home) < 14.0 * PPU: continue      # lính mới ra lò, không chờ
		alive += 1
		if dist[u] < ld + 8.0: here += 1
	var gather: bool = ld > 14.0 and ld < P.wall and here < alive * P.gather_k
	for u in army:
		var near: Array = _foes_near(s, u.position, 5.0).filter(func(f): return f.kind != "Pawn")
		# đã tới sát castle: phá castle là thắng, chỉ đánh tên áp sát
		var bld = _hit_for(s, u, hit)
		if u.position.distance_to(bld.position) < 7.0 * PPU:
			if near.size() > army.size() * P.siege_k: _engage(s, u, near, focus)
			else: _attack(u, bld)
			continue
		if not near.is_empty():
			_engage(s, u, near, focus)
		elif dist[u] < ld - 5.0 or (gather and dist[u] < ld + 3.0):
			_halt(u)          # chạy quá xa / chờ đội
		elif dist[u] > 9.0 and _travel(u, "foe"): pass
		else: _attack(u, hit)
	_monks(monks, army, lead.position)
