# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Тема «Круга»: светлая «бумага» по образцу «Музыкальных итогов», системные шрифты, плоские панели.

# Тёмная палитра до пакета 8 — сохранена на случай возврата.
const DARK_BG := Color("14161a")
const DARK_PANEL := Color("1c1f26")
const DARK_RAISED := Color("262a33")
const DARK_HOVER := Color("30353f")
const DARK_TEXT := Color("e9e7e2")
const DARK_DIM := Color("8f96a1")
const DARK_ACCENT := Color("e9b44c")
const DARK_LINE := Color("32363f")

# Палитра «Итоги» из STYLE отчёта.
const BG := Color("f8f6f1")
const PANEL := Color("ffffff")
const RAISED := Color("eef1ea")
const HOVER := Color("eef6f7")
const TEXT := Color("202d2b")
const DIM := Color("445851")
const ACCENT := Color("21796a")
const ON_ACCENT := Color("ffffff")
const LINE := Color("d8dfd8")
const ARTIST := Color("4d655e")
const DASH := Color("67746d")
const TABLE_HEAD := Color("405a51")
const HEAD_LINE := Color("254f49")
const TOP_LINE := Color("b3c7bd")
const BOTTOM_LINE := Color("bac9bf")
const INPUT_LINE := Color("778c87")
const HEAT := [Color("dbece2"), Color("b5d9c7"), Color("84ba9e"), Color("3b745c"), Color("215a49")]

# Токены «аква-стекло» (10.2).
const SKY := Color("dff4fa")
const WATER := Color("b5d9e6")
const GLASS := Color(1.0, 1.0, 1.0, 0.82)
const GLASS_BORDER := Color(174.0 / 255.0, 199.0 / 255.0, 190.0 / 255.0, 0.72)
const SHADOW := Color(25.0 / 255.0, 72.0 / 255.0, 65.0 / 255.0, 0.10)
const HEAT_ZERO := Color("f0f3ef")
const ERROR := Color("9a3324")
const ERROR_CHIP_BG := Color("fbe9e4")
const ERROR_CHIP_FG := Color("8d2f21")
const ERROR_CHIP_BORDER := Color("e2bcb3")
const QR_DARK := Color("000000")
const QR_LIGHT := Color("ffffff")
const RADIUS := 22
const TRACK_BG := Color("e3e9e2")
const PROGRESS_FROM := Color("84ba9e")
const PROGRESS_TO := Color("21796a")
const TRANSPARENT := Color(0, 0, 0, 0)
const BEAD_MID := Color("6dc4b8")
const WHITE_HI := Color(1, 1, 1, 0.95)
const WHITE_MED := Color(1, 1, 1, 0.68)
const WHITE_SOFT := Color(1, 1, 1, 0.40)
const HERO_BORDER := Color(1, 1, 1, 0.92)
const BUBBLE_FILL := Color(0.80, 0.94, 0.98, 0.30)
const BUBBLE_HI := Color(0.90, 0.97, 0.99, 0.18)
const BUBBLE_RIM := Color(1, 1, 1, 0.35)
const DEEP_LINE := Color(1, 1, 1, 0.38)
const DEEP_BUBBLE := Color(1, 1, 1, 0.20)
const DEEP_HI := Color(1, 1, 1, 0.75)
const DEEP_SUB := Color("d5ebe5")
const DEEP_SHADOW := Color(12.0 / 255.0, 48.0 / 255.0, 42.0 / 255.0, 0.10)
const AQUA_TILE_BG := Color(0.88, 0.96, 0.99, 0.95)
const AQUA_TILE_BORDER := Color(147.0 / 255.0, 199.0 / 255.0, 208.0 / 255.0, 0.72)
const HERO_STOPS := [Color("d9f1f8"), Color("e6f6f2"), Color("f4f8f2"), Color("f8f6f1")]
const HERO_AT := [0.0, 0.4, 0.68, 1.0]

