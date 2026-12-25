# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends Node
## Сеть «Круга»: поиск узлов, сервер, клиент, сопряжение, синхронизация.

signal tick
signal changed
signal update_ready(text: String)

const Session = preload("res://app/core/wire.gd")
const CryptoBox = preload("res://app/core/crypto.gd")
const Qr = preload("res://app/core/qr.gd")
const Fmt = preload("res://app/core/fmt.gd")
const Upd = preload("res://app/core/upd.gd")

const PORT := 8791
const WINDOW := 600                           # окно статистики, секунды
const SYNC_EVERY := 900.0                     # автосинхронизация телефона, секунды
const SYNC_RETRY := 60.0                      # повтор после сорвавшегося сеанса, секунды
const STATS_WAIT_MS := 15000                  # сколько ждать общий мердж статистики от компа
const PAIR_WAIT := 180                        # ожидание ответа на заявку, секунды
const INCOMING := "user://krug/incoming/"
const UPDATE_ID := "__update__"
const UPDATE_FILE := Upd.FILE
const UPDATE_NOTE := Upd.NOTE
const UPDATE_BUILT := "user://krug/update.built.json"   # какой пакет комп собрал последним
const TEXT := ["gd", "tscn", "tres", "json"]  # текстовые файлы обновления: в них переписываются пути
const WINDOWS_FILE := "user://krug/windows.json"  # открытые окна статистики с их концом
const SCREEN_GRACE_MS := 60000            # сколько экран телефона держится после обмена
const IDLE_MS := 1500                      # сколько обмен может стоять без дела, прежде чем сеанс завершится
const DEFAULT_SOURCE := "res://app"             # исходники этого проекта, пока в настройках не заданы другие

var app
var port := PORT
var server := TCPServer.new()
var udp: PacketPeerUDP
var peers: Dictionary = {}                    # id -> {name, role, ip, port, seen}
var sessions: Array = []
var _orphans: Array = []                    # закрытые сеансы, чей поток отправки ещё пишется
var pair_wait: Dictionary = {}                # id -> {sess, at}
var windows: Dictionary = {}                  # id телефона -> конец окна, unix
var notes: Array = []
var progress := ""
var qr_nonce := ""
var probing := false
var busy := false
var sync_left := 0                            # сколько секунд открыто окно у моего компа
var want_limit := 0                          # сколько треков брать за сеанс, 0 — без лимита
var update_source := ""
var _update := {}                             # {path, v, size, sha}
var _probe_at := 0
var _sync_at := 0.0
var _lan := ""
var _screen_off_at := 0                  # когда отпустить экран телефона, тики мс; 0 — не держим
var _autosync := false                   # проверочный режим: комп сам синхронизируется при старте
var _test_peer := {}                     # проверочный узел, заданный переменной KRUG_PEER
var _upload_keys := {}                   # ключи diff, отправленного компу в этом сеансе

func setup(a) -> void:
	app = a
	name = "Net"
	port = app.settings.port()
	udp = PacketPeerUDP.new()
	while udp.bind(port, "0.0.0.0") != OK and port < PORT + 16:
		port += 1
	udp.set_broadcast_enabled(true)
	if server.listen(port, "0.0.0.0") != OK:
		note("порт %d занят: входящие соединения недоступны" % port)
	probing = true
	update_source = str(app.settings.data.get("update_source", ProjectSettings.globalize_path(DEFAULT_SOURCE)))
	_load_windows()
	# предел для проверок вторым узлом на том же ПК: сколько треков брать за сеанс
	var limit := OS.get_environment("KRUG_WANT_LIMIT")
	if limit.is_valid_int():
		want_limit = int(limit)
	_autosync = OS.get_environment("KRUG_AUTOSYNC") == "1"
	# узел, которого на одном ПК не найти широковещанием: "id|ip|порт|роль"
	var forced := OS.get_environment("KRUG_PEER")
	if forced != "":
		var p := forced.split("|")
		if p.size() == 4 and p[0] != "":
			_test_peer = {"id": p[0], "ip": p[1], "port": int(p[2]), "role": p[3]}
	changed.emit()

