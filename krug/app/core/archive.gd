# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Прямая привязка к «Музыкальным итогам» — отчёту по общей истории запусков.
## Историю ведёт лончер из папки библиотеки («Музыкальные итоги.desktop», строка Exec).
## «Круг» передаёт прослушивания тем же путём, что и сам VLC: запускает этот лончер
## с аргументом `_record` и пишет ему на стандартный вход по строке на действие:
## «S<TAB>время<TAB>uri» — начался запуск, «T<TAB>мс» — сколько прослушано.
## Работает только комп: телефоны отдают статистику компу, комп передаёт её в историю.

const DESKTOP := "Музыкальные итоги.desktop"
const TextFix = preload("res://app/core/textfix.gd")
const STATE := "user://krug/archive.json"   # с какого момента считаем и что уже передано
const HISTORY_DB := "vlc/listening.sqlite3" # история того же лончера (только чтение)
const POLL := 10.0          # пауза между проверками, с
const SETTLE := 2.0         # столько времени даётся счётчику принять записи, с
const IDLE_STOP := 60.0     # без передач счётчик останавливается через, с
const FOREIGN_WAIT := 900.0   # чужое событие ждёт столько после последней известной секунды: телефон досылает итог, с
const RETRY := 120.0        # пауза после неудачи, с

var app
var since := 0              # unix: что началось раньше, не передаётся
var state_path := STATE     # где хранится учёт (проверки подменяют)

var _done: Dictionary = {}  # ключ события -> передано
var _on := false
var _dirty := false
var _acc := 0.0
var _retry := 0.0
var _pid := 0               # счётчик истории (дочерний процесс), 0 — не запущен
var _writer: FileAccess     # его стандартный вход
var _errors: FileAccess
var _armed := false         # счётчик пережил запуск и готов принимать
var _settle_at := 0         # до этого момента (мс с старта движка) записи считаются принятыми
var _batch: Array = []      # ключи записей, отправленных счётчику и не подтверждённых
var _idle_at := 0
var _closing := 0            # отпущенный счётчик: ждём, пока он закроется, и убираем за ним
var _last_error := ""
var _test_xdg := ""         # непусто — история и отчёт уходит в черновик (проверки)
var _hist_sig := ""         # отпечаток истории «Итогов» (mtime базы + since)
var _hist_note := ""

func setup(a) -> void:
	app = a
	_on = app.settings.role() == "pc"
	_test_xdg = str(app.settings.data.get("archive_xdg", ""))
	var f := FileAccess.open(state_path, FileAccess.READ)
	if f != null:
		var parsed = JSON.parse_string(f.get_as_text())
		if parsed is Dictionary:
			since = int(parsed.get("since", 0))
			_done = parsed.get("done", {})
	if since == 0:
		# история «Круга» начинается с привязки: прошлые запуски не пересчитываются
		since = int(Time.get_unix_time_from_system())
		_dirty = true
	if _on and _test_xdg == "":
		_import_history(true)

## Кадр приложения: без передач ничего не делает, кроме редкой проверки.
func poll(delta: float) -> void:
	if not _on:
		return
	_acc += delta
	if _acc < POLL:
		return
	_acc = 0.0
	_import_history()
	if _dirty:
		_save()
	if _closing != 0:
		# закрытый процесс остаётся в таблице, пока у него не спросят код выхода
		var code := OS.get_process_exit_code(_closing)
		if code != -1:
			if code != 0:
				printerr("круг: счётчик истории закрылся с кодом %d" % code)
			_closing = 0
	if not active():
		_stop()
		return
	if _retry > 0.0:
		_retry -= POLL
		return
	_drain_errors()
	var now := Time.get_ticks_msec()
	if _pid != 0 and not _running(_pid):
		# счётчик закрылся: отправленное мог не принять, ключи остаются непереданными
		_batch = []
		_drop()
		_fail("счётчик истории закрылся")
		return
	if not _batch.is_empty():
		if now < _settle_at:
			return
		for k in _batch:
			_done[k] = true
		_batch = []
		_dirty = true
		_save()
		_idle_at = now
		_last_error = ""
	if not _armed:
		if now < _settle_at:
			return
		_armed = true
	var batch := _pending()
	if batch.is_empty():
		if _pid != 0 and now - _idle_at > IDLE_STOP * 1000.0:
			_stop()
		return
	if _pid == 0:
		_start()
		return          # записи пойдут следующей проверкой, когда счётчик оживёт
	_write(batch)

