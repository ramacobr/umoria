# SPDX-License-Identifier: GPL-3.0-or-later
#
# Procedural pixel art for the 2.5D view, in a warm "candle-lit keep" style:
# 16x16 masonry, flagstones, grass and timber, outlined and shaded sprites,
# stepped light textures. Every texture is generated at start-up from small
# pixel strings (art_data.gd) and hashing/noise, so the project ships no
# binary assets and stays GPL friendly.
extends RefCounted

const Data = preload("res://scripts/art_data.gd")

const TILE := 16
const WALL_H := 24                  # 16px top face + 8px front face
const WALL_ORIGIN := Vector2i(0, 4) # walls are drawn 8px above their cell

const ALT_NORMAL := 0
const ALT_REMEMBERED := 1 # known but not currently in view

const WALL_SYMBOLS := "#%*123456"
const VARIANTS := 4

# Palette of the style
const OUTLINE := Color(0.07, 0.05, 0.06)
const REMEMBERED := Color(0.70, 0.70, 0.86)
const STONE := Color(0.43, 0.44, 0.48)
const STONE_CAP := Color(0.33, 0.34, 0.39)
const MAGMA := Color(0.46, 0.34, 0.26)
const MAGMA_CAP := Color(0.36, 0.27, 0.21)
const FLAG := Color(0.35, 0.30, 0.26)
const MOSS := Color(0.31, 0.43, 0.18)
const GRASS := [Color(0.19, 0.33, 0.13), Color(0.25, 0.41, 0.16), Color(0.31, 0.49, 0.19), Color(0.43, 0.60, 0.24)]
const WOOD := Color(0.48, 0.30, 0.15)
const WOOD_DARK := Color(0.24, 0.13, 0.07)
const ROOF := Color(0.58, 0.25, 0.16)
const PLASTER := Color(0.80, 0.72, 0.57)
const IRON := Color(0.22, 0.22, 0.26)
const GOLD := Color(0.96, 0.78, 0.30)
const WINDOW := Color(1.0, 0.80, 0.40)

# The player: a knight in a great helm and a red tabard with a gold cross.
const KNIGHT := [
	"................",
	"......gLLg......",
	".....gLwwLg.....",
	".....LwLLLD.....",
	".....kkkkkk.....",
	".....LLDLLD.....",
	"......DggD......",
	"...gLLrrrrLLg...",
	"..gLLDryyrDLLg..",
	"..gLDyyyyyyDLg..",
	"..DgDRryyrRDgD..",
	"..LD.RryyrR.DL..",
	"....bbbyybbb....",
	"....RrrrrrrR....",
	"....gLD..DLg....",
	"...bbbb..bbbb...",
]

static var font_texture: ImageTexture
static var floor_tileset: TileSet
static var wall_tileset: TileSet
static var object_tileset: TileSet
static var light_tileset: TileSet
static var object_coords := {} # symbol -> Vector2i in the object atlas
static var wall_rows := {}     # wall kind -> atlas row
static var shadow_texture: ImageTexture
static var pixel_texture: ImageTexture
static var light_texture: ImageTexture
static var glow_texture: ImageTexture
static var sconce_texture: ImageTexture
static var flame_texture: ImageTexture
static var _entity_cache := {}


static func init() -> void:
	font_texture = _make_font_texture()
	floor_tileset = _make_floor_tileset()
	wall_tileset = _make_wall_tileset()
	object_tileset = _make_object_tileset()
	light_tileset = _make_light_tileset()
	shadow_texture = _texture_from_rows(["...DDDDDDDD...", ".DDDDDDDDDDDD.", "...DDDDDDDD..."], {"D": Color(0, 0, 0, 0.42)})
	pixel_texture = _solid_texture(1, 1, Color.WHITE)
	light_texture = _make_light_texture(96)
	glow_texture = _make_glow_texture(48)
	sconce_texture = _texture_from_rows(["..w..", "..L..", ".DgD.", "DgggD", "..g..", ".gD..", "..D.."])
	flame_texture = _texture_from_rows([".w....", ".y..w.", "yoyyoy", "orooro", ".o..o."]) # 2 frames


# --- helpers -------------------------------------------------------------------

