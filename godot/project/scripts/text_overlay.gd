# SPDX-License-Identifier: GPL-3.0-or-later
#
# Draws Umoria's 80x24 text screen (status, messages, menus, inventory...)
# with the 8x8 bitmap font on top of the 2.5D world. Map cells of the text
# screen are skipped: the world view renders the dungeon instead.
extends Control

const Art = preload("res://scripts/art.gd")

const COLS := 80
const ROWS := 24
const CELL_W := 8
const CELL_H := 15 # 24 rows * 15px = 360px, the UI height
const SIDEBAR_COLS := 13

# Dark oak panels with a brass trim, parchment-coloured text.
const TEXT_COLOR := Color(0.93, 0.87, 0.74)
const MESSAGE_COLOR := Color(1.0, 0.80, 0.42)
const PANEL_COLOR := Color(0.10, 0.065, 0.045, 0.84)
const BACKDROP_COLOR := Color(0.07, 0.045, 0.035, 0.97)
const TRIM_COLOR := Color(0.55, 0.38, 0.17)
const TRIM_DARK := Color(0.22, 0.13, 0.07)

var text := PackedByteArray()
var tiles := PackedByteArray()
var cursor := Vector2i.ZERO
var show_cursor := false
var has_map := false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	text.resize(COLS * ROWS)
	text.fill(32)
	tiles.resize(COLS * ROWS)


func update_screen(new_text: PackedByteArray, new_tiles: PackedByteArray, new_cursor: Vector2i, waiting: bool, map_loaded: bool) -> void:
	text = new_text
	tiles = new_tiles
	cursor = new_cursor
	has_map = map_loaded
	show_cursor = waiting
	queue_redraw()


# True when the game is showing the dungeon (map cells present on screen).
func is_map_mode() -> bool:
	if not has_map:
		return false
	for i in tiles.size():
		if tiles[i] != 0:
			return true
	return false


func _is_text(i: int) -> bool:
	return tiles[i] == 0 and text[i] != 32


func _draw() -> void:
	var map_mode := is_map_mode()
	if map_mode:
		var w := SIDEBAR_COLS * CELL_W + 4
		draw_rect(Rect2(0, 0, w, size.y), PANEL_COLOR)
		draw_rect(Rect2(w, 0, 1, size.y), TRIM_COLOR)
		draw_rect(Rect2(w + 1, 0, 1, size.y), TRIM_DARK)
	else:
		draw_rect(Rect2(Vector2.ZERO, size), BACKDROP_COLOR)
		_frame(Rect2(3, 3, size.x - 6, size.y - 6))

	for row in ROWS:
		var color := MESSAGE_COLOR if row == 0 else TEXT_COLOR
		var col := 0
		while col < COLS:
			if not _is_text(row * COLS + col):
				col += 1
				continue
			# A segment ends after 3 blank columns, so separate texts get separate panels.
			var start := col
			var end := col
			var gap := 0
			while col < COLS and gap < 3:
				if _is_text(row * COLS + col):
					end = col
					gap = 0
				else:
					gap += 1
				col += 1
			if map_mode and start >= SIDEBAR_COLS:
				var x0 := maxi(start - 1, 0) * CELL_W
				var width := (mini(end + 2, COLS) * CELL_W) - x0
				draw_rect(Rect2(x0, row * CELL_H, width, CELL_H), PANEL_COLOR)
			for c in range(start, end + 1):
				var i := row * COLS + c
				if _is_text(i):
					draw_texture_rect_region(Art.font_texture, Rect2(c * CELL_W, row * CELL_H + 3, 8, 8), Art.glyph_rect(text[i]), color)

	if show_cursor:
		var i := cursor.y * COLS + cursor.x
		var on_map := i >= 0 and i < tiles.size() and tiles[i] != 0
		if not (map_mode and on_map):
			draw_rect(Rect2(cursor.x * CELL_W, cursor.y * CELL_H + 12, CELL_W, 1), Color.WHITE)


# A double brass line with corner studs.
func _frame(r: Rect2) -> void:
	for k in 2:
		var c := TRIM_COLOR if k == 0 else TRIM_DARK
		var rr := r.grow(-k * 2)
		draw_rect(Rect2(rr.position.x, rr.position.y, rr.size.x, 1), c)
		draw_rect(Rect2(rr.position.x, rr.end.y - 1, rr.size.x, 1), c)
		draw_rect(Rect2(rr.position.x, rr.position.y, 1, rr.size.y), c)
		draw_rect(Rect2(rr.end.x - 1, rr.position.y, 1, rr.size.y), c)
	for corner in [r.position, Vector2(r.end.x - 4, r.position.y), Vector2(r.position.x, r.end.y - 4), r.end - Vector2(4, 4)]:
		draw_rect(Rect2(corner, Vector2(4, 4)), TRIM_COLOR)
		draw_rect(Rect2(corner + Vector2(1, 1), Vector2(2, 2)), Color(0.95, 0.78, 0.40))