func _process(_delta: float) -> void:
	tick.emit()
	var now := Time.get_ticks_msec()
	if server.is_connection_available():
		_accept(server.take_connection())
	for s in sessions.duplicate():
		s.poll()
		if not s.dead and not s.secure and now - s._born > s.HANDSHAKE_MS:
			s.drop("рукопожатие не завершилось")
		elif not s.dead:
			# обмен стоит без дела: взять и отдать нечего, решения об обновлении приняты — сеанс
			# завершается сам, иначе он висит до обрыва связи и мешает следующей проверке обновлений
			var quiet: bool = s.secure and s.catalog_done and s.stats_wait == 0 and not s.sending and s.pending_send == 0 and s.pending_recv == 0
			if not quiet:
				s.quiet_since = 0
			elif s.quiet_since == 0:
				s.quiet_since = now
			elif now - s.quiet_since > IDLE_MS:
				_finish_check(s)
				if s.is_server and now - s.quiet_since > IDLE_MS * 6:
					# гость сам не прощается (старая версия): закрыть обмен, не считая его сорванным
					s.drop("сеанс завершён")
	# закрытые сеансы живут, пока их поток отправки не вернётся из записи
	for s in _orphans.duplicate():
		if s._tx.is_started() and not s._tx.is_alive():
			s._tx.wait_to_finish()
			s.peer.disconnect_from_host()
			_orphans.erase(s)
	_release_screen()
	_drain_udp()
	if not _test_peer.is_empty():
		peers[_test_peer.id] = {"name": "Узел " + str(_test_peer.id).left(8), "role": _test_peer.role, "ip": _test_peer.ip, "port": int(_test_peer.port), "seen": now}
	_expire_peers(now)
	# комп в проверочном режиме синхронизируется сам, как телефон
	if _autosync and sessions.is_empty() and Time.get_unix_time_from_system() - _sync_at > SYNC_EVERY:
		_sync_at = Time.get_unix_time_from_system()
		sync_all()
	# комп ищет чаще, телефон экономит батарею
	var period := 4000 if app.settings.role() == "pc" else 9000
	if probing and now - _probe_at > period:
		_probe_at = now
		_probe()
	_pair_timeouts(now)
	if app.settings.role() == "phone" and not busy and Time.get_unix_time_from_system() - _sync_at > SYNC_EVERY:
		sync_own_pc()

func note(text: String) -> void:
	var t := Time.get_time_dict_from_system()
	notes.append("%02d:%02d %s" % [t.hour, t.minute, text])
	while notes.size() > 40:
		notes.pop_front()
	print("круг: ", text)
	changed.emit()

# ---- поиск узлов в локальной сети ----

## Запрос уходит на широковещательный адрес своей подсети: адрес «всем» может
## уйти в VPN-туннель, если тот стал маршрутом по умолчанию.
func _probe() -> void:
	var pkt := JSON.stringify({"krug": 1, "q": 1, "id": app.keys.node_id, "name": app.settings.name_of(), "role": app.settings.role(), "port": port}).to_utf8_buffer()
	var lan := my_lan_ip()
	var targets := ["255.255.255.255"]
	if lan.count(".") == 3:
		targets.append("%s.255" % lan.rsplit(".", true, 1)[0])
	for target in targets:
		udp.set_dest_address(target, PORT)
		udp.put_packet(pkt)

func _drain_udp() -> void:
	var fresh := false
	while udp.get_available_packet_count() > 0:
		var pkt := udp.get_packet()
		var ip := udp.get_packet_ip()
		var from_port := udp.get_packet_port()
		var msg = JSON.parse_string(pkt.get_string_from_utf8())
		if not (msg is Dictionary) or int(msg.get("krug", 0)) != 1:
			continue
		var id := str(msg.get("id", ""))
		if id == "" or id == app.keys.node_id:
			continue
		peers[id] = {"name": str(msg.get("name", "")), "role": str(msg.get("role", "")), "ip": ip, "port": int(msg.get("port", PORT)), "seen": Time.get_ticks_msec()}
		fresh = true
		if int(msg.get("q", 0)) == 1:
			udp.set_dest_address(ip, from_port)
			udp.put_packet(JSON.stringify({"krug": 1, "id": app.keys.node_id, "name": app.settings.name_of(), "role": app.settings.role(), "port": port}).to_utf8_buffer())
	if fresh:
		changed.emit()

## Узел пропадает из списка через 25 секунд без объявлений.
func _expire_peers(now: int) -> void:
	var gone := false
	for id in peers:
		if now - int(peers[id].seen) > 25000:
			peers.erase(id)
			gone = true
	if gone:
		changed.emit()

func _accept(tcp: StreamPeerTCP) -> void:
	var s = Session.new()
	s.net = self
	s.begin_server(tcp)
	_wire_signals(s)
	sessions.append(s)
	_keep_screen()

