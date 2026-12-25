class_name History
extends RefCounted
# Lịch sử đấu lưu trên máy (user://). Mỗi trận một Dictionary, mới nhất đứng đầu.

const KEEP := 100

static func path(profile: String) -> String:
	return "user://history%s.json" % profile

static func load_all(profile: String) -> Array:
	var f := FileAccess.open(path(profile), FileAccess.READ)
	if f == null: return []
	var d = JSON.parse_string(f.get_as_text())
	return d if d is Array else []

static func save_all(profile: String, list: Array) -> void:
	var f := FileAccess.open(path(profile), FileAccess.WRITE)
	if f != null: f.store_string(JSON.stringify(list.slice(0, KEEP)))

static func add(profile: String, entry: Dictionary) -> void:
	var list := load_all(profile)
	list.push_front(entry)
	save_all(profile, list)

# Điền số trận dương (thắng - thua) sau trận (server báo sau khi trận xong).
static func set_score(profile: String, match_id: String, score: int) -> void:
	var list := load_all(profile)
	for e in list:
		if e.get("id", "") == match_id:
			e["score"] = score
			save_all(profile, list)
			return

static func clock(sec: float) -> String:
	return "%d:%02d" % [int(sec) / 60, int(sec) % 60]

# Bảng số liệu hai phe của một trận (dùng cho màn kết thúc và lịch sử).
static func rows(e: Dictionary) -> Array:
	var a: Dictionary = e["me"]
	var b: Dictionary = e["foe"]
	var out: Array = []
	for r in [["Units killed", "kills"], ["Units lost", "deaths"], ["Buildings destroyed", "razed"], ["Buildings lost", "blds_lost"],
			["Units trained", "trained"], ["Buildings built", "built"], ["Wood gathered", "wood"], ["Gold gathered", "gold"], ["Meat gathered", "meat"]]:
		out.append([r[0], int(a.get(r[1], 0)), int(b.get(r[1], 0))])
	return out
