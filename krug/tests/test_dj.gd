# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends SceneTree
## Headless-проверка диджея: без окна и звука, библиотека только читается.
## Запуск: KRUG_LIBRARY=... XDG_DATA_HOME=/tmp/... godot --headless --path krug -s res://tests/test_dj.gd

const Settings = preload("res://app/core/settings.gd")
const Library = preload("res://app/core/library.gd")
const Stats = preload("res://app/core/stats.gd")
const Dj = preload("res://app/core/dj.gd")
const Brain = preload("res://app/core/brain.gd")
const TextFix = preload("res://app/core/textfix.gd")

class FakePlayer extends Node:
	signal changed
	signal tracked(ev: Dictionary)
	var queue: Array = []
	var index := -1
	var state := "stopped"
	var _ev: Dictionary = {}
	func current() -> Dictionary:
		return queue[index] if index >= 0 and index < queue.size() else {}
	func length() -> float:
		return 180.0
	func append_tracks(list: Array) -> bool:
		if list.is_empty():
			return true
		for t in list:
			queue.append(t)
		changed.emit()
		return true
	func replace_upcoming(old_id: String, t: Dictionary) -> bool:
		for i in range(maxi(index, 0) + 1, queue.size()):
			if str(queue[i].get("id", "")) == old_id:
				queue[i] = t
				changed.emit()
				return true
		return false
	func drop_upcoming(ids: Array) -> bool:
		var had := {}
		for id in ids:
			had[str(id)] = true
		var nq: Array = []
		for i in queue.size():
			if i > index and had.has(str(queue[i].get("id", ""))):
				continue
			nq.append(queue[i])
		if nq.size() == queue.size():
			return false
		queue = nq
		changed.emit()
		return true
	func play_list(list: Array, at: int) -> void:
		queue = list.slice(0)
		index = at
		state = "playing"
		changed.emit()
	func upcoming() -> Array:
		if index < 0 or index >= queue.size():
			return queue.slice(0)
		return queue.slice(index + 1)
	func set_upcoming(list: Array) -> bool:
		if index < 0 or index >= queue.size():
			return false
		queue = queue.slice(0, index + 1) + list
		changed.emit()
		return true

class FakeApp:
	var library
	var stats
	var player

var fails := 0

func check(ok: bool, what: String) -> void:
	if ok:
		print("  ok: ", what)
	else:
		fails += 1
		printerr("FAIL: ", what)

