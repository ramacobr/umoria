# SPDX-License-Identifier: GPL-3.0-or-later
#
# Procedural pixel art for the 2.5D view: every texture and tileset is built
# at start-up from tiny pixel strings (art_data.gd) and simple noise, so the
# project ships no binary assets and stays GPL friendly.
extends RefCounted

const Data = preload("res://scripts/art_data.gd")

const TILE := 8
const WALL_H := 12 # 8px top face + 4px front face

# Tile alternatives used for lighting on the map layers
const ALT_TORCH := 0      # lit by the player's torch (the torch mask brightens it)
const ALT_LIT_ROOM := 1   # permanently lit room
const ALT_REMEMBERED := 2 # known but not currently visible

const WALL_SYMBOLS := "#%*123456"
const FLOOR_VARIANTS := 4
const WALL_VARIANTS := 4

static var font_texture: ImageTexture
static var floor_tileset: TileSet
static var wall_tileset: TileSet
static var object_tileset: TileSet
static var object_coords := {} # symbol -> Vector2i in the object atlas
static var wall_rows := {}     # wall symbol -> atlas row
static var shadow_texture: ImageTexture
static var pixel_texture: ImageTexture
static var _entity_cache := {}


static func init() -> void:
	font_texture = _make_font_texture()
	floor_tileset = _make_floor_tileset()
	wall_tileset = _make_wall_tileset()
	object_tileset = _make_object_tileset()
	shadow_texture = _texture_from_rows([".DDDDDD.", "DDDDDDDD", ".DDDDDD."], {"D": Color(0, 0, 0, 0.45)})
	pixel_texture = _solid_texture(1, 1, Color.WHITE)


# --- helpers -------------------------------------------------------------------

static func hash2(x: int, y: int) -> int:
	var h := (x * 374761393 + y * 668265263) & 0x7fffffff
	h = ((h ^ (h >> 13)) * 1274126177) & 0x7fffffff
	return h ^ (h >> 16)


static func _solid_texture(w: int, h: int, color: Color) -> ImageTexture:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(color)
	return ImageTexture.create_from_image(img)


static func _palette_color(key: String, extra: Dictionary) -> Color:
	if extra.has(key):
		return extra[key]
	if Data.PALETTE.has(key):
		return Data.PALETTE[key]
	return Color.MAGENTA


static func _blit_rows(img: Image, rows: Array, ox: int, oy: int, extra := {}) -> void:
	for y in rows.size():
		var row: String = rows[y]
		for x in row.length():
			var key := row[x]
			if key == ".":
				continue
			img.set_pixel(ox + x, oy + y, _palette_color(key, extra))


