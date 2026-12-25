# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Служебные вещи обновления скриптов: где лежит пакет, под каким префиксом живёт, что новее.
## Файл маленький и не меняется: на него опираются и сборщик на компе, и запуск на телефоне.

const FILE := "user://krug/update.zip"
const NOTE := "user://krug/update.json"
const TRY := "user://krug/update.try.json"   # отметка «запускаюсь с обновлением»; снимается после успешного старта

## Обновлённые файлы лежат отдельно от встроенных: у каждой версии свой префикс.
static func prefix(v: String) -> String:
	return "res://_u" + v.replace(".", "_")

static func entry(v: String) -> String:
	return prefix(v) + "/app/main.tscn"

## Сравнивает номера версий вида 0.1.202612240530.
static func newer(a: String, b: String) -> bool:
	var pa := a.split(".")
	var pb := b.split(".")
	for i in mini(pa.size(), pb.size()):
		if int(pa[i]) != int(pb[i]):
			return int(pa[i]) > int(pb[i])
	return pa.size() > pb.size()

## Версия скачанного, но ещё не применённого обновления; пусто, если заметки нет
## или версия не новее работающей (current — применённое обновление или встроенная:
## заметка остаётся на диске и после применения, с встроенной версией она была бы «новее» всегда).
## Заметку читаем, как main.gd::_read_json.
static func pending(current: String) -> String:
	var f := FileAccess.open(NOTE, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	var note = JSON.parse_string(text) if text.strip_edges() != "" else null
	var v := str(note.get("v", "")) if note is Dictionary else ""
	if v == "" or not newer(v, current):
		return ""
	return v

## Время сборки из номера вида 0.3.20261224113841 — «24.12 11:38»; пусто, если в номере нет времени.
static func stamp(v: String) -> String:
	var p := v.split(".")
	var last := p[p.size() - 1]
	if p.size() < 3 or last.length() != 14 or not last.is_valid_int():
		return ""
	return "%s.%s %s:%s" % [last.substr(6, 2), last.substr(4, 2), last.substr(8, 2), last.substr(10, 2)]
