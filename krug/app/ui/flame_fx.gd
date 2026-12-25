# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Control
## Огонёк: короткая вспышка в точке двойного касания. Рисуется кодом, без картинок.

const LIFE := 0.9

var _t := 0.0

func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	size = Vector2(110, 130)
	z_index = 50
	set_process(true)

func _process(delta: float) -> void:
	_t += delta
	position.y -= 46.0 * delta
	modulate.a = clampf(1.0 - (_t / LIFE) * (_t / LIFE), 0.0, 1.0)
	if _t >= LIFE:
		queue_free()
		return
	queue_redraw()

func _draw() -> void:
	var pop := clampf(_t / 0.12, 0.0, 1.0)
	var k := 0.7 + 0.35 * sin(pop * PI * 0.5) + 0.06 * sin(_t * 18.0)
	var c := size * 0.5
	var w := 26.0 * k
	var h := 34.0 * k
	# внешний язык пламени
	draw_colored_polygon(PackedVector2Array([
		c + Vector2(0, -h * 1.75),
		c + Vector2(w * 0.42, -h * 0.85),
		c + Vector2(w * 0.9, -h * 0.1),
		c + Vector2(w * 0.78, h * 0.62),
		c + Vector2(0, h * 1.02),
		c + Vector2(-w * 0.78, h * 0.62),
		c + Vector2(-w * 0.9, -h * 0.1),
		c + Vector2(-w * 0.42, -h * 0.85),
	]), Color(1.0, 0.45, 0.10))
	# внутренний
	draw_colored_polygon(PackedVector2Array([
		c + Vector2(0, -h * 0.72),
		c + Vector2(w * 0.36, 0.0),
		c + Vector2(w * 0.5, h * 0.55),
		c + Vector2(0, h * 0.98),
		c + Vector2(-w * 0.5, h * 0.55),
		c + Vector2(-w * 0.36, 0.0),
	]), Color(1.0, 0.78, 0.24))
	# сердцевина
	draw_circle(c + Vector2(0, h * 0.55), w * 0.32, Color(1.0, 0.96, 0.82))
