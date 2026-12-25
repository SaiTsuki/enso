# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
extends RefCounted
## Шифрование канала: AES-256-CBC и HMAC-SHA256 средствами движка, без библиотек.

const SHA := HashingContext.HASH_SHA256

static func sha256(data: PackedByteArray) -> PackedByteArray:
	var ctx := HashingContext.new()
	ctx.start(SHA)
	ctx.update(data)
	return ctx.finish()

static func hmac(key: PackedByteArray, msg: PackedByteArray) -> PackedByteArray:
	return Crypto.new().hmac_digest(SHA, key, msg)

static func random_hex(n: int) -> String:
	return Crypto.new().generate_random_bytes(n).hex_encode()

static func random_bytes(n: int) -> PackedByteArray:
	return Crypto.new().generate_random_bytes(n)

static func equal(a: PackedByteArray, b: PackedByteArray) -> bool:
	return Crypto.new().constant_time_compare(a, b)

## Два ключа из секрета: шифрование и имитовставка.
static func derive(secret: PackedByteArray) -> Dictionary:
	return {
		"enc": sha256(secret + "enc".to_utf8_buffer()),
		"mac": sha256(secret + "mac".to_utf8_buffer()),
	}

## Кадр: номер | iv | имитовставка | шифртекст. Порядок байт сетевой.
static func seal(seq: int, keys: Dictionary, plain: PackedByteArray) -> PackedByteArray:
	var iv: PackedByteArray = Crypto.new().generate_random_bytes(16)
	var pad := 16 - (plain.size() % 16)
	var body := plain.duplicate()
	for _i in pad:
		body.append(pad)
	var ctx := AESContext.new()
	ctx.start(AESContext.MODE_CBC_ENCRYPT, keys.enc, iv)
	var ct: PackedByteArray = ctx.update(body)
	ctx.finish()
	var head := PackedByteArray()
	head.resize(4)
	head.encode_u32(0, seq)
	head.append_array(iv)
	head.append_array(hmac(keys.mac, head + ct))
	head.append_array(ct)
	return head

## Расшифровывает кадр; пустой результат значит подделку или сбой.
static func open(frame: PackedByteArray, seq: int, keys: Dictionary) -> PackedByteArray:
	if frame.size() < 68 or frame.decode_u32(0) != seq:
		return PackedByteArray()
	var iv := frame.slice(4, 20)
	var mac := frame.slice(20, 52)
	var ct := frame.slice(52)
	if ct.size() % 16 != 0 or not equal(mac, hmac(keys.mac, frame.slice(0, 20) + ct)):
		return PackedByteArray()
	var ctx := AESContext.new()
	if ctx.start(AESContext.MODE_CBC_DECRYPT, keys.enc, iv) != OK:
		return PackedByteArray()
	var pt: PackedByteArray = ctx.update(ct)
	ctx.finish()
	var pad := pt[pt.size() - 1]
	if pad < 1 or pad > 16 or pad > pt.size():
		return PackedByteArray()
	return pt.slice(0, pt.size() - pad)