func _wire_signals(s) -> void:
	s.message.connect(_on_message)
	s.ready.connect(_on_ready)
	s.closed.connect(_on_closed)
	s.chunk_in.connect(_on_chunk)

## На телефоне движок спит в фоне и обмен останавливается: пока идёт обмен, экран не гаснет.
## После последнего канала экран держим ещё минуту — видно итог синхронизации.
## Кроме флага окна плагин держит блокировку будильника: экономные прошивки гасят экран и с флагом.
func _keep_screen() -> void:
	if OS.get_name() != "Android":
		return
	if not sessions.is_empty():
		_screen_off_at = 0
		_screen(true)
	elif _screen_off_at == 0:
		_screen_off_at = Time.get_ticks_msec() + SCREEN_GRACE_MS

func _release_screen() -> void:
	if _screen_off_at != 0 and Time.get_ticks_msec() > _screen_off_at:
		_screen_off_at = 0
		if sessions.is_empty():
			_screen(false)

func _screen(on: bool) -> void:
	DisplayServer.screen_set_keep_on(on)
	if Engine.has_singleton("KrugAudio"):
		var plugin = Engine.get_singleton("KrugAudio")
		if plugin.has_method("has_java_method") and plugin.has_java_method("syncMode"):
			plugin.syncMode(1 if on else 0)

## Сеанс закрыт, но его поток ещё пишет в сокет: объект живёт, пока поток не выйдет.
func keep_until_sent(sess) -> void:
	_orphans.append(sess)

## Приложение меняет версию: сеансы закрываются, поиск прекращается, экран отпускается.
func halt() -> void:
	probing = false
	_release_screen()
	for s in sessions.duplicate():
		if not s.dead:
			s.drop("приложение обновляется")

## Поиск узлов возобновляется после переключения на обновление: приложение переживает его,
## а halt() гасил поиск — до следующего запуска «Круг» молчал и не синхронизировался.
func resume() -> void:
	probing = true
	_sync_at = 0.0

## Сеансов нет и потоки отправки вернулись: приложение можно освобождать без зависания.
func idle() -> bool:
	for s in sessions:
		if not s.dead:
			return false
		if s._tx != null and s._tx.is_started() and s._tx.is_alive():
			return false
	for s in _orphans:
		if s._tx != null and s._tx.is_started() and s._tx.is_alive():
			return false
	return true

## Пользователь вернулся в приложение: недокачанное забираем сразу, не ждём таймера.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED and app != null and not sessions.is_empty():
		_sync_at = 0.0

## Соединяется с найденным узлом. Повторно не соединяется.
func connect_to(id: String, mode := "sync") -> void:
	for s in sessions:
		if not s.dead and s.remote_id == id:
			return
	var p: Dictionary = peers.get(id, {})
	if p.is_empty():
		note("узел %s сейчас не в сети" % id)
		return
	var s = Session.new()
	s.net = self
	s.remote_id = id
	s.remote_name = str(p.name)
	s.remote_role = str(p.role)
	s.begin_client(str(p.ip), int(p.port), mode)
	_wire_signals(s)
	sessions.append(s)
	_keep_screen()

# ---- сопряжение: обмен открытыми ключами ----

func request_pair(id: String) -> void:
	connect_to(id, "pair")

## Заявка от сканированного QR-кода: адрес и отпечаток взяты из кода.
func handle_scan(text: String) -> bool:
	var parts := text.strip_edges().split("|")
	if parts.size() < 4 or parts[0] != "KRUG1":
		note("код не наш: %s" % text.left(40))
		return false
	if parts[1] == "S":
		var id := parts[2]
		if not app.keys.is_trusted(id):
			note("телефон %s не доверен" % id)
			return false
		open_window(id)
		note("окно статистики открыто на %d минут для %s" % [int(WINDOW / 60.0), id])
		return true
	if parts[1] == "P" and parts.size() >= 8:
		# KRUG1|P|id|отпечаток|ip|порт|имя|nonce
		var id := parts[2]
		var s = Session.new()
		s.net = self
		s.remote_id = id
		s.expected_fp = parts[3]
		s.pair_qr = parts[7]
		s.remote_name = parts[6]
		s.begin_client(parts[4], int(parts[5]), "pair")
		_wire_signals(s)
		sessions.append(s)
		note("сопряжение по коду с %s" % parts[6])
		return true
	return false

