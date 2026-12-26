extends RefCounted
# Sương mù cho máy: chỉ biết những gì quân / nhà của nó nhìn thấy (cùng tầm nhìn với người chơi),
# nhớ nhà địch và chỗ tài nguyên đã thấy, và cử một nông dân đi dò đường.

const PPU := 64.0
const OX := 80
const OY := 50
const W := 160
const H := 100
const DIRS := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1)]

var game
var team := 1
var rng := RandomNumberGenerator.new()

var _seen := PackedByteArray()     # đã từng thấy
var _perm := PackedByteArray()     # quanh nhà mình: luôn sáng
var _lit := PackedInt32Array()     # == _gen: quân đang nhìn thấy
var _gen := 0
var _at := -1.0
var _baked := {}
var _blds := {}                    # nhà địch đã thấy
var _army := {}                    # lính địch đã thấy: id -> [node, mốc giờ]
var _disc := {}                    # bán kính -> các ô trong hình tròn
var _scout_id := 0
var _goal = null
var _field := {}
var _goal_at := 0.0
var _guess_tried := false

func _init(g, t: int) -> void:
	game = g; team = t
	rng.seed = 8803 + t * 71
	_seen.resize(W * H); _perm.resize(W * H); _lit.resize(W * H)

func _cell(pos: Vector2) -> Vector2i:
	return Vector2i(floori(pos.x / PPU), floori(pos.y / PPU))

func _index(c: Vector2i) -> int:
	var x := c.x + OX; var y := c.y + OY
	return -1 if x < 0 or y < 0 or x >= W or y >= H else y * W + x

func lit(pos: Vector2) -> bool:
	var i := _index(_cell(pos))
	return i >= 0 and (_perm[i] == 1 or _lit[i] == _gen)

func seen(pos: Vector2) -> bool:
	var i := _index(_cell(pos))
	return i >= 0 and _seen[i] == 1

func _stamp(c: Vector2i, r: int, permanent: bool) -> void:
	if not _disc.has(r):
		var list: Array = []
		for dx in range(-r, r + 1):
			for dy in range(-r, r + 1):
				if dx * dx + dy * dy <= r * r: list.append(Vector2i(dx, dy))
		_disc[r] = list
	for o in _disc[r]:
		var i := _index(c + o)
		if i < 0: continue
		_seen[i] = 1
		_lit[i] = _gen
		if permanent: _perm[i] = 1

# Cập nhật tầm nhìn (tối đa 4 lần mỗi giây game).
func update() -> void:
	if game._match_t < _at: return
	_at = game._match_t + 0.25
	_gen += 1
	for f in game.get_tree().get_nodes_in_group("fighter"):
		if f.team == team and not f.is_queued_for_deletion() and not f.is_dead():
			_stamp(_cell(f.position), int(game.SIGHT), false)
	for b in game.get_tree().get_nodes_in_group("building"):
		if b.team == team and not _baked.has(b.get_instance_id()):
			_baked[b.get_instance_id()] = true
			_stamp(_cell(b.position), int(game.HOUSE_SIGHT), true)

# Nhà địch: thấy rồi thì nhớ.
func enemy_buildings() -> Array:
	for b in game.get_tree().get_nodes_in_group("building"):
		if b.team != team and not b.is_queued_for_deletion() and lit(b.global_position): _blds[b.get_instance_id()] = b
	var out: Array = []
	for id in _blds.keys():
		var b = _blds[id]
		if not is_instance_valid(b) or b.is_queued_for_deletion(): _blds.erase(id)
		else: out.append(b)
	return out

func knows_resource(r) -> bool:
	if str(r.get_meta("tool", "")) == "Knife": return lit(r.global_position)   # cừu đi lại
	return seen(r.global_position)

# Lính địch nhìn thấy trong 90 giây gần đây vẫn phải tính tới.
func note_enemy(f) -> void:
	if f.kind != "Pawn": _army[f.get_instance_id()] = [f, game._match_t]

func known_power(table: Dictionary) -> float:
	var p := 0.0
	for id in _army.keys():
		var e: Array = _army[id]
		if not is_instance_valid(e[0]) or e[0].is_dead() or game._match_t - e[1] > 90.0: _army.erase(id)
		else: p += table.get(e[0].kind, 1.0)
	return p

# Chỗ đoán nhà địch: đối diện nhà mình qua giữa đảo (người chơi cũng biết vậy).
func guess(home: Vector2) -> Vector2:
	return Vector2(-home.x, home.y)

