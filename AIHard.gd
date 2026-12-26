extends RefCounted
# Máy mức Hard: chọn lọc từ hai AI đấu nhau trong arena/ (kinh tế lớn, nhà dân làm kho,
# Lancer + Monk, đánh một đòn vào castle). Chỉ dùng LỆNH như người chơi.

var game
var vis                        # tầm nhìn (sương mù)
var team := 1
var level := 2
var submit: Callable

var _t := 0.0
var _order := {}          # id -> [khóa lệnh, mốc giờ]
var _push := false
var _hurt := {}
var _spots_bad := {}
var rng := RandomNumberGenerator.new()
var _depot = null
var _depot_at := 0.0
var _job := {}
var _rushers: Array = []
var _rush_done := false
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
	"rush_at": 0.0,
	"rush_keep": 5,
	"weak_k": 0.8,
	"pawn_r": 9.0,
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
}

func setup(g, t: int, lv := 2) -> void:
	game = g; team = t; level = lv
	rng.seed = 517 + t * 37
	submit = func(cmd): return game.cmds.run(team, cmd)

func tick(delta: float) -> void:
	_t -= delta
	if _t > 0.0 or game._match_over: return
	_t = 0.4
	var s := _sense()
	if s.castle == null: return
	vis.scout(s, submit)
	if P.rush_at > 0.0 and s.foe_castle != null: _rush(s)
	_economy(s)
	_military(s)

