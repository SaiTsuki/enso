# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Библиотека: скан папки, каталог полученных треков, подготовка проигрываемых файлов.

signal scanned(count: int)
signal converted(id: String, path: String)

const AUDIO := ["opus", "m4a", "mp3", "ogg", "oga", "wav", "flac", "aac", "webm", "mkv"]
const NATIVE := ["mp3", "ogg", "wav"]          # Godot играет сам
const CACHE := "user://krug/cache/"
const CATALOG := "user://krug/catalog.json"
const RECEIVED := "От узлов"                   # папка в библиотеке компа для музыки от узлов

var root_dir := ""
var tracks: Array = []
var by_id: Dictionary = {}
var total_bytes := 0
var ffmpeg := ""
var my_id := ""
var is_phone := false
var native: Array = NATIVE.duplicate()     # что играет плеер этого узла (задаёт плеер)
var _catalog: Dictionary = {}                 # id -> запись полученного трека
var _jobs: Array = []                         # {id, thread, dst}
var tags: Dictionary = {}                     # id -> Array[String]: хэштеги трека
var tags_ts: Dictionary = {}                  # id -> unix последнего изменения меток
var covers: Dictionary = {}                   # id -> путь к картинке обложки
var _cover_tex: Dictionary = {}               # путь -> Texture2D
const TAGS_FILE := "user://krug/tags.json"
const COVERS_FILE := "user://krug/covers.json"

func setup(settings) -> void:
	root_dir = settings.library_dir()
	is_phone = settings.role() == "phone"
	if root_dir != "":
		DirAccess.make_dir_recursive_absolute(root_dir)
	DirAccess.make_dir_recursive_absolute(CACHE)
	if OS.get_name() != "Android":
		var out := []
		if OS.execute("sh", ["-c", "command -v ffmpeg"], out, true) == OK and not out.is_empty():
			ffmpeg = out[0].strip_edges()
	_load_meta()
	scan()

## Метки и обложки — отдельные от каталога файлы (каталог описывает только полученные треки).
func _load_meta() -> void:
	var f := FileAccess.open(TAGS_FILE, FileAccess.READ)
	if f != null:
		var d = JSON.parse_string(f.get_as_text())
		if d is Dictionary:
			tags = d.get("tags", {})
			tags_ts = d.get("ts", {})
	var c := FileAccess.open(COVERS_FILE, FileAccess.READ)
	if c != null:
		var d2 = JSON.parse_string(c.get_as_text())
		if d2 is Dictionary:
			covers = d2

func tags_of(id: String) -> Array:
	var a = tags.get(id, [])
	return a if a is Array else []

func set_tags(id: String, arr: Array, ts := 0) -> void:
	var clean: Array = []
	for t in arr:
		var g := str(t).strip_edges().trim_prefix("#").to_lower()
		if g != "" and not clean.has(g):
			clean.append(g)
	if clean.is_empty():
		tags.erase(id)
	else:
		tags[id] = clean
	tags_ts[id] = int(ts) if ts > 0 else int(Time.get_unix_time_from_system())
	var f := FileAccess.open(TAGS_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify({"tags": tags, "ts": tags_ts}))

func cover_of(id: String) -> String:
	var p := str(covers.get(id, ""))
	if p != "" and FileAccess.file_exists(p):
		return p
	return ""

func cover_texture(id: String) -> Texture2D:
	var p := cover_of(id)
	if p == "":
		return null
	if _cover_tex.has(p):
		return _cover_tex[p]
	var img := Image.load_from_file(p)
	if img == null:
		return null
	var tex := ImageTexture.create_from_image(img)
	_cover_tex[p] = tex
	return tex

func set_cover(id: String, src: String) -> String:
	var ext := src.get_extension().to_lower()
	if not ext in ["png", "jpg", "jpeg", "webp"]:
		return "Нужна картинка PNG, JPG или WebP"
	var dir := "user://krug/covers"
	DirAccess.make_dir_recursive_absolute(dir)
	var dst := dir.path_join(id_hash(id) + "." + ext)
	if FileAccess.file_exists(dst):
		DirAccess.remove_absolute(dst)
	if DirAccess.copy_absolute(src, dst) != OK:
		return "Не удалось скопировать картинку"
	covers[id] = dst
	_cover_tex.erase(dst)
	var f := FileAccess.open(COVERS_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(covers))
	return ""

