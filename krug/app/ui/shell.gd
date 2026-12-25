# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Control
## Оболочка: альбомная вёрстка с боковой навигацией и портретная «как в плеерах» —
## вкладки снизу, мини-плеер и полный экран «Играет».

const Fmt = preload("res://app/core/fmt.gd")
const ThemeBuilder = preload("res://app/core/theme.gd")
const Upd = preload("res://app/core/upd.gd")
const IconButton = preload("res://app/ui/icon_button.gd")
const LibraryPage = preload("res://app/ui/page_library.gd")
const CirclePage = preload("res://app/ui/page_circle.gd")
const StatsPage = preload("res://app/ui/page_stats.gd")
const SettingsPage = preload("res://app/ui/page_settings.gd")
const Aero = preload("res://app/ui/aero.gd")
const FlameFx = preload("res://app/ui/flame_fx.gd")

const ORDER := [["library", "Библиотека"], ["circle", "Круг"], ["stats", "Статистика"], ["settings", "Настройки"]]

## Кружки страниц внизу портрета: текущая — акцентная пилюля, нажатие открывает страницу.
class Dots extends Control:
	signal picked(i: int)
	var count := 4
	var index := 0
	var accent: Color
	var dim: Color
	var _pill: StyleBoxFlat

	func _init() -> void:
		custom_minimum_size = Vector2(0, 26)
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mouse_filter = Control.MOUSE_FILTER_STOP

	func set_index(v: int) -> void:
		index = v
		queue_redraw()

	func _draw() -> void:
		var gap := 12.0
		var start := size.x * 0.5 - gap * float(count - 1) * 0.5
		for i in count:
			var c := Vector2(start + i * gap, size.y * 0.5)
			if i == index:
				if _pill == null:
					_pill = StyleBoxFlat.new()
					_pill.bg_color = accent
					_pill.set_corner_radius_all(2)
				draw_style_box(_pill, Rect2(c.x - 7.0, c.y - 2.5, 14.0, 5.0))
			else:
				draw_circle(c, 2.5, dim)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			var gap := 12.0
			var start := size.x * 0.5 - gap * float(count - 1) * 0.5
			var best := 0
			var best_d := 1e9
			for i in count:
				var d := absf(event.position.x - (start + i * gap))
				if d < best_d:
					best_d = d
					best = i
			picked.emit(best)
			accept_event()

var app
var pages: Dictionary = {}
var page_host: Control
var deck: Control
var dots: Dots
var nav: Dictionary = {}
var progress_label: Label
var now_title: Label
var now_artist: Label
var head_label: Label
var pos_label: Label
var dur_label: Label
var slider: HSlider
var play_btn    # IconButton: значок задаётся полем kind
var big_play    # IconButton полного экрана «Играет»
var toast: Label
var now_view: Control
var big_title: Label
var big_artist: Label
var big_cover: TextureRect
var big_tags: LineEdit
var cover_btn: Button
var cover_dialog: FileDialog
var side_cover: TextureRect
var side_title: Label
var side_artist: Label
var side_tags: LineEdit
var side_cover_btn: Button
var _tags_track_id := ""
var big_pos: Label
var big_dur: Label
var big_slider: HSlider
var big_back: Button
var update_label: Label
var top_timer
var top_queue
var big_shuffle
var big_repeat
var big_timer
var big_queue
var sleep_label: Label
var current := "library"
var portrait := false
var _seeking := false
var _toast_left := 0.0
var _margin: MarginContainer
var _bar_slider: HSlider
var _bar_pos: Label
var _bar_dur: Label
var bar_shuffle
var bar_repeat
var bar_timer
var bar_queue
var _mini_track: Control
var _mini_fill: ColorRect
var proot: Control             # корень портретной вёрстки: масштабируется целиком
var ui_scale := 1.0
var queue_view: Control
var queue_list: ItemList
var queue_title: Label
var _page_wraps: Dictionary = {}
var _land_wraps: Dictionary = {}
var _strip: Control
var _deck_offset := 0.0
var _deck_tween: Tween
var _decided := 0              # 0 — не разобран, 1 — горизонталь, 2 — вертикаль
var _gesture_hscroll := false  # касание началось в горизонтальной прокрутке — не листаем страницы
var _hscroll_obj: Control = null
var _hscroll_start := 0.0
var _touch_index := -1
var _mouse_down := false
var _start := Vector2.ZERO
var _cur := Vector2.ZERO
var _press_ms := 0
var _drag_start_offset := 0.0
var _v_obj = null
var _v_is_bar := false
var _v_start := 0.0
var _swipe_end_ms := 0
var _tap_press: InputEventMouseButton
var _tap_release: InputEventMouseButton
var _replaying := false
var big_dj
var bar_dj
var flame_hint: Label
var ab_view: Control
var ab_card: PanelContainer
var ab_title: Label
var ab_a_btn: Button
var ab_b_btn: Button
var _side_now: Control = null
var _flame_tap_ms := 0
var _flame_tap_pos := Vector2.ZERO
const UPDATED_FILE := "user://krug/updated.json"
var role_override := ""        # проверка автоприменения на ПК: пусто — обычная роль узла
var _auto_at := 0              # когда применять скачанное обновление (мс тиков), 0 — намерения нет
var _auto_ver := ""
var _last_touch_ms := 0

func setup(a) -> void:
	app = a
	set_process(true)
	_last_touch_ms = Time.get_ticks_msec()
	theme = ThemeBuilder.build()
	var bg := ColorRect.new()
	bg.color = ThemeBuilder.BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	_margin = MarginContainer.new()
	_margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_margin)
	for item in ORDER:
		pages[item[0]] = _make_page(item[0])
	_build_now_view()
	_build_queue_view()
	toast = Label.new()
	toast.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	toast.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	toast.offset_top = 14.0
	toast.offset_right = -18.0
	toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	toast.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	toast.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
	toast.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	var tbox := ThemeBuilder.box(ThemeBuilder.GLASS, 18, 1, ThemeBuilder.GLASS_BORDER)
	tbox.content_margin_left = 8
	tbox.content_margin_right = 8
	tbox.content_margin_top = 5
	tbox.content_margin_bottom = 5
	toast.add_theme_stylebox_override("normal", tbox)
	toast.modulate.a = 0.0
	add_child(toast)
	_build_ab_view()
	app.player.changed.connect(_player_changed)
	app.player.changed.connect(_queue_player_changed)
	app.player.problem.connect(_on_problem)
	app.library.scanned.connect(_on_scanned)
	app.net.update_ready.connect(_on_update_ready)
	app.dj.ask_ab.connect(_on_ask_ab)
	app.dj.changed.connect(_update_modes)
	resized.connect(_relayout)
	_relayout()
	_player_changed()
	show_page("library")
	_check_updated()

