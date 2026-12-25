# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Настройки узла. Всё лежит в user://krug/.

const DIR := "user://krug/"
const PORT := 8791

var data: Dictionary = {}

func dir() -> String:
	return DIR

## Роль узла: компьютер или телефон. Переменная KRUG_ROLE задаёт роль вручную —
## так второй узел запускают на том же ПК для проверок.
func role() -> String:
	var forced := OS.get_environment("KRUG_ROLE")
	if forced == "pc" or forced == "phone":
		return forced
	return "phone" if OS.get_name() == "Android" else "pc"

func name_of() -> String:
	return str(data.get("device_name", "Узел"))

func set_name_of(v: String) -> void:
	data["device_name"] = v.strip_edges()

func library_dir() -> String:
	return str(data.get("library_dir", ""))

func set_library_dir(v: String) -> void:
	data["library_dir"] = v.strip_edges()

func port() -> int:
	return int(data.get("port", PORT))

func load_all() -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	data = {}
	var f := FileAccess.open(DIR + "config.json", FileAccess.READ)
	if f != null:
		var parsed = JSON.parse_string(f.get_as_text())
		if parsed is Dictionary:
			data = parsed
	if not data.has("device_name"):
		data["device_name"] = "ПК" if role() == "pc" else "Телефон"
	if not data.has("library_dir"):
		data["library_dir"] = _default_library()
	save()

func save() -> void:
	var f := FileAccess.open(DIR + "config.json", FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(data, "\t"))

## Папка по умолчанию: переменная окружения, системная папка музыки, на телефоне — своя.
func _default_library() -> String:
	if role() == "phone":
		return DIR + "library"
	var env := OS.get_environment("KRUG_LIBRARY")
	if env != "" and DirAccess.dir_exists_absolute(env):
		return env
	var music := OS.get_system_dir(OS.SYSTEM_DIR_MUSIC)
	if music != "" and DirAccess.dir_exists_absolute(music):
		return music
	return ""