## Привязка действует: это комп и лончер лежит в папке библиотеки.
func active() -> bool:
	return _on and desktop_path() != ""

## Файл лончера в папке библиотеки; пустая строка — его там нет.
func desktop_path() -> String:
	var p: String = app.settings.library_dir().path_join(DESKTOP)
	return p if FileAccess.file_exists(p) else ""

## Открывает «Музыкальные итоги» командой из Exec лончера. Пустая строка — получилось.
## С open = false отчёт только пересобирается, без окна браузера (проверки).
func open_year_report(open := true) -> String:
	if not _on:
		return "Итоги открываются на компе"
	var desktop := desktop_path()
	if desktop == "":
		return "В папке библиотеки нет файла «%s»" % DESKTOP
	var args := exec_args(desktop)
	if args.is_empty():
		return "В «%s» нет строки Exec" % DESKTOP
	var exe := _resolve(args[0])
	if exe == "":
		return "Не найдена программа %s" % args[0]
	var rest := args.slice(1)
	if not open:
		rest.append("--no-open")
	var had: Dictionary = _xdg_on() if _test_xdg != "" else {}
	var pid := OS.create_process(exe, rest, false)
	if _test_xdg != "":
		_xdg_off(had)
	if pid <= 0:
		return "Не удалось запустить %s" % args[0]
	app.net.note("открываю «Музыкальные итоги»")
	return ""

## Состояние для проверок.
func probe() -> Dictionary:
	return {"pid": _pid, "armed": _armed, "closing": _closing, "done": _done.size(), "since": since,
		"error": _last_error, "retry": _retry, "desktop": desktop_path(), "test": _test_xdg}

## Завершение работы: отпустить счётчик (он закроется сам, увидев конец входа).
func close() -> void:
	_stop()
	if _dirty:
		_save()

## События, которые можно передать: после начала привязки, не тестовые и уже завершённые.
func _pending() -> Array:
	var out: Array = []
	if app.stats == null or app.library == null:
		return out
	var now := int(Time.get_unix_time_from_system())
	var live := ""
	if app.player != null:
		var cur = app.player.get("_ev")
		if cur is Dictionary:
			live = str(cur.get("e", ""))
	for e in app.stats.events:
		if not (e is Dictionary):
			continue
		var k := _key(e)
		if _done.has(k) or int(e.get("x", 0)) != 0:
			continue
		var s := int(e.get("s", 0))
		if s < since:
			continue
		if live != "" and str(e.get("e", "")) == live:
			continue        # этот узел ещё слушает трек: время не окончательное
		# время чужого события на компе устаревает, пока телефон играл во время сеанса: он досылает
		# итог не раньше следующего окна. Ждём, пока с начала прошло заведомо больше, чем слушали.
		if str(e.get("d", "")) != app.keys.node_id and now - s < int(e.get("ms", 0)) / 1000 + FOREIGN_WAIT:
			continue
		var t = app.library.by_id.get(str(e.get("t", "")))
		if not (t is Dictionary):
			continue
		var path: String = app.library.original_path(t)
		if path == "":
			continue        # файла нет на компе — передавать нечего
		out.append({"k": k, "s": s, "ms": int(e.get("ms", 0)), "path": path})
	return out

func _start() -> void:
	_armed = false
	var args := exec_args(desktop_path())
	if args.is_empty():
		_fail("в «%s» нет строки Exec" % DESKTOP)
		return
	var exe := _resolve(args[0])
	if exe == "":
		_fail("не найдена программа %s" % args[0])
		return
	var had: Dictionary = _xdg_on() if _test_xdg != "" else {}
	var r := OS.execute_with_pipe(exe, PackedStringArray(["_record"]), false)
	if _test_xdg != "":
		_xdg_off(had)
	_pid = int(r.get("pid", 0))
	_writer = r.get("stdio")
	_errors = r.get("stderr")
	if _pid <= 0 or _writer == null:
		_drop()
		_fail("счётчик истории не запустился")
		return
	_settle_at = Time.get_ticks_msec() + int(SETTLE * 1000.0)
	_idle_at = Time.get_ticks_msec()
	_acc = POLL - SETTLE      # следующая проверка — как только счётчику можно верить

func _write(batch: Array) -> void:
	for e in batch:
		_writer.store_line("S\t%d\t%s" % [e.s, _file_uri(e.path)])
		_writer.store_line("T\t%d" % e.ms)
	_writer.flush()
	if _writer.get_error() != OK:
		# канал оборван: записи утеряны, ключи остаются непереданными
		_drop()
		_fail("счётчик истории не принимает записи")
		return
	for e in batch:
		_batch.append(e.k)
	_settle_at = Time.get_ticks_msec() + int(SETTLE * 1000.0)
	_idle_at = Time.get_ticks_msec()