static func hash2(x: int, y: int) -> int:
	var h := (x * 374761393 + y * 668265263) & 0x7fffffff
	h = ((h ^ (h >> 13)) * 1274126177) & 0x7fffffff
	return h ^ (h >> 16)


static func _img(w: int, h: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	return img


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
	var width := 0
	for row in rows:
		width = maxi(width, String(row).length())
	var img := _img(width, rows.size())
	_blit_rows(img, rows, 0, 0, extra)
	return ImageTexture.create_from_image(img)


# Scale2x (EPX): doubles 8x8 pixel art to 16x16 while keeping edges smooth.
static func _scale2x(rows: Array) -> Array:
	var h := rows.size()
	var w := String(rows[0]).length()
	var grid := []
	for y in h * 2:
		var line := PackedStringArray()
		line.resize(w * 2)
		grid.append(line)
	for y in h:
		var row: String = rows[y]
		for x in w:
			var p := row[x]
			var a: String = String(rows[maxi(y - 1, 0)])[x]
			var b := row[mini(x + 1, w - 1)]
			var c := row[maxi(x - 1, 0)]
			var d: String = String(rows[mini(y + 1, h - 1)])[x]
			var e0 := p
			var e1 := p
			var e2 := p
			var e3 := p
			if c == a and c != d and a != b:
				e0 = a
			if a == b and a != c and b != d:
				e1 = b
			if d == c and d != b and c != a:
				e2 = c
			if b == d and b != a and d != c:
				e3 = d
			grid[y * 2][x * 2] = e0
			grid[y * 2][x * 2 + 1] = e1
			grid[y * 2 + 1][x * 2] = e2
			grid[y * 2 + 1][x * 2 + 1] = e3
	var out := []
	for line in grid:
		out.append("".join(line))
	return out


# Top-lit shading plus a dark 1px outline around the opaque pixels.
static func _shade_outline(img: Image) -> Image:
	var w := img.get_width()
	var h := img.get_height()
	var src: Image = img.duplicate()
	for y in h:
		for x in w:
			var c := src.get_pixel(x, y)
			if c.a > 0.0:
				if y == 0 or src.get_pixel(x, y - 1).a == 0.0:
					img.set_pixel(x, y, c.lightened(0.16))
				elif y == h - 1 or src.get_pixel(x, y + 1).a == 0.0:
					img.set_pixel(x, y, c.darkened(0.25))
				continue
			for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
				var n: Vector2i = Vector2i(x, y) + d
				if n.x >= 0 and n.x < w and n.y >= 0 and n.y < h and src.get_pixelv(n).a > 0.0:
					img.set_pixel(x, y, OUTLINE)
					break
	return img


static func sprite_image(rows: Array, extra := {}) -> Image:
	var img := _img(TILE, TILE)
	_blit_rows(img, rows, 0, 0, extra)
	return _shade_outline(img)


# Builds a tileset from an atlas image; every tile also gets a dimmed
# "remembered" alternative.
static func _tileset_from(img: Image, region: Vector2i, origin: Vector2i, remembered := true) -> TileSet:
	var source := TileSetAtlasSource.new()
	source.texture = ImageTexture.create_from_image(img)
	source.texture_region_size = region
	var ts := TileSet.new()
	ts.tile_size = Vector2i(TILE, TILE)
	ts.add_source(source, 0)
	for y in img.get_height() / region.y:
		for x in img.get_width() / region.x:
			var coords := Vector2i(x, y)
			source.create_tile(coords)
			source.get_tile_data(coords, 0).texture_origin = origin
			if remembered:
				var alt := source.create_alternative_tile(coords, ALT_REMEMBERED)
				var data := source.get_tile_data(coords, alt)
				data.modulate = REMEMBERED
				data.texture_origin = origin
	return ts


# --- font ------------------------------------------------------------------------

static func _make_font_texture() -> ImageTexture:
	var img := _img(95 * 8, 8)
	for i in 95:
		var glyph: Array = Data.GLYPHS[i]
		for y in 8:
			for x in 8:
				if (int(glyph[y]) >> x) & 1:
					img.set_pixel(i * 8 + x, y, Color.WHITE)
	return ImageTexture.create_from_image(img)


static func glyph_rect(code: int) -> Rect2:
	return Rect2((clampi(code, 32, 126) - 32) * 8, 0, 8, 8)


# --- floors ----------------------------------------------------------------------

# Dungeon floor: worn flagstones with moss in the joints.
static func _paint_flagstones(img: Image, ox: int, oy: int, v: int) -> void:
	var seams: Array = [[6, 11], [9, 3], [4, 8], [11, 6]][v]
	var mortar := FLAG.darkened(0.68)
	for y in TILE:
		var course := y / 8
		var ly := y % 8
		var seam: int = seams[course]
		for x in TILE:
			var right := x >= seam
			var bx := x - seam if right else x
			var bw := TILE - seam if right else seam
			var slab := course * 2 + (1 if right else 0)
			var tone := FLAG.lightened(float(hash2(slab * 7 + v, 3) % 4) * 0.035)
			var h := hash2(ox + x * 3 + 11, y * 7 + v)
			var c := tone
			if h % 6 == 0:
				c = tone.darkened(0.10)
			elif h % 9 == 0:
				c = tone.lightened(0.08)
			if ly == 0 or bx == 0:
				c = tone.lightened(0.13)
			elif ly == 6 or bx == bw - 2:
				c = tone.darkened(0.16)
			if (ly == 6 or ly == 0) and h % 7 == 0:
				c = MOSS if h % 2 == 0 else MOSS.darkened(0.25)
			if ly == 7 or bx == bw - 1:
				c = mortar
			img.set_pixel(ox + x, oy + y, c)
	if v == 1 or v == 3: # a crack
		for k in 4:
			img.set_pixel(ox + 4 + k, oy + 10 + k / 2, FLAG.darkened(0.42))


# Town floor: grass with tufts and the odd flower.
static func _paint_grass(img: Image, ox: int, oy: int, v: int) -> void:
	for y in TILE:
		for x in TILE:
			var h := hash2(x * 5 + v * 37, y * 3 + v * 11)
			var shade := 1
			if h % 7 == 0:
				shade = 0
			elif h % 5 == 0:
				shade = 2
			img.set_pixel(ox + x, oy + y, GRASS[shade])
	for k in 5:
		var h := hash2(k * 13 + v * 7, k * 29 + v)
		var tx := 1 + h % 14
		var ty := 2 + (h >> 5) % 13
		img.set_pixel(ox + tx, oy + ty, GRASS[0])
		img.set_pixel(ox + tx - 1, oy + ty - 1, GRASS[2])
		img.set_pixel(ox + tx + 1, oy + ty - 1, GRASS[2])
		img.set_pixel(ox + tx, oy + ty - 1, GRASS[3])
		img.set_pixel(ox + tx, oy + ty - 2, GRASS[3])
	if v == 1:
		_flower(img, ox + 11, oy + 5, GOLD)
	elif v == 3:
		_flower(img, ox + 4, oy + 11, Color(0.93, 0.90, 0.86))


static func _flower(img: Image, x: int, y: int, c: Color) -> void:
	img.set_pixel(x, y, c.lightened(0.2))
	for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, -1)]:
		img.set_pixel(x + d.x, y + d.y, c)
	img.set_pixel(x, y + 1, GRASS[0])


