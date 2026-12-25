# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Сеанс связи с одним узлом: рукопожатие, шифрованные кадры, передача файлов.
## Приём идёт в главном потоке, отправка — в рабочем: запись в сокет блокирует,
## и уснувший напарник не должен замораживать интерфейс.

signal message(msg: Dictionary, sess)
signal ready(sess)
signal closed(sess, reason: String)
signal chunk_in(sess, id: String, got: int, size: int)

const CryptoBox = preload("res://app/core/crypto.gd")

const CHUNK := 192 * 1024
const BURST := 4                           # кусков между подтверждениями
const WINDOW := 24                         # максимум кусков в полёте
const MAX_FRAME := 2 * 1024 * 1024
const RX_LIMIT := WINDOW * CHUNK + MAX_FRAME   # максимум неразобранных байтов в приёме
const HANDSHAKE_MS := 20000
const STALL_MS := 60000                    # столько молчания значит, что напарник уснул

var net
var peer: StreamPeerTCP
var is_server := false
var mode := "sync"                         # sync | pair
var remote_id := ""
var expected_fp := ""                      # отпечаток из QR-кода
var pair_qr := ""                          # nonce чужого QR-кода
var pair_pub := ""                         # ключ просителя доверия
var offer := {}                            # предложенное обновление
var remote_name := ""
var remote_role := ""
var remote_version := ""                # версия приложения на той стороне (из приветствия)
var secure := false
var dead := false
var reason := ""
var rx := PackedByteArray()
var _rx_at := 0                            # сколько байтов в начале rx уже разобрано
var seq_out := 1
var seq_in := 1
var sent := 0
var got := 0
var sending := false
var pending_send := 0
var pending_recv := 0
var finished := false                      # завершение сеанса уже отмечено
var quiet_since := 0                       # с каких тиков обмен стоит без дела; 0 — дело есть
var catalog_done := false
var queue_ids: Array = []                # файлы, которые просят, пока идёт отправка
var want_accept: Array = []              # форматы, которые играют на той стороне
var stats_wait := 0                      # с какой миллисекунды ждём общий мердж (0 — не ждём)
var ack_id := ""                         # файл, по которому пришло подтверждение
var ack_n := 0                             # кусков подтверждено
var _keys := {}
var _nc := ""
var _ns := ""
var _helloed := false
var _born := 0
var _last_rx := 0
var _stalled := false
var _rx_files := {}
var _mu := Mutex.new()
var _sem := Semaphore.new()
var _queue: Array = []
var _busy := false                     # поток внутри записи — его нельзя ждать
var _flush := false                    # после закрытия дослать сообщения из очереди
var _wait_file := ""                   # файл, у которого ждут подтверждения кусков
var _wait_chunks := 0                  # сколько кусков в нём отправлено
var _tx: Thread

func begin_client(h: String, p: int, m: String) -> void:
	is_server = false
	mode = m
	peer = StreamPeerTCP.new()
	_born = Time.get_ticks_msec()
	_last_rx = _born
	peer.connect_to_host(h, p)
	_start_tx()

func begin_server(tcp: StreamPeerTCP) -> void:
	is_server = true
	peer = tcp
	_born = Time.get_ticks_msec()
	_last_rx = _born
	_start_tx()

func _start_tx() -> void:
	_tx = Thread.new()
	_tx.start(_tx_loop)

func poll() -> void:
	if dead:
		return
	if _stalled:
		drop("напарник перестал принимать")
		return
	var now := Time.get_ticks_msec()
	if not _rx_files.is_empty() and now - _last_rx > STALL_MS:
		drop("передача оборвалась")
		return
	peer.poll()
	var st := peer.get_status()
	if st == StreamPeerTCP.STATUS_ERROR or st == StreamPeerTCP.STATUS_NONE:
		drop("узел недоступен")
		return
	if st != StreamPeerTCP.STATUS_CONNECTED:
		return
	if not _helloed:
		_helloed = true
		_greet()
	var avail := peer.get_available_bytes()
	var unparsed := rx.size() - _rx_at
	if avail > 0 and unparsed < RX_LIMIT:
		# читаем не больше свободного места: если разбор не успевает, напарника притормозит сам TCP
		var got_data: Array = peer.get_data(mini(avail, RX_LIMIT - unparsed))
		if got_data.size() < 2 or int(got_data[0]) != OK:
			drop("ошибка чтения")
			return
		rx.append_array(got_data[1])
		_last_rx = now
	if secure:
		_pump_frames()
	else:
		_pump_lines()

