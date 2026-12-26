class_name AIPlayer
extends RefCounted
# Máy đánh: chỉ dùng LỆNH như người chơi (cùng giá, cùng giới hạn dân số).
# Kinh tế theo nhu cầu, nhà chắn dân số, khắc chế quân địch, thủ nhà, đánh tỉa nông dân,
# dồn hỏa lực, cung thả diều, lính yếu rút về, chỉ tổng tấn công khi có lợi.
# Đọc trạng thái qua f.task() nên chạy được cả ở máy khách (bot test).

enum { EASY, NORMAL, HARD }

var game                       # Builder
var vis                        # tầm nhìn (sương mù)
var team := 1
var level := NORMAL
var submit: Callable           # func(cmd) — mặc định chạy thẳng vào Commands

var _t := 0.0
var _order := {}               # id lính -> [chuỗi lệnh, mốc giờ] (tránh ra lệnh lặp gây giật)
var _siege := {}               # id lính -> nhớ mục tiêu nhà đang phá
var _raid: Array = []          # id lính đang đi đánh tỉa
var _raid_next := 90.0
var _raid_side := 1
var _push := false             # đang tổng tấn công
var _hurt := {}                # id lính đang rút về dưỡng thương
var _spots_bad := {}           # "loại" -> mốc thử lại (khi không tìm được chỗ xây)
var rng := RandomNumberGenerator.new()

const PPU := 64.0
const POWER := {"Pawn": 0.25, "Warrior": 1.0, "Lancer": 1.5, "Archer": 1.1, "Monk": 0.8}

func setup(g, t: int, lv := NORMAL) -> void:
	game = g; team = t; level = lv
	rng.seed = 991 + t * 37
	_raid_side = 1 if t == 0 else -1
	submit = func(cmd): return game.cmds.run(team, cmd)

func tick(delta: float) -> void:
	_t -= delta
	if _t > 0.0 or game._match_over: return
	var step := 1.6 if level == EASY else (0.4 if level == HARD else 0.6)
	_t = step
	var s := _sense()
	if s.castle == null: return
	_scout(s)
	_economy(s)
	_military(s)

# dò đường: cần biết loại tài nguyên nào đã thấy
func _scout(s: Dictionary) -> void:
	s["res"] = game.get_tree().get_nodes_in_group("resource").filter(func(r): return not r.is_queued_for_deletion() and vis.knows_resource(r))
	vis.scout(s, submit)

# ---------- nhìn tình hình ----------
func _sense() -> Dictionary:
	if vis == null: vis = load("res://AIVision.gd").new(game, team)
	vis.update()
	var s := {"castle": null, "foe_castle": null, "pawns": [], "army": [], "foes": [], "foe_army": [], "foe_pawns": [],
		"built": {}, "sites": [], "mine": [], "foe_blds": [], "queued": 0, "queued_kind": {}}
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
			for it in b.queue:
				s.queued += 1
				s.queued_kind[it["kind"]] = s.queued_kind.get(it["kind"], 0) + 1
		else:
			s.sites.append(b)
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

# Chỉ gửi khi lệnh ĐỔI (hoặc lính đã rảnh lại).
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

func _go(u, pos: Vector2, key := "m") -> void:
	if u.position.distance_to(pos) < 1.5 * PPU: return
	_command(u, "%s%d,%d" % [key, int(pos.x / 160), int(pos.y / 160)], {"type": "move", "pos": pos})