static func _make_floor_tileset() -> TileSet:
	var img := _img(TILE * VARIANTS, TILE * 2)
	for v in VARIANTS:
		_paint_flagstones(img, v * TILE, 0, v)
		_paint_grass(img, v * TILE, TILE, v)
	return _tileset_from(img, Vector2i(TILE, TILE), Vector2i.ZERO)


static func floor_coords(x: int, y: int, town: bool) -> Vector2i:
	var h := hash2(x, y)
	if town:
		# variants 1 and 3 carry flowers: keep them rare
		return Vector2i([0, 2][h % 2] if h % 9 != 0 else [1, 3][(h >> 4) % 2], 1)
	return Vector2i(h % VARIANTS, 0)


# --- walls (2.5D: top face + front face) -------------------------------------------

static func _paint_stone_wall(img: Image, ox: int, oy: int, v: int, stone: Color, cap: Color, gold: bool) -> void:
	# top face (rows 0..15): two staggered courses of cap stones
	for y in TILE:
		var course := y / 8
		var ly := y % 8
		var off := 4 if (course + v) % 2 == 1 else 0
		for x in TILE:
			var bx := (x + off) % 8
			var block := (x + off) / 8 + course * 3
			var tone := cap.lightened(float(hash2(block + v * 5, 17) % 3) * 0.04)
			var h := hash2(ox + x * 7, oy + y * 3 + v)
			var c := tone
			if h % 7 == 0:
				c = tone.darkened(0.08)
			if ly == 0 or bx == 0:
				c = tone.lightened(0.10)
			if ly == 7 or bx == 7:
				c = cap.darkened(0.40)
			if gold and h % 11 == 0 and ly > 0 and ly < 7 and bx > 0 and bx < 7:
				c = GOLD
			img.set_pixel(ox + x, oy + y, c)
	for x in TILE:
		img.set_pixel(ox + x, oy, cap.lightened(0.26)) # rim catching the light

	# front face (rows 16..23): one course of big blocks
	var widths: Array = [[6, 10], [9, 7], [4, 7, 5], [11, 5]][v]
	var mortar := stone.darkened(0.62)
	var x0 := 0
	for b in widths.size():
		var bw: int = widths[b]
		var tone := stone.lightened(float(hash2(b + v * 3, 41) % 4) * 0.035)
		for bx in bw:
			var x := x0 + bx
			for fy in 8:
				var h := hash2(ox + x * 5, fy * 11 + v)
				var c := tone
				if h % 6 == 0:
					c = tone.darkened(0.09)
				elif h % 11 == 0:
					c = tone.lightened(0.07)
				if fy == 1 or bx == 1:
					c = tone.lightened(0.16)
				if fy == 6 or bx == bw - 1:
					c = tone.darkened(0.18)
				if bx == 0:
					c = mortar
				if fy >= 5 and bx > 0 and h % 5 == 0:
					c = MOSS.darkened(0.12 * float(h % 3))
				if fy == 0:
					c = cap.darkened(0.55) # shadow under the cap
				if fy == 7:
					c = stone.darkened(0.55) # contact shadow on the floor
				img.set_pixel(ox + x, oy + TILE + fy, c)
		x0 += bw


