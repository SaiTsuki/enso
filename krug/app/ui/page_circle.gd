# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends VBoxContainer
## Страница «Круг»: узлы рядом, заявки на доверие, синхронизация, QR-коды.

const ThemeBuilder = preload("res://app/core/theme.gd")
const Qr = preload("res://app/core/qr.gd")
const Aero = preload("res://app/ui/aero.gd")

const ROLE_NAME := {"pc": "комп", "phone": "телефон"}
const HINT_KEY := "Покажите код компу. Комп сканирует его камерой и становится своим."
const HINT_SYNC := "Покажите код компу. Комп сканирует его и открывает окно статистики на 10 минут."

var app
var compact := false
var root: Container
var me_label: Label
var me_pills: HFlowContainer
var qr_view: TextureRect
var qr_hint: Label
var windows_label: Label
var peers_box: VBoxContainer
var asks_box: VBoxContainer
var ask_title: Label
var log_label: Label
var progress_label: Label
var sync_label: Label

func setup(a) -> void:
	app = a
	add_theme_constant_override("separation", 10)
	_layout(false)
	app.net.changed.connect(refresh)
	refresh()

func on_show() -> void:
	refresh()

## Портрет: панель узла сверху, список под ней. Альбом: слева и справа.
func set_compact(on: bool) -> void:
	_layout(on)
	refresh()

func _layout(on: bool) -> void:
	compact = on
	if root != null:
		for side in root.get_children():
			root.remove_child(side)
			side.queue_free()
		remove_child(root)
		root.queue_free()
	root = VBoxContainer.new() if compact else HBoxContainer.new()
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 10 if compact else 16)
	add_child(root)
	move_child(root, 0)
	root.add_child(_left())
	root.add_child(_right())

func _left() -> Control:
	var panel := PanelContainer.new()
	if compact:
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	else:
		panel.custom_minimum_size = Vector2(380, 0)
	var margin := MarginContainer.new()
	for side in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		margin.add_theme_constant_override(side, 12 if compact else 16)
	panel.add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	margin.add_child(col)
	col.add_child(_title("Этот узел"))
	me_label = _label("", ThemeBuilder.TEXT, true)
	col.add_child(me_label)
	me_pills = HFlowContainer.new()
	me_pills.add_theme_constant_override("h_separation", 6)
	me_pills.add_theme_constant_override("v_separation", 6)
	col.add_child(me_pills)
	if app.settings.role() == "phone":
		# портрет узкий: кнопки столбиком, иначе строка не помещается
		var buttons: Container = VBoxContainer.new() if compact else HBoxContainer.new()
		buttons.add_theme_constant_override("separation", 4 if compact else 8)
		col.add_child(buttons)
		buttons.add_child(_button("Ключ для компа", func(): _show_qr("key")))
		buttons.add_child(_button("Код синхронизации", func(): _show_qr("sync")))
		qr_view = TextureRect.new()
		qr_view.stretch_mode = TextureRect.STRETCH_KEEP
		qr_view.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		qr_view.visible = false
		col.add_child(qr_view)
		qr_hint = _label("", ThemeBuilder.DIM, true, ThemeBuilder.CAPTION)
		col.add_child(qr_hint)
	else:
		col.add_child(_button("Сканировать QR", func(): app.net.scan_camera()))
		col.add_child(_button("Собрать обновление", _build_update))
	windows_label = _label("", ThemeBuilder.ACCENT, true)
	col.add_child(windows_label)
	return panel

func _right() -> Control:
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", 6)
	col.add_child(_title("Узлы рядом"))
	peers_box = VBoxContainer.new()
	peers_box.add_theme_constant_override("separation", 4)
	col.add_child(peers_box)
	ask_title = _label("Заявки на доверие", ThemeBuilder.TEXT)
	ask_title.add_theme_font_override("font", ThemeBuilder.heading())
	ask_title.add_theme_font_size_override("font_size", ThemeBuilder.sz(ThemeBuilder.SECTION))
	col.add_child(ask_title)
	asks_box = VBoxContainer.new()
	asks_box.add_theme_constant_override("separation", 4)
	col.add_child(asks_box)
	var actions: Container = VBoxContainer.new() if compact else HBoxContainer.new()
	actions.add_theme_constant_override("separation", 4 if compact else 10)
	col.add_child(actions)
	actions.add_child(_button("Синхронизировать", func(): app.net.sync_all(), true))
	sync_label = _label("", ThemeBuilder.DIM, false, ThemeBuilder.CAPTION)
	actions.add_child(sync_label)
	progress_label = _label("", ThemeBuilder.TEXT, true)
	col.add_child(progress_label)
	log_label = _label("", ThemeBuilder.DIM, true, ThemeBuilder.CAPTION)
	log_label.clip_text = true
	log_label.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(log_label)
	return col