## Своя папка плюс каталог треков, полученных от других узлов.
## Полученные файлы лежат в той же папке и числятся только в каталоге:
## иначе каждый из них попадёт в список дважды — второй раз под именем-хешем.
func scan() -> int:
	tracks = []
	_catalog = _load_catalog()
	var owned := {}
	for id in _catalog:
		owned[str(_catalog[id].get("file", ""))] = true
	if root_dir != "" and DirAccess.dir_exists_absolute(root_dir):
		_walk(root_dir, "", owned)
	for id in _catalog:
		var e: Dictionary = _catalog[id]
		var p := root_dir.path_join(str(e.get("file", "")))
		if FileAccess.file_exists(p):
			tracks.append(_from_catalog(str(id), e, p))
	_sort()
	scanned.emit(tracks.size())
	return tracks.size()

func _sort() -> void:
	tracks.sort_custom(func(a, b): return a.sort < b.sort)
	by_id = {}
	total_bytes = 0
	for t in tracks:
		by_id[t.id] = t
		total_bytes += int(t.size)

func _walk(dir_path: String, rel_dir: String, owned: Dictionary) -> void:
	var sub := DirAccess.get_directories_at(dir_path)
	sub.sort()
	for d in sub:
		if d.begins_with(".") or (rel_dir == "" and d == RECEIVED):
			continue
		_walk(dir_path.path_join(d), d if rel_dir == "" else rel_dir.path_join(d), owned)
	var files := DirAccess.get_files_at(dir_path)
	files.sort()
	for f in files:
		if f.begins_with("."):
			continue
		var ext := f.get_extension().to_lower()
		if not ext in AUDIO:
			continue
		var rel := f if rel_dir == "" else rel_dir.path_join(f)
		if owned.has(rel):
			continue
		var abs := dir_path.path_join(f)
		var meta := _parse(f, ext)
		var size := _size(abs)
		var artist: String = meta[0]
		var title: String = meta[1]
		tracks.append({
			"id": rel.substr(0, rel.length() - ext.length() - 1),
			"rel": rel, "ext": ext, "path": abs,
			"artist": artist, "title": title,
			"album": "" if rel_dir == "" else rel_dir.get_file(),
			"size": size, "file": "",
			"rev": "%d-%d" % [size, FileAccess.get_modified_time(abs)],
			"via": [],
			"sort": (artist + " " + title).to_lower(),
		})

## «Исполнитель — Название [id]»; в сборниках «01 - Исполнитель - Название».
func _parse(f: String, ext: String) -> Array:
	var base := f.substr(0, f.length() - ext.length() - 1).strip_edges()
	var lb := base.rfind(" [")
	if lb > 0 and base.ends_with("]"):
		base = base.substr(0, lb)
	var parts := base.split(" - ")
	var artist := ""
	var title := base
	if parts.size() >= 3 and parts[0].strip_edges().is_valid_int():
		artist = parts[1].strip_edges()
		title = base.substr(parts[0].length() + parts[1].length() + 6).strip_edges()
	elif parts.size() >= 2:
		artist = parts[0].strip_edges()
		title = base.substr(parts[0].length() + 3).strip_edges()
	return [artist, title]

func _from_catalog(id: String, e: Dictionary, p: String) -> Dictionary:
	var artist := str(e.get("a", ""))
	var title := str(e.get("n", id.get_file()))
	return {
		"id": id, "rel": str(e.get("file", "")), "ext": p.get_extension().to_lower(), "path": "",
		"artist": artist, "title": title, "album": str(e.get("al", "")),
		"size": _size(p), "file": str(e.get("file", "")),
		"rev": str(e.get("rev", "")), "via": e.get("via", []),
		"sort": (artist + " " + title).to_lower(),
	}

func _load_catalog() -> Dictionary:
	var out := {}
	var f := FileAccess.open(CATALOG, FileAccess.READ)
	if f != null:
		var parsed = JSON.parse_string(f.get_as_text())
		if parsed is Dictionary:
			for id in parsed:
				if parsed[id] is Dictionary:
					out[id] = parsed[id]
	return out

func _save_catalog() -> void:
	var f := FileAccess.open(CATALOG, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(_catalog))

func _size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return int(f.get_length()) if f != null else 0

## Файл в том виде, в каком он хранится: свой или полученный. Пустая строка — файла нет.
func original_path(t: Dictionary) -> String:
	var p := str(t.path) if str(t.get("file", "")) == "" else root_dir.path_join(str(t.file))
	return p if FileAccess.file_exists(p) else ""

## Готовый к игре файл или пустая строка.
func playable_path(t: Dictionary) -> String:
	var original := original_path(t)
	if original != "" and (str(t.get("file", "")) != "" or str(t.ext) in native):
		return original
	var c := cache_path(str(t.id))
	return c if FileAccess.file_exists(c) else ""

## Форматы, которые узел берёт как есть: их плеер играет сам или готовит ffmpeg.
func accepted() -> Array:
	return AUDIO.duplicate() if ffmpeg != "" else native.duplicate()