# ---------- kinh tế ----------
func _economy(s: Dictionary) -> void:
	var cap: int = game.team_cap[team]
	var pop: int = s.pawns.size() + s.army.size() + s.queued
	var pawn_goal := 10 if level == EASY else 16
	_train_army(s)                                  # lính được tiêu trước nông dân
	pop = s.pawns.size() + s.army.size() + s.queued
	var makers: int = s.built.get("barracks", []).size() + s.built.get("archer", []).size()
	var reserve := 10 if makers > 0 and s.pawns.size() >= 10 and s.army.size() < 20 else 0

	# nông dân: luôn có hàng đợi ở nhà chính + nhà dân
	var pawns_total: int = s.pawns.size() + s.queued_kind.get("Pawn", 0)
	for b in s.built.get("castle", []) + s.built.get("house", []):
		if pawns_total >= pawn_goal or pop >= cap: break
		if pawns_total >= 9 and _count(s, "barracks") == 0: break      # để dành chỗ và tiền dựng nhà lính
		if b.queue.size() > 0 or _res("Meat") < 5 + reserve: continue
		_do({"type": "train", "building": _id(b), "kind": "Pawn"})
		pawns_total += 1; pop += 1

	# xây: mỗi lúc tối đa 1-2 công trường
	var max_sites := 1 if s.pawns.size() < 10 else 2
	var want := ""
	if _count(s, "barracks") == 0 and s.pawns.size() >= 6 and pop < cap: want = "barracks"   # nhà lính đầu tiên trước mọi thứ
	elif cap - pop <= 3 and cap < 50 and _count_sites(s, "house") == 0: want = "house"
	elif s.sites.size() < max_sites:
		var plan := [["barracks", 1, 6], ["barracks", 2, 13], ["archer", 1, 12], ["tower", 1, 15], ["monk", 1, 16], ["barracks", 3, 16], ["archer", 2, 16]]
		for p in plan:
			if level == EASY and p[1] > 1: continue
			if s.pawns.size() < p[2] or _count(s, p[0]) >= p[1]: continue
			# nhà thứ 2 trở đi (và chòi/đền) chỉ xây khi đang dư tiền, không thì dồn cho lính
			if not (p[0] == "barracks" and p[1] == 1) and (s.army.size() < 4 or _res("Gold") < 10): continue
			want = p[0]; break
	if want != "" and s.sites.size() <= max_sites:
		var cost: int = game.BUILD_INFO[want]["cost"]
		if _res("Wood") >= cost: _build(s, want)

	_workers(s, want)

func _count_sites(s: Dictionary, type: String) -> int:
	var n := 0
	for b in s.sites:
		if b.btype == type: n += 1
	return n

# Tìm chỗ xây quanh castle, chừa lối đi giữa các nhà. Chòi canh đặt chếch về phía địch.
func _build(s: Dictionary, type: String) -> void:
	if game._match_t < _spots_bad.get(type, 0.0): return
	var c: Vector2i = s.castle.cell
	var front := 1 if (s.foe_castle.cell.x if s.foe_castle != null else -c.x) > c.x else -1
	var best = null; var bd := INF
	for dy in range(-8, 15):
		for dx in range(-13, 14):
			var cc := Vector2i(c.x + dx, c.y + dy)
			var d := Vector2(dx, dy - 3).length()
			if type == "tower": d = Vector2(dx - front * 7, dy - 2).length()
			if d >= bd or not game._can_build(cc, type): continue
			var crowded := false
			for b in s.mine:
				if absi(b.cell.x - cc.x) < 4 and absi(b.cell.y - cc.y) < 4: crowded = true; break
			if crowded: continue
			best = cc; bd = d
	if best == null:
		_spots_bad[type] = game._match_t + 30.0
		return
	var builders: Array = s.pawns.filter(func(p): return p.task()[0] != "build")
	if builders.is_empty(): return
	var at := Vector2(best.x + 0.5, best.y + 0.5) * PPU
	builders.sort_custom(func(a, b): return a.position.distance_squared_to(at) < b.position.distance_squared_to(at))
	_do({"type": "place", "building": type, "cell": best, "units": game.cmds.ids_of(builders.slice(0, 3))})

func _tool_of(kind: String) -> String:
	return {"Wood": "Axe", "Gold": "Pickaxe", "Meat": "Knife"}[kind]

