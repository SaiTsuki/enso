# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Logger
## Диагностический журнал приложения: ошибки движка пишутся в файл.

const PATH := "user://krug/diag.log"

var _busy := false

func _init() -> void:
	var f := FileAccess.open(PATH, FileAccess.WRITE)
	if f != null:
		f.store_line("старт %s" % Time.get_datetime_string_from_system())

func _line(text: String) -> void:
	if _busy:
		return
	_busy = true
	var f := FileAccess.open(PATH, FileAccess.READ_WRITE)
	if f != null:
		f.seek_end()
		f.store_line(text)
	_busy = false

func _log_error(_function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
	_line("%s:%d %s %s" % [file.get_file(), line, code, rationale])

func _log_message(message: String, _error: bool) -> void:
	_line(message)