func _initialize() -> void:
	print("user dir: ", OS.get_user_data_dir())
	var settings = Settings.new()
	settings.load_all()
	var lib = Library.new()
	lib.setup(settings)
	print("tracks: ", lib.tracks.size())
	check(lib.tracks.size() > 5, "библиотека не пуста")
	var st = Stats.new()
	st.setup(settings.dir())
	var fp = FakePlayer.new()
	var fake = FakeApp.new()
	fake.library = lib
	fake.stats = st
	fake.player = fp
	var dj = Dj.new()
	dj.setup(fake)

	# --- модель: разделимые примеры
	var brain = Brain.new(Dj.N, Dj.D)
	var n: int = Dj.N
	var xa := PackedFloat32Array()
	xa.resize(n)
	xa[0] = 1.0
	var xb := PackedFloat32Array()
	xb.resize(n)
	xb[1] = 1.0
	for _i in 40:
		brain.train("A", xa, 1.0, 1.0)
		brain.train("B", xb, 0.0, 1.0)
	var sa := float(brain.forward(xa)[0])
	var sb := float(brain.forward(xb)[0])
	check(sa > sb + 0.5, "модель учится: %s > %s" % [str(sb + 0.5), str(sa)])

	# --- сопоставление id из истории (пути VLC, кракозябры, расширение)
	var wid := ""
	for t in lib.tracks:
		if str(t.get("artist", "")) != "" and "/" not in str(t.id):
			wid = str(t.id)
			break
	if wid != "":
		check(dj._match_id(wid) == wid, "обычный id библиотеки")
		var enc := ""
		for b in (wid + ".mp3").to_utf8_buffer():
			enc += String.chr(b)
		var vpath := "v:" + str(lib.root_dir).path_join(enc)
		check(dj._match_id(vpath) == wid, "id из пути VLC в кракозябрах: %s" % wid.substr(0, 30))
		check(dj._match_id("v:" + str(lib.root_dir).path_join(wid + ".mp3")) == wid, "id из пути VLC с расширением")
	check(dj._match_id("нет-такого-трека") == "", "чужой id не принимается")

	# --- починка кракозябр (вкладка «Статистика»: VLC пишет часть метаданных в latin-1)
	var moj := ""
	for b in "Исполнитель не установлен".to_utf8_buffer():
		moj += String.chr(b)
	check(TextFix.fix(moj) == "Исполнитель не установлен", "кракозябры → текст")
	check(TextFix.fix("Aria del CafÃ©") == "Aria del Café", "CafÃ© → Café")
	check(TextFix.fix("Aria del Café") == "Aria del Café", "нормальный Café не портится")
	check(TextFix.fix("Исполнитель") == "Исполнитель", "кириллица не портится")
	check(TextFix.fix("Anna-Maria Delacroix") == "Anna-Maria Delacroix", "латиница не портится")

	# --- выбор и предзагрузка
	check(fp.state == "stopped", "плеер стоит")
	dj.enable()
	check(dj.enabled, "диджей включён")
	check(fp.state == "playing" and fp.queue.size() >= 3, "старт + предзагрузка: очередь %d" % fp.queue.size())
	check(dj._cur_id == str(fp.queue[0].get("id", "")), "текущий трек учтён")
	var ids := {}
	var uniq := true
	for t in fp.queue:
		var id := str(t.get("id", ""))
		if ids.has(id):
			uniq = false
		ids[id] = true
		check(lib.by_id.has(id), "трек из библиотеки: " + str(t.get("title", "")).substr(0, 40))
	check(uniq, "в очереди нет повторов")

	# --- событие прослушивания и огонёк
	var cur: Dictionary = fp.current()
	fp._ev = {"e": "ev-1", "t": str(cur.id), "ms": 1000, "dur": 180000}
	var steps0: int = dj.brain.steps
	check(dj.flame(), "огонёк принят")
	check(dj.brain.steps == steps0 + 1, "огонёк учит модель")
	check(dj.flame(), "повторный огонёк в том же запуске")
	check(dj.brain.steps == steps0 + 1, "повторный огонёк не дублирует сигнал")
	var ev := {"e": "ev-1", "t": str(cur.id), "ms": 179000, "dur": 180000, "why": "advance", "s": int(Time.get_unix_time_from_system())}
	fp.tracked.emit(ev)
	check(dj.brain.steps >= steps0 + 2, "исход прослушивания учит модель")
	fp._ev = {}

	# --- A/B: B уже стоял вторым в очереди — не должен задублироваться
	var a: Dictionary = fp.queue[fp.index + 1]
	var b: Dictionary = fp.queue[fp.index + 2]
	var now := int(Time.get_unix_time_from_system())
	var xa2 = dj._make_x(str(a.id), now, {})
	var xb2 = dj._make_x(str(b.id), now, {})
	dj._ask = {}
	dj._ab_day = ""
	dj._ab_count = 0
	dj._ab_last = 0.0
	dj._asked_for = ""
	dj._maybe_ask([{"id": str(a.id), "t": a, "s": 0.20, "x": xa2}, {"id": str(b.id), "t": b, "s": 0.10, "x": xb2}], now)
	check(dj._ab_count == 1, "вопрос задан (счётчик %d)" % dj._ab_count)
	check(not dj.pending_question().is_empty(), "вопрос активен")
	check(dj.answer_question(1), "ответ B принят")
	check(str(fp.queue[fp.index + 1].get("id", "")) == str(b.id), "B заменяет поставленный A")
	var dup := false
	var seen_b := 0
	for t in fp.queue:
		if str(t.get("id", "")) == str(b.id):
			seen_b += 1
	if seen_b > 1:
		dup = true
	check(not dup, "B не задублирован (встречается %d раз)" % seen_b)
	check(dj._ask.is_empty(), "вопрос снят")

	# --- не больше трёх вопросов в день
	var asked := 1
	for _k in 4:
		dj._asked_for = ""
		dj._ab_last = float(now) - 2000.0
		dj._ask = {}
		dj._maybe_ask([{"id": str(a.id), "t": a, "s": 0.20, "x": xa2}, {"id": str(b.id), "t": b, "s": 0.10, "x": xb2}], now)
		if not dj._ask.is_empty():
			asked += 1
			dj._ask = {}
	check(asked == 3 and dj._ab_count == 3, "за день не больше 3 вопросов (спрошено %d, счётчик %d)" % [asked, dj._ab_count])

	# --- вопрос про уже играющий трек сгорает
	dj._asked_for = ""
	dj._ab_last = 0.0
	dj._ab_day = "1999-01-01"
	dj._ab_count = 0
	dj._ask = {"a": fp.queue[0], "b": fp.queue[2], "xa": xa2, "xb": xb2, "at": now}
	check(dj.pending_question().is_empty(), "вопрос о уже играющем треке сгорает")
	check(not dj.answer_question(0), "истёкший вопрос не принимается")

	# --- выключение убирает дописанное диджеем
	var before: int = fp.queue.size()
	dj.disable()
	check(not dj.enabled, "диджей выключен")
	check(fp.queue.size() < before, "дописанные треки убраны (%d → %d)" % [before, fp.queue.size()])

	# --- включение забирает очередь сейчас, выключение возвращает прежнюю
	fp.queue = [lib.tracks[0], lib.tracks[1], lib.tracks[2], lib.tracks[3], lib.tracks[4]]
	fp.index = 0
	fp.state = "playing"
	fp._ev = {}
	dj._ab_count = 0
	dj._ab_last = 0.0
	dj._ab_day = ""
	dj.enable()
	check(dj.enabled and fp.queue.size() == 1 + Dj.PREFILL, "включение забирает очередь: было 5, стало %d" % fp.queue.size())
	check(dj._stash.size() == 4, "прежняя очередь сохранена (%d)" % dj._stash.size())
	check(str(fp.queue[0].id) == str(lib.tracks[0].id), "играющий трек остался на месте")
	dj.disable()
	check(fp.queue.size() == 5 and str(fp.queue[1].id) == str(lib.tracks[1].id) and str(fp.queue[4].id) == str(lib.tracks[4].id),
		"выключение возвращает прежнюю очередь (%d)" % fp.queue.size())
	# состояние переживает перезапуск: включённость и сбережённая очередь на диске
	fp.state = "playing"
	fp.index = 0
	dj.enable()
	# плеер настоящего приложения держит очередь на диске; эмулируем это для проверки загрузки
	var qf := FileAccess.open("user://krug/queue.json", FileAccess.WRITE)
	if qf != null:
		qf.store_string(JSON.stringify({"ids": [str(fp.queue[0].id)], "index": 0, "pos_ms": 0}))
		qf.close()
	var dj2 = Dj.new()
	var fake2 = FakeApp.new()
	fake2.library = lib
	fake2.stats = st
	fake2.player = FakePlayer.new()
	dj2.setup(fake2)
	check(dj2.enabled, "включённость диджея пережила перезапуск")
	check(dj2._stash.size() == 4 and dj2._appended.size() == Dj.PREFILL, "очередь и выборы диджея на диске (%d, %d)" % [dj2._stash.size(), dj2._appended.size()])
	dj.disable()

	# --- модель едет на другой узел; узел доучивается на чужих прослушиваниях
	var payload: Dictionary = dj.model_payload()
	check(not payload.is_empty() and str(payload.get("t", "")) == "dj_model", "модель собирается в сообщение")
	var dj3 = Dj.new()
	dj3.app = fake
	dj3.lib = lib
	dj3.brain = Brain.new(Dj.N, Dj.D)
	check(dj3.adopt(payload), "другой узел принимает модель")
	check(dj3.brain.steps == dj.brain.steps, "шаги модели совпали: %d" % dj3.brain.steps)
	check(dj3._hist.size() > 0, "история приехала (%d)" % dj3._hist.size())
	check(not dj3.adopt(payload), "та же модель второй раз не принимается")
	# молодой локальный узел слушал только что, но почти ничего не выучил — модель с компа всё равно нужнее
	var dj4 = Dj.new()
	dj4.app = fake
	dj4.lib = lib
	dj4.brain = Brain.new(Dj.N, Dj.D)
	dj4._model_at = int(payload.at) + 1000
	dj4.brain.train("x", dj._make_x(str(lib.tracks[3].id), now, {}), 1.0, 1.0)
	var big := Brain.new(Dj.N, Dj.D)
	var xv := dj._make_x(str(lib.tracks[3].id), now, {})
	for _i in 20:
		big.train("x", xv, 1.0, 1.0)
	var payload_big := {"t": "dj_model", "at": int(payload.at), "data": big.to_dict(), "cnt": {}, "hist": []}
	check(dj4.adopt(payload_big), "более обученная модель принимается, даже если локальная свежее")
	check(dj4.brain.steps == big.steps, "после принятия шаги как у компа")
	var steps_before: int = dj.brain.steps
	var sample := {"t": str(lib.tracks[7].id), "s": int(Time.get_unix_time_from_system()) - 5, "ms": 1000, "dur": 180000}
	var learned_n: int = dj.learn_stats([sample, {"t": "чужой", "s": 1, "ms": 1}])
	check(learned_n == 1 and dj.brain.steps == steps_before + 1, "диджей доучивается на чужом прослушивании")

	# --- размер модели
	var sz := 0
	if FileAccess.file_exists(dj.STATE_FILE):
		sz = FileAccess.get_file_as_bytes(dj.STATE_FILE).size()
	check(sz > 0 and sz < 5 * 1024 * 1024, "модель на диске: %d байт (≤ 5 МБ)" % sz)
	print("model: ", ProjectSettings.globalize_path(dj.STATE_FILE), " ", sz, " bytes")
	print("log: ", ProjectSettings.globalize_path(dj.LOG_FILE))
	if fails == 0:
		print("ALL OK")
	else:
		printerr("FAILED: ", fails)
	quit(0 if fails == 0 else 1)