# Одна шкала размеров (10.1): подпись, текст, акцент, секция, страница.
# В портрете весь proot масштабируется ×3, поэтому на экране шаги дают 33/39/48/63/78.
const SCALE := [11, 13, 16, 21, 26]
const CAPTION := 0
const BODY := 1
const ACCENT_SIZE := 2
const SECTION := 3
const PAGE := 4
const PORTRAIT_MUL := 3

## Размер по шагу шкалы (локальные единицы вёрстки; в портрете экранный размер ×3).
static func sz(step: int) -> int:
	return SCALE[clampi(step, 0, SCALE.size() - 1)]

## Экранный размер шага: в портрете ×3.
static func sz_px(step: int, portrait: bool) -> int:
	return sz(step) * (PORTRAIT_MUL if portrait else 1)

static var _cache: Dictionary = {}

const FONT_REGULAR := "res://fonts/NimbusMonoPS-Regular.otf"
const FONT_BOLD := "res://fonts/NimbusMonoPS-Bold.otf"

## На Android нет системного «Nimbus Mono PS», поэтому шрифт кладётся в APK;
## на узле ПК (BridgeNode без файлов шрифта) остаётся системная семья как запасной путь.
static func _embedded(path: String) -> FontFile:
	if _cache.has(path):
		var cached = _cache[path]
		return cached if cached is FontFile else null
	if not ResourceLoader.exists(path):
		_cache[path] = null
		return null
	var res = load(path)
	if not (res is FontFile):
		_cache[path] = null
		return null
	var f := res as FontFile
	# SDF: в портрете весь макет масштабируется, обычные атласы глифов тогда «мылятся».
	f.multichannel_signed_distance_field = true
	_cache[path] = f
	return f

static func _system(weight := 400) -> SystemFont:
	var f := SystemFont.new()
	f.font_names = PackedStringArray(["Nimbus Mono PS", "NimbusMonoPS", "DejaVu Sans Mono", "Noto Sans Mono", "Roboto", "sans-serif"])
	f.font_weight = weight
	f.multichannel_signed_distance_field = true
	return f

static func font() -> Font:
	if not _cache.has("font"):
		var f: Font = _embedded(FONT_REGULAR)
		if f == null:
			f = _system()
		_cache["font"] = f
	return _cache["font"]

## Жирный текст (сводка, названия) — настоящий Bold той же семьи.
static func strong() -> Font:
	if not _cache.has("strong"):
		var f: Font = _embedded(FONT_BOLD)
		if f == null:
			f = _system(700)
		_cache["strong"] = f
	return _cache["strong"]

## Заголовки — та же моноширинная семья, жирные.
static func heading() -> Font:
	return strong()

## Крупный заголовок страницы: тот же моноширинный жирный шрифт без искусственного трекинга.
static func title_font() -> Font:
	return heading()

## Подпись заглавными с трекингом +1 (заголовки таблиц) — обычный вес.
static func caps_font() -> FontVariation:
	if not _cache.has("caps"):
		var f := FontVariation.new()
		f.base_font = font()
		f.spacing_glyph = 1
		_cache["caps"] = f
	return _cache["caps"]

static func box(bg: Color, radius := 8, border := 0, border_color := Color(0, 0, 0, 0)) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(radius)
	s.set_border_width_all(border)
	s.border_color = border_color
	return s

## Панель-стекло: белая 82 %, радиус 22, кант 1, мягкая тень.
static func glass_box(radius := RADIUS, border_color := GLASS_BORDER, shadow := true) -> StyleBoxFlat:
	var s := box(GLASS, radius, 1, border_color)
	if shadow:
		s.shadow_color = SHADOW
		s.shadow_size = 9
		s.shadow_offset = Vector2(0, 4)
	return s

static func pill_box() -> StyleBoxFlat:
	var s := box(GLASS, 18, 1, Color(1, 1, 1, 0.95))
	s.content_margin_left = 10
	s.content_margin_right = 10
	s.content_margin_top = 4
	s.content_margin_bottom = 4
	return s