func needs_file(t: Dictionary) -> bool:
	return playable_path(t) == ""

func cache_path(id: String) -> String:
	return CACHE + id_hash(id) + ".ogg"

func id_hash(id: String) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(id.to_utf8_buffer())
	return ctx.finish().hex_encode().substr(0, 24)

# ---- обмен с другими узлами ----

## Каталог для другого узла: у каждого трека номер редакции по размеру и времени.
func wire_catalog() -> Array:
	var out := []
	for t in tracks:
		out.append({"id": t.id, "a": t.artist, "n": t.title, "al": t.album, "rev": t.rev,
			"tg": tags_of(t.id), "tt": int(tags_ts.get(t.id, 0))})
	return out

## Паспорт трека при отправке; via — путь узлов, которыми прошёл трек, включая отправителя.
func wire_meta(t: Dictionary) -> Dictionary:
	return {"a": t.artist, "n": t.title, "al": t.album, "rev": t.rev, "via": t.via + [my_id]}

func needs_remote(r: Dictionary) -> bool:
	var mine = by_id.get(str(r.get("id", "")))
	return mine == null or str(mine.rev) != str(r.get("rev", ""))

## Кладёт полученный файл в библиотеку и записывает путь узлов.
func store_remote(id: String, tmp: String, meta: Dictionary, ext: String) -> String:
	var artist := str(meta.get("a", ""))
	var title := str(meta.get("n", id.get_file()))
	var file := ""
	if is_phone:
		file = id_hash(id) + "." + ext
	else:
		var base := _safe_name((artist + " - " + title) if artist != "" else title)
		file = "%s/%s.%s" % [RECEIVED, base, ext]
		var n := 2
		while FileAccess.file_exists(root_dir.path_join(file)):
			file = "%s/%s (%d).%s" % [RECEIVED, base, n, ext]
			n += 1
	var dst := root_dir.path_join(file)
	DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
	if not _move(tmp, dst):
		return ""
	_catalog[id] = {"a": artist, "n": title, "al": str(meta.get("al", "")), "rev": str(meta.get("rev", "")), "via": meta.get("via", []), "file": file}
	_save_catalog()
	if not by_id.has(id):
		tracks.append(_from_catalog(id, _catalog[id], dst))
		_sort()
		scanned.emit(tracks.size())
	return dst

static func _safe_name(s: String) -> String:
	var out := ""
	for ch in s.strip_edges():
		out += "_" if ch in '/\\:*?"<>|' else ch
	return out.left(120)

## Перемещает файл; между дисками — копированием.
static func _move(src: String, dst: String) -> bool:
	if DirAccess.rename_absolute(src, dst) == OK:
		return true
	if DirAccess.copy_absolute(src, dst) != OK:
		return false
	DirAccess.remove_absolute(src)
	return true

# ---- конвертация Opus в Vorbis ----

## Ждёт готовности файла: конвертация Opus в Vorbis системным ffmpeg.
func ensure(t: Dictionary) -> String:
	var path := playable_path(t)
	if path != "" or ffmpeg == "":
		return path
	_start(t)
	while true:
		var res: Array = await converted
		if res[0] == t.id:
			return res[1]
	return ""

func _start(t: Dictionary) -> void:
	for j in _jobs:
		if j.id == t.id:
			return
	var src := original_path(t)
	if src == "":
		return
	var dst := cache_path(str(t.id))
	var th := Thread.new()
	th.start(_convert.bind(src, dst + ".part.ogg"))
	_jobs.append({"id": t.id, "thread": th, "dst": dst})

## Рабочий поток: только ffmpeg, дерева сцен не касается. ffmpeg не знает user://.
func _convert(src: String, dst_part: String) -> Dictionary:
	var out := []
	var code := OS.execute(ffmpeg, ["-v", "error", "-y", "-i", src, "-vn", "-map", "a:0", "-c:a", "libvorbis", "-q:a", "5", ProjectSettings.globalize_path(dst_part)], out, true)
	return {"code": code, "out": " ".join(out)}

## Главный поток: забирает законченные конвертации.
func poll() -> void:
	var done := []
	for j in _jobs:
		if j.thread.is_alive():
			continue
		done.append(j)
		var res: Dictionary = j.thread.wait_to_finish()
		if int(res.code) == 0 and FileAccess.file_exists(j.dst + ".part.ogg"):
			DirAccess.rename_absolute(j.dst + ".part.ogg", j.dst)
			converted.emit(j.id, j.dst)
		else:
			printerr("конвертация не удалась: ", res.out)
			converted.emit(j.id, "")
	for j in done:
		_jobs.erase(j)
