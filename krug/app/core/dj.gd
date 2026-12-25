# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Диджей: крошечная нейросеть (brain.gd) выбирает следующий трек.
## Что делает:
##  - держит очередь наполненной (PREFILL треков вперёд), выбирая с учётом контекста
##    (час, день недели, когда трек слушали) и признаков трека (исполнитель, название, теги);
##  - учится на каждом прослушивании (дослушал — плюс, пропустил — минус),
##    на огоньке (двойное касание) и на ответах A/B;
##  - когда не уверен (две лучшие оценки рядом и мало данных), спрашивает A/B,
##    не чаще DAILY_ASKS раз в день и с паузой ASK_COOLDOWN;
##  - пишет свой журнал обратной связи в LOG_FILE (jsonl).
##
## Никаких внешних зависимостей и картинок. Веса — user://krug/dj_model.json, порядка сотни КБ.

signal changed
signal ask_ab(a: Dictionary, b: Dictionary)

const Brain = preload("res://app/core/brain.gd")
const TextFix = preload("res://app/core/textfix.gd")

const STATE_FILE := "user://krug/dj_model.json"
const LOG_FILE := "user://krug/dj_log.jsonl"

const K := 48            # хэшевых признаков трека (исполнитель, название, теги)
const CTX := 18          # 6 частей суток + 7 дней недели + 5 давностей
const D := 8             # эмбеддинг трека
const N := K + CTX + D

const PREFILL := 2       # сколько треков держать впереди текущего
const EXPLORE := 0.07    # доля разведочных выборов (не из самых верха)
const RECENT := 10       # последних разных треков не повторяем
const RECENT_S := 3 * 3600  # и не раньше чем через 3 часа
const ASK_TTL := 45.0    # через сколько секунд вопрос сгорает сам
const ASK_COOLDOWN := 900.0
const DAILY_ASKS := 3
const HISTORY_MAX := 6000

var app
var lib
var brain
var enabled := false

var _content := {}        # id → {бакет: вес}
var _hist: Array = []     # [{t, s}] прослушивания по времени
var _play_x := {}         # id → вход модели на старте трека
var _play_dur := {}       # id → длительность, мс
var _ms_acc := {}         # id → накопленное время (пауза дробит событие)
var _cur_id := ""
var _busy := false
var _rng := RandomNumberGenerator.new()
var _bias := 0

var _ask := {}            # {a, b, xa, xb, at}
var _asked_for := ""
var _ab_day := ""
var _ab_count := 0
var _ab_last := 0.0
var _model_at := 0        # unix последнего обучения; по нему сравниваем модели узлов
var _flamed := {}
var _cnt := {}            # id → сколько сигналов модель получила
var _appended: Array = [] # id, которые диджей дописал в очередь (чтобы убрать при выключении)
var _stash: Array = []    # очередь, которую диджей забрал при включении, — вернём при выключении

func setup(a) -> void:
	app = a
	lib = a.library
	_bias = int(Time.get_time_zone_from_system().get("bias", 0))
	_rng.randomize()
	brain = Brain.new(N, D)
	if _load():
		_hist_from_stats()
	else:
		_bootstrap()
	app.player.changed.connect(_on_player_changed)
	app.player.tracked.connect(_on_tracked)
	_on_player_changed()
	if enabled and str(app.player.state) == "stopped" and app.player.queue.is_empty():
		# диджей был включён до перезапуска, но очереди на диске нет — начинать нечего
		var f := FileAccess.open("user://krug/queue.json", FileAccess.READ)
		var saved := false
		if f != null:
			var q = JSON.parse_string(f.get_as_text())
			if q is Dictionary and q.get("ids") is Array and not q.ids.is_empty():
				saved = true
			f.close()
		if not saved:
			enabled = false

# ---------------------------------------------------------------- модель и признаки

func _stats_events() -> Array:
	var out: Array = []
	for e in app.stats.events:
		if not (e is Dictionary):
			continue
		var id := _match_id(str(e.get("t", "")))
		if id == "":
			continue
		if id == str(e.get("t", "")):
			out.append(e)
		else:
			var c: Dictionary = e.duplicate()
			c["t"] = id
			out.append(c)
	out.sort_custom(func(a, b): return int(a.get("s", 0)) < int(b.get("s", 0)))
	if out.size() > 3000:
		out = out.slice(out.size() - 3000)
	return out