func _stop() -> void:
	_drop()

## Отпускает каналы счётчика: он читает конец входа, убирает свою отметку и закрывается.
func _drop() -> void:
	if _pid != 0:
		_closing = _pid
	_writer = null
	_errors = null
	_pid = 0
	_armed = false

## Счётчик жив. Закрывшийся процесс числится работающим, пока у него не спросят код выхода.
func _running(pid: int) -> bool:
	return pid > 0 and OS.is_process_running(pid) and OS.get_process_exit_code(pid) == -1

func _fail(text: String) -> void:
	_retry = RETRY
	if text != _last_error:
		_last_error = text
		app.net.note("история: " + text)

func _drain_errors() -> void:
	if _errors == null:
		return
	var text := _errors.get_as_text().strip_edges()
	if text != "":
		printerr("круг: счётчик истории: " + text)

## История «Музыкальных итогов» — единый источник для страницы «Статистика» на компе и телефоне.
## На телефоне свои свежие прослушивания добавляются сверху (до ближайшего сеанса с компом).
func _import_history(force := false) -> void:
	if not _on or _test_xdg != "" or app == null or app.stats == null or app.library == null:
		return
	var db := _history_db()
	if not FileAccess.file_exists(db):
		return
	var mt := maxi(FileAccess.get_modified_time(db), FileAccess.get_modified_time(db + "-wal"))
	var sig := "%d|%d" % [mt, since]
	if not force and sig == _hist_sig:
		return
	_hist_sig = sig
	var out: Array = []
	var code := """import sqlite3, json, os, sys
db = sqlite3.connect('file:' + sys.argv[1] + '?mode=ro', uri=True)
q = 'select p.started_at, coalesce(p.listened_ms,0), t.path, coalesce(m.length_ms,0), m.title, m.artists from plays p join tracks t on t.id=p.track_id left join track_metadata m on m.track_id=t.id'
out = []
for s, ms, path, dur, title, artists in db.execute(q):
    try:
        a = ', '.join(json.loads(artists or '[]'))
    except Exception:
        a = artists or ''
    if not title:
        title = os.path.splitext(os.path.basename(path))[0]
    out.append([s, ms, path, dur, title, a])
print(json.dumps(out, ensure_ascii=False))
"""
	var rc := OS.execute("python3", ["-c", code, db], out, true)
	if rc != 0 or out.is_empty():
		_hist_fail("история «Итогов» не прочитана")
		return
	var rows = JSON.parse_string(str(out[0]))
	if not (rows is Array):
		_hist_fail("история «Итогов» не разобрана")
		return
	_apply_history(rows)

func _hist_fail(text: String) -> void:
	if _hist_note != text:
		_hist_note = text
		app.net.note("история: " + text)

func _history_db() -> String:
	var xdg := OS.get_environment("XDG_DATA_HOME")
	if xdg != "":
		return xdg.path_join(HISTORY_DB)
	return OS.get_environment("HOME").path_join(".local/share").path_join(HISTORY_DB)

func _date_str(s: int, bias: int) -> String:
	var d := Time.get_datetime_dict_from_unix_time(s + bias * 60)
	return "%04d-%02d-%02d" % [int(d.year), int(d.month), int(d.day)]

func _apply_history(rows: Array) -> void:
	var lib = app.library
	var root := str(lib.root_dir)
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	var seen := {}
	var out: Array = []
	var n := 0
	for r in rows:
		if not (r is Array) or r.size() < 6:
			continue
		var s := int(r[0])
		var ms := maxi(0, int(r[1]))
		var path := TextFix.fix(str(r[2]))
		var dur := maxi(0, int(r[3]))
		var tid := "v:" + path
		if root != "" and path.begins_with(root + "/"):
			var rel := path.substr(root.length() + 1)
			tid = rel.get_basename()
			if not lib.by_id.has(tid):
				tid = "v:" + path
		var tk := "%d|%s" % [s, tid]
		if seen.has(tk):
			continue
		seen[tk] = true
		out.append({"e": "vlc-%d" % n, "t": tid, "s": s, "ms": ms, "d": "vlc",
			"a": TextFix.fix(str(r[5])), "n": TextFix.fix(str(r[4])), "x": 2, "dt": _date_str(s, bias), "dur": dur})
		n += 1
	# что «Круг» услышал после начала привязки и чего ещё нет в истории «Итогов»
	for e in app.stats.events:
		if not (e is Dictionary) or not e.has("t"):
			continue
		if int(e.get("x", 0)) != 0:
			continue
		var s := int(e.get("s", 0))
		if s < since:
			continue
		var tk := "%d|%s" % [s, str(e.get("t", ""))]
		if seen.has(tk):
			continue
		seen[tk] = true
		var ev: Dictionary = e.duplicate(true)
		ev["dt"] = _date_str(s, bias)
		out.append(ev)
	out.sort_custom(func(a, b): return int(a.get("s", 0)) < int(b.get("s", 0)))
	if out.size() == app.stats.events.size() and JSON.stringify(out) == JSON.stringify(app.stats.events):
		return
	app.stats.events = out
	app.stats.save()
	_hist_note = ""
	app.net.note("история «Итогов»: %d прослушиваний" % out.size())

