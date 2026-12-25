# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Button
## Кнопка со значком: рисунок кодом, внешних картинок нет.

const ThemeBuilder = preload("res://app/core/theme.gd")

var kind := "play":
	set(v):
		kind = v
		queue_redraw()
var active := false:         # включённое состояние (перемешивание, повторы, таймер) — акцентным цветом
	set(v):
		active = v
		queue_redraw()

func _init(k := "play", side := 36.0) -> void:
	kind = k
	focus_mode = Control.FOCUS_NONE
	custom_minimum_size = Vector2(side, side)
	size_flags_vertical = Control.SIZE_SHRINK_CENTER

func _draw() -> void:
	var c: Color = ThemeBuilder.ACCENT if active and not disabled else ThemeBuilder.DIM
	var sz := get_size()
	var cx := sz.x * 0.5
	var cy := sz.y * 0.5
	var s := minf(sz.x, sz.y) * 0.27
	var w := maxf(2.0, s * 0.2)
	match kind:
		"play":
			cx += s * 0.2
			draw_colored_polygon(PackedVector2Array([Vector2(cx - s * 0.75, cy - s), Vector2(cx + s, cy), Vector2(cx - s * 0.75, cy + s)]), c)
		"pause":
			draw_rect(Rect2(cx - s * 0.75, cy - s, s * 0.5, s * 2.0), c)
			draw_rect(Rect2(cx + s * 0.25, cy - s, s * 0.5, s * 2.0), c)
		"next":
			cx -= s * 0.25
			draw_colored_polygon(PackedVector2Array([Vector2(cx - s * 0.6, cy - s), Vector2(cx + s * 0.6, cy), Vector2(cx - s * 0.6, cy + s)]), c)
			draw_rect(Rect2(cx + s * 0.8, cy - s, s * 0.22, s * 2.0), c)
		"prev":
			cx += s * 0.25
			draw_colored_polygon(PackedVector2Array([Vector2(cx + s * 0.6, cy - s), Vector2(cx - s * 0.6, cy), Vector2(cx + s * 0.6, cy + s)]), c)
			draw_rect(Rect2(cx - s * 1.02, cy - s, s * 0.22, s * 2.0), c)
		"shuffle":
			var rise := s * 0.62
			var a := Vector2(1.0, rise / s).normalized()
			draw_line(Vector2(cx - s, cy - rise), Vector2(cx + s, cy + rise), c, w)
			draw_line(Vector2(cx - s, cy + rise), Vector2(cx + s, cy - rise), c, w)
			_arrow(Vector2(cx + s, cy + rise), a, c, s, w)
			_arrow(Vector2(cx + s, cy - rise), Vector2(a.x, -a.y), c, s, w)
		"repeat":
			_loop(Vector2(cx, cy), s * 0.82, c, w)
		"repeat_one":
			_loop(Vector2(cx, cy), s * 0.9, c, w * 0.8)
			draw_line(Vector2(cx - s * 0.22, cy - s * 0.2), Vector2(cx, cy - s * 0.42), c, w)
			draw_line(Vector2(cx, cy - s * 0.42), Vector2(cx, cy + s * 0.44), c, w)
		"list":
			for i in 3:
				var y := cy + (i - 1) * s * 0.66
				draw_circle(Vector2(cx - s * 0.82, y), s * 0.15, c)
				draw_line(Vector2(cx - s * 0.42, y), Vector2(cx + s * 0.9, y), c, w)
		"timer":
			draw_arc(Vector2(cx, cy), s * 0.88, 0.0, TAU, 28, c, w)
			draw_line(Vector2(cx, cy), Vector2(cx, cy - s * 0.55), c, w)
			draw_line(Vector2(cx, cy), Vector2(cx + s * 0.34, cy + s * 0.1), c, w)
		"dj":
			# нота: головка, штиль, флажок
			draw_circle(Vector2(cx - s * 0.42, cy + s * 0.62), s * 0.42, c)
			draw_line(Vector2(cx - s * 0.02, cy + s * 0.62), Vector2(cx - s * 0.02, cy - s * 0.92), c, w)
			draw_line(Vector2(cx - s * 0.02, cy - s * 0.92), Vector2(cx + s * 0.62, cy - s * 0.55), c, w)

## Круговая стрелка: дуга с разрывом справа вверху и остриё по ходу.
func _loop(center: Vector2, radius: float, c: Color, w: float) -> void:
	var from := deg_to_rad(-32.0)
	var to := deg_to_rad(236.0)
	draw_arc(center, radius, from, to, 28, c, w)
	var tip := center + Vector2(cos(to), sin(to)) * radius
	_arrow(tip, Vector2(-sin(to), cos(to)), c, radius * 1.15, w)

## Остриё в точке tip, направленное вдоль dir.
func _arrow(tip: Vector2, dir: Vector2, c: Color, size: float, w: float) -> void:
	draw_line(tip, tip + dir.rotated(2.6) * size * 0.42, c, w)
	draw_line(tip, tip + dir.rotated(-2.6) * size * 0.42, c, w)