## Портретный или альбомный экран — по форме самой оболочки; страницы при смене сохраняются.
func _relayout(force := false) -> void:
	if app == null or size.x <= 0 or size.y <= 0:
		return
	var want := size.y > size.x
	if want == portrait and page_host != null and not force:
		_fit_proot()
		return
	portrait = want
	if portrait:
		_ensure_proot()
	else:
		if now_view != null:
			now_view.visible = false
		if queue_view != null:
			queue_view.visible = false
		_drop_proot()
	theme.default_font_size = ThemeBuilder.sz(ThemeBuilder.BODY)
	for key in pages:
		var page = pages[key]
		if page.get_parent() != null:
			page.get_parent().remove_child(page)
		if page.has_method("set_compact"):
			page.set_compact(portrait)
	while _margin.get_child_count() > 0:
		var old = _margin.get_child(0)
		_margin.remove_child(old)
		old.queue_free()
	nav.clear()
	if portrait:
		_build_portrait()
	else:
		_build_landscape()
	var tw := 210.0 if portrait else 420.0
	toast.offset_left = -18.0 - tw
	toast.offset_right = -18.0
	if portrait:
		_build_deck()
	else:
		_build_landscape_pages()
	_restyle_nav()
	if head_label != null:
		head_label.text = _page_title(current)
	_refresh_update()
	_update_modes()
	_player_changed()

func _page_title(key: String) -> String:
	for item in ORDER:
		if item[0] == key:
			return item[1]
	return ""

## Масштаб портретной вёрстки: телефон — ×3, иначе ×1 (0 — авто).
func _scale_value() -> float:
	var v := float(app.settings.data.get("ui_scale", 0.0))
	if v <= 0.0:
		return 3.0 if OS.get_name() == "Android" else 1.0
	return v

## Записывает настройку масштаба и пересобирает портретную вёрстку.
func set_ui_scale(v: float) -> void:
	if app == null:
		return
	app.settings.data["ui_scale"] = v
	app.settings.save()
	ui_scale = _scale_value()
	if portrait:
		_relayout(true)

func _ensure_proot() -> void:
	ui_scale = _scale_value()
	if proot == null:
		proot = Control.new()
		proot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(proot)
		move_child(proot, 1)
	if _margin.get_parent() != proot:
		_margin.reparent(proot, false)
	if toast.get_parent() != proot:
		toast.reparent(proot, false)
	if now_view.get_parent() != proot:
		now_view.reparent(proot, false)
	if queue_view.get_parent() != proot:
		queue_view.reparent(proot, false)
	if ab_view != null and ab_view.get_parent() != proot:
		ab_view.reparent(proot, false)
	_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	now_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	queue_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if ab_view != null:
		ab_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_layout_ab.call_deferred()
	_fit_proot()

func _fit_proot() -> void:
	if proot == null:
		return
	ui_scale = _scale_value()
	proot.position = Vector2.ZERO
	proot.scale = Vector2(ui_scale, ui_scale)
	proot.size = size / ui_scale

func _drop_proot() -> void:
	if proot == null:
		return
	if _margin.get_parent() == proot:
		_margin.reparent(self, false)
	if toast.get_parent() == proot:
		toast.reparent(self, false)
	if now_view.get_parent() == proot:
		now_view.reparent(self, false)
	if queue_view.get_parent() == proot:
		queue_view.reparent(self, false)
	if ab_view != null and ab_view.get_parent() == proot:
		ab_view.reparent(self, false)
	queue_view.visible = false
	remove_child(proot)
	proot.queue_free()
	proot = null
	_layout_ab.call_deferred()

func _process(delta: float) -> void:
	var playing: bool = app.player.state == "playing"
	if playing and not _seeking:
		if slider != null:
			slider.set_value_no_signal(app.player.position())
			pos_label.text = Fmt.clock(app.player.position())
		if portrait and now_view.visible:
			big_slider.set_value_no_signal(app.player.position())
			big_pos.text = Fmt.clock(app.player.position())
	if toast.modulate.a > 0.0:
		_toast_left -= delta
		toast.modulate.a = clampf(_toast_left / 0.6, 0.0, 1.0)
	if progress_label != null:
		progress_label.text = str(app.net.progress)
	if _mini_track != null:
		var dur: float = app.player.length()
		var ratio := 0.0
		if dur > 0.0:
			ratio = clampf(app.player.position() / dur, 0.0, 1.0)
		_mini_track.ratio = ratio
	if now_view != null and now_view.visible and sleep_label != null:
		sleep_label.text = _sleep_text()
	_ab_tick()
	_auto_update_tick()

func _on_problem(text: String) -> void:
	show_toast(text, true)

func show_toast(text: String, error := false) -> void:
	toast.text = text
	toast.add_theme_color_override("font_color", ThemeBuilder.ERROR_CHIP_FG if error else ThemeBuilder.ACCENT)
	var tb: StyleBoxFlat = ThemeBuilder.box(ThemeBuilder.ERROR_CHIP_BG, 18, 1, ThemeBuilder.ERROR_CHIP_BORDER) if error else ThemeBuilder.box(ThemeBuilder.GLASS, 18, 1, ThemeBuilder.GLASS_BORDER)
	tb.content_margin_left = 8
	tb.content_margin_right = 8
	tb.content_margin_top = 5
	tb.content_margin_bottom = 5
	toast.add_theme_stylebox_override("normal", tb)
	toast.modulate.a = 1.0
	_toast_left = 5.0

## Комп прислал обновление скриптов: сообщаем и подсказываем, что делать.
func _on_update_ready(v: String) -> void:
	_auto_ver = v
	_auto_at = Time.get_ticks_msec() + 8000
	var tail := "примените в настройках" if _auto_role() == "pc" else "применю через несколько секунд"
	show_toast(("Скачано обновление%s — " + tail) % _update_tag(v))
	_refresh_update()

## Автоприменение скачанного обновления: через 8 с после приёма, когда сеть свободна,
## пользователь не трогает экран ≥ 3 с, автоприменение не отключено и это не ПК.
func _auto_update_tick() -> void:
	if _auto_at <= 0 or app == null or app.net == null:
		return
	var pending := Upd.pending(app.net.current_version())
	if pending == "":
		_auto_at = 0
		_auto_ver = ""
		_refresh_update()
		return
	if Time.get_ticks_msec() < _auto_at:
		return
	if _auto_role() == "pc":
		return
	if app.settings.data.get("auto_update", true) == false:
		return
	if not app.net.idle():
		return
	if Input.is_anything_pressed() or Time.get_ticks_msec() - _last_touch_ms < 3000:
		return
	var f := FileAccess.open(UPDATED_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify({"v": pending}))
		f.close()
	_auto_at = 0
	_auto_ver = ""
	restart()

func _auto_role() -> String:
	if role_override != "":
		return role_override
	return app.settings.role()

## Новая оболочка после переключения: флажок «обновлено» удаляем и один раз сообщаем.
func _check_updated() -> void:
	if not FileAccess.file_exists(UPDATED_FILE):
		return
	var v := ""
	var f := FileAccess.open(UPDATED_FILE, FileAccess.READ)
	if f != null:
		var note = JSON.parse_string(f.get_as_text())
		if note is Dictionary:
			v = str(note.get("v", ""))
		f.close()
	DirAccess.remove_absolute(UPDATED_FILE)
	show_toast("Обновлено%s" % _update_tag(v) if v != "" else "Обновлено")

## Как назвать обновление пользователю: по времени сборки, номер с timestamp слишком длинный.
func _update_tag(v: String) -> String:
	var built := Upd.stamp(v)
	return " · " + built if built != "" else " " + v

## Строка об обновлении в заголовке портрета и в боковой панели альбома, пока оно не применено.
func _refresh_update() -> void:
	if update_label == null:
		return
	var v := Upd.pending(app.net.current_version())
	update_label.visible = v != ""
	var tail := "примените кнопкой ниже" if _auto_role() == "pc" else "применится само"
	update_label.text = ("Скачано обновление%s — " + tail) % _update_tag(v)