# Chia thợ theo NHU CẦU: thiếu loại nào nhiều thì dồn người sang.
func _workers(s: Dictionary, want: String) -> void:
	var early: bool = s.army.size() + s.built.get("barracks", []).size() == 0
	var goal := {"Wood": 30, "Meat": 60, "Gold": 10 if early else 35}
	if want != "" and want != "house": goal["Wood"] += 30
	var weight := {}
	var total := 0.0
	for k in goal:
		weight[k] = maxf(float(goal[k] - _res(k)), 4.0)
		total += weight[k]
	var have := {"Axe": 0, "Pickaxe": 0, "Knife": 0}
	var idle: Array = []
	for p in s.pawns:
		var t: Array = p.task()
		if t[0] == "gather" and have.has(t[2]): have[t[2]] += 1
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
			var p = _nearest(idle if not idle.is_empty() else s.pawns.filter(func(x): return x.task()[0] == "gather"), b.position)
			if p == null: break
			idle.erase(p)
			_command(p, "w%d" % _id(b), {"type": "work", "target": _id(b)}, 6.0)
			need -= 1

	var workers: int = s.pawns.size()
	var moved := 0
	for k in goal:
		var tool := _tool_of(k)
		var wantn := int(round(workers * weight[k] / total))
		while have[tool] < wantn and not idle.is_empty():
			var p = idle.pop_back()
			if _gather(s, p, tool): have[tool] += 1
	for p in idle:
		_gather(s, p, "Axe")
	# lệch quá thì rút bớt người từ loại đang dư (mỗi lượt 1 người)
	for k in goal:
		var tool := _tool_of(k)
		if have[tool] >= int(workers * weight[k] / total) - 1 or moved > 0: continue
		for p in s.pawns:
			var t: Array = p.task()
			if t[0] != "gather" or t[2] == tool: continue
			var other := "Wood" if t[2] == "Axe" else ("Gold" if t[2] == "Pickaxe" else "Meat")
			if have[t[2]] > int(ceil(workers * weight[other] / total)):
				if _gather(s, p, tool): moved += 1
				break

func _gather(s: Dictionary, p, tool: String) -> bool:
	var best = null; var bd := INF
	for r in game.get_tree().get_nodes_in_group("resource"):
		if r.is_queued_for_deletion() or str(r.get_meta("tool", "")) != tool or not vis.knows_resource(r): continue
		var pos: Vector2 = r.global_position
		# gần nhà chứa thì đi vác ngắn; tránh chỗ sát nhà địch
		var d: float = pos.distance_to(s.castle.position) + pos.distance_to(p.position) * 0.4 + rng.randf() * 96.0
		if s.foe_castle != null and pos.distance_to(s.foe_castle.position) < pos.distance_to(s.castle.position): d += 3000.0
		if not _foes_near(s, pos, 5.0).is_empty(): d += 4000.0
		if d < bd: bd = d; best = r
	if best == null: return false
	_order[_id(p)] = ["g", game._match_t]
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

# Mục tiêu đáng đánh nhất quanh u: thầy tu > cung > lính yếu máu > nông dân, ưu tiên gần.
func _best_target(u, candidates: Array):
	var best = null; var score := INF
	for f in candidates:
		var sc: float = u.position.distance_to(f.position) / PPU
		sc += f.hp / 40.0
		match f.kind:
			"Monk": sc -= 4.0
			"Archer": sc -= 2.5
			"Pawn": sc += 1.0
		if level == EASY: sc = u.position.distance_to(f.position)
		if sc < score: score = sc; best = f
	return best

# Phá nhà: đánh cái GẦN nhất (nhà ngoài chắn đường nhà trong). Đứng mãi mà không
# chạm được thì bỏ mục tiêu đó một lúc, chuyển cái khác.
func _siege_target(u, s: Dictionary):
	var id := _id(u)
	var now: float = game._match_t
	var mem: Dictionary = _siege.get(id, {"pos": u.position, "at": now, "target": 0, "skip": {}})
	if u.position.distance_to(mem.pos) > 0.5 * PPU:
		mem.pos = u.position; mem.at = now
	elif mem.target != 0 and now - mem.at > 8.0:
		var cur = game.cmds.node_of(mem.target)
		if cur != null and u.position.distance_to(cur.position) > 4.0 * PPU:
			mem.skip[mem.target] = now + 40.0
		mem.at = now
	var best = null; var bd := INF
	for b in s.foe_blds:
		if mem.skip.get(_id(b), 0.0) > now: continue
		var d: float = u.position.distance_to(b.position)
		if (b.btype == "castle" or b.btype == "tower") and d < 4.0 * PPU: d -= 2.0 * PPU
		if d < bd: bd = d; best = b
	mem.target = _id(best) if best != null else 0
	_siege[id] = mem
	return best if best != null else s.foe_castle

