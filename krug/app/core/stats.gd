# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Статистика прослушиваний: события, слияние, топ.

var events: Array = []
var summary := {}                  # саммари для телефона: отчёты по годам приходят с компа
var last_added: Array = []         # что последний merge() добавил (для диджея: обучить новое)
var _path := "user://krug/stats.json"
var _dir := ""
var test := false
const COUNT_MS := 30000
const MONTH_NAMES := ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
	"Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]
const MONTH_SHORT := ["Янв", "Фев", "Мар", "Апр", "Май", "Июн", "Июл", "Авг", "Сен", "Окт", "Ноя", "Дек"]

func setup(dir_path: String) -> void:
	_dir = dir_path
	_path = dir_path + "stats.json"
	var f := FileAccess.open(_path, FileAccess.READ)
	if f != null:
		var parsed = JSON.parse_string(f.get_as_text())
		if parsed is Array:
			var seen := {}
			var clean: Array = []
			for e in parsed:
				if not (e is Dictionary) or not e.has("t"):
					continue
				var k := _key(e)
				if seen.has(k):
					continue
				seen[k] = true
				clean.append(e)
			events = clean
			if clean.size() != parsed.size():
				save()
	var sf := FileAccess.open(dir_path + "summary.json", FileAccess.READ)
	if sf != null:
		var parsed_s = JSON.parse_string(sf.get_as_text())
		if parsed_s is Dictionary:
			summary = parsed_s

## Открывает событие и сразу пишет на диск: сбой не съест запись.
func open(ev: Dictionary) -> Dictionary:
	if test:
		ev["x"] = 1
	events.append(ev)
	save()
	return ev

func save() -> void:
	var f := FileAccess.open(_path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(events))

func save_summary() -> void:
	if _dir == "":
		return
	var f := FileAccess.open(_dir + "summary.json", FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(summary))

## Возвращает число добавленных событий; дубликаты не считаются.
func merge(remote: Array) -> int:
	var have := {}
	var hist := {}
	last_added = []
	for e in events:
		have[_key(e)] = e
		if str(e.get("d", "")) == "vlc":
			hist[_ts_key(e)] = e
	var added := 0
	var changed := 0
	for e in remote:
		if not (e is Dictionary) or not e.has("t"):
			continue
		if int(e.get("x", 0)) != 0:
			continue
		var tk := _ts_key(e)
		if hist.has(tk):
			# это же прослушивание уже пришло из истории «Музыкальных итогов»
			var h: Dictionary = hist[tk]
			if int(e.get("ms", 0)) > int(h.get("ms", 0)):
				h["ms"] = int(e.get("ms", 0))
				changed += 1
			continue
		var k := _key(e)
		if have.has(k):
			var own: Dictionary = have[k]
			if int(e.get("ms", 0)) > int(own.get("ms", 0)):
				own["ms"] = int(e.get("ms", 0))
				changed += 1
			continue
		have[k] = e
		events.append(e)
		last_added.append(e)
		added += 1
	if added > 0 or changed > 0:
		save()
	return added

## Телефон хранит только саммари (отчёты) и свой диff до отправки. Саммари приходит с компа.
func set_summary(data, since := 0, own_id := "") -> void:
	if not (data is Dictionary):
		return
	summary = data
	save_summary()
	if own_id == "":
		return
	# в diff остаются только собственные прослушивания после начала привязки, ещё не отправленные
	var kept: Array = []
	for e in events:
		if not (e is Dictionary) or not e.has("t"):
			continue
		if int(e.get("x", 0)) != 0:
			continue
		if str(e.get("d", "")) != own_id:
			continue
		if int(e.get("s", 0)) < since:
			continue
		kept.append(e)
	if kept.size() != events.size():
		events = kept
		save()

## Убрать отправленные на комп события из diff (после подтверждения).
func drop_keys(keys: Dictionary) -> void:
	var kept: Array = []
	for e in events:
		if e is Dictionary and keys.has(_key(e)):
			continue
		kept.append(e)
	if kept.size() != events.size():
		events = kept
		save()

