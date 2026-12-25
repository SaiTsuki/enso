# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends VBoxContainer
## Страница «Статистика» в духе отчёта «Музыкальные итоги»: сводка, трек года,
## топ треков и тепловая таблица исполнителей по месяцам.

const Fmt = preload("res://app/core/fmt.gd")
const ThemeBuilder = preload("res://app/core/theme.gd")
const Aero = preload("res://app/ui/aero.gd")

const SHORT := ["Янв", "Фев", "Мар", "Апр", "Май", "Июн", "Июл", "Авг", "Сен", "Окт", "Ноя", "Дек"]
const MONTHS := ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
	"Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]
const FOOTNOTE := "Прослушивание засчитывается после 30 секунд или половины трека, если она короче. Трек года определяется по числу таких прослушиваний. При равенстве учитываются число разных дней, затем суммарное время. Период определяется по местному времени начала запуска. Разные пути к файлам учитываются отдельно."

var app
var compact := false
var year := 0

func setup(a) -> void:
	app = a
	add_theme_constant_override("separation", 14)
	_build()

func on_show() -> void:
	refresh()

func refresh() -> void:
	_build()

## Портрет: те же секции столбиком; альбом: пара лидеров рядом.
func set_compact(on: bool) -> void:
	if on == compact and get_child_count() > 0:
		return
	compact = on
	_build()

func _clear() -> void:
	for c in get_children():
		remove_child(c)
		c.queue_free()

func _build() -> void:
	_clear()
	var stats = app.stats
	var by_id: Dictionary = app.library.by_id
	var years: Array = stats.years()
	if years.is_empty():
		year = int(Time.get_date_dict_from_system().year)
	elif years.find(year) < 0:
		year = int(years[0])
	var r: Dictionary = stats.year_report(year, by_id)
	var hero := Aero.HeroBox.new(ThemeBuilder.RADIUS, 4 if compact else 16)
	hero.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var hv := _vbox(3 if compact else 12)
	hero.add_child(hv)
	hv.add_child(_year_row(years))
	hv.add_child(_tiles(r))
	# Плитки занимают 70% ширины, по 15% — поля слева и справа (как max-width в «Итогах»).
	var hero_row := HBoxContainer.new()
	hero_row.add_theme_constant_override("separation", 0)
	var lpad := Control.new()
	lpad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lpad.size_flags_stretch_ratio = 15.0
	lpad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var rpad := Control.new()
	rpad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rpad.size_flags_stretch_ratio = 15.0
	rpad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hero.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hero.size_flags_stretch_ratio = 70.0
	hero_row.add_child(lpad)
	hero_row.add_child(hero)
	hero_row.add_child(rpad)
	add_child(hero_row)
	add_child(_lead_block(r))
	add_child(_pair_block(r))
	add_child(_top_section(r))
	add_child(_heat_section(r))
	add_child(_discoveries_section(r))
	add_child(_footer())

func _change_year(step: int) -> void:
	var years: Array = app.stats.years()
	var idx := years.find(year)
	var j := idx + step
	if j < 0 or j >= years.size():
		return
	year = int(years[j])
	_build()

## Четыре плитки показателей вместо строки-сводки: первая тёмная, последняя — голубое стекло.
func _tiles(r: Dictionary) -> Control:
	var grid := GridContainer.new()
	grid.columns = 2 if compact else 4
	grid.add_theme_constant_override("h_separation", 3 if compact else 8)
	grid.add_theme_constant_override("v_separation", 3 if compact else 8)
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var data := [
		["Запуски", str(int(r.starts)), "deep"],
		["Зачтено", str(int(r.listens)), "glass"],
		["Разных треков", str(int(r.tracks)), "glass"],
		["Время музыки", Fmt.clock(int(r.total_ms) / 1000.0), "aqua"],
	]
	for item in data:
		var kind := str(item[2])
		# содержимое плитки — 70% ширины, по 15% полей слева и справа
		var t := Aero.Tile.new(kind, 10 if compact else 25, 9 if compact else 14, compact)
		t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		t.size_flags_vertical = Control.SIZE_EXPAND_FILL
		var v := _vbox(2)
		v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		t.add_child(v)
		var lab_color := ThemeBuilder.DEEP_SUB if kind == "deep" else ThemeBuilder.DIM
		var val_color := ThemeBuilder.ON_ACCENT if kind == "deep" else ThemeBuilder.HEAD_LINE
		var lab := _caps(str(item[0]), lab_color)
		lab.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION) - 2)
		lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		v.add_child(lab)
		var val := _text(str(item[1]), ThemeBuilder.ACCENT_SIZE, val_color, true, ThemeBuilder.strong())
		val.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.ACCENT_SIZE) - 6)
		v.add_child(val)
		grid.add_child(t)
	return grid