## Первое сообщение: приветствие для сеанса или подписанная заявка на доверие.
func _greet() -> void:
	_nc = CryptoBox.random_hex(16)
	var me := {"t": "hello", "id": net.app.keys.node_id, "name": net.app.settings.name_of(), "role": net.app.settings.role(), "ver": net.current_version(), "pub": net.app.keys.pub_pem, "nc": _nc}
	if mode == "pair":
		var ts := int(Time.get_unix_time_from_system())
		me["t"] = "pair"
		me["ts"] = ts
		me["to"] = remote_id
		me["qr"] = pair_qr
		me["sig"] = Marshalls.raw_to_base64(net.app.keys.sign(("%s|%d|%s" % [_nc, ts, remote_id]).to_utf8_buffer()))
	send(me)

## Открытые строки читаются только до рукопожатия: дальше поток состоит из кадров.
func _pump_lines() -> void:
	while not dead and not secure:
		var nl := rx.find(10)
		if nl < 0:
			return
		var line := rx.slice(0, nl)
		rx = rx.slice(nl + 1)
		var parsed = JSON.parse_string(line.get_string_from_utf8())
		if parsed is Dictionary:
			_plain_msg(parsed)

## Разбирает кадры из буфера: не дольше 4 миллисекунд за кадр отрисовки, чтобы интерфейс не замирал.
func _pump_frames() -> void:
	var started := Time.get_ticks_usec()
	var budget := 8
	while budget > 0 and rx.size() - _rx_at >= 4 and not dead:
		var len := rx.decode_u32(_rx_at)
		if len < 68 or len > MAX_FRAME:
			drop("испорченный кадр")
			return
		if rx.size() - _rx_at < 4 + len:
			break
		var plain := CryptoBox.open(rx.slice(_rx_at + 4, _rx_at + 4 + len), seq_in, _keys)
		if plain.is_empty():
			drop("имитовставка не сошлась")
			return
		_rx_at += 4 + len
		seq_in += 1
		if plain[0] == 0:
			var parsed = JSON.parse_string(plain.slice(1).get_string_from_utf8())
			if parsed is Dictionary:
				_control(parsed)
		else:
			# кусок файла: 24 байта хеша идентификатора, 4 байта номера, данные
			_chunk(plain.slice(29), plain.slice(1, 29))
		if dead:
			return
		budget -= 1
		if budget == 0 and Time.get_ticks_usec() - started < 4000:
			budget = 8
	# разобранное начало выбрасывается одним копированием, а не по куску на кадр
	if _rx_at > 0:
		rx = rx.slice(_rx_at)
		_rx_at = 0

## Служебные сообщения сеанс обрабатывает сам, остальное уходит приложению.
func _control(msg: Dictionary) -> void:
	match str(msg.get("t", "")):
		"ack":
			_last_rx = Time.get_ticks_msec()
			ack_id = str(msg.get("id", ""))
			ack_n = int(msg.get("n", 0))
		"begin":
			_begin(msg)
		"end":
			_end(msg)
		_:
			message.emit(msg, self)

# ---- отправка: очередь и рабочий поток ----

## Ставит сообщение в очередь — впереди ожидающих файлов, но не обгоняя другие сообщения:
## ответ статистики или подтверждение не должны ждать, пока уйдёт весь список треков.
## Режим шифрования фиксируется в момент вызова.
func send(msg: Dictionary) -> void:
	if dead:
		return
	var body := JSON.stringify(msg).to_utf8_buffer()
	if secure:
		_enqueue({"kind": "frame", "body": body}, true)
	else:
		_enqueue({"kind": "raw", "body": body + "\n".to_utf8_buffer()}, true)

## Ставит файл в очередь; ложь значит, что сеанс уже закрыт.
func send_file(id: String, path: String, meta: Dictionary) -> bool:
	if dead:
		return false
	_enqueue({"kind": "file", "id": id, "path": path, "meta": meta, "ext": path.get_extension().to_lower()})
	return true

func _enqueue(item: Dictionary, front := false) -> void:
	_mu.lock()
	if front:
		var at := _queue.size()
		for i in _queue.size():
			if _queue[i].kind == "file":
				at = i
				break
		_queue.insert(at, item)
	else:
		_queue.append(item)
	_mu.unlock()
	_sem.post()

