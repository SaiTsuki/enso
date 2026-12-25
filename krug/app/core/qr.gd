# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Генератор QR-кода: байтовый режим, версии 1–10, уровни коррекции M и L.

const ThemeBuilder = preload("res://app/core/theme.gd")

# версия -> [всего кодов, L: коррекции, блоков, данных в блоке, доп. блоков, данных в доп., M: то же пять]
const TABLE := {
	1: [26, 7, 1, 19, 0, 0, 10, 1, 16, 0, 0],
	2: [44, 10, 1, 34, 0, 0, 16, 1, 28, 0, 0],
	3: [70, 15, 1, 55, 0, 0, 26, 1, 44, 0, 0],
	4: [100, 20, 1, 80, 0, 0, 18, 2, 32, 0, 0],
	5: [134, 26, 1, 108, 0, 0, 24, 2, 43, 0, 0],
	6: [172, 18, 2, 68, 0, 0, 16, 4, 27, 0, 0],
	7: [196, 20, 2, 78, 0, 0, 18, 4, 31, 0, 0],
	8: [242, 24, 2, 97, 0, 0, 22, 2, 38, 2, 39],
	9: [292, 30, 2, 116, 0, 0, 22, 3, 36, 2, 37],
	10: [346, 18, 2, 68, 2, 69, 26, 4, 43, 1, 44],
}
const ALIGN := {2: [6, 18], 3: [6, 22], 4: [6, 26], 5: [6, 30], 6: [6, 34], 7: [6, 22, 38], 8: [6, 24, 42], 9: [6, 26, 46], 10: [6, 28, 50]}
const LEVEL := {"L": 1, "M": 0, "Q": 3, "H": 2}

static var _exp := PackedByteArray()
static var _log := PackedByteArray()
static var _generators := {}

## Картинка кода с полями; модуль цельный, чтобы экран не размывал картинку.
## Возвращает null, если текст не помещается.
static func encode(text: String, target_px := 320) -> Image:
	var data := text.to_utf8_buffer()
	for level in ["M", "L"]:
		var base := 1 if level == "L" else 6
		for v in range(1, 11):
			var row: Array = TABLE[v]
			var data_cw := int(row[base + 1]) * int(row[base + 2]) + int(row[base + 3]) * int(row[base + 4])
			var count_bits := 8 if v < 10 else 16
			if data.size() <= int((data_cw * 8 - 4 - count_bits) / 8.0):
				return _image(v, level, _codewords(v, level, data, data_cw), target_px)
	return null

static func _push(bits: PackedByteArray, value: int, n: int) -> void:
	for i in n:
		bits.append((value >> (n - 1 - i)) & 1)

## Кодовые слова: режим, данные, заполнители, Рида–Соломона, чередование блоков.
static func _codewords(v: int, level: String, data: PackedByteArray, data_cw: int) -> PackedByteArray:
	var row: Array = TABLE[v]
	var base := 1 if level == "L" else 6
	var ec := int(row[base])
	var n1 := int(row[base + 1])
	var d1 := int(row[base + 2])
	var n2 := int(row[base + 3])
	var d2 := int(row[base + 4])
	var bits := PackedByteArray()
	_push(bits, 4, 4)
	_push(bits, data.size(), 8 if v < 10 else 16)
	for b in data:
		_push(bits, b, 8)
	_push(bits, 0, mini(4, data_cw * 8 - bits.size()))
	while bits.size() % 8 != 0:
		bits.append(0)
	var pad := 0xEC
	while bits.size() < data_cw * 8:
		_push(bits, pad, 8)
		pad = 0x11 if pad == 0xEC else 0xEC
	var bytes := PackedByteArray()
	for i in int(bits.size() / 8.0):
		var byte := 0
		for j in 8:
			byte = (byte << 1) | bits[i * 8 + j]
		bytes.append(byte)
	var blocks: Array = []
	var eccs: Array = []
	var pos := 0
	for _i in n1:
		blocks.append(bytes.slice(pos, pos + d1))
		pos += d1
	for _i in n2:
		blocks.append(bytes.slice(pos, pos + d2))
		pos += d2
	for b in blocks:
		eccs.append(_ecc(b, ec))
	var out := PackedByteArray()
	for i in maxi(d1, d2):
		for b in blocks:
			if i < b.size():
				out.append(b[i])
	for i in ec:
		for e in eccs:
			out.append(e[i])
	return out

# ---- поле GF(256), многочлен 0x11D ----