## «‹ 2026 ›»: годы с событиями, новые левее (стрелка «‹» — более старый год).
func _year_row(years: Array) -> Control:
	var wrap := HBoxContainer.new()
	wrap.alignment = BoxContainer.ALIGNMENT_END
	var pill := Aero.Pill.new(8, 2 if compact else 3)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	row.add_child(Aero.bead(8.0))
	var idx := years.find(year)
	var prev := Button.new()
	prev.text = "‹"
	prev.focus_mode = Control.FOCUS_NONE
	prev.flat = true
	prev.custom_minimum_size = Vector2(22, 22) if compact else Vector2(26, 26)
	prev.disabled = idx < 0 or idx + 1 >= years.size()
	prev.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.ACCENT_SIZE))
	prev.pressed.connect(_change_year.bind(1))
	row.add_child(prev)
	var label := _text(str(year), ThemeBuilder.ACCENT_SIZE, ThemeBuilder.TEXT, false)
	label.custom_minimum_size = Vector2(56, 0)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(label)
	var nxt := Button.new()
	nxt.text = "›"
	nxt.focus_mode = Control.FOCUS_NONE
	nxt.flat = true
	nxt.custom_minimum_size = Vector2(22, 22) if compact else Vector2(26, 26)
	nxt.disabled = idx <= 0
	nxt.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.ACCENT_SIZE))
	nxt.pressed.connect(_change_year.bind(-1))
	row.add_child(nxt)
	pill.add_child(row)
	wrap.add_child(pill)
	return wrap

