# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Node
## Корень «Круга»: держит службы и живёт, пока работает движок.

const VERSION := "0.4"

const Settings = preload("res://app/core/settings.gd")
const Keys = preload("res://app/core/keys.gd")
const Library = preload("res://app/core/library.gd")
const Stats = preload("res://app/core/stats.gd")
const Player = preload("res://app/core/player.gd")
const PlayerAndroid = preload("res://app/core/player_android.gd")
const Diag = preload("res://app/core/diag.gd")
const Net = preload("res://app/core/net.gd")
const Archive = preload("res://app/core/archive.gd")
const Dj = preload("res://app/core/dj.gd")

var settings
var keys
var library
var stats
var player
var net
var archive                    # привязка к «Музыкальным итогам»: общая история запусков
var dj                         # нейро-диджей: выбор следующего трека, огонёк, A/B
var diag
var shell                     # оболочка интерфейса; задаёт запуск после сборки страниц

func _init() -> void:
	name = "KrugApp"
	settings = Settings.new()
	settings.load_all()
	if ClassDB.class_exists("Logger"):
		diag = Diag.new()
		OS.add_logger(diag)
	keys = Keys.new()
	keys.setup(settings.dir())
	library = Library.new()
	library.setup(settings)
	stats = Stats.new()
	stats.setup(settings.dir())
	# на телефоне звук ведёт системный сервис: очередь не останавливается в фоне
	player = PlayerAndroid.new() if Engine.has_singleton("KrugAudio") else Player.new()
	player.setup(library, stats, keys)
	# перемешивание и повторы переживают перезапуск
	player.shuffle = bool(settings.data.get("shuffle", false))
	player.set_repeat(str(settings.data.get("repeat", "off")))
	add_child(player)
	library.native = player.native_exts()
	library.my_id = keys.node_id
	net = Net.new()
	net.setup(self)
	add_child(net)
	archive = Archive.new()
	archive.setup(self)
	dj = Dj.new()
	dj.setup(self)

func _process(delta: float) -> void:
	library.poll()
	archive.poll(delta)

func _ready() -> void:
	if player.has_method("attach_running"):
		player.call_deferred("attach_running")

## Открывает «Музыкальные итоги» — отчёт по общей истории (лончер из папки библиотеки).
## Пустая строка — получилось, иначе текст, почему нет.
func open_year_report(open := true) -> String:
	return archive.open_year_report(open)

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		if diag != null:
			OS.remove_logger(diag)
		if archive != null:
			archive.close()