func _train_army(s: Dictionary) -> void:
	var cap: int = game.team_cap[team]
	var pop: int = s.pawns.size() + s.army.size() + s.queued
	var n := {"Warrior": 0, "Lancer": 0, "Archer": 0, "Monk": 0}
	for u in s.army: n[u.kind] += 1
	for k in n: n[k] += s.queued_kind.get(k, 0)
	var foe_range := 0; var foe_melee := 0
	for u in s.foe_army:
		if u.kind == "Archer": foe_range += 1
		elif u.kind != "Monk": foe_melee += 1
	for type in ["barracks", "archer", "monk"]:
		for b in s.built.get(type, []):
			if pop >= cap or b.queue.size() > 0: continue
			var kind := "Archer"
			if type == "monk":
				kind = "Monk"
				if n["Monk"] * 5 >= s.army.size(): continue
			elif type == "barracks":
				# địch đông cung → Lancer (nhanh, trâu vừa); còn lại trộn Warrior/Lancer
				kind = "Lancer" if (foe_range > foe_melee or n["Lancer"] <= n["Warrior"]) else "Warrior"
				if not _afford(game.UNIT_INFO[kind]["cost"]): kind = "Warrior"
			if not _afford(game.UNIT_INFO[kind]["cost"]): continue
			_do({"type": "train", "building": _id(b), "kind": kind})
			n[kind] += 1; pop += 1

