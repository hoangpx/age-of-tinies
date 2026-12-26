class_name Menu
extends CanvasLayer
# Sảnh chung: số người online, rank, Find match, đấu máy, xem 2 máy, lịch sử đấu, bảng kết quả.

const RANKS := [["Peasant", 0], ["Squire", 3], ["Soldier", 8], ["Knight", 15], ["Captain", 25], ["Baron", 40], ["Duke", 60], ["King", 85]]   # theo số trận dương (thắng - thua)
const STARS := ["I", "II", "III", "IV", "V"]
const LEVELS := ["Easy", "Normal", "Hard", "Insane"]

var game                          # Builder
var online: Online
var page := ""                    # "" = đang ẩn
var level := 1                    # mức máy (đấu máy), và máy Đỏ khi xem
var level_blue := 1               # máy Xanh khi xem
var reveal := false
var _root: Control
var _dim: ColorRect
var _box: VBoxContainer
var _status: Label
var _find_btn: Button
var _counts: Label
var _rank: Label
var _accept: Control               # lớp phủ toàn màn hình + hộp Accept
var _accept_label: Label
var _accept_btn: Button
var _accept_t := 0.0
var _queue_t := 0.0
var _hud: Control                 # icon trong trận: tua nhanh (khi xem 2 máy)
var _watch_info: Control          # bảng tài nguyên 2 máy (khi xem)
var _watch_vals: Array = []       # [phe] -> {khóa: Label}
var _speed_btn: Button

static func rank_name(score: int) -> String:
	var wins := maxi(score, 0)   # âm thì vẫn ở bậc thấp nhất
	var i := 0
	while i + 1 < RANKS.size() and wins >= RANKS[i + 1][1]: i += 1
	if i == RANKS.size() - 1: return RANKS[i][0]
	var span: float = RANKS[i + 1][1] - RANKS[i][1]
	return "%s %s" % [RANKS[i][0], STARS[clampi(int((wins - RANKS[i][1]) / span * 5.0), 0, 4)]]

func setup(g, o: Online) -> void:
	game = g
	online = o
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)
	_dim = ColorRect.new()
	_dim.color = Color(0.03, 0.08, 0.12, 0.88)
	_dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(_dim)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(center)
	_box = VBoxContainer.new()
	_box.add_theme_constant_override("separation", 22)
	_box.custom_minimum_size = Vector2(1100, 0)
	center.add_child(_box)

	_hud = Control.new()
	_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_hud)
	# cùng hàng với bánh răng + đồng hồ
	_speed_btn = Button.new()
	_speed_btn.flat = true
	_speed_btn.focus_mode = Control.FOCUS_NONE
	_speed_btn.icon = _forward_icon()
	_speed_btn.position = Vector2(320, 33)
	_speed_btn.size = Vector2(110, 110)
	_speed_btn.add_theme_font_size_override("font_size", 52)
	_speed_btn.pressed.connect(func(): game.play_sfx("click"); _cycle_speed())
	_hud.add_child(_speed_btn)
	_build_watch_bar()

	_accept = Control.new()
	_accept.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.add_child(_accept)
	var blur := ColorRect.new()                 # chặn luôn bấm xuyên xuống dưới
	blur.set_anchors_preset(Control.PRESET_FULL_RECT)
	var sh := Shader.new()
	sh.code = """shader_type canvas_item;
uniform sampler2D screen : hint_screen_texture, filter_linear_mipmap;
void fragment() {
	vec3 c = textureLod(screen, SCREEN_UV, 3.5).rgb;
	COLOR = vec4(c * 0.18, 1.0);
}"""
	var mat := ShaderMaterial.new()
	mat.shader = sh
	blur.material = mat
	_accept.add_child(blur)
	var ac := CenterContainer.new()
	ac.set_anchors_preset(Control.PRESET_FULL_RECT)
	_accept.add_child(ac)
	var panel := PanelContainer.new()
	ac.add_child(panel)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.07, 0.13, 0.17, 1.0)
	sb.border_color = Color(1.0, 0.85, 0.35)
	sb.set_border_width_all(6)
	sb.set_corner_radius_all(16)
	sb.set_content_margin_all(48)
	panel.add_theme_stylebox_override("panel", sb)
	var av := VBoxContainer.new()
	av.add_theme_constant_override("separation", 24)
	av.custom_minimum_size = Vector2(900, 0)
	panel.add_child(av)
	_accept_label = _label("", 60)
	av.add_child(_accept_label)
	_accept_btn = _button("ACCEPT", func(): online.accept(); _accept_btn.disabled = true, 80, Vector2(0, 170))
	av.add_child(_accept_btn)
	av.add_child(_button("Decline", func(): online.decline(); _accept.visible = false, 44, Vector2(0, 90)))
	_accept.visible = false
	online.changed.connect(_refresh)
	online.message.connect(_on_message)
	close()

