# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends VBoxContainer
## Страница настроек: имя узла, папка библиотеки, сведения об узле.

const SysInfo = preload("res://app/core/sysinfo.gd")
const ThemeBuilder = preload("res://app/core/theme.gd")
const Upd = preload("res://app/core/upd.gd")
const Aero = preload("res://app/ui/aero.gd")

var app
var name_edit: LineEdit
var dir_edit: LineEdit
var sys_label: Label
var update_note: Label
var update_btn: Button
var ver_pill_label: Label
var compact := false
var _timer: Timer

func setup(a) -> void:
	app = a
	_build()
	_timer = Timer.new()
	_timer.wait_time = 2.0
	_timer.autostart = true
	_timer.timeout.connect(_refresh_sys)
	add_child(_timer)
	_refresh_sys()

func on_show() -> void:
	_refresh_sys()

## Портрет: подпись над полем, иначе строка настройки не помещается.
func set_compact(on: bool) -> void:
	if on == compact and name_edit != null:
		return
	compact = on
	var name_text: String = name_edit.text if name_edit != null else app.settings.name_of()
	var dir_text: String = dir_edit.text if dir_edit != null else app.settings.library_dir()
	_build(name_text, dir_text)
	_refresh_sys()

func _build(name_text := "", dir_text := "") -> void:
	for c in get_children():
		if c is Timer:
			continue
		remove_child(c)
		c.queue_free()
	add_theme_constant_override("separation", 12)
	var prow := HBoxContainer.new()
	var pill := Aero.Pill.new()
	var ph := HBoxContainer.new()
	ph.add_theme_constant_override("separation", 6)
	ph.add_child(Aero.bead(8.0))
	ver_pill_label = Label.new()
	ver_pill_label.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	ver_pill_label.add_theme_color_override("font_color", ThemeBuilder.HEAD_LINE)
	ph.add_child(ver_pill_label)
	pill.add_child(ph)
	prow.add_child(pill)
	add_child(prow)
	var grid := GridContainer.new()
	grid.columns = 1 if compact else 2
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 4 if compact else 10)
	if compact:
		grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(grid)
	name_edit = _row(grid, "Имя узла", name_text if name_text != "" else app.settings.name_of(), false)
	dir_edit = _row(grid, "Папка", dir_text if dir_text != "" else app.settings.library_dir(), OS.get_name() == "Android")
	var save := Button.new()
	save.text = "Сохранить" if compact else "Сохранить и пересканировать"
	save.pressed.connect(_apply)
	add_child(save)
	sys_label = Label.new()
	sys_label.add_theme_color_override("font_color", ThemeBuilder.DIM)
	sys_label.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	sys_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(sys_label)
	update_btn = Button.new()
	update_btn.flat = true
	update_btn.focus_mode = Control.FOCUS_NONE
	update_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	update_btn.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
	update_btn.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.BODY))
	if compact:
		update_btn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		update_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	update_btn.pressed.connect(_restart)
	update_note = Label.new()
	update_note.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
	update_note.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	update_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(update_note)
	add_child(update_btn)
	_refresh_update()
	var note := Label.new()
	note.add_theme_color_override("font_color", ThemeBuilder.DIM)
	note.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.text = "Opus Godot не читает: на ПК трек конвертируется системным ffmpeg в Vorbis при первом запуске. На телефоне звук ведёт системный сервис — он играет в фоне и показывает кнопки в шторке."
	add_child(note)

func _row(grid: GridContainer, title: String, value: String, locked: bool) -> LineEdit:
	var l := Label.new()
	l.text = title
	l.add_theme_color_override("font_color", ThemeBuilder.DIM)
	l.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.BODY))
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	grid.add_child(l)
	var e := LineEdit.new()
	e.text = value
	e.editable = not locked
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if compact:
		e.custom_minimum_size = Vector2(0, 34)
	else:
		e.custom_minimum_size = Vector2(560, 0)
	grid.add_child(e)
	return e

func _apply() -> void:
	app.settings.set_name_of(name_edit.text)
	app.settings.set_library_dir(dir_edit.text)
	app.settings.save()
	app.library.root_dir = app.settings.library_dir()
	app.library.scan()

## Кнопка «Применить обновление» при скачанном, но ещё не запущенном обновлении.
func _restart() -> void:
	app.shell.restart()

## Скачанное, но ещё не применённое обновление: строка с кнопкой под сводкой.
## Сравнение с работающей версией, а не со встроенной: заметка остаётся и после применения.
func _refresh_update() -> void:
	if update_btn == null:
		return
	var v := Upd.pending(app.net.current_version())
	update_btn.visible = v != ""
	update_btn.text = "Применить обновление"
	if update_note != null:
		var tag := ""
		var built := Upd.stamp(v)
		tag = " · " + built if built != "" else (" " + v if v != "" else "")
		update_note.visible = v != ""
		var role: String = app.settings.role()
		if app.shell != null and app.shell.has_method("_auto_role"):
			role = app.shell._auto_role()
		var tail := "примените кнопкой ниже" if role == "pc" else "применится само"
		update_note.text = ("Скачано обновление%s — " + tail) % tag

func _refresh_sys() -> void:
	# работаем обновлением — показываем время его сборки
	var built := Upd.stamp(app.net.current_version())
	if ver_pill_label != null:
		ver_pill_label.text = "версия %s%s" % [app.VERSION, " · " + built if built != "" else ""]
	sys_label.text = "Узел %s · версия %s%s · %s\n%s" % [app.keys.node_id, app.VERSION, " · " + built if built != "" else "", app.settings.role(), SysInfo.text()]
	_refresh_update()
