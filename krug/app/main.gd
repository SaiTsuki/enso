# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Control
## Точка входа: подхватывает обновление скриптов, поднимает службы и рисует оболочку.

const AppScript = preload("res://app/core/app.gd")
const Shell = preload("res://app/ui/shell.gd")
const ThemeBuilder = preload("res://app/core/theme.gd")
const Upd = preload("res://app/core/upd.gd")

const LANDSCAPE := Vector2i(1280, 720)
const PORTRAIT := Vector2i(720, 1280)

func _ready() -> void:
	if OS.get_name() == "Android":
		DisplayServer.screen_set_orientation(DisplayServer.SCREEN_SENSOR_PORTRAIT)
	if _apply_update():
		# запустилась обновлённая версия запуска — она сама поднимет службы и оболочку
		return
	# этот запуск работает прежним кодом: переключения не вышло, и сообщение «Обновлено»,
	# заготовленное прежней оболочкой, было бы ложным
	var running := str(get_script().resource_path) if get_script() != null else ""
	if not running.begins_with("res://_u") and FileAccess.file_exists("user://krug/updated.json"):
		DirAccess.remove_absolute("user://krug/updated.json")
	var root := get_tree().root
	var old := root.get_node_or_null(NodePath("KrugApp"))
	var app = null
	if old != null and old.get_script() == AppScript:
		app = old
	else:
		if old != null:
			# другая сборка: старый корень убирается, иначе он держит порты. Перед этим даём ему
			# закрыть сеансы: освобождение с живым потоком отправки виснет
			await _settle(old)
			root.remove_child(old)
			if not _busy(old):
				old.free()
			# поток отправки не вернулся — старый корень остаётся в памяти, вне дерева
		app = AppScript.new()
		root.add_child.call_deferred(app)
	_fit_window()
	get_window().size_changed.connect(_fit_window)
	var bg := ColorRect.new()
	bg.color = ThemeBuilder.BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var host := _frame_for(str(app.settings.data.get("layout", "auto")))
	var shell = Shell.new()
	shell.set_anchors_preset(Control.PRESET_FULL_RECT)
	host.add_child(shell)
	shell.setup(app)
	app.shell = shell
	# приложение могло пережить переключение на обновление: тогда его сеть остановлена
	if old == app and app.net.has_method("resume"):
		app.net.resume()
	# старт состоялся: обновление, с которым он начался, остаётся на месте
	if FileAccess.file_exists(Upd.TRY):
		DirAccess.remove_absolute(Upd.TRY)

## «Назад» на телефоне: сначала закрыть очередь/«Играет», иначе свернуть приложение.
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST and not _handed:
		var app = get_tree().root.get_node_or_null(NodePath("KrugApp"))
		var closed: bool = false
		if app != null and app.shell != null:
			closed = app.shell.back()
		if not closed and Engine.has_singleton("KrugAudio"):
			var audio = Engine.get_singleton("KrugAudio")
			# у Java-плагина has_method всегда false — методы из Java спрашиваются иначе
			if audio != null and audio.has_method("has_java_method") and audio.has_java_method("background"):
				audio.background()

## Защита от рекурсии: обновлённый запуск не применяет обновление вторично.
static var _handing_over := false
## Этот запуск передал управление обновлённому: «Назад» обрабатывает только один из них.
var _handed := false

## Останавливает сеть старого приложения и ждёт (до трёх секунд), пока вернутся его потоки.
func _settle(old) -> void:
	var net = old.get("net")
	if net == null or not net.has_method("idle"):
		return
	if net.has_method("halt"):
		net.halt()
	for i in 180:
		if net.idle():
			return
		await get_tree().process_frame

## Старое приложение ещё держит сеанс или поток отправки: освобождать его нельзя.
func _busy(old) -> bool:
	var net = old.get("net")
	return net != null and net.has_method("idle") and not net.idle()