func show_page(key: String) -> void:
	current = key
	if portrait:
		_snap_to_current()
		_restyle_nav()
		if head_label != null:
			head_label.text = _page_title(key)
		_update_dots()
	else:
		for k in pages:
			pages[k].visible = k == key
		for k in _land_wraps:
			_land_wraps[k].visible = k == key
		_restyle_nav()
		if head_label != null:
			head_label.text = _page_title(key)
	if pages[key].has_method("on_show"):
		pages[key].on_show()

# ---- колода портрета: 4 страницы бок о бок, свайп и прокрутка ----

func _build_deck() -> void:
	if deck == null:
		return
	deck.resized.connect(_layout_deck)
	_strip = Control.new()
	_strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	deck.add_child(_strip)
	_page_wraps.clear()
	for i in ORDER.size():
		var key: String = ORDER[i][0]
		var page = pages[key]
		if key == "stats":
			# узкий портрет: заголовок переносится, строки списка заканчиваются многоточием
			for c in page.get_children():
				if c is Label:
					c.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				elif c is ItemList:
					c.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		var view: Control
		if key == "library":
			page.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
			view = page
		else:
			var sc := ScrollContainer.new()
			sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
			sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
			sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			page.size_flags_vertical = Control.SIZE_EXPAND_FILL
			sc.add_child(_page_pad(page))
			view = sc
		view.visible = true
		page.visible = true
		_strip.add_child(view)
		_page_wraps[key] = view
	_layout_deck()

func _layout_deck() -> void:
	if deck == null or _strip == null:
		return
	var w := deck.size.x
	var h := deck.size.y
	if w <= 0.0 or h <= 0.0:
		return
	_strip.position.y = 0.0
	_strip.size = Vector2(w * ORDER.size(), h)
	for i in ORDER.size():
		var key: String = ORDER[i][0]
		var view: Control = _page_wraps.get(key)
		if view == null:
			continue
		view.position = Vector2(i * w, 0)
		view.size = Vector2(w, h)
	if _deck_tween != null:
		return
	if _decided != 1:
		_deck_offset = _page_index() * w
	_set_deck_offset(_deck_offset)

func _set_deck_offset(v: float) -> void:
	_deck_offset = v
	if _strip != null:
		_strip.position.x = -v

func _kill_deck_tween() -> void:
	if _deck_tween != null:
		if _deck_tween.is_valid():
			_deck_tween.kill()
		_deck_tween = null

func _animate_offset(to: float) -> void:
	_kill_deck_tween()
	_deck_offset = to
	if _strip == null:
		return
	var tw := create_tween()
	_deck_tween = tw
	tw.tween_property(_strip, "position:x", -to, 0.22).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.finished.connect(_on_deck_tween_done)

func _on_deck_tween_done() -> void:
	_deck_tween = null

func _snap_to_current() -> void:
	if deck == null or _strip == null:
		return
	_kill_deck_tween()
	_deck_offset = _page_index() * deck.size.x
	_set_deck_offset(_deck_offset)

func _page_index(key := "") -> int:
	if key == "":
		key = current
	for i in ORDER.size():
		if ORDER[i][0] == key:
			return i
	return 0

func _to_proot(p: Vector2) -> Vector2:
	if proot == null:
		return p
	return proot.get_global_transform().affine_inverse() * p

func _can_start_gesture() -> bool:
	if not portrait or proot == null or deck == null:
		return false
	if now_view.visible:
		return false
	if queue_view != null and queue_view.visible:
		return false
	return true

func _input(event: InputEvent) -> void:
	if event is InputEventScreenTouch or event is InputEventScreenDrag or event is InputEventMouseButton or event is InputEventKey:
		_last_touch_ms = Time.get_ticks_msec()
	if event is InputEventScreenTouch or event is InputEventMouseButton:
		_double_tap_check(event)
	if not portrait or proot == null or deck == null:
		return
	if _replaying:
		return
	if not _can_start_gesture():
		return
	if event is InputEventMouse and event.device == InputEvent.DEVICE_ID_EMULATION:
		# касание дублируется мышью: глотаем её и на простом нажатии повторяем сами
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_tap_press = event
				_tap_release = null
			else:
				_tap_release = event
		get_viewport().set_input_as_handled()
		return
	if event is InputEventScreenTouch:
		if event.pressed:
			_swipe_end_ms = 0
			if _touch_index == -1:
				_begin_gesture(event.position, event.index)
		elif event.index == _touch_index:
			_update_gesture(event.position)
			_end_gesture()
			var consumed := _decided != 0
			if consumed:
				get_viewport().set_input_as_handled()
			_reset_gesture()
			if not consumed:
				_replay_tap.call_deferred()
	elif event is InputEventScreenDrag:
		if _touch_index != -1 and event.index == _touch_index:
			_update_gesture(event.position)
			if _decided != 0:
				get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_swipe_end_ms = 0
				if not _mouse_down:
					_mouse_down = true
					_begin_gesture(event.position, -1)
			elif _mouse_down:
				_update_gesture(event.position)
				_end_gesture()
				_mouse_down = false
				if _decided != 0:
					get_viewport().set_input_as_handled()
				_reset_gesture()
	elif event is InputEventMouseMotion:
		if _mouse_down:
			_update_gesture(event.position)
			if _decided != 0:
				get_viewport().set_input_as_handled()

func _begin_gesture(pos: Vector2, index: int) -> void:
	_kill_deck_tween()
	_touch_index = index
	_hscroll_obj = _hscroll_at(pos)
	_gesture_hscroll = _hscroll_obj != null
	_hscroll_start = float(_hscroll_obj.get("scroll_horizontal")) if _hscroll_obj != null else 0.0
	_start = _to_proot(pos)
	_cur = _start
	_press_ms = Time.get_ticks_msec()
	_decided = 0
	_drag_start_offset = _deck_offset
	if _strip != null:
		_drag_start_offset = -_strip.position.x
	_v_obj = null
	_v_is_bar = false

func _update_gesture(pos: Vector2) -> void:
	if _touch_index == -1 and not _mouse_down:
		return
	_cur = _to_proot(pos)
	var d := _cur - _start
	if _decided == 0:
		if d.length() <= 5.0:
			return
		if _gesture_hscroll and absf(d.x) > 1.2 * absf(d.y):
			_decided = 1
			_apply_hscroll(d)
			return
		_decided = 1 if absf(d.x) > 1.2 * absf(d.y) else 2
		if _decided == 2:
			_prepare_vertical()
	if _decided == 1:
		if _gesture_hscroll:
			_apply_hscroll(d)
		else:
			_apply_horizontal(d)
	elif _decided == 2:
		_apply_vertical(d)

## Горизонтальный свайп внутри широкой таблицы («Тепло», «Открытия»): двигаем её, а не страницу.
func _apply_hscroll(d: Vector2) -> void:
	if _hscroll_obj == null:
		return
	var bar: HScrollBar = _hscroll_obj.get_h_scroll_bar()
	var mx := maxf(0.0, bar.max_value - bar.page)
	_hscroll_obj.scroll_horizontal = int(clampf(_hscroll_start - d.x, 0.0, mx))