static func _gf_init() -> void:
	if _exp.size() == 512:
		return
	_exp.resize(512)
	_log.resize(256)
	var x := 1
	for i in 256:
		_exp[i] = x
		_log[x] = i
		x <<= 1
		if x & 0x100:
			x ^= 0x11D
	for i in range(256, 512):
		_exp[i] = _exp[i - 255]

static func _mul(a: int, b: int) -> int:
	if a == 0 or b == 0:
		return 0
	return _exp[_log[a] + _log[b]]

static func _generator(n: int) -> PackedByteArray:
	if _generators.has(n):
		return _generators[n]
	_gf_init()
	var g := PackedByteArray([1])
	for i in n:
		var next := PackedByteArray()
		next.resize(g.size() + 1)
		for j in g.size():
			next[j] ^= g[j]
			next[j + 1] ^= _mul(g[j], _exp[i])
		g = next
	_generators[n] = g
	return g

## Остаток от деления данных на порождающий многочлен.
static func _ecc(data: PackedByteArray, n: int) -> PackedByteArray:
	var g := _generator(n)
	var rem := PackedByteArray()
	rem.resize(n)
	for b in data:
		var factor := b ^ rem[0]
		rem.remove_at(0)
		rem.append(0)
		if factor != 0:
			for i in n:
				rem[i] ^= _mul(g[i + 1], factor)
	return rem

# ---- матрица ----

static func _put(m: PackedByteArray, used: PackedByteArray, size: int, x: int, y: int, dark: int) -> void:
	if x < 0 or y < 0 or x >= size or y >= size:
		return
	m[y * size + x] = dark
	used[y * size + x] = 1

static func _finder(m: PackedByteArray, used: PackedByteArray, size: int, x0: int, y0: int) -> void:
	for dy in 7:
		for dx in 7:
			var border := dx == 0 or dx == 6 or dy == 0 or dy == 6
			_put(m, used, size, x0 + dx, y0 + dy, 1 if border or (dx >= 2 and dx <= 4 and dy >= 2 and dy <= 4) else 0)
	for i in 8:
		var d := i - 1
		_put(m, used, size, x0 + d, y0 - 1, 0)
		_put(m, used, size, x0 + d, y0 + 7, 0)
		_put(m, used, size, x0 - 1, y0 + d, 0)
		_put(m, used, size, x0 + 7, y0 + d, 0)
	_put(m, used, size, x0 + 7, y0 + 7, 0)

static func _masked(mask: int, x: int, y: int) -> bool:
	match mask:
		0: return (x + y) % 2 == 0
		1: return y % 2 == 0
		2: return x % 3 == 0
		3: return (x + y) % 3 == 0
		4: return (int(y / 2.0) + int(x / 3.0)) % 2 == 0
		5: return (x * y) % 2 + (x * y) % 3 == 0
		6: return ((x * y) % 2 + (x * y) % 3) % 2 == 0
		_: return ((x + y) % 2 + (x * y) % 3) % 2 == 0

## 15 бит: уровень коррекции и маска, код БЧХ с защитой 0x5412.
static func _format_bits(level: String, mask: int) -> int:
	var data := (int(LEVEL[level]) << 3) | mask
	var rem := data << 10
	while rem > 0x3FF:
		var top := 0
		var t := rem
		while t > 1:
			t >>= 1
			top += 1
		rem ^= 0x537 << (top - 10)
	return ((data << 10) | rem) ^ 0x5412

## 18 бит номера версии для кодов от седьмой версии.
static func _version_bits(v: int) -> int:
	var rem := v << 12
	while rem > 0xFFF:
		var top := 0
		var t := rem
		while t > 1:
			t >>= 1
			top += 1
		rem ^= 0x1F25 << (top - 12)
	return (v << 12) | rem