## id события истории → id трека библиотеки. Кроме обычных id понимает пути VLC
## («v:/.../data/library/...»), в том числе с именем файла в кракозябрах (UTF-8,
## прочитанный как latin-1), и с расширением в конце.
func _match_id(raw: String) -> String:
	if raw == "":
		return ""
	if lib.by_id.has(raw):
		return raw
	var fixed := TextFix.fix(raw)
	if fixed != raw and lib.by_id.has(fixed):
		return fixed
	var p := fixed.substr(2) if fixed.begins_with("v:") else fixed
	var root := str(lib.root_dir)
	while root.ends_with("/"):
		root = root.substr(0, root.length() - 1)
	if root != "" and p.begins_with(root + "/"):
		var rel := p.substr(root.length() + 1).get_basename()
		if lib.by_id.has(rel):
			return rel
	return ""

func _hist_from_stats() -> void:
	_hist = []
	for e in _stats_events():
		_hist.append({"t": str(e.t), "s": int(e.s)})
	_trim_hist()

## Первый запуск: учимся на старой статистике (если она есть).
func _bootstrap() -> void:
	var evs := _stats_events()
	if not evs.is_empty():
		var epochs := 2 if evs.size() <= 800 else 1
		brain.lr = 0.05
		for _ep in epochs:
			var last := {}
			for e in evs:
				var id := str(e.t)
				var ts := int(e.s)
				var x := _make_x(id, ts, last)
				var yw := _label_for(int(e.get("ms", 0)), int(e.get("dur", 0)))
				brain.train(id, x, float(yw[0]), float(yw[1]))
				_cnt[id] = int(_cnt.get(id, 0)) + 1
				last[id] = ts
		brain.lr = 0.08
		for e in evs:
			_hist.append({"t": str(e.t), "s": int(e.s)})
		_trim_hist()
		_model_at = int(Time.get_unix_time_from_system())
		_save()

## y ∈ [0,1] по доле прослушанного; короткий пропуск — весомее.
func _label_for(ms: int, dur: int) -> Array:
	if dur > 0:
		var frac := clampf(float(ms) / float(dur), 0.0, 1.0)
		var y := clampf((frac - 0.2) / 0.65, 0.0, 1.0)
		return [y, 0.8 if frac < 0.15 else 0.5]
	return [1.0 if ms >= 30000 else 0.0, 0.4]