func _military(s: Dictionary) -> void:
	var home: Vector2 = s.castle.position
	var front := 1.0 if (s.foe_castle.position.x if s.foe_castle != null else -home.x) > home.x else -1.0
	var rally: Vector2 = home + Vector2(front * 7.0, 3.0) * PPU
	var army: Array = s.army.duplicate()

	# ---- 1) nhà bị đánh? ----
	var threats: Array = []
	for f in s.foes:
		if f.position.distance_to(home) < 12.0 * PPU: threats.append(f); continue
		for b in s.mine:
			if f.position.distance_to(b.position) < 6.0 * PPU: threats.append(f); break
	var threat_power := _power(threats)

	# ---- 2) lính yếu rút về dưỡng (không bỏ chạy khi đang thủ nhà) ----
	if level != EASY:
		var monks: Array = army.filter(func(u): return u.kind == "Monk")
		for u in army.duplicate():
			var id := _id(u)
			var ratio: float = u.hp / u.max_hp
			if ratio < 0.3 and u.kind != "Monk" and threats.is_empty(): _hurt[id] = true
			elif ratio > 0.8 or (not monks.is_empty() and ratio > 0.6) or not threats.is_empty(): _hurt.erase(id)
			if _hurt.has(id) and not monks.is_empty():
				var m = _nearest(monks, u.position)
				_go(u, m.position, "h")
				army.erase(u)

	# cung thủ: lên chòi canh
	for tw in s.built.get("tower", []):
		if tw.garrison_full(): continue
		var archers: Array = army.filter(func(u): return u.kind == "Archer" and u.task()[0] != "garrison" and u.position.distance_to(tw.position) < 14.0 * PPU)
		if archers.size() < 2 and army.size() < 4: continue
		var a = _nearest(archers, tw.position)
		if a != null:
			_command(a, "t%d" % _id(tw), {"type": "garrison", "target": _id(tw)}, 10.0)
			army.erase(a)
	army = army.filter(func(u): return u.task()[0] != "garrison")

	# cung thả diều: cận chiến áp sát thì lùi
	if level != EASY:
		for u in army.duplicate():
			if u.kind != "Archer": continue
			var close: Array = _foes_near(s, u.position, 1.8).filter(func(f): return f.kind != "Archer" and f.kind != "Monk")
			if close.is_empty(): continue
			var away: Vector2 = (u.position - close[0].position).normalized() * 3.0 * PPU
			_order.erase(_id(u))
			_command(u, "kite", {"type": "move", "pos": u.position + away}, 0.0)
			army.erase(u)

	# toán quấy rối nhỏ: chỉ cử vài lính gần nhất đi dẹp, không kéo cả đội về
	if not threats.is_empty() and threat_power < 1.2:
		for f in threats.slice(0, 3):
			var u = _nearest(army, f.position)
			if u == null: break
			_attack(u, f)
			army.erase(u)
		threats = []
		threat_power = 0.0

	if not threats.is_empty():
		_push = false
		_raid.clear()
		# yếu hơn thì không ra lẻ: co về dưới castle (castle bắn phụ) rồi mới đánh
		var weak: bool = level != EASY and _power(army) < threat_power * 0.8
		for u in army:
			var t = _best_target(u, threats)
			if t == null: continue
			if weak and t.position.distance_to(home) > 6.0 * PPU and u.position.distance_to(t.position) > 3.0 * PPU:
				_go(u, home + Vector2(front * 1.0, 3.0) * PPU, "d")
			else: _attack(u, t)
		# ít quân: nông dân gần đó hợp sức đánh toán nhỏ, toán to thì chạy về nhà chính
		for p in s.pawns:
			var near: Array = threats.filter(func(f): return f.position.distance_to(p.position) < 5.0 * PPU)
			if near.is_empty(): continue
			if threat_power <= _power(army) + _power(s.pawns) * 0.6 and (threat_power < 3.0 or _power(army) < threat_power):
				_attack(p, _best_target(p, near))
			elif _power(near) > 1.0:
				_go(p, home + Vector2(-front * 3.0, 2.0) * PPU, "f")
		return

	# ---- 3) đánh tỉa nông dân địch ----
	_raid = _raid.filter(func(id): var u = game.cmds.node_of(id); return u != null and u.hp > u.max_hp * 0.35)
	if level != EASY and not _push and _raid.is_empty() and game._match_t >= _raid_next and army.size() >= 4 and not s.foe_pawns.is_empty():
		var pool: Array = army.filter(func(u): return u.kind == "Lancer" or u.kind == "Warrior")
		if pool.size() >= 3:
			_raid = game.cmds.ids_of(pool.slice(0, 3))
			_raid_next = game._match_t + rng.randf_range(50.0, 90.0)
			_raid_side = -_raid_side
	if not _raid.is_empty():
		var squad: Array = []
		for id in _raid:
			var u = game.cmds.node_of(id)
			if u != null: squad.append(u); army.erase(u)
		for u in squad:
			var guards: Array = _foes_near(s, u.position, 5.0).filter(func(f): return f.kind != "Pawn")
			if _power(guards) > _power(squad) * 1.1:       # gặp chủ lực thì chuồn
				_go(u, rally, "r")
				_raid.erase(_id(u))
				continue
			var prey = _nearest(s.foe_pawns, u.position)
			if prey == null: _go(u, rally, "r"); continue
			if u.position.distance_to(prey.position) > 12.0 * PPU:   # vòng sườn (phía bắc/nam) cho khó đỡ
				_go(u, Vector2((home.x + prey.position.x) * 0.5, prey.position.y + _raid_side * 8.0 * PPU), "s")
			else: _attack(u, prey)

	# ---- 4) tổng tấn công ----
	var mine := _power(army)
	var theirs := _power(s.foe_army)
	for b in s.foe_blds:
		if b.built and b.btype == "tower": theirs += 2.0
	var full: bool = game.team_cap[team] >= 40 and s.pawns.size() + s.army.size() >= game.team_cap[team] - 2
	if not _push and theirs < 1.0 and army.size() >= 3 and game._match_t > 420.0: _push = true
	if not _push and army.size() >= (6 if level == EASY else 8) and (mine > theirs * 1.35 + 2.0 or full or (army.size() >= 22 and mine > theirs * 0.9) or (game._match_t > 1100.0 and mine > theirs * 0.9)):
		_push = true
	elif _push and ((army.size() < 4 and theirs >= 1.0) or (mine < theirs * 0.7 and not full)):
		_push = false

	if s.foe_castle == null and game._match_t > 420.0 and army.size() >= 3:   # đập hết nhà đã thấy → đi lùng nốt
		var from: Vector2 = army[army.size() / 2].position
		for u in army: _go(u, vis.hunt(from, u.position), "q")
		return
	if _push and s.foe_castle != null:
		var center := Vector2.ZERO
		for u in army: center += u.position
		center /= maxf(army.size(), 1.0)
		for u in army:
			var near: Array = _foes_near(s, u.position, 6.0)
			if not near.is_empty():
				_attack(u, _best_target(u, near))
			elif level != EASY and u.position.distance_to(center) > 9.0 * PPU and center.distance_to(s.foe_castle.position) < u.position.distance_to(s.foe_castle.position):
				_go(u, center, "j")                      # đứa tụt lại: nhập đoàn
			else:
				var t = _siege_target(u, s)
				if t != null: _attack(u, t)
		return

	for u in army:
		var near: Array = _foes_near(s, u.position, 5.0)
		if not near.is_empty() and _power(near) <= mine: _attack(u, _best_target(u, near))
		elif u.position.distance_to(rally) > 4.0 * PPU: _go(u, rally, "r")