func pair_incoming(sess, msg: Dictionary) -> void:
	if str(msg.get("qr", "")) != "" and qr_nonce != "" and str(msg.get("qr")) == qr_nonce:
		_finish_pair(sess, "full")
		return
	pair_wait[sess.remote_id] = {"sess": sess, "at": Time.get_ticks_msec(), "role": sess.remote_role}
	note("%s просит доверия" % sess.remote_name)

## Ответ на заявку: уровень доверия, пустая строка — отказ.
func answer_pair(id: String, level: String) -> void:
	if not pair_wait.has(id):
		return
	var w: Dictionary = pair_wait[id]
	pair_wait.erase(id)
	_finish_pair(w.sess, level)

## Выдаёт доверие просителю и подписывает ответ своим ключом.
func _finish_pair(sess, level: String) -> void:
	if sess.dead:
		return
	if level == "":
		sess.send({"t": "pair_no"})
		sess.drop("отказано")
		note("доверие %s не выдано" % sess.remote_name)
		return
	var own_pc: bool = app.settings.role() == "phone" and level == "full"
	app.keys.trust(sess.pair_pub, sess.remote_name, sess.remote_role, level, "", own_pc)
	var ns := CryptoBox.random_hex(16)
	var sig := Marshalls.raw_to_base64(app.keys.sign((sess._nc + ns).to_utf8_buffer()))
	sess.send({"t": "pair_ok", "id": app.keys.node_id, "name": app.settings.name_of(), "role": app.settings.role(), "pub": app.keys.pub_pem, "ns": ns, "sig": sig, "level": level})
	note("доверие выдано: %s (%s)" % [sess.remote_name, level])
	sess.drop("сопряжение завершено")

func pair_result(sess, ok: bool, pem := "", grant := "") -> void:
	if not ok:
		note("%s не ответил доверием" % sess.remote_name)
		return
	app.keys.trust(pem, sess.remote_name, sess.remote_role, "full" if grant == "full" else "peer", "")
	note("сопряжён: %s" % sess.remote_name)

func _pair_timeouts(now: int) -> void:
	for id in pair_wait.keys():
		if now - int(pair_wait[id].at) > PAIR_WAIT * 1000:
			pair_wait.erase(id)
			note("заявка %s истекла" % id)

## Пускает ли узел в сеанс: доверие должно быть взаимным.
func accepts(id: String) -> bool:
	return app.keys.is_trusted(id)

func level_to(id: String) -> String:
	if not app.keys.trusted.has(id):
		return ""
	return str(app.keys.trusted[id].get("level", "full"))

# ---- сеанс синхронизации ----

## Канал установлен: обе стороны высылают каталоги.
func _on_ready(sess) -> void:
	if sess.mode == "pair":
		return
	note("канал с %s защищён%s" % [sess.remote_name, " · версия " + sess.remote_version if sess.remote_version != "" else ""])
	sess.send({"t": "catalog", "tracks": app.library.wire_catalog()})
	if app.settings.role() == "pc":
		var left := int(windows.get(sess.remote_id, 0) - Time.get_unix_time_from_system())
		if left > 0:
			sess.send({"t": "window", "left": left})
		var offer := update_offer()
		if not offer.is_empty():
			sess.send(offer)
		# Саммари «Музыкальных итогов» (отчёты по годам) едет телефону в каждом сеансе.
		if app.stats != null:
			sess.send({"t": "summary", "summary": app.stats.summary_export(app.library.by_id),
				"since": int(app.archive.since) if app.archive != null else 0})
		# Модель диджея: телефон стартует с выученного на компе, а не с нуля.
		if app.dj != null and sess.remote_role == "phone" and level_to(sess.remote_id) == "full":
			var djmsg: Dictionary = app.dj.model_payload()
			if not djmsg.is_empty():
				sess.send(djmsg)
				note("диджей: модель (%d шагов) → %s" % [int(app.dj.brain.steps), sess.remote_name])
	if app.settings.role() == "phone":
		_send_diff(sess)
	changed.emit()

## Телефон выгружает на узел свой diff (ещё не отправленные прослушивания) и хранит только его.
func _send_diff(sess) -> void:
	if app.settings.role() != "phone" or sess.remote_role != "pc" or level_to(sess.remote_id) != "full":
		return
	var diff: Array = []
	for e in app.stats.events:
		if e is Dictionary and str(e.get("d", "")) == app.keys.node_id and int(e.get("x", 0)) == 0:
			diff.append(e)
	_upload_keys = {}
	for e in diff:
		_upload_keys[app.stats._key(e)] = true
	if not diff.is_empty():
		sess.send({"t": "stats", "events": diff})