func refresh() -> void:
	var net = app.net
	var me_role: String = app.settings.role()
	me_label.text = app.settings.name_of()
	_fill_pills(me_pills, [ROLE_NAME.get(me_role, me_role), app.keys.node_id, "%s:%d" % [net.my_lan_ip(), net.port]])
	_fill(peers_box)
	for id in net.peers:
		var p: Dictionary = net.peers[id]
		var row := _row(peers_box)
		row.add_child(_label("%s" % str(p.name), ThemeBuilder.TEXT))
		row.add_child(Aero.pill(ROLE_NAME.get(str(p.role), str(p.role)), ThemeBuilder.CAPTION))
		row.add_child(Aero.pill(id.left(8) + "…", ThemeBuilder.CAPTION))
		var level: String = net.level_to(id)
		row.add_child(_label(_trust_text(id), ThemeBuilder.ACCENT if level == "full" else ThemeBuilder.DIM, false, ThemeBuilder.CAPTION))
		if compact:
			row.add_child(Aero.pill(str(p.ip), ThemeBuilder.CAPTION, ThemeBuilder.DIM))
		if level == "":
			row.add_child(_button("Доверять", func(): net.request_pair(id)))
		elif level != "export":
			row.add_child(_button("Синхронизировать", func(): net.connect_to(id)))
	if net.peers.is_empty():
		_label_in(peers_box, "Ищу комп…" if me_role == "phone" else "Телефоны ещё не объявились")
	_fill(asks_box)
	ask_title.visible = not net.pair_wait.is_empty()
	for id in net.pair_wait:
		var w: Dictionary = net.pair_wait[id]
		var role := str(w.get("role", ""))
		var row := _row(asks_box)
		row.add_child(_label("%s (%s %s) просит доверия" % [w.sess.remote_name, ROLE_NAME.get(role, role), id], ThemeBuilder.TEXT))
		if role == "pc":
			row.add_child(_button("Свой комп", func(): net.answer_pair(id, "full"), true))
			row.add_child(_button("Только выгрузка", func(): net.answer_pair(id, "export")))
		else:
			row.add_child(_button("Доверять", func(): net.answer_pair(id, "peer" if me_role == "phone" else "full"), true))
		row.add_child(_button("Отказать", func(): net.answer_pair(id, "")))
	if me_role == "pc":
		var open: Array = []
		for id in net.windows:
			if net.window_left(id) > 0:
				open.append("%s · %d мин" % [id, int(net.window_left(id) / 60.0)])
		windows_label.text = "Окна статистики: %s" % ", ".join(open) if not open.is_empty() else ""
	else:
		windows_label.text = "Окно статистики открыто: ещё %d мин" % int(net.sync_left / 60.0) if net.sync_left > 0 else ""
	progress_label.text = net.progress
	log_label.text = "\n".join(PackedStringArray(net.notes.slice(maxi(0, net.notes.size() - (6 if compact else 14)))))
	sync_label.text = "каналов: %d" % net.sessions.size()

func _trust_text(id: String) -> String:
	var level: String = app.net.level_to(id)
	if level == "" or level == "peer" or level == "export":
		return {"": "чужой", "peer": "ровня", "export": "выгрузка"}.get(level, level)
	return "свой комп" if str(app.net.peers[id].role) == "pc" else "свой телефон"

func _show_qr(mode: String) -> void:
	var text: String = app.net.pair_qr_text() if mode == "key" else app.net.sync_qr_text()
	var img := Qr.encode(text, 160 if compact else 300)
	if img == null:
		app.net.note("код не помещается в QR")
		return
	qr_view.texture = ImageTexture.create_from_image(img)
	qr_view.custom_minimum_size = Vector2(img.get_width(), img.get_height())
	qr_view.visible = true
	qr_hint.text = HINT_KEY if mode == "key" else HINT_SYNC

func _build_update() -> void:
	var err: String = app.net.build_update()
	if err != "":
		app.net.note(err)

func _fill(box: VBoxContainer) -> void:
	for c in box.get_children():
		box.remove_child(c)
		c.queue_free()

## Портрет: строка превращается в столбик — узко, всё переносится.
func _row(parent: VBoxContainer) -> Container:
	var row: Container = VBoxContainer.new() if compact else HBoxContainer.new()
	row.add_theme_constant_override("separation", 2 if compact else 10)
	parent.add_child(row)
	return row

func _label_in(parent: VBoxContainer, text: String) -> void:
	parent.add_child(_label(text, ThemeBuilder.DIM, false, ThemeBuilder.CAPTION))

func _title(text: String) -> Control:
	return Aero.heading(text, ThemeBuilder.SECTION)

func _fill_pills(box: HFlowContainer, texts: Array) -> void:
	for c in box.get_children():
		box.remove_child(c)
		c.queue_free()
	for t in texts:
		var s := str(t)
		if s != "":
			box.add_child(Aero.pill(s, ThemeBuilder.CAPTION))

## wrap: длинный текст переносится по строкам. С переносом нельзя обрезать многоточием:
## тогда движок считает высоту надписи равной нулю и она не видна.
## В портрете переносится всё: ширина строки мала, обрезка съела бы половину.
func _label(text: String, color: Color, wrap := false, step := ThemeBuilder.BODY) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", color)
	l.add_theme_font_size_override("font_size", ThemeBuilder.sz(step))
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	if wrap or compact:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	else:
		l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return l

func _button(text: String, action: Callable, accent := false) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(0, 36)
	if accent:
		var box := ThemeBuilder.box(ThemeBuilder.ACCENT, 8, 1, ThemeBuilder.ACCENT)
		for st in ["normal", "hover", "pressed"]:
			b.add_theme_stylebox_override(st, box)
			b.add_theme_color_override("font_" + st + "_color" if st != "normal" else "font_color", ThemeBuilder.ON_ACCENT)
	b.pressed.connect(action)
	return b
