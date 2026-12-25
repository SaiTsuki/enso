# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Node
## Плеер телефона: звук ведёт системный сервис, очередь не останавливается в фоне.
## Главное окно движка в фоне спит, поэтому очередь и переходы живут в сервисе.
## Порядок очереди и параметры (перемешивание, повторы, таймер сна) держит приложение
## и отправляет их сервису; сервис мешает сам, только когда очередь пошла на новый круг.

signal changed
signal problem(text: String)
## Закрытое событие прослушивания: t, e, ms, dur, why. Диджей считает по нему исход.
signal tracked(ev: Dictionary)

const REPEATS := ["off", "all", "one"]
const SLEEP := [0, 15, 30, 60]        # минуты; 0 — таймер выключен
const OPT_SETTLE_MS := 1200           # ответы сервиса моложе этого могут нести старые параметры
const QUEUE_FILE := "user://krug/queue.json"   # очередь и позиция переживают перезапуск

var library
var stats
var keys
var plugin
var queue: Array = []
var index := -1
var state := "stopped"        # stopped | loading | playing | paused | error
var shuffle := false          # очередь играет в случайном порядке
var repeat := "off"           # off | all | one
var sleep_i := 0              # номер в SLEEP; 0 — таймер сна выключен
var _pos := 0
var _dur := 0
var _serial := -1             # номер запуска трека в сервисе
var _ev: Dictionary = {}
var _base := 0                # время, уже учтённое прошлым запуском приложения
var _adopt := false           # следующий трек подхватывается, а не начинается
var _since_save := 0
var _source: Array = []       # очередь в том порядке, в каком её задали
var _qver := 0                # версия порядка очереди сервиса
var _opt_sent := 0            # тики мс, когда ушли параметры
var _restore_ms := -1         # после восстановления очереди — одна перемотка, когда придёт пауза
var _hold_ms := -1            # где стояли, когда сервис сам остановился после долгой паузы

func _init() -> void:
	name = "Player"
	if Engine.has_singleton("KrugAudio"):
		plugin = Engine.get_singleton("KrugAudio")

func _ready() -> void:
	if plugin != null:
		plugin.connect("krug_state", _on_state)
	restore_queue()

func setup(lib, st, k) -> void:
	library = lib
	stats = st
	keys = k

## Системный плеер Андроида понимает больше форматов, чем движок: Opus и m4a остаются оригиналами.
func native_exts() -> Array:
	return ["mp3", "ogg", "wav", "opus", "oga", "m4a", "flac", "aac", "webm", "mkv"]

## Методы Java-плагина движок не регистрирует: has_method для них всегда false, хотя вызов работает.
## Поэтому спрашиваем у плагина напрямую (has_java_method).
func _can(method: String) -> bool:
	if plugin == null:
		return false
	if plugin.has_method("has_java_method") and plugin.has_java_method(method):
		return true
	return plugin.has_method(method)

## Сервис второй версии: порядок очереди меняется без перезапуска трека.
func _v2() -> bool:
	return _can("options")

## При старте приложения подхватывает очередь, которую сервис играет с прошлого раза.
func attach_running() -> void:
	if plugin == null:
		return
	var raw_state := str(plugin.state())
	var raw_queue := str(plugin.queue())
	if raw_state == "" or raw_queue == "":
		return
	var snap = JSON.parse_string(raw_state)
	var items = JSON.parse_string(raw_queue)
	if not (snap is Dictionary) or not (items is Array) or int(snap.get("index", -1)) < 0:
		return
	queue = _tracks_of(items)
	index = int(snap.index)
	_source = queue.duplicate()
	_adopt = true
	_on_state(JSON.stringify(snap))

func _tracks_of(items: Array) -> Array:
	var out: Array = []
	for item in items:
		var t: Dictionary = library.by_id.get(str(item.get("id", "")), {})
		if not t.is_empty():
			out.append(t)
		else:
			out.append({"id": str(item.get("id", "")), "title": str(item.get("title", "")), "artist": str(item.get("artist", "")), "rel": ""})
	return out

func _items() -> Array:
	var items := []
	for t in queue:
		items.append({
			"id": t.id,
			"path": ProjectSettings.globalize_path(library.playable_path(t)),
			"title": t.title, "artist": t.artist,
		})
	return items