func _tokens_into(w: Dictionary, text: String, weight: float) -> void:
	var cur := ""
	for i in text.length():
		var c := text.unicode_at(i)
		var ok := (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
		if not ok and c >= 128 and c != 0x2014 and c != 0x2013 and c != 0x2018 and c != 0x2019 \
				and c != 0x201C and c != 0x201D and c != 0x2026 and c != 0x00AB and c != 0x00BB \
				and c != 0x00A0 and c != 0x00B7:
			ok = true
		if ok:
			cur += String.chr(c)
		elif cur != "":
			_bucket(w, cur, weight)
			cur = ""
	if cur != "":
		_bucket(w, cur, weight)

func _bucket(w: Dictionary, tok: String, weight: float) -> void:
	var t := tok.to_lower()
	if t.length() > 32:
		t = t.substr(0, 32)
	var b := posmod(t.hash(), K)
	if not w.has(b) or float(w[b]) < weight:
		w[b] = weight

func _content_of(id: String) -> Dictionary:
	if _content.has(id):
		return _content[id]
	var w := {}
	var t: Dictionary = lib.by_id.get(id, {})
	_tokens_into(w, str(t.get("artist", "")), 1.0)
	_tokens_into(w, str(t.get("title", "")), 0.6)
	for g in lib.tags_of(id):
		_tokens_into(w, str(g), 1.0)
	_content[id] = w
	return w

func _make_x(id: String, ts: int, last: Dictionary) -> PackedFloat32Array:
	var x := PackedFloat32Array()
	x.resize(N)
	var w := _content_of(id)
	for b in w:
		x[int(b)] = float(w[b])
	var dt := Time.get_datetime_dict_from_unix_time(ts + _bias * 60)
	x[K + clampi(int(dt.hour) / 4, 0, 5)] = 1.0
	x[K + 6 + clampi(int(dt.weekday), 0, 6)] = 1.0
	var last_ts := int(last.get(id, -1))
	var d := 0
	if last_ts >= 0:
		var days := float(ts - last_ts) / 86400.0
		if days > 30.0:
			d = 1
		elif days > 7.0:
			d = 2
		elif days > 2.0:
			d = 3
		else:
			d = 4
	x[K + 13 + d] = 1.0
	var e: PackedFloat32Array = brain.embed(id)
	for i in D:
		x[K + CTX + i] = e[i]
	return x

func _last_map() -> Dictionary:
	var m := {}
	for e in _hist:
		var t := str(e.t)
		var s := int(e.s)
		if not m.has(t) or int(m[t]) < s:
			m[t] = s
	return m

func _recent_set() -> Dictionary:
	var seen := {}
	var out := {}
	for i in range(_hist.size() - 1, -1, -1):
		var id := str(_hist[i].t)
		if seen.has(id):
			continue
		seen[id] = true
		out[id] = true
		if out.size() >= RECENT:
			break
	return out

func _trim_hist() -> void:
	if _hist.size() > HISTORY_MAX:
		_hist = _hist.slice(_hist.size() - (HISTORY_MAX / 2))

# ---------------------------------------------------------------- текущее прослушивание

func _on_player_changed() -> void:
	if _busy:
		return
	var p = app.player
	var st := str(p.state)
	var t: Dictionary = p.current()
	var id := str(t.get("id", ""))
	if id != "" and st != "stopped" and id != _cur_id:
		_cur_id = id
		_track_started(id)
	if enabled and st != "stopped" and not p.queue.is_empty():
		_prefill()

func _track_started(id: String) -> void:
	var now := int(Time.get_unix_time_from_system())
	_play_x[id] = _make_x(id, now, _last_map())
	_play_dur[id] = int(app.player.length() * 1000.0)
	_hist.append({"t": id, "s": now})
	_trim_hist()

## Плеер закрыл событие прослушивания: pause/sleep — только копим время,
## advance — считаем исход и учимся.
func _on_tracked(ev: Dictionary) -> void:
	var id := str(ev.get("t", ""))
	if id == "":
		return
	var why := str(ev.get("why", ""))
	_ms_acc[id] = int(_ms_acc.get(id, 0)) + int(ev.get("ms", 0))
	if why == "pause" or why == "sleep":
		return
	var total := int(_ms_acc.get(id, 0))
	_ms_acc.erase(id)
	if not lib.by_id.has(id):
		_play_x.erase(id)
		_play_dur.erase(id)
		return
	var dur := int(ev.get("dur", 0))
	if dur <= 0:
		dur = int(_play_dur.get(id, 0))
	var x = _play_x.get(id)
	if x == null:
		x = _make_x(id, int(ev.get("s", Time.get_unix_time_from_system())), _last_map())
	var yw := _label_for(total, dur)
	brain.train(id, x, float(yw[0]), float(yw[1]))
	_cnt[id] = int(_cnt.get(id, 0)) + 1
	_model_at = int(Time.get_unix_time_from_system())
	_log({"k": "play", "e": str(ev.get("e", "")), "t": id, "ms": total, "dur": dur,
		"at": int(ev.get("s", 0)), "y": float(yw[0])})
	_play_x.erase(id)
	_play_dur.erase(id)
	_save()

## Огонёк: двойное касание. Сильный положительный сигнал, один раз за запуск трека.
func flame() -> bool:
	var p = app.player
	var st := str(p.state)
	if st != "playing" and st != "paused" and st != "loading":
		return false
	var t: Dictionary = p.current()
	var id := str(t.get("id", ""))
	if id == "":
		return false
	var ev = p.get("_ev")
	var key := ""
	if ev is Dictionary:
		key = str(ev.get("e", ""))
	if key == "":
		key = "%s|%d" % [id, int(p.get("index", 0))]
	if _flamed.has(key):
		return true
	_flamed[key] = true
	if _flamed.size() > 400:
		_flamed = {}
		_flamed[key] = true
	var x = _play_x.get(id)
	if x == null:
		x = _make_x(id, int(Time.get_unix_time_from_system()), _last_map())
	brain.train(id, x, 1.0, 2.5)
	_cnt[id] = int(_cnt.get(id, 0)) + 1
	_model_at = int(Time.get_unix_time_from_system())
	_log({"k": "flame", "t": id, "e": key, "at": int(Time.get_unix_time_from_system())})
	_save()
	return true

# ---------------------------------------------------------------- выбор

func _rank(taken: Dictionary, now: int, strict: bool) -> Array:
	var last := _last_map()
	var recent := _recent_set() if strict else {}
	var out: Array = []
	for t in lib.tracks:
		var id := str(t.id)
		if taken.has(id):
			continue
		if strict:
			if recent.has(id):
				continue
			var last_ts := int(last.get(id, -1))
			if last_ts >= 0 and now - last_ts < RECENT_S:
				continue
		var x := _make_x(id, now, last)
		var f: Array = brain.forward(x)
		out.append({"id": id, "t": t, "s": float(f[0]), "x": x})
	out.sort_custom(func(a, b): return float(a.s) > float(b.s))
	return out

func _choice_index(ranked: Array) -> int:
	var cur_artist := str(app.player.current().get("artist", ""))
	var n := ranked.size()
	if n > 8 and _rng.randf() < EXPLORE:
		var lo := 3
		var hi := mini(24, n - 1)
		for _k in 3:
			var i := _rng.randi_range(lo, hi)
			if cur_artist == "" or str(ranked[i].t.get("artist", "")) != cur_artist:
				return i
		return _rng.randi_range(lo, hi)
	# не ставим исполнителя того же, что сейчас играет, если рядом есть другой
	if cur_artist != "" and n > 1 and str(ranked[0].t.get("artist", "")) == cur_artist:
		var top_s := float(ranked[0].s)
		for i in range(1, mini(n, 20)):
			if str(ranked[i].t.get("artist", "")) != cur_artist and float(ranked[i].s) >= top_s - 0.5:
				return i
	return 0

func _ab_roll(now: int) -> void:
	var day := Time.get_date_string_from_system()
	if day != _ab_day:
		_ab_day = day
		_ab_count = 0

## Спрашиваем, только когда две лучшие оценки рядом и по ним мало данных.
func _maybe_ask(ranked: Array, now: int) -> void:
	if not _ask.is_empty() or _cur_id == "" or str(app.player.state) == "stopped":
		return
	if _asked_for == _cur_id:
		return
	_ab_roll(now)
	if _ab_count >= DAILY_ASKS:
		return
	if _ab_last > 0.0 and float(now) - _ab_last < ASK_COOLDOWN:
		return
	if ranked.size() < 2:
		return
	var a: Dictionary = ranked[0]
	var b: Dictionary = {}
	for i in range(1, ranked.size()):
		if str(ranked[i].t.get("artist", "")) != str(a.t.get("artist", "")):
			b = ranked[i]
			break
	if b.is_empty():
		b = ranked[1]
	var gap := float(a.s) - float(b.s)
	var na := int(_cnt.get(a.id, 0))
	var nb := int(_cnt.get(b.id, 0))
	var unc := 1.0 / sqrt(1.0 + na) + 1.0 / sqrt(1.0 + nb)
	if gap > 0.15 + 0.12 * unc:
		return
	_ask = {"a": a.t, "b": b.t, "xa": a.x, "xb": b.x, "at": now}
	_ab_count += 1
	_ab_last = float(now)
	_asked_for = _cur_id
	_log({"k": "ab_ask", "a": a.id, "b": b.id, "at": now})
	_save()
	ask_ab.emit(a.t, b.t)

func _choose(taken: Dictionary) -> Dictionary:
	var now := int(Time.get_unix_time_from_system())
	var ranked := _rank(taken, now, true)
	if ranked.is_empty():
		ranked = _rank(taken, now, false)
	if ranked.is_empty():
		return {}
	var i := _choice_index(ranked)
	if i > 0:
		var t: Dictionary = ranked[i].t
		_log({"k": "pick", "t": str(t.id), "at": now, "mode": "explore"})
		return {"track": t}
	var pick: Dictionary = ranked[0].t
	_maybe_ask(ranked, now)
	_log({"k": "pick", "t": str(pick.id), "at": now, "mode": "ask" if not _ask.is_empty() else "model"})
	return {"track": pick}

func _prefill() -> void:
	_busy = true
	var p = app.player
	var guard := 0
	var added := 0
	while guard < 4:
		guard += 1
		var upcoming := int(p.queue.size()) - int(p.index) - 1
		if upcoming >= PREFILL:
			break
		var taken := {}
		for i in range(maxi(int(p.index), 0), p.queue.size()):
			taken[str(p.queue[i].get("id", ""))] = true
		var pick := _choose(taken)
		if pick.is_empty():
			break
		if not p.append_tracks([pick.track]):
			break
		_appended.append(str(pick.track.id))
		added += 1
	_busy = false
	if added > 0:
		_save()

# ---------------------------------------------------------------- A/B

func _still_upcoming(id: String) -> bool:
	var p = app.player
	for i in range(int(p.index) + 1, p.queue.size()):
		if str(p.queue[i].get("id", "")) == id:
			return true
	return false

## Вопрос, который сейчас показан; {} — показывать нечего (ответили, истёк, A уже заиграл).
func pending_question() -> Dictionary:
	if _ask.is_empty():
		return {}
	var now := float(Time.get_unix_time_from_system())
	if now - float(_ask.at) > ASK_TTL or not _still_upcoming(str(_ask.a.get("id", ""))):
		_ask = {}
		return {}
	return {"a": _ask.a, "b": _ask.b, "left": ASK_TTL - (now - float(_ask.at))}

## which: 0 — A, 1 — B. Учим пару и, если выбран B, меняем уже поставленный A.
func answer_question(which: int) -> bool:
	var q := pending_question()
	if q.is_empty():
		return false
	var a: Dictionary = _ask.a
	var b: Dictionary = _ask.b
	var aid := str(a.get("id", ""))
	var bid := str(b.get("id", ""))
	var winner_a := which != 1
	_busy = true
	brain.train_pair(aid, _ask.xa, bid, _ask.xb, winner_a, 1.5)
	_cnt[aid] = int(_cnt.get(aid, 0)) + 1
	_cnt[bid] = int(_cnt.get(bid, 0)) + 1
	_model_at = int(Time.get_unix_time_from_system())
	_log({"k": "ab", "a": aid, "b": bid, "w": aid if winner_a else bid,
		"at": int(Time.get_unix_time_from_system())})
	_ask = {}
	if not winner_a:
		# B мог уже стоять в очереди вторым — убираем дубль, потом ставим B на место A
		if _still_upcoming(bid):
			app.player.drop_upcoming([bid])
			for i in range(_appended.size() - 1, -1, -1):
				if str(_appended[i]) == bid:
					_appended.remove_at(i)
					break
		if app.player.replace_upcoming(aid, b):
			for i in _appended.size():
				if str(_appended[i]) == aid:
					_appended[i] = bid
					break
	_busy = false
	_save()
	_prefill()
	changed.emit()
	return true

# ---------------------------------------------------------------- включение/выключение

func toggle() -> bool:
	if enabled:
		disable()
	else:
		enable()
	return enabled

func enable() -> void:
	if enabled:
		return
	enabled = true
	_appended = []
	_asked_for = ""
	_ask = {}
	var p = app.player
	var cur: Dictionary = p.current()
	var has_cur := str(cur.get("id", "")) != "" and str(p.state) != "stopped"
	if not has_cur or p.queue.is_empty():
		_stash = []
		_cur_id = ""
		var pick := _choose({})
		if not pick.is_empty():
			_busy = true
			p.play_list([pick.track], 0)
			_busy = false
			_on_player_changed()
	else:
		# диджей забирает очередь сейчас: текущий трек доигрывает, дальше — его выбор
		_stash = p.upcoming()
		_busy = true
		var ok: bool = p.set_upcoming([])
		_busy = false
		if not ok:
			enabled = false
			_stash = []
			return
		_prefill()
	_save()
	changed.emit()

func disable() -> void:
	if not enabled:
		return
	enabled = false
	_ask = {}
	var p = app.player
	# если впереди только выборы диджея — возвращаем очередь, которая была до него
	var clean := int(p.index) >= 0
	if clean:
		for i in range(int(p.index) + 1, p.queue.size()):
			if not _appended.has(str(p.queue[i].get("id", ""))):
				clean = false
				break
	_busy = true
	if clean and not _stash.is_empty():
		p.set_upcoming(_stash)
	elif clean and not _appended.is_empty():
		p.drop_upcoming(_appended)
	_busy = false
	_stash = []
	_appended = []
	_save()
	changed.emit()

# ---------------------------------------------------------------- хранение

func _save() -> void:
	var d: Dictionary = brain.to_dict()
	var st: Array = []
	for t in _stash:
		st.append(str(t.get("id", "")))
	d["meta"] = {"ab_day": _ab_day, "ab_count": _ab_count, "ab_last": _ab_last,
		"cnt": _cnt, "v": 1, "enabled": enabled, "stash": st, "appended": _appended,
		"at": _model_at}
	var f := FileAccess.open(STATE_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(d))
		f.close()

func _load() -> bool:
	if not FileAccess.file_exists(STATE_FILE):
		return false
	var f := FileAccess.open(STATE_FILE, FileAccess.READ)
	if f == null:
		return false
	var text := f.get_as_text()
	f.close()
	var d = JSON.parse_string(text) if text.strip_edges() != "" else null
	if not (d is Dictionary) or not brain.from_dict(d):
		return false
	var m = d.get("meta", {})
	if m is Dictionary:
		_ab_day = str(m.get("ab_day", ""))
		_ab_count = int(m.get("ab_count", 0))
		_ab_last = float(m.get("ab_last", 0.0))
		var c = m.get("cnt", {})
		if c is Dictionary:
			_cnt = {}
			for id in c:
				_cnt[str(id)] = int(c[id])
		enabled = bool(m.get("enabled", false))
		_stash = []
		var st = m.get("stash", [])
		if st is Array:
			for id in st:
				var t = lib.by_id.get(str(id))
				if t is Dictionary:
					_stash.append(t)
		_appended = []
		var ap = m.get("appended", [])
		if ap is Array:
			for id in ap:
				_appended.append(str(id))
		_model_at = int(m.get("at", 0))
		if _model_at <= 0 and int(brain.steps) > 0:
			# модель от версии без отметки времени: считаем её выученной тогда, когда записана
			_model_at = int(FileAccess.get_modified_time(STATE_FILE))
	return true

## Модель с компом: веса, счётчики и последние прослушивания — телефону для старта
## (у телефона своей истории почти нет, а у компа — вся).
func model_payload() -> Dictionary:
	if _model_at <= 0 or int(brain.steps) <= 0:
		return {}
	var h: Array = []
	for i in range(maxi(0, _hist.size() - 400), _hist.size()):
		h.append({"t": str(_hist[i].t), "s": int(_hist[i].s)})
	return {"t": "dj_model", "at": _model_at, "data": brain.to_dict(), "cnt": _cnt, "hist": h}

## Принять модель, которая училась позже нашей. Свою историю не теряем — сливаем.
func adopt(msg: Dictionary) -> bool:
	var at := int(msg.get("at", 0))
	var data = msg.get("data", {})
	var nb := Brain.new(N, D)
	if not (data is Dictionary) or not nb.from_dict(data):
		return false
	# чужое принимаем, если оно новее или заметно больше выучено
	if at <= _model_at and int(nb.steps) <= int(brain.steps) + 10:
		return false
	brain = nb
	_model_at = at
	var c = msg.get("cnt", {})
	if c is Dictionary:
		_cnt = {}
		for id in c:
			_cnt[str(id)] = int(c[id])
	var h = msg.get("hist", [])
	if h is Array and not h.is_empty():
		var merged := {}
		for e in _hist:
			merged["%d|%s" % [int(e.s), str(e.t)]] = {"t": str(e.t), "s": int(e.s)}
		for e in h:
			if e is Dictionary and lib.by_id.has(str(e.get("t", ""))):
				merged["%d|%s" % [int(e.get("s", 0)), str(e.t)]] = {"t": str(e.t), "s": int(e.get("s", 0))}
		_hist = merged.values()
		_hist.sort_custom(func(a, b): return int(a.s) < int(b.s))
		_trim_hist()
	_save()
	return true

## Обучиться на новых прослушиваниях, пришедших с другого узла (там их уже записал stats.merge).
func learn_stats(events: Array) -> int:
	var evs: Array = []
	for e in events:
		if not (e is Dictionary):
			continue
		var id := _match_id(str(e.get("t", "")))
		if id == "":
			continue
		var c: Dictionary = e.duplicate()
		c["t"] = id
		evs.append(c)
	if evs.is_empty():
		return 0
	evs.sort_custom(func(a, b): return int(a.get("s", 0)) < int(b.get("s", 0)))
	for e in evs:
		var id := str(e.t)
		var ts := int(e.get("s", 0))
		var x := _make_x(id, ts, _last_map())
		var yw := _label_for(int(e.get("ms", 0)), int(e.get("dur", 0)))
		brain.train(id, x, float(yw[0]), float(yw[1]))
		_cnt[id] = int(_cnt.get(id, 0)) + 1
		_hist.append({"t": id, "s": ts})
		_trim_hist()
	_model_at = int(Time.get_unix_time_from_system())
	_save()
	return evs.size()

func _log(rec: Dictionary) -> void:
	var f: FileAccess
	if FileAccess.file_exists(LOG_FILE):
		f = FileAccess.open(LOG_FILE, FileAccess.READ_WRITE)
		if f != null:
			f.seek_end()
	else:
		f = FileAccess.open(LOG_FILE, FileAccess.WRITE)
	if f != null:
		f.store_line(JSON.stringify(rec))
		f.close()
