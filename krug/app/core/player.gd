# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Node
## Плеер: очередь, воспроизведение, учёт прослушиваний.

signal changed
signal problem(text: String)
## Закрытое событие прослушивания: t, e, ms, dur, why (advance | pause | sleep | end).
## Диджей считает по нему исход («дослушал / пропустил»); остальная статистика не меняется.
signal tracked(ev: Dictionary)

const REPEATS := ["off", "all", "one"]
const SLEEP := [0, 15, 30, 60]        # минуты; 0 — таймер выключен
const QUEUE_FILE := "user://krug/queue.json"   # очередь и позиция переживают перезапуск

var library
var stats
var keys
var queue: Array = []
var index := -1
var state := "stopped"        # stopped | loading | playing | paused | error
var shuffle := false          # очередь играет в случайном порядке
var repeat := "off"           # off | all | one
var sleep_i := 0              # номер в SLEEP; 0 — таймер сна выключен
var _sp: AudioStreamPlayer
var _track: Dictionary = {}
var _token := 0
var _listened_ms := 0
var _since_save := 0.0
var _ev: Dictionary = {}
var _source: Array = []       # очередь в том порядке, в каком её задали
var _sleep_left := 0.0
var _resume_ms := -1          # позиция, на которой восстановленная очередь встаёт на паузу

func _init() -> void:
	name = "Player"
	_sp = AudioStreamPlayer.new()
	add_child(_sp)
	_sp.finished.connect(_on_finished)
	set_process(false)

func _ready() -> void:
	restore_queue()

func setup(lib, st, k) -> void:
	library = lib
	stats = st
	keys = k

## Форматы, которые этот плеер играет без подготовки.
func native_exts() -> Array:
	return ["mp3", "ogg", "wav"]

func current() -> Dictionary:
	return _track

func length() -> float:
	return _sp.stream.get_length() if _sp.stream != null else 0.0

func position() -> float:
	if _sp.stream == null:
		return 0.0
	return clampf(_sp.get_playback_position() + AudioServer.get_time_since_last_mix() - AudioServer.get_output_latency(), 0.0, length())

func play_list(list: Array, at: int) -> void:
	queue = list.slice(0)
	_source = queue.duplicate()
	index = at
	if shuffle:
		_shuffle_keep()
	_start()
	save_queue(0)

func toggle() -> void:
	if state == "playing":
		_sp.stream_paused = true
		state = "paused"
		set_process(false)
		_flush(true, "pause")
		save_queue()
	elif state == "paused":
		_sp.stream_paused = false
		state = "playing"
		set_process(true)
		if _ev.is_empty():
			_open_event()
	else:
		_start()
	changed.emit()

func next() -> void:
	if queue.is_empty():
		return
	if index + 1 >= queue.size():
		if repeat != "all":
			# очередь доиграла: останавливаемся
			_flush(true, "end")
			_token += 1
			_sp.stop()
			set_process(false)
			state = "stopped"
			save_queue()
			changed.emit()
			return
		if shuffle:
			_reshuffle()
		index = 0
	_start()
	save_queue(0)

func prev() -> void:
	if state == "playing" and position() > 4.0:
		seek(0.0)
		return
	if queue.is_empty():
		return
	index = wrapi(index - 1, 0, queue.size())
	_start()
	save_queue(0)

## Перейти к треку очереди по его номеру.
func jump_to(at: int) -> void:
	if queue.is_empty():
		return
	index = clampi(at, 0, queue.size() - 1)
	_start()
	save_queue(0)

func set_shuffle(on: bool) -> void:
	shuffle = on
	if not queue.is_empty():
		if shuffle:
			_shuffle_keep()
		else:
			var cur: Dictionary = queue[index] if index >= 0 and index < queue.size() else {}
			queue = _source.slice(0)
			index = _find(cur)
	changed.emit()
	save_queue()

func toggle_shuffle() -> void:
	set_shuffle(not shuffle)

func set_repeat(mode: String) -> void:
	repeat = mode if mode in REPEATS else "off"
	changed.emit()

## Диджей дописывает треки в конец очереди, не трогая текущий.
func append_tracks(list: Array) -> bool:
	if list.is_empty():
		return true
	for t in list:
		queue.append(t)
		_source.append(t)
	save_queue()
	changed.emit()
	return true

## Подменить ещё не игравший трек очереди (ответ «B» в вопросе диджея).
func replace_upcoming(old_id: String, t: Dictionary) -> bool:
	for i in range(maxi(index, 0) + 1, queue.size()):
		if str(queue[i].get("id", "")) == old_id:
			queue[i] = t
			for j in _source.size():
				if str(_source[j].get("id", "")) == old_id:
					_source[j] = t
					break
			save_queue()
			changed.emit()
			return true
	return false

## Убрать из будущего треки, которых не было в очереди до диджея.
func drop_upcoming(ids: Array) -> bool:
	if ids.is_empty():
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
	if index < 0 or index >= queue.size():
		queue = list.slice(0)
		index = 0 if not queue.is_empty() else -1
	else:
		queue = queue.slice(0, index + 1) + list
	_source = queue.duplicate()
	save_queue()
	changed.emit()
	return true