func _apply_horizontal(d: Vector2) -> void:
	if deck == null or _strip == null:
		return
	var w := deck.size.x
	var max_o := w * (ORDER.size() - 1)
	var target := _drag_start_offset - d.x
	if target < 0.0:
		target /= 3.0
	elif target > max_o:
		target = max_o + (target - max_o) / 3.0
	_set_deck_offset(target)

func _prepare_vertical() -> void:
	_v_obj = null
	_v_is_bar = false
	if current == "library":
		var bar: VScrollBar = pages["library"].list.get_v_scroll_bar()
		_v_obj = bar
		_v_is_bar = true
		_v_start = bar.value
	else:
		var sc = _page_wraps.get(current)
		if sc is ScrollContainer:
			_v_obj = sc
			_v_start = float(sc.scroll_vertical)

func _apply_vertical(d: Vector2) -> void:
	if _v_obj == null:
		return
	var v := _v_start - d.y
	if _v_is_bar:
		var bar: VScrollBar = _v_obj
		bar.value = clampf(v, bar.min_value, maxf(bar.min_value, bar.max_value - bar.page))
	else:
		var sc: ScrollContainer = _v_obj
		sc.scroll_vertical = int(round(maxf(0.0, v)))

func _end_gesture() -> void:
	if _decided == 1:
		_finish_horizontal()

func _finish_horizontal() -> void:
	if deck == null or _strip == null:
		return
	if _hscroll_obj != null:
		return
	var w := deck.size.x
	var dx := _cur.x - _start.x
	var dt := maxf(0.05, float(Time.get_ticks_msec() - _press_ms) / 1000.0)
	var fast := absf(dx) > 15.0 and absf(dx) / dt > 350.0
	var cur_i := _page_index()
	var target := cur_i
	if dx < 0.0 and (fast or -dx > 0.25 * w):
		target = mini(cur_i + 1, ORDER.size() - 1)
	elif dx > 0.0 and (fast or dx > 0.25 * w):
		target = maxi(cur_i - 1, 0)
	if target != cur_i:
		current = ORDER[target][0]
		if head_label != null:
			head_label.text = _page_title(current)
		_restyle_nav()
		_update_dots()
		if pages[current].has_method("on_show"):
			pages[current].on_show()
	_animate_offset(target * w)

func _reset_gesture() -> void:
	if _decided != 0:
		_swipe_end_ms = Time.get_ticks_msec()
		_tap_press = null
		_tap_release = null
	_touch_index = -1
	_mouse_down = false
	_decided = 0
	_gesture_hscroll = false
	_hscroll_obj = null
	_v_obj = null

## Точка (в координатах холста) внутри горизонтально прокручиваемой области («Тепло», «Открытия»).
func _hscroll_at(pos: Vector2) -> Control:
	for n in get_tree().get_nodes_in_group("krug_hscroll"):
		var c := n as Control
		if c != null and c.is_visible_in_tree() and c.get_global_rect().has_point(pos):
			return c
	return null

## Простое нажатие касанием: отдаём приложению проглоченные события мыши.
func _replay_tap() -> void:
	var press := _tap_press
	_tap_press = null
	var rel := _tap_release
	_tap_release = null
	if press == null:
		return
	if rel == null:
		rel = press.duplicate()
		rel.pressed = false
	_replaying = true
	get_viewport().push_input(press, true)
	get_viewport().push_input(rel, true)
	_replaying = false

func _restyle_nav() -> void:
	for k in nav:
		var b: Button = nav[k]
		if k == current:
			var active := ThemeBuilder.box(ThemeBuilder.ACCENT, 8, 1, ThemeBuilder.ACCENT)
			for st in ["normal", "hover", "pressed"]:
				b.add_theme_stylebox_override(st, active)
			for st in ["font_color", "font_hover_color", "font_pressed_color"]:
				b.add_theme_color_override(st, ThemeBuilder.ON_ACCENT)
			b.add_theme_font_override("font", ThemeBuilder.strong())
		else:
			for st in ["normal", "hover", "pressed"]:
				b.remove_theme_stylebox_override(st)
			for st in ["font_color", "font_hover_color", "font_pressed_color"]:
				b.remove_theme_color_override(st)
			b.remove_theme_font_override("font")

func _make_page(key: String):
	match key:
		"library":
			var p = LibraryPage.new()
			p.setup(app)
			return p
		"circle":
			var p = CirclePage.new()
			p.setup(app)
			return p
		"stats":
			var p = StatsPage.new()
			p.setup(app)
			return p
		"settings":
			var p = SettingsPage.new()
			p.setup(app)
			return p
	return null

func _on_scanned(_n: int) -> void:
	_player_changed()

# ---- альбомная вёрстка: боковая навигация слева ----

func _build_landscape() -> void:
	for side in ["margin_left", "margin_right"]:
		_margin.add_theme_constant_override(side, 18)
	_margin.add_theme_constant_override("margin_top", 16)
	_margin.add_theme_constant_override("margin_bottom", 14)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 12)
	_margin.add_child(col)
	var row := HBoxContainer.new()
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 16)
	col.add_child(row)
	row.add_child(_sidebar())
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 6)
	row.add_child(right)
	head_label = _heading_label(_page_title(current), ThemeBuilder.PAGE, true)
	right.add_child(head_label)
	var rule := ColorRect.new()
	rule.color = ThemeBuilder.HEAD_LINE
	rule.custom_minimum_size = Vector2(0, 2)
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right.add_child(rule)
	page_host = MarginContainer.new()
	page_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(page_host)
	col.add_child(_player_bar())
	progress_label = null
	deck = null
	dots = null
	_mini_track = null
	_mini_fill = null
	slider = _bar_slider
	pos_label = _bar_pos
	dur_label = _bar_dur