# Town buildings: tiled roof on top, timber-framed plaster below.
static func _paint_house(img: Image, ox: int, oy: int, v: int, roof: Color, store_sign := Color(0, 0, 0, 0)) -> void:
	for y in TILE:
		var row := y / 4
		var ly := y % 4
		var off := 2 if row % 2 == 1 else 0
		for x in TILE:
			var tx := (x + off) % 4
			var c := roof
			if hash2(ox + x, y + v) % 5 == 0:
				c = roof.lightened(0.06)
			if ly == 0:
				c = roof.lightened(0.14)
			if tx == 3:
				c = roof.darkened(0.18)
			if ly == 3:
				c = roof.darkened(0.38)
			img.set_pixel(ox + x, oy + y, c)
	for x in TILE:
		img.set_pixel(ox + x, oy, roof.lightened(0.3)) # ridge

	for fy in 8:
		for x in TILE:
			var c := PLASTER
			if hash2(ox + x * 3, fy + v) % 7 == 0:
				c = PLASTER.darkened(0.07)
			if fy == 0:
				c = WOOD_DARK # eave shadow
			elif fy == 1:
				c = WOOD      # beam
			elif fy == 7:
				c = STONE.darkened(0.25) # footing
			elif x == 0 or x == TILE - 1:
				c = WOOD
			img.set_pixel(ox + x, oy + TILE + fy, c)

	if store_sign.a > 0.0:
		# arched door on the front, hanging sign on the roof
		for fy in range(2, 8):
			for x in range(5, 11):
				if fy == 2 and (x == 5 or x == 10):
					continue
				var c := WOOD.darkened(0.1) if (x - 5) % 2 == 0 else WOOD
				if x == 5 or x == 10 or fy == 2 or (fy == 3 and (x == 6 or x == 9)):
					c = WOOD_DARK
				img.set_pixel(ox + x, oy + TILE + fy, c)
		img.set_pixel(ox + 9, oy + TILE + 5, GOLD)
		for y in range(8, 14):
			for x in range(3, 13):
				var c := store_sign
				if y == 8 or y == 13 or x == 3 or x == 12:
					c = WOOD_DARK
				elif y == 9:
					c = store_sign.lightened(0.25)
				img.set_pixel(ox + x, oy + y, c)
		img.set_pixel(ox + 5, oy + 7, IRON)
		img.set_pixel(ox + 10, oy + 7, IRON)
	elif v % 2 == 1:
		# a warm, lit window
		for fy in range(2, 7):
			for x in range(4, 11):
				var c := WINDOW
				if x == 4 or x == 10 or x == 7 or fy == 2 or fy == 6:
					c = WOOD_DARK
				elif fy == 3:
					c = WINDOW.lightened(0.3)
				img.set_pixel(ox + x, oy + TILE + fy, c)