func _on_message(msg: Dictionary, sess) -> void:
	match str(msg.get("t", "")):
		"catalog":
			sess.catalog_done = true
			var want: Array = []
			var remote: Array = msg.get("tracks", [])
			for r in remote:
				if not (r is Dictionary) or not r.has("tg") or not r.has("tt"):
					continue
				var rid := str(r.get("id", ""))
				if int(r.get("tt", 0)) > int(app.library.tags_ts.get(rid, 0)):
					app.library.set_tags(rid, r.get("tg", []), int(r.get("tt", 0)))
			if _may_request(sess):
				for r in remote:
					if r is Dictionary and app.library.needs_remote(r):
						want.append(str(r.id))
			if want_limit > 0:
				want = want.slice(0, want_limit)
			sess.pending_recv = want.size()
			if want.size() > 0:
				sess.want_accept = app.library.accepted()
				sess.send({"t": "want", "ids": want, "accept": sess.want_accept})
			note("у %s %s, взять %d" % [sess.remote_name, Fmt.plural(remote.size(), "трек", "трека", "треков"), want.size()])
		"want":
			sess.want_accept = msg.get("accept", ["mp3", "ogg", "wav"])
			_serve(sess, msg.get("ids", []))
		"got":
			sess.pending_send -= 1
			if not bool(msg.get("ok", false)):
				note("%s не принял %s" % [sess.remote_name, str(msg.get("id", "")).get_file()])
			_finish_check(sess)
		"fail":
			sess.pending_recv -= 1
			note("%s не смог отдать %s" % [sess.remote_name, str(msg.get("id", "")).get_file()])
			_finish_check(sess)
		"window":
			sync_left = int(msg.get("left", 0))
			if sync_left > 0 and level_to(sess.remote_id) == "full":
				progress = "жду общую статистику с компа"
				_send_diff(sess)
		"stats":
			if level_to(sess.remote_id) == "full":
				var added: int = app.stats.merge(msg.get("events", []))
				if added > 0:
					note("мердж с %s: +%d прослушиваний" % [sess.remote_name, added])
					if app.dj != null:
						var learned: int = app.dj.learn_stats(app.stats.last_added)
						if learned > 0:
							note("диджей: выучил %d прослушиваний с %s" % [learned, sess.remote_name])
				sess.send({"t": "summary", "summary": app.stats.summary_export(app.library.by_id),
					"since": int(app.archive.since) if app.archive != null else 0, "ack": true})
		"stats_merged":
			sess.stats_wait = 0
			progress = ""
			app.stats.adopt(msg.get("events", []))
			sync_left = 0
			note("общая статистика получена: +%d" % int(msg.get("added", 0)))
		"summary":
			if app.settings.role() == "phone" and sess.remote_role == "pc" and level_to(sess.remote_id) == "full":
				app.stats.set_summary(msg.get("summary", {}), int(msg.get("since", 0)), app.keys.node_id)
				if bool(msg.get("ack", false)) and not _upload_keys.is_empty():
					app.stats.drop_keys(_upload_keys)
					_upload_keys = {}
				sync_left = 0
				progress = ""
				note("общая статистика получена")
				changed.emit()
		"dj_model":
			if app.settings.role() == "phone" and sess.remote_role == "pc" and app.dj != null:
				if app.dj.adopt(msg):
					note("диджей: модель получена с компа (%d шагов)" % int(app.dj.brain.steps))
		"update":
			_on_update_offer(sess, msg)
		"want_update":
			_send_update(sess)
		"update_ok":
			note("%s обновился до %s" % [sess.remote_name, msg.get("v", "")])
		"bye":
			# гость закончил: отмечаем завершение, если не отметили раньше
			_finish_check(sess)
			sess.drop("сеанс завершён")

## Могу ли просить музыку: у своего компа, у ровней и у телефонов.
func _may_request(sess) -> bool:
	if sess.remote_role == "phone":
		return true
	return level_to(sess.remote_id) != "export"