func _sidebar() -> Control:
	var side := VBoxContainer.new()
	side.custom_minimum_size = Vector2(196, 0)
	var brand := _label("КРУГ", ThemeBuilder.PAGE, ThemeBuilder.ACCENT)
	brand.add_theme_font_override("font", ThemeBuilder.title_font())
	side.add_child(brand)
	side.add_child(_label("свой круг · своя музыка", ThemeBuilder.CAPTION, ThemeBuilder.DIM))
	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 22)
	side.add_child(gap)
	for item in ORDER:
		var b := _nav_button(item[1], false)
		side.add_child(b)
		nav[item[0]] = b
	_side_now = VBoxContainer.new()
	var now_block: Control = _side_now
	now_block.add_theme_constant_override("separation", 4)
	side.add_child(now_block)
	side_cover = TextureRect.new()
	side_cover.custom_minimum_size = Vector2(0, 110)
	side_cover.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	side_cover.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	side_cover.visible = false
	now_block.add_child(side_cover)
	side_title = _label("", ThemeBuilder.BODY, ThemeBuilder.TEXT)
	side_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	now_block.add_child(side_title)
	side_artist = _label("", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	side_artist.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	now_block.add_child(side_artist)
	side_tags = LineEdit.new()
	side_tags.placeholder_text = "хэштеги"
	side_tags.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	side_tags.text_submitted.connect(_save_tags_text)
	now_block.add_child(side_tags)
	var side_row := HBoxContainer.new()
	side_row.add_theme_constant_override("separation", 4)
	now_block.add_child(side_row)
	var side_ok := Button.new()
	side_ok.text = "Сохранить"
	side_ok.focus_mode = Control.FOCUS_NONE
	side_ok.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	side_ok.pressed.connect(func(): _save_tags_text(side_tags.text))
	side_row.add_child(side_ok)
	if OS.get_name() != "Android":
		side_cover_btn = Button.new()
		side_cover_btn.text = "Обложка"
		side_cover_btn.focus_mode = Control.FOCUS_NONE
		side_cover_btn.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
		side_cover_btn.pressed.connect(_pick_cover)
		side_row.add_child(side_cover_btn)
	var spring := Control.new()
	spring.size_flags_vertical = Control.SIZE_EXPAND_FILL
	side.add_child(spring)
	var foot := _label("%s\n%s" % [app.settings.name_of(), app.keys.node_id], ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	side.add_child(foot)
	update_label = _label("", ThemeBuilder.CAPTION, ThemeBuilder.ACCENT)
	update_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	side.add_child(update_label)
	return side

func _nav_button(title: String, wide: bool) -> Button:
	var b := Button.new()
	b.text = title
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER if wide else HORIZONTAL_ALIGNMENT_LEFT
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(0, 36)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL if wide else Control.SIZE_FILL
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.pressed.connect(show_page.bind(_key_of(title)))
	return b

func _key_of(title: String) -> String:
	for item in ORDER:
		if item[1] == title:
			return item[0]
	return "library"

func _player_bar() -> Control:
	var panel := Aero.GlassPanel.new(ThemeBuilder.RADIUS, false, 0, false)
	panel.custom_minimum_size = Vector2(0, 76)
	var inner := MarginContainer.new()
	for side in ["margin_left", "margin_right"]:
		inner.add_theme_constant_override(side, 12)
	inner.add_theme_constant_override("margin_top", 6)
	inner.add_theme_constant_override("margin_bottom", 6)
	panel.add_child(inner)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	inner.add_child(bar)
	bar_shuffle = IconButton.new("shuffle", 36)
	bar_shuffle.pressed.connect(_on_shuffle)
	bar.add_child(bar_shuffle)
	bar_repeat = IconButton.new("repeat", 36)
	bar_repeat.pressed.connect(_on_repeat)
	bar.add_child(bar_repeat)
	bar.add_child(_step_button("prev"))
	bar.add_child(_play_button(44))
	bar.add_child(_step_button("next"))
	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	info.custom_minimum_size = Vector2(220, 0)
	now_title = _now_title_label(ThemeBuilder.ACCENT_SIZE)
	now_artist = _now_artist_label(ThemeBuilder.CAPTION)
	info.add_child(now_title)
	info.add_child(now_artist)
	bar.add_child(info)
	_bar_pos = _label("0:00", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	_bar_dur = _label("0:00", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	_bar_slider = _new_slider()
	bar.add_child(_bar_pos)
	bar.add_child(_bar_slider)
	bar.add_child(_bar_dur)
	bar_timer = IconButton.new("timer", 36)
	bar_timer.pressed.connect(_on_sleep)
	bar.add_child(bar_timer)
	bar_queue = IconButton.new("list", 36)
	bar_queue.pressed.connect(_open_queue)
	bar.add_child(bar_queue)
	bar_dj = IconButton.new("dj", 36)
	bar_dj.pressed.connect(_on_dj)
	bar.add_child(bar_dj)
	return panel

# ---- портретная вёрстка: вкладки снизу, мини-плеер над ними ----

func _build_portrait() -> void:
	side_cover = null
	side_title = null
	side_artist = null
	side_tags = null
	side_cover_btn = null
	_side_now = null
	for side in ["margin_left", "margin_right"]:
		_margin.add_theme_constant_override(side, 12)
	_margin.add_theme_constant_override("margin_top", 12)
	_margin.add_theme_constant_override("margin_bottom", 12)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	_margin.add_child(col)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 6)
	col.add_child(top)
	head_label = _heading_label(_page_title(current), ThemeBuilder.PAGE, true)
	head_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	top.add_child(head_label)
	update_label = _label("", ThemeBuilder.CAPTION, ThemeBuilder.ACCENT)
	update_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(update_label)
	var rule := ColorRect.new()
	rule.color = ThemeBuilder.HEAD_LINE
	rule.custom_minimum_size = Vector2(0, 2)
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(rule)
	progress_label = _label("", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	progress_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	progress_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	progress_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	progress_label.clip_text = true
	progress_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	top.add_child(progress_label)
	deck = Control.new()
	deck.clip_contents = true
	deck.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	deck.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(deck)
	page_host = deck
	col.add_child(_mini_player())
	col.add_child(_dots())
	slider = null
	pos_label = null
	dur_label = null
	bar_shuffle = null
	bar_repeat = null
	bar_timer = null
	bar_queue = null
	bar_dj = null

## Альбом: длинные страницы («Статистика», «Настройки», «Круг») прокручиваются колесом.
func _build_landscape_pages() -> void:
	_land_wraps.clear()
	for key in pages:
		var page = pages[key]
		page.visible = key == current
		if key == "library":
			page_host.add_child(page)
			continue
		var sc := ScrollContainer.new()
		sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
		page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sc.add_child(_page_pad(page))
		page_host.add_child(sc)
		sc.visible = key == current
		_land_wraps[key] = sc

## Правый отступ страницы равен ширине узкой полосы прокрутки: содержимое под неё не заходит.
func _page_pad(page: Control) -> MarginContainer:
	var pad := MarginContainer.new()
	pad.add_theme_constant_override("margin_right", 4)
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pad.add_child(page)
	return pad

func _dots() -> Control:
	dots = Dots.new()
	dots.count = ORDER.size()
	dots.index = _page_index()
	dots.accent = ThemeBuilder.ACCENT
	dots.dim = ThemeBuilder.DIM
	dots.picked.connect(_on_dot_picked)
	return dots

func _on_dot_picked(i: int) -> void:
	show_page(ORDER[i][0])

func _update_dots() -> void:
	if dots != null:
		dots.set_index(_page_index())

func _mini_player() -> Control:
	var panel := Aero.GlassPanel.new(ThemeBuilder.RADIUS, false, 0, false)
	panel.custom_minimum_size = Vector2(0, 46)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.gui_input.connect(_on_mini_input)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 0)
	panel.add_child(stack)
	var inner := MarginContainer.new()
	for side in ["margin_left", "margin_right"]:
		inner.add_theme_constant_override(side, 6)
	inner.add_theme_constant_override("margin_top", 2)
	inner.add_theme_constant_override("margin_bottom", 2)
	inner.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stack.add_child(inner)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	inner.add_child(bar)
	bar.add_child(_play_button(36))
	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	info.add_theme_constant_override("separation", 0)
	now_title = _now_title_label(ThemeBuilder.ACCENT_SIZE)
	now_artist = _now_artist_label(ThemeBuilder.CAPTION)
	info.add_child(now_title)
	info.add_child(now_artist)
	bar.add_child(info)
	bar.add_child(_step_button("next", 32))
	var track_margin := MarginContainer.new()
	for side in ["margin_left", "margin_right"]:
		track_margin.add_theme_constant_override(side, 8)
	track_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stack.add_child(track_margin)
	_mini_track = Aero.ProgressLine.new()
	_mini_track.custom_minimum_size = Vector2(0, 4)
	track_margin.add_child(_mini_track)
	_mini_fill = null
	return panel

## Касание мини-плеера открывает полный экран «Играет».
func _on_mini_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		_show_now(true)

func _build_now_view() -> void:
	now_view = Control.new()
	now_view.set_anchors_preset(Control.PRESET_FULL_RECT)
	now_view.visible = false
	now_view.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(now_view)
	var hero := Aero.HeroBox.new(0, 20)
	hero.set_anchors_preset(Control.PRESET_FULL_RECT)
	now_view.add_child(hero)
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["margin_left", "margin_right"]:
		margin.add_theme_constant_override(side, 12)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	now_view.add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	margin.add_child(col)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 4)
	col.add_child(top)
	big_back = Button.new()
	big_back.text = "‹ Назад"
	big_back.focus_mode = Control.FOCUS_NONE
	big_back.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
	big_back.pressed.connect(_show_now.bind(false))
	top.add_child(big_back)
	top.add_child(_spring(0, true))
	if OS.get_name() != "Android":
		cover_btn = Button.new()
		cover_btn.text = "Обложка"
		cover_btn.focus_mode = Control.FOCUS_NONE
		cover_btn.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
		cover_btn.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
		cover_btn.pressed.connect(_pick_cover)
		top.add_child(cover_btn)
	top_timer = IconButton.new("timer", 28)
	top_timer.pressed.connect(_on_sleep)
	top.add_child(top_timer)
	top_queue = IconButton.new("list", 28)
	top_queue.pressed.connect(_open_queue)
	top.add_child(top_queue)
	col.add_child(_heading_label("Сейчас играет", ThemeBuilder.SECTION))
	big_title = _label("", ThemeBuilder.ACCENT_SIZE, ThemeBuilder.TEXT)
	big_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(big_title)
	big_artist = _label("", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	big_artist.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(big_artist)
	flame_hint = _label("", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	flame_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	col.add_child(flame_hint)
	big_cover = TextureRect.new()
	big_cover.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	big_cover.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	big_cover.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	big_cover.size_flags_vertical = Control.SIZE_EXPAND_FILL
	big_cover.custom_minimum_size = Vector2(0, 90)
	big_cover.visible = false
	col.add_child(big_cover)
	var tag_row := HBoxContainer.new()
	tag_row.add_theme_constant_override("separation", 4)
	col.add_child(tag_row)
	big_tags = LineEdit.new()
	big_tags.placeholder_text = "хэштеги: #любимое #ночь"
	big_tags.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	big_tags.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.BODY))
	big_tags.text_submitted.connect(_save_tags_text)
	tag_row.add_child(big_tags)
	var tag_ok := Button.new()
	tag_ok.text = "OK"
	tag_ok.focus_mode = Control.FOCUS_NONE
	tag_ok.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
	tag_ok.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	tag_ok.pressed.connect(func(): _save_tags_text(big_tags.text))
	tag_row.add_child(tag_ok)
	col.add_child(_spring(2))
	big_slider = _new_slider()
	big_slider.custom_minimum_size = Vector2(0, 28)
	col.add_child(big_slider)
	var times := HBoxContainer.new()
	col.add_child(times)
	big_pos = _label("0:00", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	big_dur = _label("0:00", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	times.add_child(big_pos)
	times.add_child(_spring(0, true))
	times.add_child(big_dur)
	var controls := HBoxContainer.new()
	controls.alignment = BoxContainer.ALIGNMENT_CENTER
	controls.add_theme_constant_override("separation", 24)
	col.add_child(controls)
	controls.add_child(_step_button("prev", 44))
	big_play = IconButton.new("play", 64)
	big_play.pressed.connect(func(): app.player.toggle())
	controls.add_child(big_play)
	controls.add_child(_step_button("next", 44))
	var modes := HBoxContainer.new()
	modes.alignment = BoxContainer.ALIGNMENT_CENTER
	modes.add_theme_constant_override("separation", 16)
	col.add_child(modes)
	big_shuffle = IconButton.new("shuffle", 32)
	big_shuffle.pressed.connect(_on_shuffle)
	modes.add_child(big_shuffle)
	big_repeat = IconButton.new("repeat", 32)
	big_repeat.pressed.connect(_on_repeat)
	modes.add_child(big_repeat)
	big_dj = IconButton.new("dj", 32)
	big_dj.pressed.connect(_on_dj)
	modes.add_child(big_dj)
	big_timer = IconButton.new("timer", 32)
	big_timer.pressed.connect(_on_sleep)
	modes.add_child(big_timer)
	big_queue = IconButton.new("list", 32)
	big_queue.pressed.connect(_open_queue)
	modes.add_child(big_queue)
	sleep_label = _label("", ThemeBuilder.CAPTION, ThemeBuilder.DIM)
	sleep_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(sleep_label)
	col.add_child(_spring(1))

func _show_now(on: bool) -> void:
	if not portrait:
		return
	now_view.visible = on
	if on:
		_update_modes()
	_player_changed()

## Закрывает очередь, затем «Играет»; false — закрывать нечего.
func back() -> bool:
	if queue_view != null and queue_view.visible:
		_close_queue()
		return true
	if portrait and now_view != null and now_view.visible:
		_show_now(false)
		return true
	return false

## Диджей: включить/выключить.
func _on_dj() -> void:
	var on: bool = app.dj.toggle()
	show_toast("Диджей включён" if on else "Диджей выключен")
	_update_modes()

## Двойное касание в области «Играет» или боковой панели — огонёк.
func _double_tap_check(event: InputEvent) -> void:
	var pos := Vector2.ZERO
	if event is InputEventScreenTouch:
		if not event.pressed:
			return
		pos = event.position
	elif event is InputEventMouseButton:
		if event.device == InputEvent.DEVICE_ID_EMULATION or event.button_index != MOUSE_BUTTON_LEFT or not event.pressed:
			return
		pos = event.position
	else:
		return
	if not _in_flame_zone(pos):
		_flame_tap_ms = 0
		return
	var now := Time.get_ticks_msec()
	if _flame_tap_ms > 0 and now - _flame_tap_ms <= 360 and pos.distance_to(_flame_tap_pos) <= 60.0:
		_flame_tap_ms = 0
		_on_flame(pos)
	else:
		_flame_tap_ms = now
		_flame_tap_pos = pos

func _in_flame_zone(pos: Vector2) -> bool:
	if now_view != null and now_view.visible:
		return not _over_interactive(now_view, pos)
	if _side_now != null and is_instance_valid(_side_now) and _side_now.is_visible_in_tree():
		return _side_now.get_global_rect().grow(6.0).has_point(pos) and not _over_interactive(_side_now, pos)
	return false

## Касание над кнопкой, ползунком или полем — не огонёк: двойной клик по ним трек не лайкает.
func _over_interactive(root: Control, pos: Vector2) -> bool:
	for n in root.find_children("*", "Control", true, false):
		var c := n as Control
		if c == null or not c.is_visible_in_tree():
			continue
		if c is BaseButton or c is Range or c is LineEdit or c is ItemList:
			if c.get_global_rect().has_point(pos):
				return true
	return false

func _on_flame(pos: Vector2) -> void:
	if not app.dj.flame():
		return
	_flame_fx(pos)

func _flame_fx(pos: Vector2) -> Control:
	var fx = FlameFx.new()
	add_child(fx)
	var local := get_global_transform().affine_inverse() * pos
	fx.position = local - fx.size * 0.5
	move_child(fx, get_child_count() - 1)
	return fx

## Вопрос диджея A/B: компактная карточка сверху, плеер не блокирует.
func _build_ab_view() -> void:
	ab_view = Control.new()
	ab_view.set_anchors_preset(Control.PRESET_FULL_RECT)
	ab_view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ab_view.visible = false
	add_child(ab_view)
	ab_view.resized.connect(_layout_ab)
	ab_card = PanelContainer.new()
	ab_card.mouse_filter = Control.MOUSE_FILTER_STOP
	ab_card.add_theme_stylebox_override("panel", ThemeBuilder.box(ThemeBuilder.PANEL, 18, 1, ThemeBuilder.GLASS_BORDER))
	var margin := MarginContainer.new()
	for side in ["margin_left", "margin_right"]:
		margin.add_theme_constant_override(side, 10)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 8)
	ab_card.add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	margin.add_child(col)
	ab_title = Label.new()
	ab_title.text = "Диджей не уверен · что лучше?"
	ab_title.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.CAPTION))
	ab_title.add_theme_color_override("font_color", ThemeBuilder.DIM)
	ab_title.clip_text = true
	col.add_child(ab_title)
	var chooser := VBoxContainer.new()
	chooser.add_theme_constant_override("separation", 4)
	col.add_child(chooser)
	ab_a_btn = _ab_button(chooser, 0)
	ab_b_btn = _ab_button(chooser, 1)
	ab_view.add_child(ab_card)

func _ab_button(row: Container, which: int) -> Button:
	var b := Button.new()
	b.focus_mode = Control.FOCUS_NONE
	b.clip_text = true
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.custom_minimum_size = Vector2(0, 34)
	b.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.BODY))
	b.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
	b.pressed.connect(_on_ab.bind(which))
	row.add_child(b)
	return b