func current() -> Dictionary:
	return queue[index] if index >= 0 and index < queue.size() else {}

func length() -> float:
	return _dur / 1000.0

func position() -> float:
	return _pos / 1000.0

func play_list(list: Array, at: int) -> void:
	if plugin == null:
		problem.emit("Сервис воспроизведения недоступен")
		return
	# новая очередь начата с нашей стороны: прошлый запуск трека закрыт. Номер запуска сервис
	# начинает заново, если пересоздался после остановки, и мог бы совпасть с прежним
	_close_event()
	_serial = -1
	_hold_ms = -1
	queue = list.slice(0)
	_source = queue.duplicate()
	index = at
	if shuffle:
		_shuffle_keep()
	state = "loading"
	changed.emit()
	plugin.play(JSON.stringify(_items()), index)
	_push_options()
	save_queue(0)

func toggle() -> void:
	if plugin == null:
		return
	if state == "stopped":
		# сервис останавливается после долгой паузы: продолжаем с того места, где стояли
		_restore_ms = _hold_ms
		play_list(queue, maxi(index, 0))
	else:
		plugin.cmd("pause" if state == "playing" or state == "loading" else "resume", 0)
		save_queue()

func next() -> void:
	if plugin != null and not queue.is_empty():
		plugin.cmd("next", 0)

func prev() -> void:
	if plugin != null and not queue.is_empty():
		plugin.cmd("prev", 0)

## Перейти к треку очереди по его номеру.
func jump_to(at: int) -> void:
	if queue.is_empty():
		return
	index = clampi(at, 0, queue.size() - 1)
	if plugin == null:
		return
	if _v2():
		plugin.cmd("jump", index)
	else:
		plugin.play(JSON.stringify(_items()), index)
	save_queue(0)

func seek(sec: float) -> void:
	if plugin != null:
		plugin.cmd("seek", int(sec * 1000.0))

func set_shuffle(on: bool) -> void:
	shuffle = on
	if not queue.is_empty():
		if shuffle:
			_shuffle_keep()
		else:
			var cur: Dictionary = current()
			queue = _source.slice(0)
			index = _find(cur)
	changed.emit()
	_push_queue()
	_push_options()
	save_queue()

func toggle_shuffle() -> void:
	set_shuffle(not shuffle)

func set_repeat(mode: String) -> void:
	repeat = mode if mode in REPEATS else "off"
	changed.emit()
	_push_options()

## Диджей дописывает треки в конец очереди. Без reorder в плагине — отказ (не рвём идущий трек).
func append_tracks(list: Array) -> bool:
	if list.is_empty():
		return true
	if plugin == null or not _can("reorder"):
		return false
	for t in list:
		queue.append(t)
		_source.append(t)
	_push_queue()
	save_queue()
	changed.emit()
	return true

## Подменить ещё не игравший трек очереди (ответ «B» в вопросе диджея).
func replace_upcoming(old_id: String, t: Dictionary) -> bool:
	if plugin == null or not _can("reorder"):
		return false
	for i in range(maxi(index, 0) + 1, queue.size()):
		if str(queue[i].get("id", "")) == old_id:
			queue[i] = t
			for j in _source.size():
				if str(_source[j].get("id", "")) == old_id:
					_source[j] = t
					break
			_push_queue()
			save_queue()
			changed.emit()
			return true
	return false

## Убрать из будущего треки, которых не было в очереди до диджея.
func drop_upcoming(ids: Array) -> bool:
	if ids.is_empty() or plugin == null or not _can("reorder"):
		return false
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
	var cur_id := str(current().get("id", ""))
	for id in had:
		if str(id) == cur_id:
			continue
		for j in _source.size():
			if str(_source[j].get("id", "")) == str(id):
				_source.remove_at(j)
				break
	_push_queue()
	save_queue()
	changed.emit()
	return true

## Что стоит в очереди после текущего трека.
func upcoming() -> Array:
	if index < 0 or index >= queue.size():
		return queue.slice(0)
	return queue.slice(index + 1)

## Заменить всё, что после текущего (диджей забирает очередь, не трогая играющий трек).
func set_upcoming(list: Array) -> bool:
	if plugin == null or not _can("reorder") or index < 0 or index >= queue.size():
		return false
	queue = queue.slice(0, index + 1) + list
	_source = queue.duplicate()
	_push_queue()
	save_queue()
	changed.emit()
	return true