## Отдаёт запрошенные файлы по очереди. Оригинал уходит, если получатель его играет
## (это форматы из его заявки want); иначе Opus и m4a заранее превращаются в Vorbis.
func _serve(sess, ids: Array) -> void:
	if sess.dead:
		return
	if sess.sending:
		sess.queue_ids.append_array(ids)
		return
	sess.sending = true
	sess.queue_ids = ids.duplicate()
	sess.pending_send += ids.size()
	var accept: Array = sess.want_accept
	while not sess.queue_ids.is_empty() and not sess.dead:
		var id := str(sess.queue_ids.pop_front())
		var t: Dictionary = app.library.by_id.get(id, {})
		var path: String = ""
		if not t.is_empty():
			if str(t.ext) in accept:
				path = app.library.original_path(t)
			if path == "":
				path = app.library.playable_path(t)
			if path == "" and app.library.ffmpeg != "":
				path = await app.library.ensure(t)
		if path == "" or sess.dead:
			sess.send({"t": "fail", "id": id})
			continue
		progress = "отдаю %s — %s" % [t.artist, t.title]
		sess.send_file(id, path, app.library.wire_meta(t))
	sess.sending = false
	_finish_check(sess)

func _on_chunk(sess, id: String, got: int, size: int) -> void:
	if size > 0:
		progress = "получаю %s · %d%%" % [id.left(8), int(got * 100.0 / size)]
	changed.emit()

func _on_closed(sess, why: String) -> void:
	sessions.erase(sess)
	_keep_screen()
	# сеанс сорвался, не обменявшись каталогом, — повторяем скорее, чем через четверть часа
	var failed: bool = not sess.catalog_done or sess.pending_send > 0 or sess.pending_recv > 0
	if sess.mode != "pair" and failed and app.settings.role() == "phone" and sessions.is_empty():
		_sync_at = Time.get_unix_time_from_system() - SYNC_EVERY + SYNC_RETRY
	if why != "готово" and why != "сеанс завершён" and why != "сопряжение завершено":
		note("связь с %s закрыта: %s" % [sess.remote_name, why])
	for id in pair_wait.keys():
		if pair_wait[id].sess == sess:
			pair_wait.erase(id)
	progress = ""
	changed.emit()

func _finish_check(sess) -> void:
	changed.emit()
	if sess.dead or sess.finished or not sess.catalog_done or sess.sending or sess.pending_send > 0 or sess.pending_recv > 0:
		return
	if sess.stats_wait != 0:
		# общую статистику с компа ждём, прежде чем прощаться; нет ответа 15 секунд — закрываемся
		if Time.get_ticks_msec() - sess.stats_wait < STATS_WAIT_MS:
			return
		sess.stats_wait = 0
		note("комп не вернул общую статистику")
	sess.finished = true
	note("синхронизация с %s завершена" % sess.remote_name)
	if not sess.is_server:
		sess.send({"t": "bye"})
		sess.drop("готово")

func hash_of(id: String) -> String:
	return app.library.id_hash(id)

func incoming_path(id: String) -> String:
	return INCOMING + hash_of(id) + ".part"

## Файл получен целиком: положить в библиотеку или в обновление.
func place_file(_sess, id: String, tmp: String, meta: Dictionary, ext: String) -> String:
	if id == UPDATE_ID:
		DirAccess.remove_absolute(UPDATE_FILE)
		return UPDATE_FILE if DirAccess.rename_absolute(tmp, UPDATE_FILE) == OK else ""
	return app.library.store_remote(id, tmp, meta, ext)

func file_received(sess, id: String, ok: bool, _final: String, meta: Dictionary) -> void:
	if id == UPDATE_ID:
		_update_received(sess, ok)
		sess.pending_recv -= 1
		sess.offer = {}
		_finish_check(sess)
		return
	sess.pending_recv -= 1
	if ok:
		note("получен %s — %s" % [meta.get("a", ""), meta.get("n", "")])
	else:
		note("не получился %s" % id)
	_finish_check(sess)

## Синхронизация со всеми доверенными узлами в сети.
func sync_all() -> void:
	for id in peers:
		if app.keys.is_trusted(id):
			connect_to(id)
	_sync_at = Time.get_unix_time_from_system()

## Автосинхронизация телефона со своим компом. Время отмечается, только если комп нашёлся:
## иначе старт до обнаружения компа отложил бы синхронизацию на четверть часа.
func sync_own_pc() -> void:
	var found := false
	for id in peers:
		if level_to(id) == "full" and str(peers[id].role) == "pc":
			found = true
			connect_to(id)
	if found:
		_sync_at = Time.get_unix_time_from_system()

# ---- окно статистики ----

## Открытые окна переживают перезапуск приложения: окно обещано на десять минут.
func open_window(id: String) -> void:
	windows[id] = int(Time.get_unix_time_from_system()) + WINDOW
	var f := FileAccess.open(WINDOWS_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(windows))