func _layout_ab() -> void:
	if ab_view == null or ab_card == null or ab_view.size.x <= 0.0:
		return
	var cw := minf(620.0, maxf(220.0, ab_view.size.x - 24.0))
	var top := 48.0 if (proot != null and ab_view.get_parent() == proot) else 56.0
	ab_card.position = Vector2((ab_view.size.x - cw) * 0.5, top)
	ab_card.size = Vector2(cw, ab_card.get_combined_minimum_size().y)

func _short_line(t: Dictionary) -> String:
	var line := _queue_line(t)
	if line.length() > 38:
		line = line.substr(0, 36).strip_edges() + "…"
	return line

func _on_ask_ab(a: Dictionary, b: Dictionary) -> void:
	if ab_view == null:
		return
	ab_a_btn.text = "A · " + _short_line(a)
	ab_b_btn.text = "B · " + _short_line(b)
	ab_a_btn.tooltip_text = _queue_line(a)
	ab_b_btn.tooltip_text = _queue_line(b)
	ab_view.visible = true
	ab_view.move_to_front()
	_layout_ab.call_deferred()

func _on_ab(which: int) -> void:
	if ab_view != null:
		ab_view.visible = false
	app.dj.answer_question(which)

func _ab_tick() -> void:
	if ab_view != null and ab_view.visible and app.dj.pending_question().is_empty():
		ab_view.visible = false