# Bảng khi xem 2 máy: mỗi phe một hàng icon + số, nằm giữa phía trên.
const WATCH_ICONS := {
	"Wood": "Pawn and Resources/Wood/Wood Resource/Wood Resource.png",
	"Gold": "UI Elements/Icons/Icon_03.png",
	"Meat": "Pawn and Resources/Meat/Meat Resource/Meat Resource.png",
	"pop": "UI Elements/Human Avatars/Avatars_05.png",
	"kills": "UI Elements/Icons/Icon_05.png",
}

func _build_watch_bar() -> void:
	var holder := CenterContainer.new()
	holder.position = Vector2(0, 16)
	holder.size = Vector2(game.get_viewport().get_visible_rect().size.x, 180)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(holder)
	var grid := GridContainer.new()
	grid.columns = 1 + WATCH_ICONS.size()
	grid.add_theme_constant_override("h_separation", 44)
	grid.add_theme_constant_override("v_separation", 8)
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(grid)
	for t in 2:
		var name := _outlined("", Color(0.55, 0.8, 1.0) if t == 0 else Color(1.0, 0.55, 0.5))
		name.custom_minimum_size = Vector2(340, 0)
		grid.add_child(name)
		var vals := {"name": name}
		for key in WATCH_ICONS:
			var cell := HBoxContainer.new()
			cell.custom_minimum_size = Vector2(190, 0)
			cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var icon := TextureRect.new()
			icon.texture = load(game.ART + WATCH_ICONS[key])
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Vector2(80, 80)
			cell.add_child(icon)
			vals[key] = _outlined("", Color.WHITE)
			cell.add_child(vals[key])
			grid.add_child(cell)
		_watch_vals.append(vals)
	_watch_info = holder

func _outlined(t: String, color: Color) -> Label:
	var l := _label(t, 48, color)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 10)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l

func _update_watch_bar() -> void:
	var pop := [0, 0]
	for f in game.get_tree().get_nodes_in_group("fighter"):
		if not f.is_dead(): pop[f.team] += 1
	for t in 2:
		var r: Dictionary = game.team_res[t]
		var v: Dictionary = _watch_vals[t]
		v["name"].text = "%s (%s)" % [game.TEAM_COLOR[t], LEVELS[game._level_blue if t == 0 else game._level]]
		for key in ["Wood", "Gold", "Meat"]: v[key].text = str(r[key])
		v["pop"].text = "%d/%d" % [pop[t], game.team_cap[t]]
		v["kills"].text = str(int(game.stats[t]["kills"]))

# ---------- khung ----------
func _label(t: String, size: int, color := Color.WHITE) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l

func _button(t: String, cb: Callable, size := 56, min_size := Vector2(0, 118)) -> Button:
	var b := Button.new()
	b.text = t
	b.custom_minimum_size = min_size
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", size)
	game._style_btn(b)
	b.pressed.connect(func(): game.play_sfx("click"); cb.call())
	return b

func _row(children: Array) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 20)
	for c in children:
		c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.add_child(c)
	return h

func _clear(name: String) -> void:
	page = name
	for c in _box.get_children():
		_box.remove_child(c)
		c.queue_free()
	_status = null; _find_btn = null; _counts = null; _rank = null
	_dim.visible = true
	_box.visible = true

func close() -> void:
	_clear("")
	_dim.visible = false
	_box.visible = false

func is_open() -> bool: return page != ""

# ---------- sảnh ----------
func show_main() -> void:
	_clear("main")
	_box.add_child(_label("AGE OF TINIES", 100, Color(1.0, 0.85, 0.35)))
	_counts = _label("", 46, Color(0.6, 1.0, 0.7))
	_box.add_child(_counts)
	var name := LineEdit.new()
	name.text = str(online.account.get("name", ""))
	name.max_length = 16
	name.alignment = HORIZONTAL_ALIGNMENT_CENTER
	name.add_theme_font_size_override("font_size", 52)
	name.custom_minimum_size = Vector2(0, 90)
	name.text_submitted.connect(func(t): online.set_player_name(t); name.release_focus())
	name.focus_exited.connect(func(): online.set_player_name(name.text))
	_box.add_child(name)
	_rank = _label("", 52)
	_box.add_child(_rank)
	_find_btn = _button("Find match", _toggle_find, 72, Vector2(0, 160))
	_box.add_child(_find_btn)
	_status = _label("", 40)
	_box.add_child(_status)
	_box.add_child(_row([_button("Play vs AI", show_ai), _button("Watch AI vs AI", show_watch)]))
	_box.add_child(_button("Match history", show_history))
	_refresh()