func _save() -> void:
	_dirty = false
	var f := FileAccess.open(state_path, FileAccess.WRITE)
	if f == null:
		_dirty = true
		return
	f.store_string(JSON.stringify({"since": since, "done": _done}))

## Подменяет каталоги данных и кэша для запускаемой программы (история и готовый отчёт
## уходят в черновик); возвращает прежние значения.
func _xdg_on() -> Dictionary:
	var had := {"XDG_DATA_HOME": OS.get_environment("XDG_DATA_HOME"), "XDG_CACHE_HOME": OS.get_environment("XDG_CACHE_HOME")}
	var base := ProjectSettings.globalize_path(_test_xdg)
	OS.set_environment("XDG_DATA_HOME", base)
	OS.set_environment("XDG_CACHE_HOME", base.path_join("cache"))
	return had

func _xdg_off(had: Dictionary) -> void:
	for name in had:
		if str(had[name]) == "":
			OS.unset_environment(name)
		else:
			OS.set_environment(name, str(had[name]))

## Адрес файла для счётчика: как у VLC — черты настоящие, кодируются лишь пробелы, знаки «%#?»
## и нелатинские буквы. Кодировать черту целиком нельзя: адрес уходит в «хост», путь пустеет.
static func _file_uri(path: String) -> String:
	var parts := path.split("/")
	for i in parts.size():
		parts[i] = parts[i].uri_encode()
	return "file://" + "/".join(parts)

## Ключ события как в статистике, только время целое: после записи на диск число
## читается дробным («1798111875.0»), и одно событие получило бы два ключа — и две передачи.
static func _key(e: Dictionary) -> String:
	return "%s|%d|%s" % [e.get("d", ""), int(e.get("s", 0)), e.get("t", "")]

## Команда из строки Exec файла лончера; коды полей (%f, %u…) опускаются.
static func exec_args(desktop: String) -> PackedStringArray:
	var out := PackedStringArray()
	var f := FileAccess.open(desktop, FileAccess.READ)
	if f == null:
		return out
	while not f.eof_reached():
		var line := f.get_line()
		if line.begins_with("Exec="):
			for w in _split_cmd(line.substr(5)):
				if not (w.begins_with("%") and not w.begins_with("%%")):
					out.append(w)
			return out
	return out

## Делит командную строку по пробелам, уважая кавычки и перечисленные в спецификации экранирования.
static func _split_cmd(s: String) -> PackedStringArray:
	var words: Array[String] = []
	var word := ""
	var started := false
	var quote := ""
	var i := 0
	while i < s.length():
		var c := s[i]
		if c == "\\" and i + 1 < s.length():
			i += 1
			word += " " if s[i] == "s" else s[i]
			started = true
		elif quote != "":
			if c == quote:
				quote = ""
			else:
				word += c
		elif c == "\"" or c == "'":
			quote = c
			started = true
		elif c == " " or c == "\t":
			if started:
				words.append(word)
				word = ""
				started = false
		else:
			word += c
			started = true
		i += 1
	if started:
		words.append(word)
	return PackedStringArray(words)

## Программа по слову из Exec: путь как есть или поиск по PATH.
static func _resolve(tok: String) -> String:
	if tok.begins_with("~"):
		tok = OS.get_environment("HOME") + tok.substr(1)
	if tok.contains("/"):
		return tok if FileAccess.file_exists(tok) else ""
	for dir in OS.get_environment("PATH").split(":"):
		var p := dir.path_join(tok)
		if FileAccess.file_exists(p):
			return p
	return ""
