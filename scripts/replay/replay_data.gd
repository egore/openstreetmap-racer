class_name ReplayData
extends RefCounted

## A recorded run: where the player's car was, how its wheels sat, and which
## traffic cars were around it, sampled SAMPLE_RATE times a second.
##
## Pure data with no scene tree, like KudosTracker, so recording, saving and
## playing back can be unit-tested. The samples live in one packed byte buffer
## (a few dozen bytes per car per sample, about a megabyte for a three-minute
## run) instead of in objects, and playback decodes only the two samples it
## blends:
##
##   player   position f32 x3, rotation s16 x4 (a unit quaternion), steering
##            angle s16, then per wheel the hub's pose relative to the body.
##   traffic  a count, then per car: its slot in the traffic pool, an index into
##            the appearance table, its position relative to the player in
##            centimetres, rotation and a brake-light flag.
##
## Traffic cars are recorded as what was drawn, not as how they drive: a replay
## shows the cars the player saw without simulating anything.

const MAGIC := "ORRP"
const FORMAT_VERSION := 1
const SAMPLE_RATE := 30.0
const WHEELS := 4
## Traffic further than this (m) from the player is left out: it is out of sight
## and, on this scale, would not fit the 16-bit relative coordinates (+-327 m).
const TRAFFIC_RANGE := 250.0
## A car that moved further than this (m) between two samples was recycled onto
## another road rather than driven there, and must not be blended across.
const _MAX_BLEND_JUMP := 12.0

const _POSITION_BYTES := 12
const _QUATERNION_BYTES := 8
const _PLAYER_BYTES := _POSITION_BYTES + _QUATERNION_BYTES + 2 + WHEELS * (6 + _QUATERNION_BYTES)
const _TRAFFIC_BYTES := 1 + 2 + 6 + _QUATERNION_BYTES + 1
const _STEERING_SCALE := 10000.0
const _HUB_SCALE := 1000.0
const _TRAFFIC_SCALE := 100.0
const _COMPONENT_SCALE := 32767.0
const _MAX_SLOT := 255
const _MAX_APPEARANCES := 65535


## The player's car at one instant.
class PlayerState:
	var position := Vector3.ZERO
	var rotation := Quaternion.IDENTITY
	## Front wheel angle (rad).
	var steering: float = 0.0
	## Each hub's pose relative to the body, front left, front right, rear left,
	## rear right.
	var hub_positions := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
	var hub_rotations: Array[Quaternion] = [
		Quaternion.IDENTITY, Quaternion.IDENTITY, Quaternion.IDENTITY, Quaternion.IDENTITY]
	## Set when read back: metres per second, from the neighbouring samples.
	var velocity := Vector3.ZERO


## One traffic car at one instant.
class TrafficState:
	## Which pooled car this is. A slot keeps its car for a while but is reused
	## when the car is recycled, so the appearance is what says what it looks like.
	var slot: int = 0
	var appearance: int = 0
	var position := Vector3.ZERO
	var rotation := Quaternion.IDENTITY
	var braking: bool = false


class Frame:
	var player := PlayerState.new()
	var traffic: Array[TrafficState] = []


## Free-form facts about the run (map, mode, result) kept next to the samples.
var meta: Dictionary = {}

var _bytes := PackedByteArray()
var _size: int = 0
var _offsets := PackedInt32Array()
var _appearance_kinds := PackedInt32Array()
var _appearance_colors := PackedColorArray()
var _appearance_scales := PackedFloat32Array()
var _appearance_lookup: Dictionary = {}


func sample_count() -> int:
	return _offsets.size()


func duration() -> float:
	return maxf(float(sample_count() - 1), 0.0) / SAMPLE_RATE


func is_empty() -> bool:
	return _offsets.is_empty()


## Bytes of sample data held, before compression.
func byte_size() -> int:
	return _size


# ─── Appearances ─────────────────────────────────────────────────────────────

