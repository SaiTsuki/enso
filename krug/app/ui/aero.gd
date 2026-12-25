# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Компоненты «аква-стекло»: бусины, стеклянные панели, плитки, пилюли, герой, прогресс.

const ThemeBuilder = preload("res://app/core/theme.gd")

class Bead extends Control:
	var d := 10.0

	func _init(size := 10.0) -> void:
		d = size
		custom_minimum_size = Vector2(size, size)
		size_flags_vertical = Control.SIZE_SHRINK_CENTER
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var c := size * 0.5
		var r := minf(size.x, size.y) * 0.5
		draw_circle(c, r, ThemeBuilder.ACCENT)
		draw_circle(c + Vector2(-r * 0.22, -r * 0.28), r * 0.62, ThemeBuilder.BEAD_MID)
		draw_circle(c + Vector2(-r * 0.32, -r * 0.36), r * 0.28, ThemeBuilder.WHITE_HI)
		draw_arc(c, r, 0.0, TAU, 24, ThemeBuilder.WHITE_MED, maxf(1.0, r * 0.12))

class GlassPanel extends PanelContainer:
	var bubble := false

	func _init(radius := ThemeBuilder.RADIUS, with_bubble := false, margin := 16, shadow := true) -> void:
		bubble = with_bubble
		var s := ThemeBuilder.glass_box(radius, ThemeBuilder.GLASS_BORDER, shadow)
		s.content_margin_left = margin
		s.content_margin_right = margin
		s.content_margin_top = margin
		s.content_margin_bottom = margin
		add_theme_stylebox_override("panel", s)

	func _draw() -> void:
		if bubble:
			var r := minf(size.x, size.y) * 0.34
			var c := Vector2(size.x - r * 0.55, r * 0.55)
			draw_circle(c, r, ThemeBuilder.BUBBLE_FILL)
			draw_arc(c, r * 0.94, 0.0, TAU, 28, ThemeBuilder.WHITE_MED, 1.0)
			draw_circle(c + Vector2(-r * 0.30, -r * 0.34), r * 0.20, ThemeBuilder.WHITE_HI)
		if size.x > 48:
			draw_line(Vector2(22, 2), Vector2(size.x - 22, 2), ThemeBuilder.HERO_BORDER, 1.5)

class Tile extends PanelContainer:
	var kind := "glass"
	var bubble_bottom := false

	func _init(k := "glass", margin := 14, top_margin := -1, bubble_at_bottom := false) -> void:
		kind = k
		bubble_bottom = bubble_at_bottom
		var s: StyleBoxFlat
		if k == "deep":
			s = ThemeBuilder.box(ThemeBuilder.HEAD_LINE, ThemeBuilder.RADIUS, 1, ThemeBuilder.DEEP_LINE)
			s.shadow_color = ThemeBuilder.DEEP_SHADOW
		elif k == "aqua":
			s = ThemeBuilder.box(ThemeBuilder.AQUA_TILE_BG, ThemeBuilder.RADIUS, 1, ThemeBuilder.AQUA_TILE_BORDER)
			s.shadow_color = ThemeBuilder.SHADOW
		else:
			s = ThemeBuilder.glass_box(ThemeBuilder.RADIUS)
		s.shadow_size = 9
		s.shadow_offset = Vector2(0, 4)
		s.content_margin_left = margin
		s.content_margin_right = margin
		s.content_margin_top = margin if top_margin < 0 else top_margin
		s.content_margin_bottom = margin
		add_theme_stylebox_override("panel", s)

	func _draw() -> void:
		var rad := float(ThemeBuilder.RADIUS)
		var r := minf(minf(size.x, size.y) * (0.12 if bubble_bottom else 0.16), rad * 0.5)
		var off := rad - (rad - r) / sqrt(2.0)
		var c := Vector2(size.x - off, (size.y - off) if bubble_bottom else off)
		if kind == "deep":
			draw_circle(c, r, ThemeBuilder.DEEP_BUBBLE)
			draw_circle(c + Vector2(-r * 0.3, -r * 0.33), r * 0.20, ThemeBuilder.DEEP_HI)
			draw_line(Vector2(20, 2), Vector2(size.x - 20, 2), ThemeBuilder.WHITE_SOFT, 1.5)
		else:
			draw_circle(c, r, ThemeBuilder.BUBBLE_FILL)
			draw_arc(c, r * 0.95, 0.0, TAU, 28, ThemeBuilder.BUBBLE_RIM, 1.0)
			draw_circle(c + Vector2(-r * 0.3, -r * 0.33), r * 0.21, ThemeBuilder.WHITE_HI)
			draw_line(Vector2(20, 2), Vector2(size.x - 20, 2), ThemeBuilder.WHITE_HI, 1.5)