func _load_windows() -> void:
	var f := FileAccess.open(WINDOWS_FILE, FileAccess.READ)
	if f == null:
		return
	var parsed = JSON.parse_string(f.get_as_text())
	if parsed is Dictionary:
		for id in parsed:
			if int(parsed[id]) > int(Time.get_unix_time_from_system()):
				windows[id] = int(parsed[id])

func window_left(id: String) -> int:
	return maxi(0, int(windows.get(id, 0) - Time.get_unix_time_from_system()))

# ---- QR-коды ----

func my_lan_ip() -> String:
	if _lan != "":
		return _lan
	for iface in IP.get_local_interfaces():
		for a in iface.get("addresses", []):
			var s := str(a)
			if s.count(".") != 3 or s.begins_with("127."):
				continue
			if _lan == "" or (s.begins_with("192.168.") and not _lan.begins_with("192.168.")):
				_lan = s
	return _lan

func new_qr_nonce() -> String:
	qr_nonce = CryptoBox.random_hex(8)
	return qr_nonce

## Ключ узла для сопряжения: адрес и отпечаток уходят тому, кто сканирует.
func pair_qr_text() -> String:
	return "KRUG1|P|%s|%s|%s|%d|%s|%s" % [app.keys.node_id, app.keys.fingerprint(app.keys.pub_pem), my_lan_ip(), port, app.settings.name_of().replace("|", "/"), new_qr_nonce()]

## Код, открывающий на компе окно статистики на 10 минут.
func sync_qr_text() -> String:
	return "KRUG1|S|%s|%s" % [app.keys.node_id, new_qr_nonce()]

## Снимок с камеры системным ffmpeg, разбор системным zbarimg.
func scan_camera() -> String:
	var dev := str(app.settings.data.get("camera", "/dev/video0"))
	var png := OS.get_user_data_dir().path_join("krug/scan.png")
	DirAccess.make_dir_recursive_absolute(png.get_base_dir())
	if app.library.ffmpeg == "" or OS.execute(app.library.ffmpeg, ["-v", "error", "-f", "v4l2", "-i", dev, "-frames:v", "1", "-y", png], [], true) != 0:
		note("камера %s не отдала кадр" % dev)
		return ""
	var out := []
	if OS.execute("zbarimg", ["--raw", "-q", png], out, true) != 0 or out.is_empty():
		note("в кадре нет кода")
		return ""
	var text := str(out[0]).strip_edges()
	note("отсканировано: %s" % text.left(24) + "…")
	handle_scan(text)
	return text

# ---- обновление скриптов с компа на телефон ----

## Предложение обновления телефону. На компе пакет пересобирается сам, когда изменились исходники:
## после правки кода телефону не нужна новая установка — при следующем сеансе он заберёт обновление.
## При первом запуске исходники считаются тем, из чего собрано само приложение.
func update_offer() -> Dictionary:
	if app.settings.role() != "pc" or update_source == "" or not DirAccess.dir_exists_absolute(update_source):
		return {}
	var stamp := _source_stamp()
	if _update.is_empty():
		# после перезапуска компа пакет не собирается заново: сведения о нём читаются из записи
		_update = _built_update()
	if int(_update.get("stamp", -1)) != stamp or not FileAccess.file_exists(str(_update.get("path", ""))):
		var err := build_update()
		if err != "":
			note("обновление не собралось: %s" % err)
	if _update.is_empty() or not FileAccess.file_exists(str(_update.path)):
		return {}
	return {"t": "update", "v": _update.v, "size": int(_update.size), "sha256": _update.sha, "sig": Marshalls.raw_to_base64(app.keys.sign(("%s|%s" % [_update.sha, _update.v]).to_utf8_buffer()))}

## Время самого свежего файла исходников: по нему видно, что код менялся.
func _source_stamp() -> int:
	var files: Array = []
	_collect(update_source, "app", files)
	var newest := 0
	for rel in files:
		newest = maxi(newest, FileAccess.get_modified_time(update_source.path_join(rel.substr(4))))
	return newest