## Отчёты всех лет для отправки на телефон (считаются по полным событиям компа).
func summary_export(by_id: Dictionary = {}) -> Dictionary:
	var ys: Array = []
	var reps := {}
	for y in years():
		var yv := int(y)
		ys.append(yv)
		reps[str(yv)] = year_report(yv, by_id)
	return {"years": ys, "reports": reps}

## Заменяет свои события общим мерджем, который вернул комп.
func adopt(merged: Array) -> void:
	var clean: Array = []
	for e in merged:
		if e is Dictionary and e.has("t"):
			clean.append(e)
	events = clean
	save()

func top(limit := 25) -> Array:
	var acc := {}
	for e in events:
		var t := str(e.get("t", ""))
		if not acc.has(t):
			acc[t] = {"t": t, "a": str(e.get("a", "")), "n": str(e.get("n", "")), "plays": 0, "ms": 0}
		var row: Dictionary = acc[t]
		row.plays += 1
		row.ms += int(e.get("ms", 0))
	var rows: Array = acc.values()
	rows.sort_custom(func(a, b): return a.ms > b.ms if a.ms != b.ms else a.plays > b.plays)
	return rows.slice(0, mini(limit, rows.size()))

func totals() -> Dictionary:
	var ms := 0
	for e in events:
		ms += int(e.get("ms", 0))
	return {"plays": events.size(), "ms": ms}

## Годы, за которые есть события (по местному времени начала), — новые сверху.
func years() -> Array:
	if summary is Dictionary and summary.get("years") is Array:
		var out_y: Array = []
		for y in summary.years:
			out_y.append(int(y))
		return out_y
	var seen := {}
	for e in events:
		var d := local_date(e)
		seen[int(d.year)] = true
	var out: Array = seen.keys()
	out.sort()
	out.reverse()
	return out

## Местное время начала события: unix s + смещение часового пояса.
func local_date(e: Dictionary) -> Dictionary:
	var dt := str(e.get("dt", ""))
	var parts := dt.split("-")
	if parts.size() == 3 and parts[0].is_valid_int() and parts[1].is_valid_int() and parts[2].is_valid_int():
		return {"year": int(parts[0]), "month": int(parts[1]), "day": int(parts[2]), "hour": 0, "minute": 0, "second": 0}
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	return Time.get_datetime_dict_from_unix_time(int(e.get("s", 0)) + bias * 60)

## Длительность трека в мс из записи библиотеки; 0 — неизвестна.
func track_duration_ms(by_id: Dictionary, tid: String, e: Dictionary = {}) -> int:
	var t = by_id.get(tid)
	if t is Dictionary:
		for k in ["dur_ms", "length_ms", "dur", "duration", "length", "len"]:
			if t.has(k) and int(t[k]) > 0:
				return int(t[k])
	var d := int(e.get("dur", 0))
	if d > 0:
		return d
	return 0

## Засчитано ли прослушивание: 30 с или половина трека, если он короче минуты.
func counted(ms: int, dur_ms: int) -> bool:
	if ms >= COUNT_MS:
		return true
	return dur_ms > 0 and dur_ms < 60000 and ms >= (dur_ms + 1) / 2