class HeroBox extends PanelContainer:
	func _init(radius := ThemeBuilder.RADIUS, margin := 16) -> void:
		var s := ThemeBuilder.box(ThemeBuilder.TRANSPARENT, 0)
		s.content_margin_left = margin
		s.content_margin_right = margin
		s.content_margin_top = margin
		s.content_margin_bottom = margin
		add_theme_stylebox_override("panel", s)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		clip_contents = true
		resized.connect(queue_redraw)

	func _grad(t: float) -> Color:
		var at: Array = ThemeBuilder.HERO_AT
		var stops: Array = ThemeBuilder.HERO_STOPS
		for i in range(1, at.size()):
			if t <= float(at[i]):
				var k: float = (t - float(at[i - 1])) / maxf(0.0001, float(at[i]) - float(at[i - 1]))
				return stops[i - 1].lerp(stops[i], clampf(k, 0.0, 1.0))
		return stops[stops.size() - 1]

	func _draw() -> void:
		var w := size.x
		var h := size.y
		if w <= 0.0 or h <= 0.0:
			return
		var rad := ThemeBuilder.RADIUS
		var y := 0.0
		while y < h:
			var inset := 0.0
			if y < rad:
				inset = rad - sqrt(maxf(0.0, rad * rad - (rad - y) * (rad - y)))
			elif y > h - rad:
				var d := y - (h - rad)
				inset = rad - sqrt(maxf(0.0, rad * rad - d * d))
			draw_rect(Rect2(inset, y, w - 2.0 * inset, minf(2.0, h - y)), _grad(y / h))
			y += 2.0
		var base := minf(w, h)
		for b in [[0.72, 0.18, 0.14], [0.87, 0.55, 0.08], [0.55, 0.12, 0.05], [0.12, 0.68, 0.09]]:
			var c := Vector2(w * float(b[0]), h * float(b[1]))
			var r := minf(base * float(b[2]), h * 0.26)
			if r < 3.0:
				continue
			draw_circle(c, r, ThemeBuilder.BUBBLE_FILL)
			draw_circle(c + Vector2(-r * 0.18, -r * 0.20), r * 0.72, ThemeBuilder.BUBBLE_HI)
			draw_arc(c, r, 0.0, TAU, 32, ThemeBuilder.BUBBLE_RIM, 1.0)
			draw_circle(c + Vector2(-r * 0.32, -r * 0.36), r * 0.18, ThemeBuilder.WHITE_HI)
		draw_style_box(ThemeBuilder.box(ThemeBuilder.TRANSPARENT, rad, 1, ThemeBuilder.HERO_BORDER), Rect2(0, 0, w, h))

class Pill extends PanelContainer:
	func _init(margin_x := 10, margin_y := 4) -> void:
		var s := ThemeBuilder.pill_box()
		s.content_margin_left = margin_x
		s.content_margin_right = margin_x
		s.content_margin_top = margin_y
		s.content_margin_bottom = margin_y
		add_theme_stylebox_override("panel", s)
		size_flags_vertical = Control.SIZE_SHRINK_CENTER

class ProgressLine extends Control:
	var ratio := 0.0:
		set(v):
			ratio = clampf(v, 0.0, 1.0)
			queue_redraw()

	func _init() -> void:
		custom_minimum_size = Vector2(0, 4)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var w := size.x
		var h := maxf(2.0, size.y)
		var r := h * 0.5
		draw_style_box(ThemeBuilder.box(ThemeBuilder.TRACK_BG, int(r)), Rect2(0, (size.y - h) * 0.5, w, h))
		var fw := w * ratio
		if fw <= 0.0:
			return
		var steps := maxi(2, int(ceil(fw)))
		for i in steps:
			var t := float(i) / float(maxi(1, steps - 1))
			var c := ThemeBuilder.PROGRESS_FROM.lerp(ThemeBuilder.PROGRESS_TO, clampf(t, 0.0, 1.0))
			draw_rect(Rect2(float(i), (size.y - h) * 0.5, 1.0, h), c)
		draw_circle(Vector2(r, size.y * 0.5), r, ThemeBuilder.PROGRESS_FROM)
		draw_circle(Vector2(maxf(r, fw - r), size.y * 0.5), r, ThemeBuilder.PROGRESS_TO)

static func bead(size := 10.0) -> Control:
	return Bead.new(size)

## Заголовок секции с бусиной-пузырьком (page — заголовок страницы).
static func heading(text: String, step: int, page := false, color := ThemeBuilder.TEXT, with_bead := true) -> Control:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	h.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if with_bead:
		h.add_child(Bead.new(10.0))
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", ThemeBuilder.sz(step))
	l.add_theme_color_override("font_color", color)
	l.add_theme_font_override("font", ThemeBuilder.title_font() if page else ThemeBuilder.heading())
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(l)
	return h

## Пилюля «стекло + бусина».
static func pill(text: String, step := ThemeBuilder.CAPTION, color := ThemeBuilder.HEAD_LINE, with_bead := true) -> PanelContainer:
	var p := Pill.new()
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 6)
	if with_bead:
		h.add_child(Bead.new(8.0))
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", ThemeBuilder.sz(step))
	l.add_theme_color_override("font_color", color)
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	h.add_child(l)
	p.add_child(h)
	return p