## Собирает пакет из папки исходников и подписывает ключом этого компа.
## Внутри пакета файлы лежат под префиксом своей версии: обновление не смешивается
## с встроенным кодом и не мешает ему загрузиться, если в обновлении ошибка.
func build_update() -> String:
	if not DirAccess.dir_exists_absolute(update_source):
		return "нет папки исходников: %s" % update_source
	DirAccess.make_dir_recursive_absolute("user://krug/")
	var v := "%s.%s" % [app.VERSION, Time.get_datetime_string_from_system().replace("-", "").replace("T", "").replace(":", "")]
	var prefix := Upd.prefix(v)
	var pack := ZIPPacker.new()
	if pack.open(UPDATE_FILE + ".build") != OK:
		return "не удалось создать пакет"
	var files: Array = []
	_collect(update_source, "app", files)
	for rel in files:
		var data := FileAccess.get_file_as_bytes(update_source.path_join(rel.substr(4)))
		if rel.get_extension() in TEXT:
			# «res://» и «app/» склеены из двух частей: иначе средство разработки само перепишет строку поиска
			data = data.get_string_from_utf8().replace("res:/" + "/app/", prefix + "/app/").to_utf8_buffer()
		# внутри архива пути записываются без res://
		pack.start_file(prefix.substr(6) + "/" + rel)
		pack.write_file(data)
		pack.close_file()
	pack.close()
	_update = {"path": UPDATE_FILE + ".build", "v": v, "size": FileAccess.get_size(UPDATE_FILE + ".build"), "sha": FileAccess.get_sha256(UPDATE_FILE + ".build"), "stamp": _source_stamp()}
	var built := FileAccess.open(UPDATE_BUILT, FileAccess.WRITE)
	if built != null:
		built.store_string(JSON.stringify(_update))
		built.close()
	note("обновление собрано: %s, %d файлов" % [v, files.size()])
	return ""

## Сведения о пакете из прошлого запуска: {path, v, size, sha, stamp}; пусто, если записи нет
## или файл пакета менялся мимо записи. По записи пакет предлагается тем же номером версии.
func _built_update() -> Dictionary:
	var f := FileAccess.open(UPDATE_BUILT, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var d = JSON.parse_string(text) if text.strip_edges() != "" else null
	if not (d is Dictionary):
		return {}
	var path := str(d.get("path", ""))
	if path == "" or not FileAccess.file_exists(path):
		return {}
	if FileAccess.get_size(path) != int(d.get("size", -1)) or FileAccess.get_sha256(path) != str(d.get("sha", "")):
		return {}
	return d

## Рекурсивно собирает код и сцены приложения.
func _collect(dir_path: String, prefix: String, out: Array) -> void:
	for f in DirAccess.get_files_at(dir_path):
		if f.get_extension() in TEXT:
			out.append(prefix + "/" + f)
	for d in DirAccess.get_directories_at(dir_path):
		if not d.begins_with("."):
			_collect(dir_path.path_join(d), prefix + "/" + d, out)

## Что уже стоит на узле: применённое обновление или встроенная версия.
func current_version() -> String:
	return str(app.settings.data.get("update_v", app.VERSION))

## Телефон принимает обновление только от своего компа и только новее.
func _on_update_offer(sess, msg: Dictionary) -> void:
	var v := str(msg.get("v", ""))
	var sha := str(msg.get("sha256", ""))
	var sig: PackedByteArray = Marshalls.base64_to_raw(str(msg.get("sig", "")))
	if sess.remote_role != "pc" or level_to(sess.remote_id) != "full":
		return
	if not app.keys.verify(("%s|%s" % [sha, v]).to_utf8_buffer(), sig, str(app.keys.trusted[sess.remote_id].pub)):
		note("подпись обновления не сошлась")
		return
	if not Upd.newer(v, current_version()):
		return
	sess.offer = {"v": v, "size": int(msg.get("size", 0)), "sha": sha}
	sess.pending_recv += 1
	sess.send({"t": "want_update"})

func _send_update(sess) -> void:
	if _update.is_empty():
		return
	# пока пакет идёт, обмен не считается стоящим без дела
	sess.sending = true
	await sess.send_file(UPDATE_ID, str(_update.path), {})
	sess.sending = false
	_finish_check(sess)

## Проверяет размер и хеш, откладывает до следующего запуска.
func _update_received(sess, ok: bool) -> void:
	var offer: Dictionary = sess.get("offer")
	if ok and not offer.is_empty() and FileAccess.get_size(UPDATE_FILE) == int(offer.size) and FileAccess.get_sha256(UPDATE_FILE) == str(offer.sha):
		var f := FileAccess.open(UPDATE_NOTE, FileAccess.WRITE)
		f.store_string(JSON.stringify({"v": offer.v, "sha": offer.sha, "from": sess.remote_id}))
		f.close()
		sess.send({"t": "update_ok", "v": offer.v})
		note("обновление %s принято, применится при запуске" % offer.v)
		update_ready.emit(str(offer.v))
	else:
		DirAccess.remove_absolute(UPDATE_FILE)
		note("обновление не прошло проверку")