## Сводка за год в том же духе, что «Музыкальные итоги»: запуски, зачтённые, дни, время.
func year_report(year: int, by_id: Dictionary = {}) -> Dictionary:
	if summary is Dictionary and summary.get("reports") is Dictionary:
		var reps: Dictionary = summary.reports
		var skey := str(year)
		if reps.has(skey) and reps[skey] is Dictionary:
			return reps[skey]
	var first_listen := {}
	for e in events:
		var tid0 := str(e.get("t", ""))
		var ms0 := int(e.get("ms", 0))
		if not counted(ms0, track_duration_ms(by_id, tid0, e)):
			continue
		var d0 := local_date(e)
		var ym := int(d0.year) * 12 + int(d0.month)
		if not first_listen.has(tid0) or ym < int(first_listen[tid0]):
			first_listen[tid0] = ym
	var rows := {}
	var month_ms := []
	var month_listened := []
	for i in 12:
		month_ms.append(0)
		month_listened.append({})
	var artists_month := []
	for i in 12:
		artists_month.append({})
	var artists := {}
	var starts := 0
	var listens := 0
	var total_ms := 0
	var month_any := []
	for i in 12:
		month_any.append(false)
	for e in events:
		var d := local_date(e)
		if int(d.year) != year:
			continue
		var tid := str(e.get("t", ""))
		var ms := int(e.get("ms", 0))
		var mi := int(d.month) - 1
		month_any[mi] = true
		var ok := counted(ms, track_duration_ms(by_id, tid, e))
		if not rows.has(tid):
			var tr = by_id.get(tid)
			var artist := str(e.get("a", ""))
			var title := str(e.get("n", ""))
			if tr is Dictionary:
				if artist == "":
					artist = str(tr.get("artist", ""))
				if title == "":
					title = str(tr.get("title", tid))
			rows[tid] = {"t": tid, "a": artist, "n": title if title != "" else tid,
				"starts": 0, "listens": 0, "days": {}, "ms": 0}
		var row: Dictionary = rows[tid]
		row.starts += 1
		row.ms += ms
		row.days["%04d-%02d-%02d" % [int(d.year), int(d.month), int(d.day)]] = true
		starts += 1
		total_ms += ms
		month_ms[mi] += ms
		if ok:
			row.listens += 1
			listens += 1
			month_listened[mi][tid] = true
		if row.a != "":
			artists[row.a] = int(artists.get(row.a, 0)) + ms
			artists_month[mi][row.a] = int(artists_month[mi].get(row.a, 0)) + ms
	var ranking: Array = rows.values()
	for r in ranking:
		r["days"] = r.days.size()
	ranking.sort_custom(func(a, b):
		if int(a.listens) != int(b.listens):
			return int(a.listens) > int(b.listens)
		if int(a.days) != int(b.days):
			return int(a.days) > int(b.days)
		if int(a.ms) != int(b.ms):
			return int(a.ms) > int(b.ms)
		if str(a.n).to_lower() != str(b.n).to_lower():
			return str(a.n).to_lower() < str(b.n).to_lower()
		return str(a.t) < str(b.t))
	var start_max := 0
	var time_max := 0
	for r in ranking:
		start_max = maxi(start_max, int(r.starts))
		time_max = maxi(time_max, int(r.ms))
	var start_leaders: Array = []
	var time_leaders: Array = []
	for r in ranking:
		if int(r.starts) == start_max and start_max > 0:
			start_leaders.append(r)
		if total_ms > 0 and int(r.ms) == time_max and time_max > 0:
			time_leaders.append(r)
	var artist_rows: Array = artists.keys()
	var positive: Array = []
	for a in artist_rows:
		if int(artists[a]) > 0:
			positive.append(a)
	artist_rows = positive
	artist_rows.sort_custom(func(a, b):
		if int(artists[a]) != int(artists[b]):
			return int(artists[a]) > int(artists[b])
		return str(a).to_lower() < str(b).to_lower())
	var discoveries: Array = []
	for mi in 12:
		if not month_any[mi]:
			continue
		var heard: Dictionary = month_listened[mi]
		var new_count := 0
		var ym := year * 12 + mi + 1
		for tid in heard:
			if int(first_listen.get(tid, 0)) == ym:
				new_count += 1
		discoveries.append({"month": mi + 1, "ms": int(month_ms[mi]),
			"heard": heard.size(), "new": new_count, "known": heard.size() - new_count})
	return {
		"year": year, "starts": starts, "listens": listens,
		"tracks": ranking.size(), "total_ms": total_ms,
		"ranking": ranking, "start_leaders": start_leaders, "time_leaders": time_leaders,
		"month_ms": month_ms, "artists_month": artists_month, "artists": artists,
		"artist_order": artist_rows, "discoveries": discoveries,
	}

func _key(e: Dictionary) -> String:
	return "%s|%d|%s" % [e.get("d", ""), int(e.get("s", 0)), e.get("t", "")]

## Ключ прослушивания без узла: одно и то же прослушивание может прийти и от «Круга», и из истории.
func _ts_key(e: Dictionary) -> String:
	return "%d|%s" % [int(e.get("s", 0)), e.get("t", "")]