static func _make_wall_tileset() -> TileSet:
	var kinds := ["#", "%", "*", "house"]
	var rows := kinds.size() + Data.STORE_ROOFS.size()
	var img := _img(TILE * VARIANTS, WALL_H * rows)
	for r in kinds.size():
		wall_rows[kinds[r]] = r
	for v in VARIANTS:
		var ox := v * TILE
		_paint_stone_wall(img, ox, 0 * WALL_H, v, STONE, STONE_CAP, false)
		_paint_stone_wall(img, ox, 1 * WALL_H, v, MAGMA, MAGMA_CAP, false)
		_paint_stone_wall(img, ox, 2 * WALL_H, v, MAGMA, MAGMA_CAP, true)
		_paint_house(img, ox, 3 * WALL_H, v, ROOF)
	for i in Data.STORE_ROOFS.size():
		var r := kinds.size() + i
		wall_rows[str(i + 1)] = r
		var sign: Color = Data.PALETTE[Data.STORE_ROOFS[i]]
		for v in VARIANTS:
			_paint_house(img, v * TILE, r * WALL_H, v, ROOF.darkened(0.08), sign)
	return _tileset_from(img, Vector2i(TILE, WALL_H), WALL_ORIGIN)


static func wall_coords(symbol: String, x: int, y: int, town: bool, border: bool) -> Vector2i:
	var row: int = wall_rows.get(symbol, 0)
	if town and symbol == "#" and not border:
		row = wall_rows["house"]
	return Vector2i(hash2(x, y) % VARIANTS, row)


# --- objects (features + items) ------------------------------------------------------

static func _paint_door(open: bool) -> Image:
	var img := _img(TILE, TILE)
	for y in TILE:
		for x in TILE:
			var c: Color
			if x <= 1 or x >= 14 or y <= 1:
				c = STONE if hash2(x, y) % 4 != 0 else STONE.darkened(0.15)
				if x == 1 or x == 14 or y == 1:
					c = STONE.darkened(0.45)
			elif open:
				c = Color(0.07, 0.05, 0.06) if x > 4 else (WOOD_DARK if x == 4 else WOOD)
			else:
				c = WOOD.lightened(0.05 * float(((x - 2) / 4) % 2))
				if hash2(x, y * 3) % 5 == 0:
					c = c.darkened(0.12)
				if (x - 2) % 4 == 3:
					c = WOOD_DARK
				if y == 5 or y == 11:
					c = IRON
			img.set_pixel(x, y, c)
	if not open:
		for p in [Vector2i(3, 5), Vector2i(12, 5), Vector2i(3, 11), Vector2i(12, 11)]:
			img.set_pixelv(p, IRON.lightened(0.45))
		img.set_pixel(11, 8, GOLD)
		img.set_pixel(11, 9, GOLD.darkened(0.3))
	return img


static func _paint_stairs(up: bool) -> Image:
	var img := _img(TILE, TILE)
	for y in TILE:
		for x in TILE:
			var c: Color
			if x <= 1 or x >= 14:
				c = STONE.darkened(0.5 if (x == 1 or x == 14) else 0.3)
			else:
				var step := y / 4
				var ly := y % 4
				if up:
					c = STONE.lightened(0.28 - float(step) * 0.09)
				else:
					c = STONE.darkened(0.78 - float(step) * 0.17)
				if ly == 0:
					c = c.lightened(0.16) # step nose
				elif ly == 3:
					c = c.darkened(0.35) # riser shadow
			img.set_pixel(x, y, c)
	return img


