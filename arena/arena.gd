extends SceneTree
# Một trận AI vs AI không cửa sổ. Tham số: --a=AI_A --b=AI_B --map=N [--swap]
var g
var f := 0
var a := "AI_BASE"
var b := "AI_BASE"
var map := 0
var swap := false
const LIMIT := 1500.0   # giây game; quá giờ = hoà (chấm điểm để tham khảo)

func _initialize():
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--a="): a = arg.trim_prefix("--a=")
		elif arg.begins_with("--b="): b = arg.trim_prefix("--b=")
		elif arg.begins_with("--map="): map = int(arg.trim_prefix("--map="))
		elif arg == "--swap": swap = true
	g = load("res://Main.tscn").instantiate()
	root.add_child(g)

func _process(_d):
	f += 1
	if f == 5:
		g.menu.close()
		g._gen_count = map
		g.start_match("watch", 2, true)
		var names := [b, a] if swap else [a, b]
		g.bots = []
		for t in 2:
			var bot = load("res://arena/%s.gd" % names[t]).new()
			bot.setup(g, t, 2)
			g.bots.append(bot)
	if f > 5 and (g._match_over or g._match_t >= LIMIT):
		var team_a := 1 if swap else 0
		var w := "draw"
		if g._match_over: w = "A" if g._winner == team_a else "B"
		print("RESULT map=%d swap=%d winner=%s time=%d A=%s B=%s" % [map, int(swap), w, int(g._match_t), _info(team_a), _info(1 - team_a)])
		quit()
	return false

func _info(t: int) -> String:
	var army := 0; var pawns := 0; var blds := 0
	for u in get_nodes_in_group("fighter"):
		if u.team == t and not u.is_dead():
			if u.kind == "Pawn": pawns += 1
			else: army += 1
	for x in get_nodes_in_group("building"):
		if x.team == t and not x.is_dead(): blds += 1
	return "{pawns:%d,army:%d,blds:%d,kills:%d}" % [pawns, army, blds, int(g.stats[t]["kills"])]