func _on_shuffle() -> void:
	app.player.toggle_shuffle()
	_update_modes()

func _on_repeat() -> void:
	app.player.cycle_repeat()
	_update_modes()

func _on_sleep() -> void:
	app.player.cycle_sleep()
	_update_modes()

func _open_queue() -> void:
	if queue_view == null:
		return
	_fill_queue()
	queue_view.visible = true

func _close_queue() -> void:
	if queue_view != null:
		queue_view.visible = false

func _build_queue_view() -> void:
	queue_view = Control.new()
	queue_view.set_anchors_preset(Control.PRESET_FULL_RECT)
	queue_view.visible = false
	queue_view.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(queue_view)
	var bg := ColorRect.new()
	bg.color = ThemeBuilder.BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	queue_view.add_child(bg)
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["margin_left", "margin_right"]:
		margin.add_theme_constant_override(side, 12)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	queue_view.add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	margin.add_child(col)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 6)
	col.add_child(top)
	var back := Button.new()
	back.text = "‹ Назад"
	back.focus_mode = Control.FOCUS_NONE
	back.add_theme_color_override("font_color", ThemeBuilder.ACCENT)
	back.pressed.connect(_close_queue)
	top.add_child(back)
	queue_title = _heading_label("Очередь", ThemeBuilder.SECTION)
	queue_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	queue_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(queue_title)
	queue_list = ItemList.new()
	queue_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	queue_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	queue_list.fixed_icon_size = Vector2(1, 26)
	queue_list.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	queue_list.item_selected.connect(_on_queue_pick)
	col.add_child(queue_list)

func _queue_line(t: Dictionary) -> String:
	var artist := str(t.get("artist", ""))
	var title := str(t.get("title", ""))
	return (artist + " — " + title) if artist != "" else title

func _fill_queue() -> void:
	var q: Array = app.player.queue
	queue_list.clear()
	for t in q:
		queue_list.add_item(_queue_line(t))
	queue_title.text = "Очередь · %s" % Fmt.plural(q.size(), "трек", "трека", "треков")
	_mark_queue()

func _mark_queue() -> void:
	if queue_list == null:
		return
	var q: Array = app.player.queue
	if queue_list.item_count != q.size():
		_fill_queue()
		return
	var cur: int = app.player.index
	for i in q.size():
		var line := "» " + _queue_line(q[i]) if i == cur else _queue_line(q[i])
		if queue_list.get_item_text(i) != line:
			queue_list.set_item_text(i, line)

func _queue_player_changed() -> void:
	if queue_view != null and queue_view.visible:
		_mark_queue()

func _on_queue_pick(i: int) -> void:
	app.player.jump_to(i)
	_mark_queue()

func _update_modes() -> void:
	var p = app.player
	if big_shuffle != null:
		big_shuffle.active = p.shuffle
	if big_repeat != null:
		big_repeat.kind = "repeat_one" if p.repeat == "one" else "repeat"
		big_repeat.active = p.repeat != "off"
	if big_timer != null:
		big_timer.active = p.sleep_i > 0
	if top_timer != null:
		top_timer.active = p.sleep_i > 0
	if bar_shuffle != null:
		bar_shuffle.active = p.shuffle
	if bar_repeat != null:
		bar_repeat.kind = "repeat_one" if p.repeat == "one" else "repeat"
		bar_repeat.active = p.repeat != "off"
	if bar_timer != null:
		bar_timer.active = p.sleep_i > 0
	if big_dj != null:
		big_dj.active = app.dj.enabled
	if bar_dj != null:
		bar_dj.active = app.dj.enabled
	if flame_hint != null:
		flame_hint.visible = app.dj.enabled
		flame_hint.text = "дважды коснись — огонёк" if app.dj.enabled else ""
	if sleep_label != null:
		sleep_label.text = _sleep_text()

func _sleep_text() -> String:
	var p = app.player
	if p.sleep_i <= 0:
		return ""
	var mins := int(p.SLEEP[p.sleep_i])
	var left = p.get("_sleep_left")
	if left != null:
		mins = maxi(1, int(ceil(float(left) / 60.0)))
	return "Сон: %d мин" % mins