func cycle_repeat() -> void:
	set_repeat(REPEATS[(REPEATS.find(repeat) + 1) % REPEATS.size()])

## Таймер сна: выключен → 15 → 30 → 60 → выключен.
func cycle_sleep() -> void:
	sleep_i = (sleep_i + 1) % SLEEP.size()
	_sleep_left = SLEEP[sleep_i] * 60.0
	changed.emit()

func seek(sec: float) -> void:
	if _sp.stream != null:
		_sp.seek(sec)
	changed.emit()

## Текущий трек остаётся на месте, остальные идут в случайном порядке.
func _shuffle_keep() -> void:
	var cur: Dictionary = queue[index] if index >= 0 and index < queue.size() else {}
	var rest := queue.duplicate()
	if index >= 0 and index < rest.size():
		rest.remove_at(index)
	rest.shuffle()
	queue = ([cur] + rest) if not cur.is_empty() else rest
	index = 0

## Новый круг: только что звучавший трек не становится первым.
func _reshuffle() -> void:
	var last: Dictionary = queue[index] if index >= 0 and index < queue.size() else {}
	queue.shuffle()
	if queue.size() > 1 and not last.is_empty() and _same(queue[0], last):
		queue[0] = queue[1]
		queue[1] = last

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

func _start() -> void:
	_flush(true, "advance")
	_token += 1
	var token := _token
	var resume := _resume_ms
	_resume_ms = -1
	_sp.stop()
	set_process(false)
	_track = {}
	state = "loading"
	changed.emit()
	if index < 0 or index >= queue.size():
		state = "stopped"
		changed.emit()
		return
	_track = queue[index]
	if library.needs_file(_track):
		var got: String = await library.ensure(_track)
		if token != _token:
			return
		if got == "":
			state = "error"
			problem.emit("Файл не подготовлен: " + str(_track.title))
			changed.emit()
			return
	if token != _token:
		return
	var stream = _load(library.playable_path(_track))
	if stream == null:
		state = "error"
		problem.emit("Файл не читается: " + str(_track.rel))
		changed.emit()
		return
	_sp.stream = stream
	_sp.stream_paused = false
	_listened_ms = 0
	_since_save = 0.0
	if resume >= 0:
		# восстановленная очередь: старт с сохранённой позиции и сразу пауза
		var at := clampf(float(resume) / 1000.0, 0.0, maxf(0.0, stream.get_length()))
		_sp.play(at)
		_sp.stream_paused = true
		state = "paused"
		set_process(false)
		changed.emit()
		return
	_sp.play()
	state = "playing"
	_open_event()
	set_process(true)
	changed.emit()

func _open_event() -> void:
	if _track.is_empty():
		return
	_ev = stats.open({
		"e": keys.node_id + "-" + Crypto.new().generate_random_bytes(6).hex_encode(),
		"t": _track.id, "s": int(Time.get_unix_time_from_system()), "ms": 0,
		"d": keys.node_id, "a": _track.artist, "n": _track.title,
		"dt": Time.get_date_string_from_system(), "dur": int(length() * 1000.0),
	})

func _load(path: String):
	match path.get_extension().to_lower():
		"mp3":
			return AudioStreamMP3.load_from_file(path)
		"wav":
			return AudioStreamWAV.load_from_file(path)
		_:
			return AudioStreamOggVorbis.load_from_file(path)

func _flush(to_disk: bool, why := "") -> void:
	if _ev.is_empty():
		return
	_ev.ms = _listened_ms
	_ev["why"] = why
	if to_disk:
		stats.save()
	tracked.emit(_ev.duplicate())
	_ev = {}
	_listened_ms = 0

func _process(delta: float) -> void:
	_listened_ms += int(delta * 1000.0)
	_since_save += delta
	if _since_save >= 30.0:
		_since_save = 0.0
		if not _ev.is_empty():
			_ev.ms = _listened_ms
			stats.save()
	if sleep_i > 0:
		_sleep_left -= delta
		if _sleep_left <= 0.0:
			# таймер сна: звук останавливается, трек остаётся на паузе
			sleep_i = 0
			_sp.stream_paused = true
			set_process(false)
			_flush(true, "sleep")
			state = "paused"
			changed.emit()

func _on_finished() -> void:
	if repeat == "one":
		_sp.play()
		return
	next()

## Очередь и позиция на диске: переживают перезапуск приложения.
## pos_ms < 0 — взять текущую позицию играющего или стоящего на паузе трека.
func save_queue(pos_ms := -1) -> void:
	if pos_ms < 0:
		pos_ms = int(position() * 1000.0) if (state == "playing" or state == "paused") else 0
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

## Очередь с прошлого запуска: треки собираются по id через library.by_id,
## недостающие пропускаются. Настройки shuffle/repeat не трогаем — их восстанавливает app.gd.
func restore_queue() -> void:
	if not queue.is_empty():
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
	_resume_ms = maxi(0, int(d.get("pos_ms", 0)))
	_start()

## Приложение уходит в фон: сохраняем очередь и позицию (телефон и ПК).
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		save_queue()