func _tx_loop() -> void:
	while true:
		_sem.wait()
		while true:
			_mu.lock()
			var empty := _queue.is_empty()
			var item: Dictionary = {} if empty else _queue.pop_front()
			if not empty:
				_busy = true
			_mu.unlock()
			if empty:
				break
			var sent_ok := _tx_item(item)
			_mu.lock()
			_busy = false
			_mu.unlock()
			if not sent_ok:
				return
		if dead:
			return

func _tx_item(item: Dictionary) -> bool:
	# после закрытия досылаются только сообщения: файл обрывает поток сразу
	if dead and (item.kind == "file" or not _flush):
		return false
	if item.kind == "file":
		return _tx_file(item)
	if item.kind == "raw":
		return _put(item.body)
	return _put(_framed(PackedByteArray([0]) + item.body))

func _framed(plain: PackedByteArray) -> PackedByteArray:
	var frame := CryptoBox.seal(seq_out, _keys, plain)
	seq_out += 1
	var head := PackedByteArray()
	head.resize(4)
	head.encode_u32(0, frame.size())
	return head + frame

## Единственное место записи в сокет. Блокирует, пока напарник не прочитает.
## Проверка закрытия — на вызывающей стороне: при закрытии сообщения ещё досылаются.
func _put(wire: PackedByteArray) -> bool:
	var ok := peer.put_data(wire) == OK
	sent += wire.size()
	return ok

func _tx_file(job: Dictionary) -> bool:
	var path := str(job.path)
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return _tx_item({"kind": "frame", "body": JSON.stringify({"t": "fail", "id": job.id}).to_utf8_buffer()})
	var hash: PackedByteArray = net.hash_of(str(job.id)).to_utf8_buffer()
	var hash_str := hash.get_string_from_utf8()
	var size := f.get_length()
	if not _wait_acked():
		return false
	if not _tx_item({"kind": "frame", "body": JSON.stringify({"t": "begin", "id": job.id, "size": size, "ext": job.ext, "sha256": FileAccess.get_sha256(path), "meta": job.meta}).to_utf8_buffer()}):
		return false
	var index := 0
	var last_progress := Time.get_ticks_msec()
	while not dead:
		var data := f.get_buffer(CHUNK)
		if data.is_empty():
			break
		# окно передачи: не отправлять больше WINDOW кусков без подтверждения
		while not dead and index - _acked(hash_str) >= WINDOW:
			OS.delay_msec(20)
			if Time.get_ticks_msec() - last_progress > STALL_MS:
				_stalled = true
				return false
			if _acked(hash_str) >= index:
				last_progress = Time.get_ticks_msec()
		if dead:
			break
		if not _put(_framed(PackedByteArray([1]) + hash + _u32(index) + data)):
			return false
		index += 1
	if dead:
		return false
	_wait_file = hash_str
	_wait_chunks = index
	return _tx_item({"kind": "frame", "body": JSON.stringify({"t": "end", "id": job.id}).to_utf8_buffer()})

## Перед новым файлом ждёт подтверждения всех кусков предыдущего: окно передачи
## не копится между файлами. Последнее подтверждение приходит вместе с обработкой «end».
func _wait_acked() -> bool:
	if _wait_file == "":
		return not dead
	var since := Time.get_ticks_msec()
	while not dead and _acked(_wait_file) < _wait_chunks:
		OS.delay_msec(20)
		if Time.get_ticks_msec() - since > STALL_MS:
			_stalled = true
			return false
	_wait_file = ""
	return not dead

## Подтверждение учитывается только по тому файлу, который отправляется.
func _acked(hash_str: String) -> int:
	return ack_n if ack_id == hash_str else 0