func cycle_repeat() -> void:
	set_repeat(REPEATS[(REPEATS.find(repeat) + 1) % REPEATS.size()])

## Таймер сна: выключен → 15 → 30 → 60 → выключен. Считает сервис — окно движка в фоне спит.
func cycle_sleep() -> void:
	sleep_i = (sleep_i + 1) % SLEEP.size()
	changed.emit()
	_push_options()

func _push_options() -> void:
	if not _can("options"):
		return
	plugin.options(JSON.stringify({"shuffle": shuffle, "repeat": REPEATS.find(repeat), "sleep": SLEEP[sleep_i]}))
	_opt_sent = Time.get_ticks_msec()

## Новый порядок очереди уходит сервису; текущий трек при этом не перезапускается.
func _push_queue() -> void:
	if plugin == null or queue.is_empty():
		return
	if _can("reorder"):
		plugin.reorder(JSON.stringify(_items()), index)
	else:
		plugin.play(JSON.stringify(_items()), index)

## Текущий трек остаётся на месте, остальные идут в случайном порядке.
func _shuffle_keep() -> void:
	var cur: Dictionary = current()
	var rest := queue.duplicate()
	if index >= 0 and index < rest.size():
		rest.remove_at(index)
	rest.shuffle()
	queue = ([cur] + rest) if not cur.is_empty() else rest
	index = 0

func _find(t: Dictionary) -> int:
	if t.is_empty():
		return 0
	for i in queue.size():
		if _same(queue[i], t):
			return i
	return 0

func _same(a, b) -> bool:
	if is_same(a, b):
		return true
	return str(a.get("id", "")) != "" and str(a.get("id", "")) == str(b.get("id", ""))

## Сервис сам перемешал очередь на новом круге: берём его порядок.
func _reload_queue() -> void:
	var items = JSON.parse_string(str(plugin.queue()))
	if items is Array:
		queue = _tracks_of(items)

## События приходят пачкой после возвращения в приложение — порядок сохраняется.
func _on_state(json: String) -> void:
	var m = JSON.parse_string(json)
	if not (m is Dictionary):
		return
	var order_changed := false
	if Time.get_ticks_msec() - _opt_sent > OPT_SETTLE_MS and int(m.get("qver", 0)) != _qver:
		# сервис сам перемешал очередь на новом круге: берём его порядок, пока читается трек
		_qver = int(m.get("qver", 0))
		_reload_queue()
		_source = queue.duplicate()
		order_changed = true
	var serial := int(m.get("serial", -1))
	var at := int(m.get("index", -1))
	if serial != _serial:
		_close_event()
		_serial = serial
		index = at
		# заиграл другой запуск трека: запомненное место больше не нужно
		_hold_ms = -1
		# прошлый запуск приложения уже записал начало трека — считаем только остаток
		_base = int(m.get("listened", 0)) if _adopt else 0
		_adopt = false
		var t: Dictionary = current()
		if not t.is_empty():
			_ev = stats.open({
				"e": keys.node_id + "-" + Crypto.new().generate_random_bytes(6).hex_encode(),
				"t": t.id, "s": int(Time.get_unix_time_from_system()), "ms": 0,
				"d": keys.node_id, "a": t.artist, "n": t.title,
				"dt": Time.get_date_string_from_system(),
			})
	else:
		index = at
	var stopped := str(m.get("state", "stopped")) == "stopped"
	# сервис остановился после долгой паузы и сообщил позицию 0: место, где стояли, помним и на диске
	if stopped and state == "paused" and int(m.get("pos", 0)) == 0 and not queue.is_empty():
		m["pos"] = _pos
		_hold_ms = _pos
		save_queue()
	state = str(m.get("state", "stopped"))
	_pos = int(m.get("pos", 0))
	_dur = int(m.get("dur", 0))
	if not _ev.is_empty():
		_ev["dur"] = _dur
	# продолжение с запомненного места: одна перемотка, когда трек готов (пауза или уже играет)
	var settled := true                   # позиция этого события окончательная (не ждём перемотку)
	if _restore_ms >= 0:
		if state == "paused" or state == "playing":
			var ms := _restore_ms
			_restore_ms = -1
			if plugin != null and absi(_pos - ms) > 1500:
				plugin.cmd("seek", ms)
				settled = false
		elif state == "error" or state == "stopped":
			_restore_ms = -1
	if settled and state == "paused" and not queue.is_empty():
		# пауза и перемотка на паузе: место записываем сразу
		save_queue()
	if order_changed and _restore_ms < 0:
		save_queue()
	# параметры, отправленные только что, сервис мог ещё не применить — такие ответы пропускаем
	if Time.get_ticks_msec() - _opt_sent > OPT_SETTLE_MS:
		if bool(m.get("shuffle", shuffle)) != shuffle:
			# переключили кнопкой в шторке: порядок очереди держит приложение
			set_shuffle(bool(m.get("shuffle", false)))
		var svc_repeat := str(REPEATS[clampi(int(m.get("repeat", 0)), 0, REPEATS.size() - 1)])
		if svc_repeat != repeat:
			repeat = svc_repeat
			changed.emit()
		if sleep_i != 0 and int(m.get("sleep", 0)) == 0 and state == "stopped":
			sleep_i = 0
	if not _ev.is_empty():
		_ev.ms = maxi(0, int(m.get("listened", 0)) - _base)
		_since_save += 1
		if state == "paused" or state == "stopped" or state == "error" or _since_save >= 30:
			_since_save = 0
			stats.save()
	if state == "error":
		problem.emit("Не удалось воспроизвести: " + str(current().get("title", "")))
	changed.emit()

