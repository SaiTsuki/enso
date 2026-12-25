# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Форматы текста: время, размеры, русские окончания.

static func clock(sec: float) -> String:
	var s := maxi(0, int(sec))
	if s >= 3600:
		return "%d:%02d:%02d" % [int(s / 3600.0), int((s % 3600) / 60.0), s % 60]
	return "%d:%02d" % [int(s / 60.0), s % 60]

static func plural(n: int, one: String, few: String, many: String) -> String:
	var m10 := n % 10
	var m100 := n % 100
	if m10 == 1 and m100 != 11:
		return "%d %s" % [n, one]
	if m10 >= 2 and m10 <= 4 and (m100 < 12 or m100 > 14):
		return "%d %s" % [n, few]
	return "%d %s" % [n, many]

static func size(bytes: int) -> String:
	if bytes >= 1073741824:
		return "%.1f ГиБ" % (bytes / 1073741824.0)
	if bytes >= 1048576:
		return "%.0f МиБ" % (bytes / 1048576.0)
	return "%.0f КиБ" % (bytes / 1024.0)