# ---------- nhìn tình hình ----------
func _sense() -> Dictionary:
	if vis == null: vis = load("res://AIVision.gd").new(game, team)
	vis.update()
	var s := {"castle": null, "foe_castle": null, "pawns": [], "army": [], "foes": [], "foe_army": [], "foe_pawns": [],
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

# ---------- tổng động viên nông dân (đánh sớm khi địch chưa có quân) ----------
func _rush(s: Dictionary) -> void:
	if _rush_done: return
	if _rushers.is_empty():
		if game._match_t < P.rush_at or s.pawns.size() < P.rush_keep + 8: return
		var at: Vector2 = s.foe_castle.position
		var l: Array = s.pawns.duplicate()
		l.sort_custom(func(a, b): return a.position.distance_squared_to(at) < b.position.distance_squared_to(at))
		_rushers = game.cmds.ids_of(l.slice(0, l.size() - P.rush_keep))
	var alive: Array = []
	var units: Array = []
	for id in _rushers:
		var u = game.cmds.node_of(id)
		if u != null and not u.is_dead(): alive.append(id); units.append(u)
	_rushers = alive
	if units.size() < 4: _rush_done = true
	for u in units:
		var near: Array = _foes_near(s, u.position, 3.0).filter(func(f): return f.kind != "Pawn")
		if not near.is_empty(): _attack(u, _nearest(near, u.position))
		else: _attack(u, s.foe_castle)
	for u in units: s.pawns.erase(u)

# ---------- kinh tế ----------
func _economy(s: Dictionary) -> void:
	var cap: int = game.team_cap[team]
	var pop: int = s.pawns.size() + s.army.size() + s.queued
	var pawns_total: int = s.pawns.size() + s.queued_kind.get("Pawn", 0)
	var goal: int = P.pawns
	# nông dân
	var makers: int = s.built.get("barracks", []).size()
	var trainers: Array = s.built.get("castle", []) + s.built.get("house", [])
	var training_pawns := 0
	for b in trainers: training_pawns += b.queue.size()
	for b in trainers:
		if pawns_total >= goal or pop >= cap: break
		if pawns_total >= P.pawn_hold and _count(s, "barracks") == 0: break
		if training_pawns >= 4: break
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
	var pop: int = s.pawns.size() + s.army.size() + s.queued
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
	# đừng đè lên cừu (đặt nhà là xóa mất thịt)
	var foot := 0 if (type == "house" or type == "tower") else 1
	for r in s.res:
		if str(r.get_meta("tool", "")) != "Knife": continue
		var rc: Vector2i = game.hmap.cell_of(r.global_position)
		if rc.y <= cc.y + 1 and rc.y > cc.y - 4 and absi(rc.x - cc.x) <= foot + 1: return false
	return true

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
	if type == "house": best = _depot_spot(s)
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
			if _spot_ok(s, cd[1], type): best = cd[1]; break
	if best == null:
		_spots_bad[type] = game._match_t + 20.0
		return
	var at := Vector2(best.x + 0.5, best.y + 0.5) * PPU
	var builders: Array = s.pawns.filter(func(p): return p.task()[0] != "build")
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
	if want != "" and want != "house": goal["Wood"] += 25
	if monks > 0: goal["Wood"] += 15
	var weight := {}
	var total := 0.0
	for k in goal:
		weight[k] = maxf(float(goal[k] - _res(k)), 4.0)
		total += weight[k]
	var have := {"Axe": 0, "Pickaxe": 0, "Knife": 0}
	var idle: Array = []
	var gatherers: Array = []
	for p in s.pawns:
		var t: Array = p.task()
		if t[0] == "gather" and have.has(t[2]):
			have[t[2]] += 1; gatherers.append(p)
		elif t[0] == "idle": idle.append(p)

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
			if _hittable(u, f) and f.hp - (30.0 if f.kind == "Monk" else 0.0) < score:
				score = f.hp - (30.0 if f.kind == "Monk" else 0.0); best = f
		if best != null: return best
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
		var mine := _power(army) + _power(monks)
		var weak: bool = mine < threat_power * P.weak_k
		var anchor: Vector2 = home + Vector2(front * 1.0, 3.0) * PPU
		for u in army:
			var t = _best_target(u, threats, focus)
			if t == null: continue
			# yếu hơn: co về dưới castle cho castle bắn phụ
			if weak and t.position.distance_to(home) > 7.0 * PPU and u.position.distance_to(t.position) > 2.5 * PPU:
				_go(u, anchor, "d")
			else: _attack(u, t)
		_monks(monks, army, anchor)
		if threat_power > mine * 0.7:
			for p in s.pawns:
				var near: Array = threats.filter(func(f): return f.position.distance_to(p.position) < 5.0 * PPU)
				if near.is_empty(): continue
				if threat_power <= mine + _power(s.pawns) * 0.7 and (p.position.distance_to(home) < P.pawn_r * PPU):
					_attack(p, _nearest(near, p.position))
				elif _power(near) > 1.0:
					_go(p, home + Vector2(-front * 3.0, 2.0) * PPU, "f")
		return

	var mine := _power(army) + _power(monks)
	var theirs := maxf(_power(s.foe_army), vis.known_power(POWER))
	for b in s.foe_blds:
		if b.built and b.btype == "tower": theirs += 2.0
	var full: bool = game.team_cap[team] >= 45 and s.pawns.size() + s.army.size() >= game.team_cap[team] - 2
	var n: int = army.size() + monks.size()
	if not _push and theirs < 1.0 and n >= 3 and game._match_t > 420.0: _push = true
	if not _push and n >= 8 and ((n >= P.push_min and mine > theirs * P.push_ratio + 2.0) or mine > theirs * 2.5 + 6.0 or (full and mine > theirs * 0.9) or (game._match_t > 1000.0 and mine > theirs * 0.9)):
		_push = true
	elif _push and ((n < 5 and theirs >= 1.0) or (mine < theirs * 0.7 and not full)):
		_push = false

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
			_attack(u, _best_target(u, near, focus))
		elif u.position.distance_to(rally) > 3.5 * PPU: _go(u, rally, "r")
	_monks(monks, army, rally + Vector2(-front * 1.0, 0) * PPU)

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
		elif far > 2.5: _go(m, goal, "k", 2.0)

# Nhà địch nên đập: gần lính nhất, ưu tiên castle một chút.
func _hit_for(s: Dictionary, u, main):
	var best = main; var bd: float = u.position.distance_to(main.position) - 3.0 * PPU
	for b in s.foe_blds:
		var d: float = u.position.distance_to(b.position)
		if d < bd: bd = d; best = b
	return best

# Đòn quyết định: đi cả khối, gặp quân địch thì dồn hỏa lực, còn lại đập thẳng castle.
func _strike(s: Dictionary, army: Array, monks: Array, focus: Dictionary) -> void:
	var goal = s.foe_castle
	# điểm dẫn đầu: trung vị theo khoảng cách tới castle địch
	var order: Array = army.duplicate()
	order.sort_custom(func(a, b): return a.position.distance_squared_to(goal.position) < b.position.distance_squared_to(goal.position))
	var lead = order[order.size() / 3]
	var close_to_goal: bool = lead.position.distance_to(goal.position) < 9.0 * PPU
	for u in army:
		var near: Array = _foes_near(s, u.position, 5.0).filter(func(f): return f.kind != "Pawn")
		# đã tới sát castle: phá castle là thắng, chỉ đánh tên áp sát
		var bld = _hit_for(s, u, goal)
		if u.position.distance_to(bld.position) < 7.0 * PPU:
			if near.size() > army.size() * 0.5: _attack(u, _best_target(u, near, focus))
			else: _attack(u, bld)
			continue
		if not near.is_empty():
			_attack(u, _best_target(u, near, focus))
		elif not close_to_goal and u.position.distance_to(lead.position) > 6.0 * PPU and u.position.distance_to(goal.position) > lead.position.distance_to(goal.position):
			_go(u, lead.position, "j")
		elif not close_to_goal and u.position.distance_to(goal.position) < lead.position.distance_to(goal.position) - 6.0 * PPU:
			_halt(u)          # chạy quá xa: chờ đội
		else:
			_attack(u, goal)
	_monks(monks, army, lead.position)
