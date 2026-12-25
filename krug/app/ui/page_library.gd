# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends VBoxContainer
## Страница библиотеки: поиск и список треков.

const Fmt = preload("res://app/core/fmt.gd")
const ThemeBuilder = preload("res://app/core/theme.gd")

var app
var head: Container
var list: ItemList
var search: LineEdit
var info: Label
var empty: Label
var shown: Array = []
var compact := false
var _marked := -1

func setup(a) -> void:
	app = a
	add_theme_constant_override("separation", 8)
	info = Label.new()
	info.add_theme_color_override("font_color", ThemeBuilder.DIM)
	info.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	search = LineEdit.new()
	search.placeholder_text = "поиск: исполнитель или название"
	search.text_changed.connect(_on_search)
	_build_head()
	list = ItemList.new()
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list.item_selected.connect(_pick)
	add_child(list)
	empty = Label.new()
	empty.add_theme_color_override("font_color", ThemeBuilder.DIM)
	empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	empty.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(empty)
	app.library.scanned.connect(_on_scanned)
	app.player.changed.connect(_mark_current)
	refresh()

func on_show() -> void:
	refresh()

## Портрет: поиск занимает всю строку, строки списка выше — под палец.
func set_compact(on: bool) -> void:
	list.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS if on else TextServer.OVERRUN_NO_TRIMMING
	if on == compact and head != null:
		return
	compact = on
	_build_head()
	list.fixed_icon_size = Vector2(1, 26) if compact else Vector2i.ZERO
	refresh()

## Альбом: счётчик слева, поиск справа. Портрет: поиск отдельной строкой во всю ширину.
func _build_head() -> void:
	if head != null:
		head.remove_child(info)
		head.remove_child(search)
		remove_child(head)
		head.queue_free()
	head = VBoxContainer.new() if compact else HBoxContainer.new()
	head.add_theme_constant_override("separation", 4 if compact else 12)
	add_child(head)
	move_child(head, 0)
	head.add_child(info)
	if compact:
		search.placeholder_text = "Поиск"
		search.custom_minimum_size = Vector2(0, 34)
		search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		head.add_child(search)
	else:
		var spring := Control.new()
		spring.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		head.add_child(spring)
		search.custom_minimum_size = Vector2(300, 0)
		search.size_flags_horizontal = Control.SIZE_FILL
		head.add_child(search)

func _on_scanned(_n: int) -> void:
	refresh()

func _on_search(_t: String) -> void:
	refresh()

func _pick(index: int) -> void:
	app.player.play_list(shown.slice(0), index)

func refresh() -> void:
	var lib = app.library
	var words := search.text.strip_edges().to_lower().split(" ", false)
	shown = []
	for t in lib.tracks:
		var ok := true
		var hay := str(t.sort)
		for g in lib.tags_of(t.id):
			hay += " " + str(g)
		for w in words:
			var q := w.substr(1) if w.begins_with("#") else w
			if q != "" and not hay.contains(q):
				ok = false
				break
		if ok:
			shown.append(t)
	list.clear()
	for t in shown:
		var line := (str(t.artist) + " — " + str(t.title)) if str(t.artist) != "" else str(t.title)
		list.add_item(line)
		list.set_item_metadata(list.item_count - 1, line)
	_marked = -1
	_mark_current()
	var hint := ""
	if lib.root_dir == "":
		hint = "Папка библиотеки не задана — укажите её в настройках."
	elif lib.tracks.is_empty():
		hint = "Музыка появится после сопряжения с компьютером." if OS.get_name() == "Android" else "В папке нет музыки."
	if shown.is_empty():
		empty.text = hint if words.is_empty() else "Ничего не найдено."
	list.visible = not shown.is_empty()
	empty.visible = shown.is_empty()
	info.text = "" if lib.tracks.is_empty() else "%s · %s" % [Fmt.plural(lib.tracks.size(), "трек", "трека", "треков"), Fmt.size(lib.total_bytes)]

## Играющий трек помечается в списке.
func _mark_current() -> void:
	if list == null:
		return
	var id := str(app.player.current().get("id", ""))
	if _marked >= 0 and _marked < list.item_count:
		list.set_item_text(_marked, str(list.get_item_metadata(_marked)))
	_marked = -1
	for i in mini(list.item_count, shown.size()):
		if str(shown[i].id) == id:
			_marked = i
			break
	if _marked >= 0:
		list.set_item_text(_marked, "» " + str(list.get_item_metadata(_marked)))