static func _matrix(v: int, level: String, cw: PackedByteArray, mask: int) -> PackedByteArray:
	var size := 17 + 4 * v
	var m := PackedByteArray()
	var used := PackedByteArray()
	m.resize(size * size)
	used.resize(size * size)
	_finder(m, used, size, 0, 0)
	_finder(m, used, size, size - 7, 0)
	_finder(m, used, size, 0, size - 7)
	for i in range(8, size - 8):
		_put(m, used, size, i, 6, 1 - i % 2)
		_put(m, used, size, 6, i, 1 - i % 2)
	var pos: Array = ALIGN.get(v, [])
	for cx in pos:
		for cy in pos:
			if (cx <= 8 and cy <= 8) or (cx >= size - 9 and cy <= 8) or (cx <= 8 and cy >= size - 9):
				continue
			for dy in 5:
				for dx in 5:
					_put(m, used, size, cx - 2 + dx, cy - 2 + dy, 1 if dx == 0 or dx == 4 or dy == 0 or dy == 4 or (dx == 2 and dy == 2) else 0)
	_put(m, used, size, 8, size - 8, 1)
	if v >= 7:
		var vb := _version_bits(v)
		for i in 18:
			var bit := (vb >> i) & 1
			_put(m, used, size, size - 11 + i % 3, int(i / 3.0), bit)
			_put(m, used, size, int(i / 3.0), size - 11 + i % 3, bit)
	var fb := _format_bits(level, mask)
	for i in 15:
		var bit := (fb >> (14 - i)) & 1
		# первая копия: строка под левым верхним поисковиком, затем его правый столбец
		if i < 6:
			_put(m, used, size, i, 8, bit)
		elif i == 6:
			_put(m, used, size, 7, 8, bit)
		elif i == 7:
			_put(m, used, size, 8, 8, bit)
		elif i == 8:
			_put(m, used, size, 8, 7, bit)
		else:
			_put(m, used, size, 8, 14 - i, bit)
		# вторая копия: столбец слева от нижнего поисковика, затем строка под правым верхним
		if i < 7:
			_put(m, used, size, 8, size - 1 - i, bit)
		else:
			_put(m, used, size, size - 15 + i, 8, bit)
	# данные змейкой снизу вверх, справа налево
	var bit_index := 0
	var total := cw.size() * 8
	var col := size - 1
	while col > 0:
		if col == 6:
			col -= 1
		# направление задаёт формула стандарта: пропуск шестого столбца сбивает простое чередование
		var up := ((col + 1) & 2) == 0
		for k in size:
			var y := size - 1 - k if up else k
			for x in [col, col - 1]:
				var idx: int = y * size + x
				if used[idx]:
					continue
				var dark := 0
				if bit_index < total:
					dark = (cw[bit_index / 8] >> (7 - bit_index % 8)) & 1
					bit_index += 1
				m[idx] = dark ^ (1 if _masked(mask, x, y) else 0)
		col -= 2
	return m

## Штраф по правилам стандарта: линии, блоки, узоры, доля тёмных модулей.
static func _penalty(m: PackedByteArray, size: int) -> int:
	var score := 0
	var dark := 0
	for i in m.size():
		if m[i] == 1:
			dark += 1
	for y in size:
		var run := 1
		for x in range(1, size):
			if m[y * size + x] == m[y * size + x - 1]:
				run += 1
			else:
				if run >= 5:
					score += run - 2
				run = 1
		if run >= 5:
			score += run - 2
	for x in size:
		var run := 1
		for y in range(1, size):
			if m[y * size + x] == m[(y - 1) * size + x]:
				run += 1
			else:
				if run >= 5:
					score += run - 2
				run = 1
		if run >= 5:
			score += run - 2
	for y in size - 1:
		for x in size - 1:
			var a := m[y * size + x]
			if m[y * size + x + 1] == a and m[(y + 1) * size + x] == a and m[(y + 1) * size + x + 1] == a:
				score += 3
	var pattern := [1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0]
	for i in size * 2:
		var line := PackedByteArray()
		for k in size:
			line.append(m[k * size + i] if i < size else m[(i - size) * size + k])
		var rev := line.duplicate()
		rev.reverse()
		for seq in [line, rev]:
			for start in seq.size() - 10:
				var same := true
				for k in 11:
					if seq[start + k] != int(pattern[k]):
						same = false
						break
				if same:
					score += 40
	var share := int(dark * 100.0 / m.size())
	score += (absi(share - 50) / 5) * 10
	return score

static func _image(v: int, level: String, cw: PackedByteArray, target_px: int) -> Image:
	var size := 17 + 4 * v
	var best := PackedByteArray()
	var best_score := -1
	for mask in 8:
		var m := _matrix(v, level, cw, mask)
		var score := _penalty(m, size)
		if best_score < 0 or score < best_score:
			best = m
			best_score = score
	var full := size + 8
	var scale := maxi(1, int(target_px / float(full)))
	var img := Image.create_empty(full * scale, full * scale, false, Image.FORMAT_RGBA8)
	img.fill(ThemeBuilder.QR_LIGHT)
	var dark := ThemeBuilder.QR_DARK
	for y in size:
		for x in size:
			if best[y * size + x] == 1:
				img.fill_rect(Rect2i((x + 4) * scale, (y + 4) * scale, scale, scale), dark)
	return img