func _spring(weight: int, horizontal := false) -> Control:
	var c := Control.new()
	if horizontal:
		c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	else:
		c.size_flags_vertical = Control.SIZE_EXPAND_FILL
		c.size_flags_stretch_ratio = weight
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c

func _new_slider() -> HSlider:
	var s := HSlider.new()
	s.min_value = 0.0
	s.step = 1.0
	s.custom_minimum_size = Vector2(200, 0)
	s.focus_mode = Control.FOCUS_NONE
	s.drag_started.connect(_on_drag_started)
	s.drag_ended.connect(_on_drag_ended)
	return s

func _step_button(kind: String, side := 36.0) -> Button:
	var b = IconButton.new(kind, side)
	b.pressed.connect(func(): app.player.next() if kind == "next" else app.player.prev())
	return b

func _play_button(side: float) -> Button:
	var b = IconButton.new("play", side)
	b.pressed.connect(func(): app.player.toggle())
	play_btn = b
	return b

func _now_title_label(step: int) -> Label:
	var l := _label("Тишина", step, ThemeBuilder.TEXT)
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return l

func _now_artist_label(step: int) -> Label:
	var l := _label("выберите трек в библиотеке", step, ThemeBuilder.DIM)
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return l

func _on_drag_started() -> void:
	_seeking = true

func _on_drag_ended(apply: bool) -> void:
	_seeking = false
	if apply:
		app.player.seek((_seek_slider()).value)

## Ползунок, который тянут: в портрете это полный экран «Играет», иначе нижняя панель.
func _seek_slider() -> HSlider:
	return big_slider if portrait else slider

func _player_changed() -> void:
	var p = app.player
	var t: Dictionary = p.current()
	var st := str(p.state)
	var title := str(t.get("title", ""))
	var artist := str(t.get("artist", ""))
	match st:
		"playing", "loading":
			now_title.text = title
			now_artist.text = ("готовлю файл…" if app.library.needs_file(t) else artist) if st == "loading" else artist
			play_btn.kind = "pause"
		"paused":
			now_title.text = title
			now_artist.text = "пауза · " + artist
			play_btn.kind = "play"
		"error":
			now_artist.text = "не удалось воспроизвести"
			play_btn.kind = "play"
		_:
			now_title.text = "Тишина"
			now_artist.text = "выберите трек в библиотеке"
			play_btn.kind = "play"
	_refresh_media(t)
	big_play.kind = play_btn.kind
	var dur: float = p.length()
	if not portrait:
		slider.max_value = maxf(1.0, dur)
		dur_label.text = Fmt.clock(dur)
		pos_label.text = Fmt.clock(p.position())
	elif now_view.visible:
		big_title.text = title if title != "" else "Тишина"
		big_artist.text = artist
		big_slider.max_value = maxf(1.0, dur)
		big_dur.text = Fmt.clock(dur)
		big_pos.text = Fmt.clock(p.position())
	_save_modes()

## Обложка и метки для «Сейчас играет» (портрет) и боковой панели (альбом).
func _refresh_media(t: Dictionary) -> void:
	var tid := str(t.get("id", ""))
	var tex: Texture2D = app.library.cover_texture(tid) if tid != "" else null
	if big_cover != null:
		big_cover.texture = tex
		big_cover.visible = tex != null
	if side_cover != null:
		side_cover.texture = tex
		side_cover.visible = tex != null
	if side_title != null:
		side_title.text = str(t.get("title", "")) if not t.is_empty() else "Тишина"
		side_artist.text = str(t.get("artist", "")) if not t.is_empty() else ""
	if tid != _tags_track_id:
		var arr: Array = app.library.tags_of(tid) if tid != "" else []
		var parts := PackedStringArray()
		for g in arr:
			parts.append("#" + str(g))
		var text := " ".join(parts)
		if big_tags != null and not big_tags.has_focus():
			big_tags.text = text
		if side_tags != null and not side_tags.has_focus():
			side_tags.text = text
		_tags_track_id = tid

func _save_tags_text(text: String) -> void:
	var t = app.player.current()
	if t.is_empty():
		show_toast("Сейчас ничего не играет", true)
		return
	var arr: Array = []
	for s in text.replace(",", " ").replace(";", " ").split(" ", false):
		var g := str(s).strip_edges()
		if g != "":
			arr.append(g)
	app.library.set_tags(str(t.get("id", "")), arr)
	_tags_track_id = str(t.get("id", ""))
	show_toast("Метки сохранены")

func _pick_cover() -> void:
	if OS.get_name() == "Android":
		show_toast("Обложка пока выбирается на компе", true)
		return
	var t = app.player.current()
	if t.is_empty():
		show_toast("Сейчас ничего не играет", true)
		return
	if cover_dialog == null:
		cover_dialog = FileDialog.new()
		cover_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		cover_dialog.access = FileDialog.ACCESS_FILESYSTEM
		cover_dialog.filters = PackedStringArray(["*.png, *.jpg, *.jpeg, *.webp ; Картинки"])
		cover_dialog.title = "Обложка трека"
		cover_dialog.size = Vector2i(900, 600)
		cover_dialog.file_selected.connect(_cover_selected)
		add_child(cover_dialog)
	cover_dialog.popup_centered()

func _cover_selected(path: String) -> void:
	var t = app.player.current()
	if t.is_empty():
		return
	var id := str(t.get("id", ""))
	var err: String = app.library.set_cover(id, path)
	if err != "":
		show_toast(err, true)
		return
	show_toast("Обложка добавлена")
	var tex: Texture2D = app.library.cover_texture(id)
	if big_cover != null:
		big_cover.texture = tex
		big_cover.visible = tex != null
	if side_cover != null:
		side_cover.texture = tex
		side_cover.visible = tex != null

## Режимы перемешивания и повтора переживают перезапуск приложения.
func _save_modes() -> void:
	if app == null or app.settings == null:
		return
	var d: Dictionary = app.settings.data
	if bool(d.get("shuffle", false)) == app.player.shuffle and str(d.get("repeat", "off")) == app.player.repeat:
		return
	d["shuffle"] = app.player.shuffle
	d["repeat"] = app.player.repeat
	app.settings.save()

## Переключение на скачанное обновление. Очередь сохраняется; сцена запуска собирается заново
## и подключает обновление тем же путём, что и при старте. Без перезапуска процесса: после
## выхода из движка приложение может не открыться снова, а так музыка в сервисе не прерывается.
## Запасной путь — перезапуск процесса, если сцены запуска нет.
func restart() -> void:
	if app == null:
		return
	if app.player.has_method("save_queue"):
		app.player.save_queue()
	if get_tree().current_scene != null and app.net.has_method("halt"):
		app.net.halt()
		get_tree().call_deferred("reload_current_scene")
	else:
		OS.set_restart_on_exit(true)
		get_tree().quit()

func _label(text: String, step: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", ThemeBuilder.sz(step))
	l.add_theme_color_override("font_color", color)
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l

## Заголовок: page — заголовок страницы (шаг PAGE), иначе заголовок секции.
func _heading_label(text: String, step: int, page := false, color := ThemeBuilder.TEXT) -> Label:
	var l := _label(text, step, color)
	l.add_theme_font_override("font", ThemeBuilder.title_font() if page else ThemeBuilder.heading())
	return l