# Cử một nông dân đi dò khi chưa thấy nhà địch hoặc thiếu chỗ khai thác. Người dò bị rút khỏi s.pawns.
func scout(s: Dictionary, submit: Callable) -> void:
	var have := {}
	for r in s.res: have[str(r.get_meta("tool", ""))] = true
	var lacking: bool = not (have.has("Axe") and have.has("Pickaxe") and have.has("Knife"))
	if s.foe_castle != null and not lacking: return
	if s.pawns.size() < 6 and not lacking: return
	var p = null
	for x in s.pawns:
		if game.cmds.id_of(x) == _scout_id: p = x; break
	if p == null:
		for x in s.pawns:
			var t: String = x.task()[0]
			if t != "build" and not x.ai_carrying(): p = x; break
		if p == null: return
		_scout_id = game.cmds.id_of(p)
		_goal = null
	var c := _cell(p.position)
	if _goal == null or game._match_t - _goal_at > 100.0 or _close(c, _goal, 4) or (s.foe_castle != null and seen(game.hmap.center(_goal))):
		if _goal == null and game._match_t < _goal_at + 4.0: return     # vừa tìm không ra: nghỉ một lúc
		_pick_goal(s, c)
	if _goal == null: return                  # không còn gì để dò: người này về làm việc
	if not _field.has(c):
		_goal = null
		return
	s.pawns.erase(p)
	if p.task()[0] == "move" and _wp != Vector2.INF and p.position.distance_to(_wp) > 3.0 * PPU: return
	var at := c
	for i in 10:
		var best := at
		for o in DIRS:
			var nb: Vector2i = at + o
			if _field.get(nb, 99999) < _field[best] and game.hmap.step_ok(at, nb): best = nb
		if best == at: break
		at = best
	_wp = game.hmap.center(at)
	submit.call({"type": "move", "pos": _wp, "units": [_scout_id]})

var _wp := Vector2.INF

func _close(a: Vector2i, b: Vector2i, r: int) -> bool:
	return absi(a.x - b.x) <= r and absi(a.y - b.y) <= r

# Đích dò: trước hết là chỗ đoán nhà địch, sau đó là các vùng còn tối, gần nhà trước.
func _pick_goal(s: Dictionary, from: Vector2i) -> void:
	_goal = null; _wp = Vector2.INF; _goal_at = game._match_t
	var home: Vector2 = s.castle.position
	var want := Vector2i.ZERO
	var found := false
	if s.foe_castle == null and not _guess_tried:
		want = _cell(guess(home)) + Vector2i(0, 5); found = true
	else:
		var bd := INF
		for i in 60:
			var c := Vector2i(rng.randi_range(-68, 68), rng.randi_range(-42, 42))
			if not game.hmap.walkable.get(c, false) or seen(game.hmap.center(c)): continue
			var d: float = game.hmap.center(c).distance_to(home) + rng.randf() * 600.0
			if d < bd: bd = d; want = c; found = true
	if not found: return
	_spread(want)
	if _field.has(from):
		_goal = want
		_guess_tried = true

# Lùng nốt nhà địch còn khuất: cả toán đi tới một vùng đang tối, từng chặng một.
var _hunt := Vector2i.ZERO
var _hunt_field := {}
var _hunt_at := 0.0

func hunt(group: Vector2, unit: Vector2) -> Vector2:
	if _hunt_field.is_empty() or game._match_t >= _hunt_at or group.distance_to(game.hmap.center(_hunt)) < 5.0 * PPU or lit(game.hmap.center(_hunt)):
		var best := Vector2i.ZERO; var bd := INF
		for i in 80:
			var c := Vector2i(rng.randi_range(-68, 68), rng.randi_range(-42, 42))
			if not game.hmap.walkable.get(c, false) or lit(game.hmap.center(c)): continue
			var d: float = game.hmap.center(c).distance_to(group) + rng.randf() * 900.0 + (1500.0 if seen(game.hmap.center(c)) else 0.0)
			if d < bd: bd = d; best = c
		_hunt = best; _hunt_at = game._match_t + 45.0
		var keep := _field
		_spread(best)
		_hunt_field = _field
		_field = keep
	var at := _cell(unit)
	if not _hunt_field.has(at): return game.hmap.center(_hunt)
	for i in 12:
		var next := at
		for o in DIRS:
			var nb: Vector2i = at + o
			if _hunt_field.get(nb, 99999) < _hunt_field[next] and game.hmap.step_ok(at, nb): next = nb
		if next == at: break
		at = next
	return game.hmap.center(at)

# Loang khoảng cách từ đích (tìm đường của lính bỏ cuộc khi quá xa nên đi từng chặng).
func _spread(to: Vector2i) -> void:
	_field = {}
	var start := to
	for r in 8:
		var ok := false
		for dx in range(-r, r + 1):
			for dy in range(-r, r + 1):
				if not ok and game.hmap.walkable.get(to + Vector2i(dx, dy), false):
					start = to + Vector2i(dx, dy); ok = true
		if ok: break
	_field[start] = 0
	var q: Array = [start]
	var h := 0
	while h < q.size():
		var c: Vector2i = q[h]; h += 1
		var v: int = _field[c] + 1
		for o in DIRS:
			var nb: Vector2i = c + o
			if _field.has(nb) or not game.hmap.step_ok(nb, c): continue
			_field[nb] = v; q.append(nb)
