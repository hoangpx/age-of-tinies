class_name SelectBar
extends CanvasLayer
# Nút chọn quân và lệnh theo vùng (dành cho cảm ứng, chuột cũng dùng được).
#   Trái : nông dân rảnh · quét vùng · chọn theo loại lính
#   Phải : tấn công vùng · thủ vùng · bỏ chọn (hiện khi đang chọn quân)

const KINDS := ["Warrior", "Archer", "Lancer", "Monk"]
const BTN := Vector2(290, 104)
const ON := Color(1.0, 0.85, 0.35)

const MARK_ATTACK := Color(1.0, 0.32, 0.30)    # cùng màu MoveMarker "attack"
const MARK_DEFEND := Color(0.35, 0.75, 1.0)    # cùng màu MoveMarker "defend"
var game                              # Builder
var area_mode := false                # đang chờ quét vùng chọn
var pending := ""                     # "attack" | "defend": đang chờ chạm chọn tâm vùng
var _left: VBoxContainer
var _right: VBoxContainer
var _idle_btn: Button
var _area_btn: Button
var _kind_btns := {}
var _attack_btn: Button
var _defend_btn: Button
var _rect: Control                    # khung quét trên màn hình
var _zones: Node2D                    # ký hiệu đánh dấu vùng trên bản đồ
var _from := Vector2.ZERO
var _to := Vector2.ZERO
var _dragging := false
var _t := 0.0

func setup(g) -> void:
	game = g
	layer = 5
	_left = _column()
	_idle_btn = _button(_left, "Idle workers", _pick_idle)
	_area_btn = _button(_left, "Select area", _toggle_area)
	for k in KINDS:
		_kind_btns[k] = _button(_left, k, _pick_kind.bind(k))
	_right = _column()
	_attack_btn = _button(_right, "Attack area", _toggle_pending.bind("attack"))
	_defend_btn = _button(_right, "Defend area", _toggle_pending.bind("defend"))
	_button(_right, "Cancel", cancel)
	_rect = Control.new()
	_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rect.draw.connect(_draw_rect_box)
	add_child(_rect)
	_zones = Node2D.new()
	_zones.z_index = 1100
	_zones.draw.connect(_draw_zones)
	game.add_child(_zones)
	_refresh()

func _column() -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	add_child(v)
	return v

func _button(box: VBoxContainer, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = BTN
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 40)
	game._style_btn(b)
	b.pressed.connect(cb)
	box.add_child(b)
	return b

func active() -> bool:
	return not (game.spectator or game._match_over or (game.menu != null and game.menu.is_open()))

# ---------- chọn quân ----------
func _mine() -> Array:
	return game.get_tree().get_nodes_in_group("fighter").filter(func(f):
		return is_instance_valid(f) and f.team == game.local_team and not f.is_dead())

func idle_pawns() -> Array:
	return _mine().filter(func(f): return f.kind == "Pawn" and f.task()[0] == "idle")

func _pick_idle() -> void:
	_reset_modes()
	var idle := idle_pawns()
	if idle.is_empty():
		game._show_msg("No idle workers")
		return
	game._select_units(idle)
	_look_at(idle)

func _pick_kind(kind: String) -> void:
	_reset_modes()
	var list := _mine().filter(func(f): return f.kind == kind)
	if list.is_empty(): return
	game._select_units(list)
	_look_at(list)

# Không ai trong nhóm vừa chọn đang trên màn hình → đưa khung nhìn tới đó.
func _look_at(units: Array) -> void:
	var view: Rect2 = game._view_rect()
	var best = units[0]
	for u in units:
		if view.has_point(u.position): return
		if u.position.distance_squared_to(view.get_center()) < best.position.distance_squared_to(view.get_center()): best = u
	game._cam.position = best.position

func cancel() -> void:
	_reset_modes()
	game._cancel_build()
	game._clear_selection()

func _reset_modes() -> void:
	area_mode = false
	pending = ""
	_dragging = false
	_rect.queue_redraw()
	_refresh()

func _toggle_area() -> void:
	var on := not area_mode
	_reset_modes()
	area_mode = on
	if on:
		game._cancel_build()
		game._show_msg("Drag across your units")
	_refresh()

func _toggle_pending(mode: String) -> void:
	var on := pending != mode
	_reset_modes()
	if on:
		game._cancel_build()
		pending = mode
		game._show_msg("Tap the area to %s" % mode)
	_refresh()