func _level_button(title := "AI", prop := "level") -> Button:
	var lv := _button("%s: %s" % [title, LEVELS[get(prop)]], func(): pass, 56)
	lv.pressed.connect(func():
		set(prop, (int(get(prop)) + 1) % LEVELS.size())
		lv.text = "%s: %s" % [title, LEVELS[get(prop)]])
	return lv

func show_ai() -> void:
	_clear("ai")
	_box.add_child(_label("Play vs AI", 90, Color(1.0, 0.85, 0.35)))
	_box.add_child(_level_button())
	var rv := _button("Map: " + ("Revealed" if reveal else "Fog of war"), func(): pass, 56)
	rv.pressed.connect(func(): reveal = not reveal; rv.text = "Map: " + ("Revealed" if reveal else "Fog of war"))
	_box.add_child(rv)
	_box.add_child(_button("Start", func(): game.start_match("ai", level, reveal); close(), 72, Vector2(0, 160)))
	_box.add_child(_button("Back", show_main))

func show_watch() -> void:
	_clear("watch")
	_box.add_child(_label("Watch AI vs AI", 90, Color(1.0, 0.85, 0.35)))
	_box.add_child(_level_button("Blue AI", "level_blue"))
	_box.add_child(_level_button("Red AI", "level"))
	_box.add_child(_button("Start", func(): game.start_match("watch", level, true, level_blue); close(), 72, Vector2(0, 160)))
	_box.add_child(_button("Back", show_main))

func _toggle_find() -> void:
	if online.state == "queued": online.cancel()
	elif online.state == "idle":
		_queue_t = 0.0
		online.find_match()

func _refresh() -> void:
	if page != "main" or _status == null: return
	var on := online.state != "offline"
	_counts.text = "%d online   ·   %d searching   ·   %d matches" % [online.stats["online"], online.stats["queue"], online.stats["matches"]] if on else "Offline"
	if online.me.is_empty(): _rank.text = ""
	else:
		var w := int(online.me["wins"])
		var l := int(online.me["losses"])
		_rank.text = "%s   ·   %+d   ·   %dW %dL" % [rank_name(w - l), w - l, w, l]
	_find_btn.disabled = not online.state in ["idle", "queued"]
	_find_btn.text = "Cancel search" if online.state == "queued" else "Find match"
	match online.state:
		"offline": _status.text = "Connecting to the lobby..."
		"queued": _status.text = "Searching... " + History.clock(_queue_t)
		_: _status.text = ""

func _on_message(m: Dictionary) -> void:
	match str(m.get("t", "")):
		"found":
			_accept_t = float(m["seconds"])
			var o: Dictionary = m["opponent"]
			_accept_label.text = "Match found!\nvs %s\n%s" % [o["name"], rank_name(int(o["wins"]) - int(o["losses"]))]
			_accept_btn.disabled = false
			_accept.visible = true
		"start", "idle", "requeue": _accept.visible = false

# ---------- lịch sử ----------
func show_history() -> void:
	_clear("history")
	_box.add_child(_label("Match history", 72))
	var list := History.load_all(game.profile)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(1500, 900)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(v)
	for e in list:
		var entry: Dictionary = e
		var extra := ""
		if entry.has("score"): extra = "   " + rank_name(int(entry["score"]))
		var b := _button("%s   %s   vs %s   %s   K/D %d/%d%s" % [str(entry["date"]).left(16).replace("T", " "), "WIN" if entry["won"] else "LOSS",
			entry["opponent"], History.clock(entry["time"]), int(entry["me"]["kills"]), int(entry["me"]["deaths"]), extra],
			func(): show_result(entry, "history"), 38, Vector2(0, 84))
		v.add_child(b)
	if list.is_empty(): v.add_child(_label("No matches yet", 48))
	_box.add_child(scroll)
	_box.add_child(_button("Back", show_main))