## The index of a vehicle look (kind, paint, size jitter), added on first use.
## Returns -1 when the table is full.
func appearance_index(kind: int, color: Color, scale: float) -> int:
	var key := "%d/%s/%.3f" % [kind, color.to_html(), scale]
	if _appearance_lookup.has(key):
		return _appearance_lookup[key]
	if _appearance_kinds.size() >= _MAX_APPEARANCES:
		return -1
	_appearance_kinds.append(kind)
	_appearance_colors.append(Color.from_string(color.to_html(), color))
	_appearance_scales.append(scale)
	_appearance_lookup[key] = _appearance_kinds.size() - 1
	return _appearance_kinds.size() - 1


func appearance_count() -> int:
	return _appearance_kinds.size()


func appearance_kind(index: int) -> int:
	return _appearance_kinds[index]


func appearance_color(index: int) -> Color:
	return _appearance_colors[index]


func appearance_scale(index: int) -> float:
	return _appearance_scales[index]


# ─── Writing ─────────────────────────────────────────────────────────────────

## Append one sample. Traffic further than TRAFFIC_RANGE from the player, or
## with a slot or appearance that does not fit, is dropped.
func add_sample(frame: Frame) -> void:
	var kept: Array[TrafficState] = []
	for car: TrafficState in frame.traffic:
		if car.slot < 0 or car.slot > _MAX_SLOT or car.appearance < 0 \
				or car.appearance >= _appearance_kinds.size():
			continue
		if car.position.distance_to(frame.player.position) > TRAFFIC_RANGE:
			continue
		kept.append(car)
	kept.sort_custom(func(a: TrafficState, b: TrafficState) -> bool: return a.slot < b.slot)

	var at := _size
	_reserve(_PLAYER_BYTES + 2 + kept.size() * _TRAFFIC_BYTES)
	_offsets.append(at)
	var p := frame.player
	_bytes.encode_float(at, p.position.x)
	_bytes.encode_float(at + 4, p.position.y)
	_bytes.encode_float(at + 8, p.position.z)
	at += _POSITION_BYTES
	at = _encode_quaternion(at, p.rotation)
	_bytes.encode_s16(at, _quantise(p.steering, _STEERING_SCALE))
	at += 2
	for i: int in WHEELS:
		at = _encode_vector(at, p.hub_positions[i], _HUB_SCALE)
		at = _encode_quaternion(at, p.hub_rotations[i])
	_bytes.encode_u16(at, kept.size())
	at += 2
	for car: TrafficState in kept:
		_bytes.encode_u8(at, car.slot)
		_bytes.encode_u16(at + 1, car.appearance)
		at += 3
		at = _encode_vector(at, car.position - p.position, _TRAFFIC_SCALE)
		at = _encode_quaternion(at, car.rotation)
		_bytes.encode_u8(at, 1 if car.braking else 0)
		at += 1
	_size = at


## Trim the buffer to what was written. Call once recording is over.
func seal() -> void:
	_bytes.resize(_size)


func _reserve(extra: int) -> void:
	if _size + extra > _bytes.size():
		_bytes.resize(maxi(_size + extra, _bytes.size() * 2))


func _encode_vector(at: int, v: Vector3, scale: float) -> int:
	_bytes.encode_s16(at, _quantise(v.x, scale))
	_bytes.encode_s16(at + 2, _quantise(v.y, scale))
	_bytes.encode_s16(at + 4, _quantise(v.z, scale))
	return at + 6


func _encode_quaternion(at: int, q: Quaternion) -> int:
	var n := q.normalized()
	_bytes.encode_s16(at, _quantise(n.x, _COMPONENT_SCALE))
	_bytes.encode_s16(at + 2, _quantise(n.y, _COMPONENT_SCALE))
	_bytes.encode_s16(at + 4, _quantise(n.z, _COMPONENT_SCALE))
	_bytes.encode_s16(at + 6, _quantise(n.w, _COMPONENT_SCALE))
	return at + _QUATERNION_BYTES


static func _quantise(value: float, scale: float) -> int:
	return clampi(roundi(value * scale), -32767, 32767)