func _lead_block(r: Dictionary) -> Control:
	var panel := Aero.GlassPanel.new(ThemeBuilder.RADIUS, false, 10 if compact else 18)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	panel.add_child(row)
	var bar := ColorRect.new()
	bar.color = ThemeBuilder.ACCENT
	bar.custom_minimum_size = Vector2(4, 0)
	bar.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(bar)
	var box := _vbox(6 if compact else 8)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(box)
	box.add_child(Aero.heading("Трек года", ThemeBuilder.SECTION))
	var ranking: Array = r.ranking
	if ranking.is_empty() or int(r.listens) == 0:
		var msg := ("За %d год пока нет записей" % year) if ranking.is_empty() else "Пока нет зачтённых прослушиваний"
		box.add_child(_text(msg, ThemeBuilder.BODY, ThemeBuilder.TEXT, true))
		return panel
	var best: Dictionary = ranking[0]
	box.add_child(_text(str(best.n), ThemeBuilder.ACCENT_SIZE, ThemeBuilder.TEXT, true))
	if str(best.a) != "":
		box.add_child(_text(str(best.a), ThemeBuilder.CAPTION, ThemeBuilder.ARTIST, true))
	box.add_child(_text("Зачтено %d · дней прослушивания %d · %s" % [
		int(best.listens), int(best.days), Fmt.clock(int(best.ms) / 1000.0)],
		ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	return panel

func _pair_block(r: Dictionary) -> Control:
	var box: Container = VBoxContainer.new() if compact else HBoxContainer.new()
	box.add_theme_constant_override("separation", 14 if compact else 24)
	var starts: Array = r.start_leaders
	var times: Array = r.time_leaders
	var start_max := int(starts[0].starts) if not starts.is_empty() else 0
	var time_max := int(times[0].ms) if not times.is_empty() else 0
	box.add_child(_pair_section("Больше всего запусков", starts, "Запусков: %d" % start_max))
	box.add_child(_pair_section("Больше всего времени", times, Fmt.clock(time_max / 1000.0)))
	return box

func _pair_section(title: String, leaders: Array, caption: String) -> Control:
	var panel := Aero.GlassPanel.new(ThemeBuilder.RADIUS, false, 10 if compact else 16)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var s := _vbox(6 if compact else 8)
	panel.add_child(s)
	var line := ColorRect.new()
	line.color = ThemeBuilder.TOP_LINE
	line.custom_minimum_size = Vector2(0, 1)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	s.add_child(line)
	s.add_child(Aero.heading(title, ThemeBuilder.SECTION))
	if leaders.is_empty():
		s.add_child(_text("Нет данных", ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	elif leaders.size() > 3:
		s.add_child(_text("Лидеров с одинаковым результатом: %d" % leaders.size(), ThemeBuilder.CAPTION, ThemeBuilder.TEXT, true))
	else:
		for row in leaders:
			s.add_child(_track_labels(row))
	s.add_child(_text(caption, ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	return panel

func _track_labels(row: Dictionary) -> Control:
	var b := _vbox(0)
	b.add_child(_text(str(row.n), ThemeBuilder.BODY, ThemeBuilder.TEXT, true))
	if str(row.a) != "":
		b.add_child(_text(str(row.a), ThemeBuilder.CAPTION, ThemeBuilder.ARTIST, true))
	return b

func _top_section(r: Dictionary) -> Control:
	var panel := Aero.GlassPanel.new(ThemeBuilder.RADIUS, false, 10 if compact else 16)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var s := _vbox(8)
	panel.add_child(s)
	s.add_child(Aero.heading("Топ треков", ThemeBuilder.SECTION))
	var tracks: Array = r.ranking.slice(0, 10)
	var widths := [20, 18, 20, 40] if compact else [66, 44, 70, 52]
	if compact:
		if tracks.is_empty():
			s.add_child(_text("За %d год пока нет записей" % year, ThemeBuilder.BODY, ThemeBuilder.DIM, true))
		else:
			for row in tracks:
				s.add_child(_top_card(row))
		return panel
	var table := _vbox(0)
	table.add_child(_top_header(widths))
	if tracks.is_empty():
		table.add_child(_text("За %d год пока нет записей" % year, ThemeBuilder.BODY, ThemeBuilder.DIM, true))
	else:
		for row in tracks:
			table.add_child(_top_row(row, widths))
	s.add_child(table)
	return panel

## Портрет: строки «Топ треков» не таблицей (четыре числовые колонки не влезают),
## а карточками — название и одна строка показателей под ним.
func _top_card(r: Dictionary) -> Control:
	var v := _vbox(2)
	v.add_child(_text(str(r.n), ThemeBuilder.BODY, ThemeBuilder.TEXT, true))
	if str(r.a) != "":
		v.add_child(_text(str(r.a), ThemeBuilder.CAPTION, ThemeBuilder.ARTIST, true))
	v.add_child(_text("Зачтено %d · дней %d · запусков %d · %s" % [
		int(r.listens), int(r.days), int(r.starts), Fmt.clock(int(r.ms) / 1000.0)],
		ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	return _hover_row(v)

func _top_header(widths: Array) -> Control:
	var wrap := _vbox(0)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4 if compact else 10)
	var first := _caps("Трек", ThemeBuilder.TABLE_HEAD)
	first.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(first)
	var heads := ["Зч", "Дн", "Зп", "Вр"] if compact else ["Зачтено", "Дней", "Запусков", "Время"]
	for i in 4:
		var l := _caps(heads[i], ThemeBuilder.TABLE_HEAD)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		l.custom_minimum_size = Vector2(widths[i], 0)
		row.add_child(l)
	wrap.add_child(row)
	wrap.add_child(_hline(ThemeBuilder.LINE))
	return wrap

## Подсветка строки таблицы небом при наведении.
func _hover_row(row: Control) -> Control:
	var p := PanelContainer.new()
	var clear := ThemeBuilder.box(ThemeBuilder.TRANSPARENT, 6)
	var lit := ThemeBuilder.box(ThemeBuilder.HOVER, 6)
	p.add_theme_stylebox_override("panel", clear)
	p.add_child(row)
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	p.mouse_entered.connect(func(): p.add_theme_stylebox_override("panel", lit))
	p.mouse_exited.connect(func(): p.add_theme_stylebox_override("panel", clear))
	return p

func _top_row(r: Dictionary, widths: Array) -> Control:
	var wrap := _vbox(0)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4 if compact else 10)
	var track := _vbox(0)
	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track.add_child(_text(str(r.n), ThemeBuilder.BODY, ThemeBuilder.TEXT, true))
	if str(r.a) != "":
		track.add_child(_text(str(r.a), ThemeBuilder.CAPTION, ThemeBuilder.ARTIST, true))
	row.add_child(track)
	var vals := [str(int(r.listens)), str(int(r.days)), str(int(r.starts)), Fmt.clock(int(r.ms) / 1000.0)]
	for i in 4:
		var l := _text(vals[i], ThemeBuilder.BODY, ThemeBuilder.TEXT)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		l.custom_minimum_size = Vector2(widths[i], 0)
		row.add_child(l)
	wrap.add_child(row)
	wrap.add_child(_hline(ThemeBuilder.LINE))
	return _hover_row(wrap)

func _heat_section(r: Dictionary) -> Control:
	var panel := Aero.GlassPanel.new(ThemeBuilder.RADIUS, false, 10 if compact else 16)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var s := _vbox(8)
	panel.add_child(s)
	s.add_child(Aero.heading("Исполнители по месяцам", ThemeBuilder.SECTION))
	var order: Array = r.artist_order
	var artists: Dictionary = r.artists
	if order.is_empty():
		s.add_child(_text("Пока нет времени прослушивания с тегом исполнителя.", ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
		return panel
	var covered := 0
	for a in order:
		covered += int(artists[a])
	var intro := "До восьми лидеров года. В ячейке — доля всего времени прослушивания за месяц. Теги охватывают %s времени за год. Если в файле несколько тегов, время разделено между ними поровну." % _share(covered, int(r.total_ms))
	s.add_child(_text(intro, ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_to_group("krug_hscroll", true)
	var grid := GridContainer.new()
	grid.columns = 13
	grid.add_theme_constant_override("h_separation", 2)
	grid.add_theme_constant_override("v_separation", 2)
	var cell_w := 34 if compact else 42
	var cell_h := 22 if compact else 24
	var name_w := 92 if compact else 200
	grid.add_child(_spacer(name_w, cell_h))
	for m in 12:
		var hl := _caps(SHORT[m], ThemeBuilder.TABLE_HEAD)
		hl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		hl.custom_minimum_size = Vector2(cell_w, cell_h)
		grid.add_child(hl)
	var month_ms: Array = r.month_ms
	var monthly: Array = r.artists_month
	for i in mini(order.size(), 8):
		var name := str(order[i])
		var nl := _text(name, ThemeBuilder.BODY, ThemeBuilder.TEXT, true)
		nl.custom_minimum_size = Vector2(name_w, cell_h)
		grid.add_child(nl)
		for m in 12:
			var total := int(month_ms[m])
			var value := int(monthly[m].get(name, 0))
			var bg := ThemeBuilder.HEAT_ZERO
			var fg := ThemeBuilder.DASH
			var txt := "—"
			if total > 0:
				if value > 0:
					var share := float(value) / float(total)
					var level := clampi(int(share * 5.0) + 1, 1, 5)
					bg = ThemeBuilder.HEAT[level - 1]
					fg = ThemeBuilder.ON_ACCENT if level >= 4 else ThemeBuilder.TEXT
					txt = _share(value, total)
				else:
					txt = "0%"
			grid.add_child(_heat_cell(txt, bg, fg, cell_w, cell_h))
	scroll.add_child(grid)
	s.add_child(scroll)
	return panel

func _heat_cell(txt: String, bg: Color, fg: Color, w: int, h: int) -> Control:
	var p := PanelContainer.new()
	var sb := ThemeBuilder.box(bg, 0)
	sb.content_margin_left = 1
	sb.content_margin_right = 1
	sb.content_margin_top = 1
	sb.content_margin_bottom = 1
	p.add_theme_stylebox_override("panel", sb)
	p.custom_minimum_size = Vector2(w, h)
	var l := _text(txt, ThemeBuilder.BODY, fg)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.add_child(l)
	return p

func _spacer(w: int, h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(w, h)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c

func _discoveries_section(r: Dictionary) -> Control:
	var panel := Aero.GlassPanel.new(ThemeBuilder.RADIUS, false, 10 if compact else 16)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var s := _vbox(8)
	panel.add_child(s)
	s.add_child(Aero.heading("Открытия и знакомая музыка", ThemeBuilder.SECTION))
	s.add_child(_text("Трек считается новым в месяц первого зачтённого прослушивания за всю сохранённую историю.", ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	var rows: Array = r.discoveries
	if rows.is_empty():
		return panel
	var widths := [40, 24, 30, 34] if compact else [80, 210, 70, 90]
	var headers := ["Мес.", "Вр.", "Тр.", "Нов.", "Знак."] if compact else ["Месяц", "Время", "Разных треков с прослушиванием", "Впервые", "Знакомых"]
	var body := _vbox(0)
	var head_row := HBoxContainer.new()
	head_row.add_theme_constant_override("separation", 4 if compact else 10)
	var mh := _caps(headers[0], ThemeBuilder.TABLE_HEAD)
	mh.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head_row.add_child(mh)
	for i in range(1, 5):
		var l := _caps(headers[i], ThemeBuilder.TABLE_HEAD)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		l.custom_minimum_size = Vector2(widths[i - 1], 0)
		head_row.add_child(l)
	body.add_child(head_row)
	body.add_child(_hline(ThemeBuilder.LINE))
	for row in rows:
		var hr := HBoxContainer.new()
		hr.add_theme_constant_override("separation", 4 if compact else 10)
		var m := _text(MONTHS[int(row.month) - 1], ThemeBuilder.BODY, ThemeBuilder.TEXT, true)
		m.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hr.add_child(m)
		var vals := [Fmt.clock(int(row.ms) / 1000.0), str(int(row.heard)), str(int(row.new)), str(int(row.known))]
		for i in 4:
			var l := _text(vals[i], ThemeBuilder.BODY, ThemeBuilder.TEXT)
			l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			l.custom_minimum_size = Vector2(widths[i], 0)
			hr.add_child(l)
		body.add_child(hr)
		body.add_child(_hline(ThemeBuilder.LINE))
	if compact:
		var sc := ScrollContainer.new()
		sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sc.add_to_group("krug_hscroll", true)
		body.custom_minimum_size = Vector2(210, 0)
		sc.add_child(body)
		s.add_child(sc)
	else:
		s.add_child(body)
	return panel

func _footer() -> Control:
	var s := _vbox(8)
	s.add_child(_hline(ThemeBuilder.BOTTOM_LINE))
	s.add_child(_text(FOOTNOTE, ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	var role: String = app.settings.role()
	var note_text := "Телефон хранит только неотправленные прослушивания и краткую сводку; полная история — на узле."
	if role != "phone":
		note_text = "Полная история «Музыкальных итогов» хранится здесь; телефон выгружает свои прослушивания и получает сводку."
	s.add_child(_text(note_text, ThemeBuilder.CAPTION, ThemeBuilder.DIM, true))
	if _can_open_year_report():
		var b := Button.new()
		b.flat = true
		b.focus_mode = Control.FOCUS_NONE
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.text = "Музыкальные итоги →"
		b.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
		b.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.BODY))
		b.pressed.connect(_open_year_report)
		s.add_child(b)
	return s

## Кнопка «Музыкальные итоги →» только на компе и только если в папке библиотеки есть ярлык отчёта.
func _can_open_year_report() -> bool:
	if app.settings.role() != "pc":
		return false
	var dir: String = app.settings.library_dir()
	if dir == "":
		return false
	return FileAccess.file_exists(dir.path_join("Музыкальные итоги.desktop"))

## Открывает отчёт методом app.open_year_report(); непустая строка — текст ошибки для плашки.
func _open_year_report() -> void:
	if not app.has_method("open_year_report"):
		return
	var err = app.call("open_year_report")
	if err is String and err != "":
		app.shell.show_toast(err)

func _share(portion: int, total: int) -> String:
	if portion <= 0 or total <= 0:
		return "0%"
	var p := 100.0 * float(portion) / float(total)
	if p < 1.0:
		return "<1%"
	return "%d%%" % int(round(p))

func _hline(color: Color) -> Control:
	var line := ColorRect.new()
	line.color = color
	line.custom_minimum_size = Vector2(0, 1)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return line

func _vbox(sep: int) -> VBoxContainer:
	var b := VBoxContainer.new()
	b.add_theme_constant_override("separation", sep)
	return b

## Заголовок таблицы: подпись заглавными, трекинг +1.
func _caps(t: String, color: Color) -> Label:
	var l := _text(t.to_upper(), ThemeBuilder.CAPTION, color, false, ThemeBuilder.caps_font())
	return l

func _text(t: String, step: int, color: Color, wrap := false, font = null) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", ThemeBuilder.sz(step))
	l.add_theme_color_override("font_color", color)
	if font != null:
		l.add_theme_font_override("font", font)
	if wrap:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l
