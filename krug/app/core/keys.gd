# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Ключи узла и доверенные узлы. Доверие нетранзитивно.

var crypto: Crypto
var key: CryptoKey
var pub_pem := ""
var node_id := ""
var trusted: Dictionary = {}    # id -> {pub, name, role, via, since}
var _dir := "user://krug/"

func setup(dir_path: String) -> void:
	_dir = dir_path
	crypto = Crypto.new()
	key = CryptoKey.new()
	var path := dir_path + "key.pem"
	if not (FileAccess.file_exists(path) and key.load(path) == OK):
		key = crypto.generate_rsa(2048)
		key.save(path)
	pub_pem = key.save_to_string(true)
	node_id = fingerprint(pub_pem).substr(0, 8)
	trusted = {}
	var f := FileAccess.open(dir_path + "trusted.json", FileAccess.READ)
	if f != null:
		var parsed = JSON.parse_string(f.get_as_text())
		if parsed is Dictionary:
			trusted = parsed

## Записывает доверие: кому, с каким уровнем, кто поручился. Пустой via — личное сопряжение.
## Уровни: full — свой узел, peer — обмен музыкой, export — только забирает музыку.
## single: телефон служит одному компу, прежний комп становится ровней.
func trust(pem: String, who: String, role_name: String, level: String, via: String = "", single := false) -> String:
	var id := fingerprint(pem).substr(0, 8)
	if single:
		for other in trusted:
			if other != id and str(trusted[other].role) == "pc" and str(trusted[other].get("level", "full")) == "full":
				trusted[other].level = "peer"
	trusted[id] = {"pub": pem, "name": who, "role": role_name, "level": level, "via": via, "since": int(Time.get_unix_time_from_system())}
	var f := FileAccess.open(_dir + "trusted.json", FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(trusted, "\t"))
	return id

func is_trusted(id: String) -> bool:
	return trusted.has(id)

## Тот ли это ключ: сверяется отпечаток, а не текст PEM — переводы строк у разных библиотек отличаются.
func matches(id: String, pem: String) -> bool:
	return pem != "" and trusted.has(id) and fingerprint(str(trusted[id].pub)) == fingerprint(pem)

func public_key_of(id: String) -> CryptoKey:
	if not trusted.has(id):
		return null
	var k := CryptoKey.new()
	if k.load_from_string(str(trusted[id].pub), true) != OK:
		return null
	return k

func fingerprint(pem: String) -> String:
	var b64 := ""
	for line in pem.split("\n"):
		if not line.begins_with("-----"):
			b64 += line.strip_edges()
	return sha256(Marshalls.base64_to_raw(b64)).hex_encode()

func sign(payload: PackedByteArray) -> PackedByteArray:
	return crypto.sign(HashingContext.HASH_SHA256, sha256(payload), key)

func verify(payload: PackedByteArray, sig: PackedByteArray, pem: String) -> bool:
	var k := CryptoKey.new()
	if k.load_from_string(pem, true) != OK:
		return false
	return crypto.verify(HashingContext.HASH_SHA256, sha256(payload), sig, k)

func sha256(data: PackedByteArray) -> PackedByteArray:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(data)
	return ctx.finish()
