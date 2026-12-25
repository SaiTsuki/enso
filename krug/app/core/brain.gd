# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Крошечная нейросеть диджея: x → tanh(H) → логит.
## Вход x собирает dj.gd: хэшевые признаки трека + контекст + эмбеддинг трека.
## Веса: W1 (H×N), b1, w2, b2 и эмбеддинги треков (D). Учится SGD по одному примеру.
## Параметров единицы тысяч: в JSON это десятки килобайт, не мегабайты.

const HIDDEN := 16

var n_in := 0
var d_emb := 0
var w1 := PackedFloat32Array()
var b1 := PackedFloat32Array()
var w2 := PackedFloat32Array()
var b2 := 0.0
var emb: Dictionary = {}           # id → PackedFloat32Array(d_emb)
var steps := 0
var lr := 0.08
var wd := 0.0002

func _init(n: int, d: int, seed := 7) -> void:
	n_in = n
	d_emb = d
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	w1.resize(HIDDEN * n)
	b1.resize(HIDDEN)
	w2.resize(HIDDEN)
	for i in HIDDEN * n:
		w1[i] = rng.randfn(0.0, 0.08)
	for j in HIDDEN:
		b1[j] = 0.0
		w2[j] = rng.randfn(0.0, 0.05)
	b2 = 0.0

## Эмбеддинг трека: детерминированный старт по id, дальше его учит SGD.
func embed(id: String) -> PackedFloat32Array:
	if emb.has(id):
		return emb[id]
	var rng := RandomNumberGenerator.new()
	rng.seed = id.hash()
	var v := PackedFloat32Array()
	v.resize(d_emb)
	for i in d_emb:
		v[i] = rng.randfn(0.0, 0.05)
	emb[id] = v
	return v

## Сырой логит и активации скрытого слоя.
func forward(x: PackedFloat32Array) -> Array:
	var h := PackedFloat32Array()
	h.resize(HIDDEN)
	var s := b2
	for j in HIDDEN:
		var z := b1[j]
		var off := j * n_in
		for k in n_in:
			var xk := x[k]
			if xk != 0.0:
				z += w1[off + k] * xk
		var hj := tanh(z)
		h[j] = hj
		s += w2[j] * hj
	return [s, h]

func sigmoid(z: float) -> float:
	if z >= 0.0:
		return 1.0 / (1.0 + exp(-z))
	var e := exp(z)
	return e / (1.0 + e)

## Один шаг по событию: y ∈ [0, 1] — насколько прослушивание удалось, weight — важность.
func train(id: String, x: PackedFloat32Array, y: float, weight: float) -> void:
	var f := forward(x)
	var s: float = f[0]
	var h: PackedFloat32Array = f[1]
	var g := (sigmoid(s) - clampf(y, 0.0, 1.0)) * weight
	_backward(id, x, h, g)
	steps += 1

## Пара A/B: побеждает выбранный (winner_a — выбрали A).
func train_pair(id_a: String, xa: PackedFloat32Array, id_b: String, xb: PackedFloat32Array, winner_a: bool, weight: float) -> void:
	var fa := forward(xa)
	var fb := forward(xb)
	var sa: float = fa[0]
	var sb: float = fb[0]
	var p := sigmoid(sa - sb)
	var g := (p - (1.0 if winner_a else 0.0)) * weight
	_backward(id_a, xa, fa[1], g)
	_backward(id_b, xb, fb[1], -g)
	steps += 1

## g — производная потери по логиту (до применения шага).
func _backward(id: String, x: PackedFloat32Array, h: PackedFloat32Array, g: float) -> void:
	var e0 := n_in - d_emb
	var dh := PackedFloat32Array()
	dh.resize(HIDDEN)
	for j in HIDDEN:
		dh[j] = g * w2[j] * (1.0 - h[j] * h[j])
	# градиент по эмбеддингу — по старым W1, до их обновления
	var ge := PackedFloat32Array()
	ge.resize(d_emb)
	for j in HIDDEN:
		var off := j * n_in
		var dj := dh[j]
		for d in d_emb:
			ge[d] += dj * w1[off + e0 + d]
	for j in HIDDEN:
		var off := j * n_in
		var dhj := dh[j]
		var lr_dh := lr * dhj
		for k in n_in:
			w1[off + k] -= lr_dh * x[k] + lr * wd * w1[off + k]
		b1[j] -= lr_dh
		w2[j] -= lr * (g * h[j] + wd * w2[j])
	b2 -= lr * g
	var e: PackedFloat32Array = embed(id)
	for d in d_emb:
		e[d] -= lr * (ge[d] + wd * e[d])
	emb[id] = e

func to_dict() -> Dictionary:
	var e := {}
	for id in emb:
		e[id] = Array(emb[id])
	return {"n": n_in, "d": d_emb, "h": HIDDEN, "w1": Array(w1), "b1": Array(b1),
		"w2": Array(w2), "b2": b2, "emb": e, "steps": steps}

func from_dict(dv: Dictionary) -> bool:
	if not (dv is Dictionary):
		return false
	if int(dv.get("n", 0)) != n_in or int(dv.get("d", 0)) != d_emb or int(dv.get("h", 0)) != HIDDEN:
		return false
	var a1 = dv.get("w1", [])
	var ab = dv.get("b1", [])
	var a2 = dv.get("w2", [])
	if not (a1 is Array) or not (ab is Array) or not (a2 is Array):
		return false
	if a1.size() != HIDDEN * n_in or ab.size() != HIDDEN or a2.size() != HIDDEN:
		return false
	w1 = PackedFloat32Array(a1)
	b1 = PackedFloat32Array(ab)
	w2 = PackedFloat32Array(a2)
	b2 = float(dv.get("b2", 0.0))
	emb = {}
	var ed = dv.get("emb", {})
	if ed is Dictionary:
		for id in ed:
			var v = ed[id]
			if v is Array and v.size() == d_emb:
				emb[str(id)] = PackedFloat32Array(v)
	steps = int(dv.get("steps", 0))
	return true