# Builder hỏi khi người chơi chạm bản đồ: true = lần chạm này là để đặt vùng.
func take_tap(world: Vector2) -> bool:
	if pending == "": return false
	game._send({"type": "zone", "mode": pending, "pos": world})
	game._spawn_move_marker(world, pending)
	_reset_modes()
	return true

# ---------- quét vùng (toạ độ màn hình) ----------
func drag_start(p: Vector2) -> void:
	_from = p
	_to = p
	_dragging = true
	_rect.queue_redraw()

func drag_move(p: Vector2) -> void:
	if not _dragging: return
	_to = p
	_rect.queue_redraw()

func drag_cancel() -> void:
	_dragging = false
	_rect.queue_redraw()

func drag_end() -> void:
	if not _dragging: return
	var inv: Transform2D = game.get_viewport().get_canvas_transform().affine_inverse()
	var box := Rect2(inv * _from, Vector2.ZERO).expand(inv * _to)
	var hit := _mine().filter(func(f): return box.has_point(f.position + Vector2(0, -28)))
	var army := hit.filter(func(f): return f.kind != "Pawn")
	_reset_modes()
	if not army.is_empty(): game._select_units(army)          # có lính thì không lấy kèm nông dân
	elif not hit.is_empty(): game._select_units(hit)

func _draw_rect_box() -> void:
	if not _dragging: return
	var r := Rect2(_from, Vector2.ZERO).expand(_to)
	_rect.draw_rect(r, Color(ON, 0.18))
	_rect.draw_rect(r, ON, false, 4.0)

# ---------- vùng tấn công / phòng thủ đang có ----------
func _draw_zones() -> void:          # chỉ hiện vùng của lính ĐANG CHỌN
	var seen := {}
	for f in _mine():
		if not f in game._selected: continue
		var t: Array = f.task()
		if not str(t[0]).ends_with("_zone"): continue
		seen["%s %d %d" % [t[0], int(t[3].x / 64.0), int(t[3].y / 64.0)]] = [t[0], t[3]]
	for z in seen.values():
		# giống hệt ký hiệu khi chạm ra lệnh (MoveMarker), nhưng lặp lại suốt
		var col := MARK_ATTACK if z[0] == "attack_zone" else MARK_DEFEND
		var c: Vector2 = z[1]
		var t := fmod(Time.get_ticks_msec() / 900.0, 1.0)
		_zones.draw_set_transform(c, 0.0, Vector2(1.0, MoveMarker.FLAT))
		_zones.draw_arc(Vector2.ZERO, 10.0 + t * 34.0, 0.0, TAU, 40, Color(col, (1.0 - t) * 0.9), 5.0, true)
		_zones.draw_set_transform(Vector2.ZERO)
		var tip := c + Vector2(0, -12.0 * absf(sin(t * PI)))
		_zones.draw_polyline(PackedVector2Array([tip + Vector2(-15, -10), tip, tip + Vector2(15, -10)]), col, 6.0, true)

func _show_panels() -> void:         # ẩn/hiện ngay theo lựa chọn (chạy mỗi khung hình)
	var on := active()
	var picked: bool = not game._selected.is_empty()
	_left.visible = on
	_right.visible = on and (picked or area_mode or pending != "")
	_attack_btn.visible = picked
	_defend_btn.visible = picked
	_area_btn.modulate = ON if area_mode else Color.WHITE
	_attack_btn.modulate = ON if pending == "attack" else Color.WHITE
	_defend_btn.modulate = ON if pending == "defend" else Color.WHITE

func _refresh() -> void:             # số đếm trên nút (chạy 5 lần/giây)
	if _left == null or _right == null: return
	_show_panels()
	var on := active()
	if not on: return
	var count := {}
	for f in _mine(): count[f.kind] = int(count.get(f.kind, 0)) + 1
	_idle_btn.text = "Idle workers (%d)" % idle_pawns().size()
	for k in KINDS:
		_kind_btns[k].visible = count.has(k)
		_kind_btns[k].text = "%s (%d)" % [k, int(count.get(k, 0))]

func _process(delta: float) -> void:
	var vp: Vector2 = game.get_viewport().get_visible_rect().size
	_left.position = Vector2(30, vp.y - _left.size.y - 70)
	_right.position = Vector2(vp.x - BTN.x - 30, vp.y - _right.size.y - 70)
	_left.reset_size()
	_right.reset_size()
	if not active() and (area_mode or pending != ""): _reset_modes()
	_show_panels()
	_t -= delta / maxf(Engine.time_scale, 0.001)
	if _t <= 0.0:
		_t = 0.2
		_refresh()
	_zones.queue_redraw()
