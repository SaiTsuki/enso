# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Сведения об устройстве: память узла без чужих библиотек.

## PSS и RSS в МиБ. На Android читается smaps самого процесса: сводка есть с Android 8,
## на седьмой складываются все участки smaps. Если чтение файла недоступно — та же сводка
## через системную оболочку (по абсолютному пути: PATH в приложении нет).
static func memory_mib() -> Dictionary:
	var res := {"pss": -1.0, "rss": -1.0, "peak": -1.0}
	if OS.get_name() == "Android":
		var pss := _pss_of("/proc/self/smaps_rollup")
		if pss <= 0.0:
			var m := _parse(via_sh("/system/bin/sh"))
			pss = m.pss
			res.rss = m.rss
		if pss <= 0.0:
			pss = _pss_of("/proc/self/smaps")
		res.pss = pss
	else:
		var f := FileAccess.open("/proc/self/status", FileAccess.READ)
		if f != null:
			while not f.eof_reached():
				var line := f.get_line()
				if line.begins_with("VmRSS:"):
					res.rss = float(line.split(" ", false)[1]) / 1024.0
				elif line.begins_with("VmHWM:"):
					res.peak = float(line.split(" ", false)[1]) / 1024.0
	return res

## Сумма строк Pss в файле памяти процесса, в МиБ; 0 — файла нет.
static func _pss_of(path: String) -> float:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return 0.0
	var total := 0.0
	while not f.eof_reached():
		var line := f.get_line()
		if line.begins_with("Pss:"):
			total += float(line.split(" ", false)[1])
	return total / 1024.0

## Запасной путь для Android: сводка smaps_rollup этого процесса, прочитанная оболочкой.
## Файл берётся по номеру процесса приложения: внутри оболочки «self» — сама оболочка.
static func via_sh(sh_path: String) -> String:
	var out: Array = []
	var code := OS.execute(sh_path, PackedStringArray(["-c", "cat /proc/%d/smaps_rollup" % OS.get_process_id()]), out, true)
	if code != 0 or out.is_empty():
		return ""
	return str(out[0]).strip_edges()

## Строки сводки smaps_rollup в МиБ.
static func _parse(text: String) -> Dictionary:
	var m := {"pss": 0.0, "rss": -1.0}
	for line in text.split("\n", false):
		var fields := line.split(" ", false)
		if fields.size() < 2:
			continue
		if fields[0] == "Pss:":
			m.pss += float(fields[1]) / 1024.0
		elif fields[0] == "Rss:":
			m.rss = float(fields[1]) / 1024.0
	return m

static func text() -> String:
	var m := memory_mib()
	var parts: PackedStringArray = []
	if m.pss >= 0.0:
		parts.append("PSS %.0f МиБ" % m.pss)
	if m.rss >= 0.0:
		parts.append("RSS %.0f МиБ" % m.rss)
	parts.append("графика %.0f МиБ" % (Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0))
	return " · ".join(parts)