func show_result(e: Dictionary, back := "match") -> void:
	_clear("result")
	_box.add_child(_label("VICTORY" if e["won"] else "DEFEAT", 110, Color(0.3, 1.0, 0.4) if e["won"] else Color(1.0, 0.4, 0.4)))
	var head := "vs %s   ·   %s" % [e["opponent"], History.clock(e["time"])]
	if e.has("score"): head += "   ·   %s (%+d)" % [rank_name(int(e["score"])), int(e["score"])]
	_box.add_child(_label(head, 46))
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 80)
	for h in ["", "You", "Opponent"]: grid.add_child(_label(h, 46, Color(1.0, 0.85, 0.35)))
	for r in History.rows(e):
		var n := _label(r[0], 40)
		n.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		n.custom_minimum_size = Vector2(520, 0)
		grid.add_child(n)
		grid.add_child(_label(str(r[1]), 40))
		grid.add_child(_label(str(r[2]), 40))
	var cc := CenterContainer.new()
	cc.add_child(grid)
	_box.add_child(cc)
	if back == "history":
		_box.add_child(_button("Back", show_history))
	else:
		_box.add_child(_row([_button("View map", close), _button("Back to lobby", game.back_to_lobby)]))

# ---------- trong trận ----------
func _on_menu_pressed() -> void:
	game._close_settings()
	if game.spectator or game._match_over:
		game.back_to_lobby()
		return
	_clear("leave")
	var note := "It counts as a loss." if game.is_online() else "This match will be lost."
	_box.add_child(_label("Leave the match?\n" + note, 64))
	_box.add_child(_row([_button("Leave", _leave), _button("Resume", _stay)]))
	get_tree().paused = not game.is_online()   # online không được dừng trận

var _hold_label: Label
var _hold_text := ""
var _hold_t := 0.0

# Online: trận đứng yên chờ vào lại.
func show_hold(text: String, seconds: float) -> void:
	_clear("hold")
	_hold_text = text; _hold_t = seconds
	_hold_label = _label("", 64)
	_box.add_child(_hold_label)
	_box.add_child(_button("Leave match (counts as a loss)", func(): game.back_to_lobby(), 44, Vector2(0, 100)))
	_update_hold()

func _update_hold() -> void:
	_hold_label.text = "%s\n%d" % [_hold_text, int(ceil(maxf(_hold_t, 0.0)))]

func ask_surrender() -> void:
	_clear("leave")
	_box.add_child(_label("Surrender this match?\nIt counts as a loss.", 64))
	_box.add_child(_row([_button("Surrender", func(): get_tree().paused = false; close(); game.surrender()), _button("Keep playing", _stay)]))
	get_tree().paused = not game.is_online()

func _leave() -> void:
	get_tree().paused = false
	game.back_to_lobby()

func _stay() -> void:
	get_tree().paused = false
	close()

# Icon "tua nhanh" (hai tam giác), viền tối cho hợp bộ icon.
func _forward_icon() -> ImageTexture:
	var img := Image.create(104, 80, false, Image.FORMAT_RGBA8)
	for y in range(80):
		for x in range(104):
			var best := -999.0      # độ sâu bên trong tam giác (px)
			for left in [6.0, 52.0]:
				var dx: float = x - left
				var inside: float = minf(dx, (46.0 - dx) * 0.62 - absf(y - 40.0) * 0.78)
				best = maxf(best, inside)
			if best >= 5.0: img.set_pixel(x, y, Color(0.96, 0.91, 0.76))
			elif best >= -1.0: img.set_pixel(x, y, Color(0.12, 0.14, 0.22))
	return ImageTexture.create_from_image(img)

func _cycle_speed() -> void:
	Engine.time_scale = {1.0: 2.0, 2.0: 4.0, 4.0: 1.0}.get(Engine.time_scale, 1.0)

func _process(delta: float) -> void:
	var real := delta / maxf(Engine.time_scale, 0.001)
	var bare: bool = page == "" and not (game._settings_panel != null and game._settings_panel.visible)
	_hud.visible = bare
	_speed_btn.visible = game.spectator
	_speed_btn.text = "x%d" % int(Engine.time_scale) if Engine.time_scale > 1.0 else ""
	_watch_info.visible = game.spectator and bare
	if _watch_info.visible: _update_watch_bar()
	for c in game._top_hud: c.visible = not game.spectator
	if _accept.visible:
		_accept_t -= real
		if _accept_t <= 0.0: _accept.visible = false
	if page == "hold":
		_hold_t -= real
		_update_hold()
	if online.state == "queued":
		_queue_t += real
		_refresh()