func _u32(v: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(4)
	b.encode_u32(0, v)
	return b

# ---- приём файла ----

func _begin(msg: Dictionary) -> void:
	var id := str(msg.get("id", ""))
	var tmp: String = net.incoming_path(id)
	DirAccess.make_dir_recursive_absolute(tmp.get_base_dir())
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		send({"t": "got", "id": id, "ok": false})
		return
	_rx_files[net.hash_of(id)] = {"f": f, "tmp": tmp, "size": int(msg.get("size", 0)), "sha": str(msg.get("sha256", "")), "got": 0, "index": 0, "since": 0, "meta": msg.get("meta", {}), "ext": str(msg.get("ext", "ogg"))}

func _chunk(data: PackedByteArray, header: PackedByteArray) -> void:
	var h: String = header.slice(0, 24).get_string_from_utf8()
	var st: Dictionary = _rx_files.get(h, {})
	if st.is_empty() or int(header.decode_u32(24)) != int(st.index):
		return
	var f: FileAccess = st.f
	f.store_buffer(data)
	st.got = int(st.got) + data.size()
	st.index = int(st.index) + 1
	st.since = int(st.since) + 1
	got += data.size()
	if int(st.since) >= BURST:
		st.since = 0
		send({"t": "ack", "id": h, "n": int(st.index)})
	chunk_in.emit(self, h, int(st.got), int(st.size))

func _end(msg: Dictionary) -> void:
	var id := str(msg.get("id", ""))
	var key: String = net.hash_of(id)
	var st: Dictionary = _rx_files.get(key, {})
	if st.is_empty():
		send({"t": "got", "id": id, "ok": false})
		return
	st.f.close()
	_rx_files.erase(key)
	send({"t": "ack", "id": key, "n": int(st.index)})
	var ok := int(st.got) == int(st.size) and FileAccess.file_exists(str(st.tmp))
	if ok and str(st.sha) != "":
		ok = FileAccess.get_sha256(str(st.tmp)) == str(st.sha)
	var final := ""
	if ok:
		final = net.place_file(self, id, str(st.tmp), st.meta, str(st.ext))
		ok = final != ""
	if not ok and FileAccess.file_exists(str(st.tmp)):
		DirAccess.remove_absolute(str(st.tmp))
	send({"t": "got", "id": id, "ok": ok, "size": int(st.got)})
	net.file_received(self, id, ok, final, st.meta)

## Закрывает сеанс. Короткие сообщения, поставленные перед закрытием (ответ сопряжения,
## отказ, прощание), поток успевает дослать; передача файла обрывается.
## Главный поток не ждёт поток, ушедший в запись: уснувший напарник не заморозит приложение.
func drop(why: String) -> void:
	_mu.lock()
	if dead:
		_mu.unlock()
		return
	_flush = true
	dead = true
	var busy := _busy
	_mu.unlock()
	reason = why
	for key in _rx_files:
		_rx_files[key].f.close()
	_rx_files = {}
	rx = PackedByteArray()
	_rx_at = 0
	_sem.post()
	if _tx != null and not busy:
		_tx.wait_to_finish()
		peer.disconnect_from_host()
	elif _tx != null:
		net.keep_until_sent(self)
	closed.emit(self, why)

## Объект уходит (собрали новое приложение): поток отправки останавливается вместе с ним.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _tx != null:
		_mu.lock()
		_flush = false
		dead = true
		_mu.unlock()
		_sem.post()
		if _tx.is_started():
			_tx.wait_to_finish()

# ---- рукопожатие ----

## Сервер: проверяет ключ просителя и доверие, задаёт секрет сеанса.
func _on_hello(msg: Dictionary) -> void:
	_nc = str(msg.get("nc", ""))
	var id := str(msg.get("id", ""))
	var pem := str(msg.get("pub", ""))
	var why := ""
	if id == "" or net.app.keys.fingerprint(pem).substr(0, 8) != id:
		why = "чужой ключ"
	elif not net.accepts(id) or not net.app.keys.matches(id, pem):
		why = "нет доверия"
	if why != "":
		send({"t": "refused", "reason": why})
		drop("отказано: " + why)
		return
	var pub := CryptoKey.new()
	if pub.load_from_string(pem, true) != OK:
		drop("ключ не читается")
		return
	var secret := CryptoBox.random_bytes(32)
	_ns = CryptoBox.random_hex(16)
	var ek := Marshalls.raw_to_base64(Crypto.new().encrypt(pub, secret))
	var sig := Marshalls.raw_to_base64(net.app.keys.sign((_nc + _ns + ek).to_utf8_buffer()))
	remote_id = id
	remote_name = str(msg.get("name", ""))
	remote_role = str(msg.get("role", ""))
	remote_version = str(msg.get("ver", ""))
	send({"t": "welcome", "v": 1, "id": net.app.keys.node_id, "name": net.app.settings.name_of(), "role": net.app.settings.role(), "ver": net.current_version(), "pub": net.app.keys.pub_pem, "ns": _ns, "ek": ek, "sig": sig})
	_keys = CryptoBox.derive(secret)
	secure = true
	ready.emit(self)

## Клиент: сверяет сервер с доверенным узлом, проверяет подпись, получает секрет.
func _on_welcome(msg: Dictionary) -> void:
	var id := str(msg.get("id", ""))
	var pem := str(msg.get("pub", ""))
	if id != remote_id or net.app.keys.fingerprint(pem).substr(0, 8) != id:
		drop("ответил не тот узел")
		return
	if not net.accepts(id) or not net.app.keys.matches(id, pem):
		drop("узлу нет доверия")
		return
	var ek := str(msg.get("ek", ""))
	var sig: PackedByteArray = Marshalls.base64_to_raw(str(msg.get("sig", "")))
	if not net.app.keys.verify((_nc + str(msg.get("ns", "")) + ek).to_utf8_buffer(), sig, pem):
		drop("подпись не сошлась")
		return
	var secret: PackedByteArray = Crypto.new().decrypt(net.app.keys.key, Marshalls.base64_to_raw(ek))
	if secret.size() != 32:
		drop("секрет сеанса не расшифровался")
		return
	remote_name = str(msg.get("name", ""))
	remote_role = str(msg.get("role", ""))
	remote_version = str(msg.get("ver", ""))
	_keys = CryptoBox.derive(secret)
	secure = true
	ready.emit(self)

# ---- сопряжение до доверия: сообщения подписаны ключами узлов ----

func _on_pair(msg: Dictionary) -> void:
	mode = "pair"
	_nc = str(msg.get("nc", ""))
	var id := str(msg.get("id", ""))
	var pem := str(msg.get("pub", ""))
	var ts := int(msg.get("ts", 0))
	var ok: bool = id != "" and net.app.keys.fingerprint(pem).substr(0, 8) == id
	if ok:
		ok = absi(ts - int(Time.get_unix_time_from_system())) < 600 and str(msg.get("to", "")) == net.app.keys.node_id
	if ok:
		var sig: PackedByteArray = Marshalls.base64_to_raw(str(msg.get("sig", "")))
		ok = net.app.keys.verify(("%s|%d|%s" % [msg.get("nc", ""), ts, msg.get("to", "")]).to_utf8_buffer(), sig, pem)
	if not ok:
		send({"t": "pair_no"})
		drop("заявка не подтвердилась")
		return
	remote_id = id
	remote_name = str(msg.get("name", ""))
	remote_role = str(msg.get("role", ""))
	pair_pub = pem
	if remote_role == "pc" and net.app.settings.role() == "pc":
		send({"t": "pair_no"})
		drop("компы друг другу не доверяют")
		return
	net.pair_incoming(self, msg)

func _on_pair_ok(msg: Dictionary) -> void:
	var pem := str(msg.get("pub", ""))
	if net.app.keys.fingerprint(pem).substr(0, 8) != remote_id:
		drop("ответил не тот узел")
		return
	if expected_fp != "" and net.app.keys.fingerprint(pem) != expected_fp:
		drop("отпечаток не совпал с QR")
		return
	var sig: PackedByteArray = Marshalls.base64_to_raw(str(msg.get("sig", "")))
	if not net.app.keys.verify((_nc + str(msg.get("ns", ""))).to_utf8_buffer(), sig, pem):
		drop("подпись не сошлась")
		return
	remote_name = str(msg.get("name", ""))
	remote_role = str(msg.get("role", ""))
	net.pair_result(self, true, pem, str(msg.get("level", "peer")))
	drop("сопряжение завершено")

func _plain_msg(msg: Dictionary) -> void:
	match str(msg.get("t", "")):
		"hello":
			if is_server:
				_on_hello(msg)
		"welcome":
			if not is_server:
				_on_welcome(msg)
		"refused":
			drop("отказ: %s" % str(msg.get("reason", "")))
		"pair":
			if is_server:
				_on_pair(msg)
		"pair_ok":
			if not is_server:
				_on_pair_ok(msg)
		"pair_no":
			if not is_server:
				net.pair_result(self, false)
				drop("в доверии отказано")
		_:
			message.emit(msg, self)