static func _btn(bg: Color, border := 0) -> StyleBoxFlat:
	var s := box(bg, 8, border, LINE if border > 0 else Color(0, 0, 0, 0))
	s.content_margin_left = 12
	s.content_margin_right = 12
	s.content_margin_top = 6
	s.content_margin_bottom = 6
	return s

static func build() -> Theme:
	var t := Theme.new()
	t.default_font = font()
	t.default_font_size = sz(BODY)
	t.set_color("font_color", "Label", TEXT)
	# кнопки
	t.set_stylebox("normal", "Button", _btn(RAISED))
	t.set_stylebox("hover", "Button", _btn(HOVER))
	t.set_stylebox("pressed", "Button", _btn(HOVER.darkened(0.06)))
	t.set_stylebox("disabled", "Button", _btn(PANEL, 1))
	t.set_stylebox("focus", "Button", StyleBoxEmpty.new())
	t.set_color("font_color", "Button", TEXT)
	t.set_color("font_hover_color", "Button", TEXT)
	t.set_color("font_pressed_color", "Button", ACCENT)
	t.set_color("font_disabled_color", "Button", DIM)
	# поле ввода
	t.set_stylebox("normal", "LineEdit", box(PANEL, 6, 1, INPUT_LINE))
	t.set_stylebox("focus", "LineEdit", box(PANEL, 6, 1, ACCENT))
	t.set_color("font_color", "LineEdit", TEXT)
	t.set_color("font_placeholder_color", "LineEdit", DIM)
	t.set_color("caret_color", "LineEdit", ACCENT)
	t.set_color("selection_color", "LineEdit", HEAT[1])
	# список
	t.set_stylebox("panel", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("selected", "ItemList", box(RAISED, 6))
	t.set_stylebox("selected_focus", "ItemList", box(RAISED, 6))
	t.set_stylebox("hovered", "ItemList", box(HOVER, 6))
	t.set_stylebox("cursor", "ItemList", StyleBoxEmpty.new())
	t.set_color("font_color", "ItemList", TEXT)
	t.set_color("font_selected_color", "ItemList", ACCENT)
	t.set_color("font_hovered_color", "ItemList", TEXT)
	t.set_color("guide_color", "ItemList", Color(0, 0, 0, 0))
	# ползунок
	var track := box(TRACK_BG, 4)
	track.content_margin_top = 4
	track.content_margin_bottom = 4
	var filled := box(ACCENT, 4)
	filled.content_margin_top = 4
	filled.content_margin_bottom = 4
	t.set_stylebox("slider", "HSlider", track)
	t.set_stylebox("grabber_area", "HSlider", filled)
	t.set_stylebox("grabber_area_highlight", "HSlider", filled)
	# полоса прокрутки: тонкая #b3c7bd
	var scroll_track := StyleBoxFlat.new()
	scroll_track.bg_color = Color(0, 0, 0, 0)
	scroll_track.content_margin_left = 2
	scroll_track.content_margin_right = 2
	scroll_track.content_margin_top = 2
	scroll_track.content_margin_bottom = 2
	var grab := box(TOP_LINE, 4)
	grab.content_margin_left = 2
	grab.content_margin_right = 2
	grab.content_margin_top = 2
	grab.content_margin_bottom = 2
	t.set_stylebox("scroll", "VScrollBar", scroll_track)
	t.set_stylebox("grabber", "VScrollBar", grab)
	t.set_stylebox("grabber_highlight", "VScrollBar", grab)
	t.set_stylebox("grabber_pressed", "VScrollBar", grab)
	t.set_stylebox("scroll", "HScrollBar", scroll_track)
	t.set_stylebox("grabber", "HScrollBar", grab)
	t.set_stylebox("grabber_highlight", "HScrollBar", grab)
	t.set_stylebox("grabber_pressed", "HScrollBar", grab)
	# панель плеера
	t.set_stylebox("panel", "PanelContainer", glass_box())
	t.set_stylebox("panel", "Panel", glass_box())
	return t