func _close_event() -> void:
	if _ev.is_empty():
		return
	_ev["why"] = "advance"
	stats.save()
	tracked.emit(_ev.duplicate())
	_ev = {}

## Очередь и позиция на диске: переживают перезапуск приложения.
## pos_ms < 0 — взять текущую позицию играющего или стоящего на паузе трека.
func save_queue(pos_ms := -1) -> void:
	if pos_ms < 0:
		if state == "playing" or state == "paused":
			pos_ms = _pos
		else:
			# сервис уже остановился: помним, где стояли, иначе после перезапуска трек начнётся с начала
			pos_ms = maxi(0, _hold_ms)
	var ids := []
	for t in queue:
		ids.append(str(t.get("id", "")))
	var f := FileAccess.open(QUEUE_FILE, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({"ids": ids, "index": index, "pos_ms": maxi(0, pos_ms), "shuffle": shuffle, "repeat": repeat}))
	f.close()

func _load_queue() -> Dictionary:
	var f := FileAccess.open(QUEUE_FILE, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text) if text.strip_edges() != "" else null
	return parsed if parsed is Dictionary else {}

## Сервис уже играет с прошлого раза: тогда очередь подхватывает attach_running.
func _service_running() -> bool:
	if plugin == null:
		return false
	var snap = JSON.parse_string(str(plugin.state()))
	var items = JSON.parse_string(str(plugin.queue()))
	return snap is Dictionary and int(snap.get("index", -1)) >= 0 and items is Array

## Очередь с прошлого запуска, только если сервиса нет и очередь пуста: треки собираются
## по id через library.by_id, недостающие пропускаются. Настройки shuffle/repeat не трогаем.
## Сервис ставится на паузу сразу во время подготовки; одна перемотка — в состоянии paused.
func restore_queue() -> void:
	if not queue.is_empty() or plugin == null or _service_running():
		return
	var d := _load_queue()
	var raw = d.get("ids", [])
	if not (raw is Array):
		return
	var ids: Array = raw
	if ids.is_empty():
		return
	var want := int(d.get("index", -1))
	queue = []
	var at := -1
	for i in ids.size():
		var t: Dictionary = library.by_id.get(str(ids[i]), {})
		if t.is_empty():
			continue
		if i == want:
			at = queue.size()
		queue.append(t)
	if queue.is_empty():
		return
	_source = queue.duplicate()
	index = clampi(at if at >= 0 else 0, 0, queue.size() - 1)
	_restore_ms = maxi(0, int(d.get("pos_ms", 0)))
	state = "loading"
	changed.emit()
	plugin.play(JSON.stringify(_items()), index)
	plugin.cmd("pause", 0)
	_push_options()

## Приложение уходит в фон: сохраняем очередь и позицию.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		save_queue()