## Принятое обновление скриптов встраивается в процесс и запускает свой вариант запуска.
## Подпись и хеш проверены при приёме; здесь сверяются хеш файла и версия новее встроенной.
## Обновление живёт под своим префиксом: если оно не загрузится, в дело идёт встроенный код.
## Перед стартом ставится отметка: не дошли до конца — в следующий раз обновление отбрасывается.
func _apply_update() -> bool:
	if _handing_over:
		return false
	if not (FileAccess.file_exists(Upd.NOTE) and FileAccess.file_exists(Upd.FILE)):
		return false
	var note = _read_json(Upd.NOTE)
	var v := str(note.get("v", "")) if note is Dictionary else ""
	# Этот запуск и есть то обновление, о котором заметка: отметку запуска он ставил сам, файлы не трогает.
	# Проверка стояла после отметки «не запустилось»: обновлённый запуск принимал её за сбой и стирал
	# себя с диска, отчего уже следующий запуск работал встроенной версией.
	if v != "" and get_script() != null and str(get_script().resource_path).begins_with(Upd.prefix(v)):
		return false
	var built_in := str(ProjectSettings.get_setting("application/config/version", "0"))
	if v == "" or not Upd.newer(v, built_in) or FileAccess.get_sha256(Upd.FILE) != str(note.get("sha", "")):
		# устарело или испорчено: встроенная версия не хуже
		_clear_update()
		return false
	# с этим обновлением уже пытались стартовать и не дошли до конца
	var tried = _read_json(Upd.TRY)
	if tried is Dictionary and str(tried.get("v", "")) == v:
		_clear_update()
		printerr("круг: обновление %s не запустилось в прошлый раз — работаю встроенной версией" % v)
		return false
	var loaded := ProjectSettings.load_resource_pack(Upd.FILE, false)
	var packed = load(Upd.entry(v)) if loaded else null
	if not (packed is PackedScene):
		_clear_update()
		printerr("круг: обновление %s не загрузилось" % v)
		return false
	var config = _read_json("user://krug/config.json")
	if config is Dictionary:
		config["update_v"] = v
		var f := FileAccess.open("user://krug/config.json", FileAccess.WRITE)
		if f != null:
			f.store_string(JSON.stringify(config, "\t"))
			f.close()
	# файл закрывается сразу: обновлённый запуск читает его в тот же кадр
	var mark := FileAccess.open(Upd.TRY, FileAccess.WRITE)
	if mark != null:
		mark.store_string(JSON.stringify({"v": v}))
		mark.close()
	_handing_over = true
	var updated: Node = packed.instantiate()
	add_child(updated)
	_handing_over = false
	_handed = true
	print("круг: применено обновление %s" % v)
	return true

static func _read_json(path: String):
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var text := f.get_as_text()
	f.close()
	return JSON.parse_string(text) if text.strip_edges() != "" else null

static func _clear_update() -> void:
	DirAccess.remove_absolute(Upd.FILE)
	DirAccess.remove_absolute(Upd.NOTE)
	DirAccess.remove_absolute(Upd.TRY)

## Логическое разрешение: 1280×720 в альбоме, 720×1280 в портрете.
## Интерфейс одинаков на ПК и телефоне, какой бы ни была плотность экрана.
## Узкое окно ПК оставляем как есть — так портрет проверяется и на компьютере.
func _fit_window() -> void:
	var w := get_window()
	w.content_scale_size = PORTRAIT if w.size.y > w.size.x else LANDSCAPE
	w.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	w.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	if OS.get_name() != "Android" and w.size.x >= w.size.y and (w.size.x < LANDSCAPE.x or w.size.y < LANDSCAPE.y):
		w.size = LANDSCAPE
		if w.has_method("center"):
			w.center()

## Настройка layout: auto | portrait | landscape. Портрет можно проверить
## и в альбомном окне — оболочка займёт рамку телефона по центру.
func _frame_for(layout: String) -> Control:
	var view := get_viewport_rect().size
	if layout != "portrait" or view.y >= view.x:
		return self
	var frame := PanelContainer.new()
	frame.set_anchors_preset(Control.PRESET_CENTER)
	var width := view.y * 0.5
	frame.offset_left = -width / 2.0
	frame.offset_right = width / 2.0
	frame.offset_top = -view.y / 2.0
	frame.offset_bottom = view.y / 2.0
	frame.add_theme_stylebox_override("panel", ThemeBuilder.box(ThemeBuilder.PANEL, 0, 2, ThemeBuilder.LINE))
	add_child(frame)
	return frame