static func _texture_from_rows(rows: Array, extra := {}) -> ImageTexture:
	var img := Image.create(rows[0].length(), rows.size(), false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	_blit_rows(img, rows, 0, 0, extra)
	return ImageTexture.create_from_image(img)


static func _new_tileset() -> TileSet:
	var ts := TileSet.new()
	ts.tile_size = Vector2i(TILE, TILE)
	return ts


# Adds lit-room and remembered alternatives to every tile of a source.
static func _add_light_alternatives(source: TileSetAtlasSource, coords: Vector2i, origin: Vector2i, lit: Color, dim: Color) -> void:
	source.get_tile_data(coords, 0).texture_origin = origin
	var a1 := source.create_alternative_tile(coords, ALT_LIT_ROOM)
	source.get_tile_data(coords, a1).modulate = lit
	source.get_tile_data(coords, a1).texture_origin = origin
	var a2 := source.create_alternative_tile(coords, ALT_REMEMBERED)
	source.get_tile_data(coords, a2).modulate = dim
	source.get_tile_data(coords, a2).texture_origin = origin


# --- font ------------------------------------------------------------------------

static func _make_font_texture() -> ImageTexture:
	var img := Image.create(95 * 8, 8, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for i in 95:
		var glyph: Array = Data.GLYPHS[i]
		for y in 8:
			for x in 8:
				if (int(glyph[y]) >> x) & 1:
					img.set_pixel(i * 8 + x, y, Color.WHITE)
	return ImageTexture.create_from_image(img)


static func glyph_rect(code: int) -> Rect2:
	return Rect2((clampi(code, 32, 126) - 32) * 8, 0, 8, 8)


# --- floor -----------------------------------------------------------------------

static func _make_floor_tileset() -> TileSet:
	var img := Image.create(TILE * FLOOR_VARIANTS, TILE, false, Image.FORMAT_RGBA8)
	var base := Color(0.20, 0.18, 0.25)
	for v in FLOOR_VARIANTS:
		for y in TILE:
			for x in TILE:
				var h := hash2(x + v * 31, y + v * 7)
				var c := base.lightened(float(h % 3) * 0.035)
				if h % 23 == 0:
					c = base.lightened(0.22) # pebble
				if x == TILE - 1 or y == TILE - 1:
					c = base.darkened(0.25) # flagstone seam
				img.set_pixel(v * TILE + x, y, c)

	var source := TileSetAtlasSource.new()
	source.texture = ImageTexture.create_from_image(img)
	source.texture_region_size = Vector2i(TILE, TILE)
	var ts := _new_tileset()
	ts.add_source(source, 0)
	for v in FLOOR_VARIANTS:
		var coords := Vector2i(v, 0)
		source.create_tile(coords)
		_add_light_alternatives(source, coords, Vector2i.ZERO, Color(2.1, 2.0, 1.8), Color(0.8, 0.8, 1.0))
	return ts


static func floor_coords(x: int, y: int) -> Vector2i:
	return Vector2i(hash2(x, y) % FLOOR_VARIANTS, 0)


# --- walls (2.5D: top face + front face) -------------------------------------------

static func _paint_wall(img: Image, ox: int, oy: int, v: int, top: Color, face: Color, gold: bool) -> void:
	# top face, rows 0..7
	for y in TILE:
		for x in TILE:
			var h := hash2(x + v * 13 + ox, y + v * 5)
			var c := top.lightened(float(h % 3) * 0.04)
			if h % 13 == 0:
				c = top.darkened(0.18) # crack
			if y == 0:
				c = top.lightened(0.30) # rim highlight
			elif y == TILE - 1:
				c = top.darkened(0.12)
			if gold and h % 9 == 0 and y > 0:
				c = Color(0.96, 0.82, 0.25)
			img.set_pixel(ox + x, oy + y, c)
	# front face, rows 8..11: staggered bricks with an ambient occlusion line
	var mortar := face.darkened(0.45)
	for y in range(TILE, WALL_H):
		var fy := y - TILE
		for x in TILE:
			var c := face
			var shift := (v * 3 + (2 if fy >= 2 else 0)) % 4
			if fy == 0 or (x + shift) % 4 == 0:
				c = mortar
			elif fy == WALL_H - TILE - 1:
				c = face.darkened(0.25)
			img.set_pixel(ox + x, oy + y, c)


static func _paint_store(img: Image, ox: int, oy: int, roof: Color) -> void:
	for y in TILE:
		for x in TILE:
			var c := roof.lightened(0.15) if (x + y) % 3 == 0 else roof
			if y == 0:
				c = roof.lightened(0.35)
			if y == TILE - 1:
				c = roof.darkened(0.3)
			img.set_pixel(ox + x, oy + y, c)
	var wall := Color(0.78, 0.74, 0.66)
	var door := Color(0.43, 0.27, 0.14)
	for y in range(TILE, WALL_H):
		for x in TILE:
			var c := wall
			if x >= 3 and x <= 4:
				c = door
			if y == TILE:
				c = wall.darkened(0.35)
			img.set_pixel(ox + x, oy + y, c)
	img.set_pixel(ox + 4, oy + TILE + 2, Color(0.96, 0.82, 0.25)) # door knob


static func _make_wall_tileset() -> TileSet:
	var kinds := [
		["#", Color(0.46, 0.45, 0.52), Color(0.34, 0.32, 0.40), false],
		["%", Color(0.55, 0.40, 0.26), Color(0.40, 0.28, 0.18), false],
		["*", Color(0.55, 0.40, 0.26), Color(0.40, 0.28, 0.18), true],
	]
	var rows := kinds.size() + Data.STORE_ROOFS.size()
	var img := Image.create(TILE * WALL_VARIANTS, WALL_H * rows, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for r in kinds.size():
		var kind: Array = kinds[r]
		wall_rows[kind[0]] = r
		for v in WALL_VARIANTS:
			_paint_wall(img, v * TILE, r * WALL_H, v, kind[1], kind[2], kind[3])
	for i in Data.STORE_ROOFS.size():
		var r := kinds.size() + i
		wall_rows[str(i + 1)] = r
		var roof: Color = Data.PALETTE[Data.STORE_ROOFS[i]]
		for v in WALL_VARIANTS:
			_paint_store(img, v * TILE, r * WALL_H, roof)

	var source := TileSetAtlasSource.new()
	source.texture = ImageTexture.create_from_image(img)
	source.texture_region_size = Vector2i(TILE, WALL_H)
	var ts := _new_tileset()
	ts.add_source(source, 0)
	# The 8x12 texture is drawn 4px higher than the 8x8 cell: the top face
	# "rises" above the floor and the front face fills the cell.
	var origin := Vector2i(0, 2)
	for r in rows:
		for v in WALL_VARIANTS:
			var coords := Vector2i(v, r)
			source.create_tile(coords)
			_add_light_alternatives(source, coords, origin, Color(1.9, 1.85, 1.75), Color(0.75, 0.75, 0.95))
	return ts


static func wall_coords(symbol: String, x: int, y: int) -> Vector2i:
	return Vector2i(hash2(x, y) % WALL_VARIANTS, wall_rows.get(symbol, 0))


# --- objects (features + items) ------------------------------------------------------

static func _make_object_tileset() -> TileSet:
	var symbols: Array = []
	for symbol in Data.SPRITES.keys():
		var s: String = symbol
		if s == "@" or s == "." or WALL_SYMBOLS.contains(s) or _is_letter(s):
			continue
		symbols.append(s)

	var img := Image.create(TILE * symbols.size(), TILE, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for i in symbols.size():
		_blit_rows(img, Data.SPRITES[symbols[i]], i * TILE, 0)
		object_coords[symbols[i]] = Vector2i(i, 0)

	var source := TileSetAtlasSource.new()
	source.texture = ImageTexture.create_from_image(img)
	source.texture_region_size = Vector2i(TILE, TILE)
	var ts := _new_tileset()
	ts.add_source(source, 0)
	for i in symbols.size():
		source.create_tile(Vector2i(i, 0))
		_add_light_alternatives(source, Vector2i(i, 0), Vector2i.ZERO, Color(1.9, 1.85, 1.75), Color(0.75, 0.75, 0.95))
	return ts


static func _is_letter(s: String) -> bool:
	return s.length() == 1 and ((s >= "a" and s <= "z") or (s >= "A" and s <= "Z"))


# --- entities ------------------------------------------------------------------------

# Sprite for the player or a monster. Monsters without art get their letter,
# coloured and outlined so it still reads as a creature.
static func entity_texture(symbol: String) -> ImageTexture:
	if _entity_cache.has(symbol):
		return _entity_cache[symbol]
	var tex: ImageTexture
	if Data.SPRITES.has(symbol):
		tex = _texture_from_rows(Data.SPRITES[symbol])
	else:
		tex = _outlined_glyph(symbol)
	_entity_cache[symbol] = tex
	return tex


static func _outlined_glyph(symbol: String) -> ImageTexture:
	var code := symbol.unicode_at(0)
	var glyph: Array = Data.GLYPHS[clampi(code, 32, 126) - 32]
	var color := Color(0.95, 0.55, 0.22) if symbol == symbol.to_lower() else Color(0.92, 0.28, 0.28)
	var img := Image.create(TILE, TILE, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var set_px := func(x: int, y: int) -> bool:
		return x >= 0 and x < 8 and y >= 0 and y < 8 and ((int(glyph[y]) >> x) & 1) == 1
	for y in TILE:
		for x in TILE:
			if set_px.call(x, y):
				img.set_pixel(x, y, color)
			elif set_px.call(x - 1, y) or set_px.call(x + 1, y) or set_px.call(x, y - 1) or set_px.call(x, y + 1):
				img.set_pixel(x, y, Color(0.05, 0.03, 0.08))
	return ImageTexture.create_from_image(img)


# --- light and background --------------------------------------------------------------

# Torch + darkness in one texture, drawn with multiply blending over the world:
# warm and bright at the centre, falling off in hard bands (pixel-art look) to
# the dungeon's ambient darkness. One sprite replaces a 2D light pass.
static func make_torch_mask(size: int, darkness: Color) -> ImageTexture:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var warm := Color(1.0, 0.90, 0.72)
	var bands := [[0.10, 1.0], [0.17, 0.82], [0.25, 0.62], [0.34, 0.40], [0.42, 0.18]]
	var c := float(size) / 2.0
	for y in size:
		for x in size:
			var d := Vector2(x + 0.5 - c, y + 0.5 - c).length() / c
			var t := 0.0
			for band in bands:
				if d < band[0]:
					t = band[1]
					break
			img.set_pixel(x, y, darkness.lerp(warm, t))
	return ImageTexture.create_from_image(img)


static func _quantized_noise(size: int, seed_value: int, frequency: float) -> Image:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.frequency = frequency
	noise.fractal_octaves = 3
	return noise.get_seamless_image(size, size)


# Far layer: the rock of the abyss behind the dungeon.
static func make_cave_background() -> ImageTexture:
	var size := 128
	var n := _quantized_noise(size, 7, 0.035)
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var shades := [Color(0.10, 0.09, 0.16), Color(0.14, 0.12, 0.21), Color(0.19, 0.16, 0.27), Color(0.25, 0.21, 0.33)]
	for y in size:
		for x in size:
			var level := clampi(int(n.get_pixel(x, y).r * 4.0), 0, 3)
			img.set_pixel(x, y, shades[level])
	return ImageTexture.create_from_image(img)


# Middle layer: sparse glowing crystals that drift past with parallax.
static func make_crystal_layer() -> ImageTexture:
	var size := 160
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var colors := [Color(0.35, 0.85, 0.95), Color(0.70, 0.45, 0.95), Color(0.95, 0.80, 0.35)]
	for i in 14:
		var h := hash2(i * 17, i * 29)
		var cx := h % size
		var cy := (h >> 8) % size
		var col: Color = colors[i % colors.size()]
		for p in [Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1)]:
			img.set_pixel((cx + p.x + size) % size, (cy + p.y + size) % size, col if p == Vector2i.ZERO else col.darkened(0.35))
	for i in 40:
		var h := hash2(i * 7 + 3, i * 13 + 1)
		img.set_pixel(h % size, (h >> 9) % size, Color(0.55, 0.55, 0.75, 0.8))
	return ImageTexture.create_from_image(img)


# Near layer: drifting fog banks.
static func make_fog_layer() -> ImageTexture:
	var size := 128
	var n := _quantized_noise(size, 21, 0.03)
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for y in size:
		for x in size:
			var v := n.get_pixel(x, y).r
			var a := 0.0
			if v > 0.72:
				a = 0.30
			elif v > 0.6:
				a = 0.16
			img.set_pixel(x, y, Color(0.62, 0.62, 0.80, a))
	return ImageTexture.create_from_image(img)