static func _paint_rubble() -> Image:
	var img := _img(TILE, TILE)
	var rocks := [[4, 11, 3], [11, 11, 3], [7, 6, 3], [12, 5, 2], [3, 5, 2]]
	for k in rocks.size():
		var r: Array = rocks[k]
		var base := STONE.darkened(0.12 * float(k % 2))
		for y in range(-r[2], r[2] + 1):
			for x in range(-r[2], r[2] + 1):
				if x * x + y * y > r[2] * r[2] + 1:
					continue
				var c := base
				if x + y < -r[2] + 1:
					c = base.lightened(0.2)
				elif x + y > r[2] - 1:
					c = base.darkened(0.3)
				img.set_pixel(clampi(r[0] + x, 0, 15), clampi(r[1] + y, 0, 15), c)
	return _shade_outline(img)


static func _painted_feature(symbol: String) -> Image:
	match symbol:
		"+": return _paint_door(false)
		"'": return _paint_door(true)
		"<": return _paint_stairs(true)
		">": return _paint_stairs(false)
		":": return _paint_rubble()
	return null


static func _make_object_tileset() -> TileSet:
	var symbols: Array = []
	for symbol in Data.SPRITES.keys():
		var s: String = symbol
		if s == "@" or s == "." or WALL_SYMBOLS.contains(s) or _is_letter(s):
			continue
		symbols.append(s)

	var img := _img(TILE * symbols.size(), TILE)
	for i in symbols.size():
		var s: String = symbols[i]
		var tile := _painted_feature(s)
		if tile == null:
			tile = sprite_image(_scale2x(Data.SPRITES[s]))
		img.blit_rect(tile, Rect2i(0, 0, TILE, TILE), Vector2i(i * TILE, 0))
		object_coords[s] = Vector2i(i, 0)
	return _tileset_from(img, Vector2i(TILE, TILE), Vector2i.ZERO)


static func _is_letter(s: String) -> bool:
	return s.length() == 1 and ((s >= "a" and s <= "z") or (s >= "A" and s <= "Z"))


# --- entities ------------------------------------------------------------------------

# Sprite for the player or a monster. Monsters without art get their letter,
# smoothed, coloured and outlined so it still reads as a creature.
static func entity_texture(symbol: String) -> ImageTexture:
	if _entity_cache.has(symbol):
		return _entity_cache[symbol]
	var img: Image
	if symbol == "@":
		img = _knight_image()
	elif Data.SPRITES.has(symbol):
		img = sprite_image(_scale2x(Data.SPRITES[symbol]))
	else:
		img = _letter_image(symbol)
	var tex := ImageTexture.create_from_image(img)
	_entity_cache[symbol] = tex
	return tex


static func _knight_image() -> Image:
	var img := _img(TILE, TILE)
	_blit_rows(img, KNIGHT, 0, 0)
	# longsword held point-down at the right hand
	for y in range(2, 10):
		img.set_pixel(14, y, Data.PALETTE["w"] if y < 5 else Data.PALETTE["L"])
	for x in range(13, 16):
		img.set_pixel(x, 10, GOLD)
	img.set_pixel(14, 11, WOOD)
	img.set_pixel(14, 12, GOLD)
	return _shade_outline(img)


static func _letter_image(symbol: String) -> Image:
	var code := symbol.unicode_at(0)
	var glyph: Array = Data.GLYPHS[clampi(code, 32, 126) - 32]
	var rows := []
	for y in 8:
		var row := ""
		for x in 8:
			row += "m" if (int(glyph[y]) >> x) & 1 else "."
		rows.append(row)
	var hues := [Color(0.92, 0.45, 0.20), Color(0.55, 0.78, 0.30), Color(0.70, 0.45, 0.85), Color(0.35, 0.70, 0.85), Color(0.90, 0.30, 0.28)]
	var color: Color = hues[hash2(code, 5) % hues.size()]
	return sprite_image(_scale2x(rows), {"m": color})


# --- light -----------------------------------------------------------------------------

# Stepped radial falloff (white = full light) for the light map.
static func _make_light_texture(size: int) -> ImageTexture:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var bands := [[0.16, 1.0], [0.26, 0.86], [0.36, 0.68], [0.46, 0.50], [0.57, 0.33], [0.69, 0.18], [0.83, 0.07]]
	var c := float(size) / 2.0
	for y in size:
		for x in size:
			var d := Vector2(x + 0.5 - c, y + 0.5 - c).length() / c
			var t := 0.0
			for band in bands:
				if d < band[0]:
					t = band[1]
					break
			img.set_pixel(x, y, Color(t, t, t, 1.0))
	return ImageTexture.create_from_image(img)


