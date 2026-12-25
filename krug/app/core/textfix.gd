# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Починка кракозябр: UTF-8, прочитанный как latin-1 (так часть путей и метаданных
## лежит в базе VLC). Правим только тогда, когда байты складываются в корректный UTF-8:
## «Café» (é — один байт) остаётся как есть, «CafÃ©» становится «Café».

static func valid_utf8(b: PackedByteArray) -> bool:
	var i := 0
	var n := b.size()
	while i < n:
		var c := int(b[i])
		var need := 0
		if c < 0x80:
			need = 0
		elif c >= 0xC2 and c <= 0xDF:
			need = 1
		elif c >= 0xE0 and c <= 0xEF:
			need = 2
		elif c >= 0xF0 and c <= 0xF4:
			need = 3
		else:
			return false
		if i + need >= n:
			return false
		var cp := c & (0x7F >> need)
		for k in range(1, need + 1):
			var cc := int(b[i + k])
			if cc < 0x80 or cc > 0xBF:
				return false
			cp = (cp << 6) | (cc & 0x3F)
		if need == 1:
			if cp < 0x80:
				return false
		elif need == 2:
			if cp < 0x800 or (cp >= 0xD800 and cp <= 0xDFFF):
				return false
		elif need == 3:
			if cp < 0x10000 or cp > 0x10FFFF:
				return false
		i += need + 1
	return true

## Строка с символами ≤ 0xFF (байты) → правильный UTF-8; иначе исходная.
static func fix(s: String) -> String:
	if s == "":
		return s
	var bytes := PackedByteArray()
	for i in s.length():
		var c := s.unicode_at(i)
		if c > 255:
			return s
		bytes.append(c)
	if not valid_utf8(bytes):
		return s
	var out := bytes.get_string_from_utf8()
	return out if out != "" else s