# ─── Reading ─────────────────────────────────────────────────────────────────

## The run `time` seconds in, blended between the two nearest samples. Null when
## nothing was recorded.
func frame_at(time: float) -> Frame:
	var count := sample_count()
	if count == 0:
		return null
	var position := clampf(time, 0.0, duration()) * SAMPLE_RATE
	var index := mini(floori(position), count - 1)
	var blend := position - float(index)
	var next := mini(index + 1, count - 1)
	var a := sample(index)
	var b := sample(next)

	var out := Frame.new()
	var p := out.player
	p.position = a.player.position.lerp(b.player.position, blend)
	p.rotation = a.player.rotation.slerp(b.player.rotation, blend)
	p.steering = lerpf(a.player.steering, b.player.steering, blend)
	for i: int in WHEELS:
		p.hub_positions[i] = a.player.hub_positions[i].lerp(b.player.hub_positions[i], blend)
		p.hub_rotations[i] = a.player.hub_rotations[i].slerp(b.player.hub_rotations[i], blend)
	# The last sample has nothing after it, so its speed is that of the step into it.
	if next > index:
		p.velocity = (b.player.position - a.player.position) * SAMPLE_RATE
	elif index > 0:
		p.velocity = (a.player.position - sample(index - 1).player.position) * SAMPLE_RATE
	out.traffic = _blend_traffic(a.traffic, b.traffic, blend)
	return out


## Sample `index` exactly as it was recorded. Its player velocity is not stored.
func sample(index: int) -> Frame:
	var at := _offsets[index]
	var frame := Frame.new()
	var p := frame.player
	p.position = Vector3(_bytes.decode_float(at), _bytes.decode_float(at + 4), _bytes.decode_float(at + 8))
	at += _POSITION_BYTES
	p.rotation = _decode_quaternion(at)
	at += _QUATERNION_BYTES
	p.steering = float(_bytes.decode_s16(at)) / _STEERING_SCALE
	at += 2
	for i: int in WHEELS:
		p.hub_positions[i] = _decode_vector(at, _HUB_SCALE)
		at += 6
		p.hub_rotations[i] = _decode_quaternion(at)
		at += _QUATERNION_BYTES
	var count := _bytes.decode_u16(at)
	at += 2
	for _i: int in count:
		var car := TrafficState.new()
		car.slot = _bytes.decode_u8(at)
		car.appearance = _bytes.decode_u16(at + 1)
		at += 3
		car.position = p.position + _decode_vector(at, _TRAFFIC_SCALE)
		at += 6
		car.rotation = _decode_quaternion(at)
		at += _QUATERNION_BYTES
		car.braking = _bytes.decode_u8(at) != 0
		at += 1
		frame.traffic.append(car)
	return frame


func _decode_vector(at: int, scale: float) -> Vector3:
	return Vector3(_bytes.decode_s16(at), _bytes.decode_s16(at + 2), _bytes.decode_s16(at + 4)) / scale


func _decode_quaternion(at: int) -> Quaternion:
	var q := Quaternion(
		float(_bytes.decode_s16(at)), float(_bytes.decode_s16(at + 2)),
		float(_bytes.decode_s16(at + 4)), float(_bytes.decode_s16(at + 6)))
	return q.normalized() if q.length_squared() > 0.0 else Quaternion.IDENTITY


## Cars present in both samples (matched by slot, both lists being in slot order)
## glide between them; one that is only in the first is shown until halfway and
## one only in the second from halfway on, so a car appearing or vanishing
## between two samples pops at most once.
func _blend_traffic(a: Array[TrafficState], b: Array[TrafficState], blend: float) -> Array[TrafficState]:
	var out: Array[TrafficState] = []
	var i := 0
	var j := 0
	while i < a.size() or j < b.size():
		var from: TrafficState = a[i] if i < a.size() else null
		var to: TrafficState = b[j] if j < b.size() else null
		if from != null and to != null and from.slot == to.slot:
			out.append(_blend_car(from, to, blend))
			i += 1
			j += 1
		elif to == null or (from != null and from.slot < to.slot):
			if blend < 0.5:
				out.append(from)
			i += 1
		else:
			if blend >= 0.5:
				out.append(to)
			j += 1
	return out