# Warm halo drawn additively over the lit scene (fake bloom around flames).
static func _make_glow_texture(size: int) -> ImageTexture:
	var img := _img(size, size)
	var bands := [[0.15, 0.55], [0.30, 0.34], [0.50, 0.18], [0.75, 0.07]]
	var c := float(size) / 2.0
	for y in size:
		for x in size:
			var d := Vector2(x + 0.5 - c, y + 0.5 - c).length() / c
			for band in bands:
				if d < band[0]:
					img.set_pixel(x, y, Color(1.0, 0.62, 0.28, band[1]))
					break
	return ImageTexture.create_from_image(img)


# Light map tiles: tile 0 lights a floor cell, tile 1 a wall (cell + raised top).
static func _make_light_tileset() -> TileSet:
	var img := _img(TILE * 2, WALL_H)
	for y in WALL_H:
		for x in TILE:
			img.set_pixel(TILE + x, y, Color.WHITE)
			if y >= WALL_H - TILE:
				img.set_pixel(x, y, Color.WHITE)
	return _tileset_from(img, Vector2i(TILE, WALL_H), WALL_ORIGIN, false)


# Dark edges of the screen, in hard steps.
static func make_vignette(w: int, h: int) -> ImageTexture:
	var img := _img(w, h)
	for y in h:
		for x in w:
			var d := Vector2((x + 0.5) / w - 0.5, (y + 0.5) / h - 0.5).length() * 2.0
			var a := 0.0
			if d > 1.15:
				a = 0.55
			elif d > 1.0:
				a = 0.38
			elif d > 0.88:
				a = 0.22
			elif d > 0.76:
				a = 0.10
			img.set_pixel(x, y, Color(0.04, 0.02, 0.05, a))
	return ImageTexture.create_from_image(img)


# --- background layers --------------------------------------------------------------------

# Far layer: the masonry of the keep, dimly visible beyond the explored map.
static func make_castle_background() -> ImageTexture:
	var w := 128
	var h := 64
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var base := Color(0.20, 0.20, 0.25)
	var mortar := Color(0.07, 0.06, 0.09)
	for y in h:
		var course := y / 16
		var ly := y % 16
		var off := 16 if course % 2 == 1 else 0
		for x in w:
			var bx := (x + off) % 32
			var block := ((x + off) / 32) % 4 + course * 5
			var tone := base.lightened(float(hash2(block, 3) % 4) * 0.03)
			var c := tone
			var hh := hash2(x * 3, y * 5)
			if hh % 5 == 0:
				c = tone.darkened(0.1)
			if ly == 1 or bx == 1:
				c = tone.lightened(0.10)
			elif ly == 14 or bx == 30:
				c = tone.darkened(0.2)
			if ly >= 12 and hh % 7 == 0:
				c = MOSS.darkened(0.55)
			if ly == 0 or bx == 0:
				c = mortar
			img.set_pixel(x, y, c)
	return ImageTexture.create_from_image(img)


# Middle layer: embers rising in the air.
static func make_ember_layer() -> ImageTexture:
	var size := 160
	var img := _img(size, size)
	var colors := [Color(1.0, 0.75, 0.35), Color(1.0, 0.52, 0.20), Color(1.0, 0.90, 0.60)]
	for i in 26:
		var h := hash2(i * 17, i * 29)
		var x := h % size
		var y := (h >> 8) % size
		var col: Color = colors[i % colors.size()]
		img.set_pixel(x, y, col)
		if i % 3 == 0:
			img.set_pixel((x + 1) % size, y, col.darkened(0.4))
	return ImageTexture.create_from_image(img)


# Near layer: warm smoke drifting through.
static func make_haze_layer() -> ImageTexture:
	var size := 128
	var noise := FastNoiseLite.new()
	noise.seed = 21
	noise.frequency = 0.03
	noise.fractal_octaves = 3
	var n := noise.get_seamless_image(size, size)
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for y in size:
		for x in size:
			var v := n.get_pixel(x, y).r
			var a := 0.0
			if v > 0.72:
				a = 0.20
			elif v > 0.6:
				a = 0.10
			img.set_pixel(x, y, Color(0.60, 0.46, 0.38, a))
	return ImageTexture.create_from_image(img)