func _blend_car(from: TrafficState, to: TrafficState, blend: float) -> TrafficState:
	if from.appearance != to.appearance or from.position.distance_to(to.position) > _MAX_BLEND_JUMP:
		return from if blend < 0.5 else to
	var car := TrafficState.new()
	car.slot = from.slot
	car.appearance = from.appearance
	car.position = from.position.lerp(to.position, blend)
	car.rotation = from.rotation.slerp(to.rotation, blend)
	car.braking = from.braking if blend < 0.5 else to.braking
	return car


# ─── Files ───────────────────────────────────────────────────────────────────

## The whole replay as one compressed blob: a header (format, meta, appearances),
## then the samples. An empty replay serialises to a valid blob too.
func to_bytes() -> PackedByteArray:
	var looks: Array = []
	for i: int in _appearance_kinds.size():
		looks.append([_appearance_kinds[i], _appearance_colors[i].to_html(), _appearance_scales[i]])
	var header := JSON.stringify({
		"version": FORMAT_VERSION,
		"rate": SAMPLE_RATE,
		"samples": sample_count(),
		"raw_size": _size,
		"meta": meta,
		"appearances": looks,
	}).to_utf8_buffer()

	var out := PackedByteArray()
	out.append_array(MAGIC.to_ascii_buffer())
	out.resize(MAGIC.length() + 4)
	out.encode_u32(MAGIC.length(), header.size())
	out.append_array(header)
	var samples := _bytes.slice(0, _size)
	out.append_array(samples.compress(FileAccess.COMPRESSION_ZSTD))
	return out


## Read a blob written by to_bytes(). Null when it is not a replay this version
## can play (wrong magic or format, truncated, or inconsistent).
static func from_bytes(blob: PackedByteArray) -> ReplayData:
	var magic_size := MAGIC.length()
	if blob.size() < magic_size + 4 or blob.slice(0, magic_size).get_string_from_ascii() != MAGIC:
		return null
	var header_size := blob.decode_u32(magic_size)
	var body_at := magic_size + 4 + header_size
	if header_size == 0 or body_at > blob.size():
		return null
	var header: Variant = JSON.parse_string(
		blob.slice(magic_size + 4, body_at).get_string_from_utf8())
	if not header is Dictionary:
		return null
	var info: Dictionary = header
	if int(info.get("version", 0)) != FORMAT_VERSION or not is_equal_approx(float(info.get("rate", 0.0)), SAMPLE_RATE):
		return null
	var raw_size := int(info.get("raw_size", -1))
	var samples := int(info.get("samples", -1))
	if raw_size < 0 or samples < 0:
		return null

	var data := ReplayData.new()
	data.meta = info.get("meta", {})
	for look: Variant in info.get("appearances", []):
		if not look is Array or (look as Array).size() != 3:
			return null
		data.appearance_index(int(look[0]), Color.from_string(String(look[1]), Color.WHITE), float(look[2]))
	var packed := blob.slice(body_at)
	data._bytes = packed.decompress(raw_size, FileAccess.COMPRESSION_ZSTD) if raw_size > 0 \
		else PackedByteArray()
	if data._bytes.size() != raw_size:
		return null
	data._size = raw_size
	return data if data._index_samples(samples) else null


## Rebuild the sample offsets from the byte stream; false when it does not hold
## exactly `expected` whole samples.
func _index_samples(expected: int) -> bool:
	var at := 0
	_offsets = PackedInt32Array()
	while at < _size:
		if at + _PLAYER_BYTES + 2 > _size:
			return false
		_offsets.append(at)
		var count := _bytes.decode_u16(at + _PLAYER_BYTES)
		at += _PLAYER_BYTES + 2 + count * _TRAFFIC_BYTES
	return at == _size and _offsets.size() == expected
