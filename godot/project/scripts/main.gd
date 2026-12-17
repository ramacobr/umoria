# SPDX-License-Identifier: GPL-3.0-or-later
#
# Umoria 2.5D front end.
#
# The game engine runs inside the UmoriaGame GDExtension (on its own thread).
# Every frame we poll for a new snapshot of the game state and turn it into a
# pixel-art scene:
#
#   * the world is rendered into a 320x180 SubViewport, scaled x2 to the
#     640x360 UI (itself scaled by whole numbers to the window): cheap and crisp
#   * parallax layers of rock, crystals and fog sit behind the dungeon, so the
#     background moves with the camera (and the fog drifts on its own)
#   * walls are 2.5D (top face raised above a brick front face) and y-sorted
#     with the creatures, so creatures walk behind walls
#   * darkness and a flickering torch from one multiply-blended mask sprite
#   * moves are turn based, but sprites slide between cells with short tweens
#
# Environment variables (testing / development):
#   UMORIA_GODOT_NEW=1      start a new game        UMORIA_GODOT_SEED=n    game seed
#   UMORIA_GODOT_WIZARD=1   wizard (debug) mode     UMORIA_GODOT_SAVE=path save file
#   UMORIA_GODOT_KEYS=...   scripted keys: {R} Return, {E} Escape, {^X} Ctrl-X,
#                           {S} screenshot, {Q} quit
#   UMORIA_GODOT_SHOT_DIR   where screenshots (F12 or {S}) are written
extends Node

const Art = preload("res://scripts/art.gd")
const TextOverlay = preload("res://scripts/text_overlay.gd")

const TILE := 8
const WORLD_SIZE := Vector2i(320, 180)
const UI_SIZE := Vector2i(640, 360)
const SPACE := 32

const LIGHT_PERMANENT := 1
const LIGHT_TEMPORARY := 2

const DUNGEON_DARKNESS := Color(0.30, 0.28, 0.40)
const TOWN_DAYLIGHT := Color(0.56, 0.54, 0.52)

var game: Object
var overlay: Control
var world_viewport: SubViewport
var darkness: CanvasModulate
var floor_layer: TileMapLayer
var object_layer: TileMapLayer
var wall_layer: TileMapLayer
var world: Node2D
var player: Node2D
var torch_mask: Sprite2D
var camera: Camera2D

var monsters := {} # monster id -> Node2D
var map_size := Vector2i.ZERO
var depth := -1
var known := PackedByteArray()      # remembered terrain per cell (Moria forgets dark corridors)
var last_map := PackedByteArray()
var last_light := PackedByteArray()
var last_player := Vector2i(-1, -1)
var anim_time := 0.0
var was_running := false

var script_keys: Array = []
var script_wait := false # waiting for the game to react to the last scripted key
var settle_time := 0.0   # seconds since the last game update
var shot_counter := 0
var trace := OS.get_environment("UMORIA_GODOT_TRACE") != ""
var trace_us := 0
var trace_frames := 0


func _ready() -> void:
	Art.init()
	_build_world()
	overlay = TextOverlay.new()
	overlay.size = Vector2(UI_SIZE)
	add_child(overlay)

	game = ClassDB.instantiate("UmoriaGame")
	if game == null:
		push_error("UmoriaGame extension not loaded: build godot/extension first.")
		return
	add_child(game)

	var data_dir := ProjectSettings.globalize_path("res://umoria_data")
	var save_path := OS.get_environment("UMORIA_GODOT_SAVE")
	if save_path.is_empty():
		save_path = ProjectSettings.globalize_path("user://umoria.sav")
	var new_game := OS.get_environment("UMORIA_GODOT_NEW") == "1"
	var seed_value := OS.get_environment("UMORIA_GODOT_SEED").to_int()
	var wizard := OS.get_environment("UMORIA_GODOT_WIZARD") == "1"
	_parse_script_keys(OS.get_environment("UMORIA_GODOT_KEYS"))
	game.start_game(data_dir, save_path, new_game, seed_value, wizard)


# --- scene construction -----------------------------------------------------------

func _build_world() -> void:
	# The world renders at 320x180 and the container doubles it to the UI size.
	# (stretch_shrink would do the same, but offsets 2D lights in this renderer.)
	var container := SubViewportContainer.new()
	container.stretch = false
	container.size = Vector2(WORLD_SIZE)
	container.scale = Vector2(UI_SIZE) / Vector2(WORLD_SIZE)
	container.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(container)

	world_viewport = SubViewport.new()
	world_viewport.size = WORLD_SIZE
	world_viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	world_viewport.snap_2d_transforms_to_pixel = true
	world_viewport.snap_2d_vertices_to_pixel = true
	container.add_child(world_viewport)

	# Ambient tint (daylight in town; the torch mask handles the dungeon)
	darkness = CanvasModulate.new()
	darkness.color = Color.WHITE
	world_viewport.add_child(darkness)

	# Background: three parallax layers, from far to near.
	_add_parallax(Art.make_cave_background(), Vector2(0.25, 0.25), Vector2(0, 0), Color(1.6, 1.6, 1.7))
	_add_parallax(Art.make_crystal_layer(), Vector2(0.5, 0.5), Vector2(-2.0, 0.0), Color(2.2, 2.2, 2.2))
	_add_parallax(Art.make_fog_layer(), Vector2(0.75, 0.75), Vector2(5.0, 1.5), Color(1.4, 1.4, 1.6))

	floor_layer = TileMapLayer.new()
	floor_layer.tile_set = Art.floor_tileset
	world_viewport.add_child(floor_layer)

	object_layer = TileMapLayer.new()
	object_layer.tile_set = Art.object_tileset
	world_viewport.add_child(object_layer)

	# Walls and creatures share a y-sorted parent so creatures go behind walls.
	world = Node2D.new()
	world.y_sort_enabled = true
	world_viewport.add_child(world)

	wall_layer = TileMapLayer.new()
	wall_layer.tile_set = Art.wall_tileset
	wall_layer.y_sort_enabled = true
	world.add_child(wall_layer)

	player = _make_entity("@")
	player.visible = false
	world.add_child(player)

	# Torch light and darkness: one multiply-blended sprite following the player.
	torch_mask = Sprite2D.new()
	torch_mask.texture = Art.make_torch_mask(400, DUNGEON_DARKNESS)
	torch_mask.z_index = 50
	var multiply := CanvasItemMaterial.new()
	multiply.blend_mode = CanvasItemMaterial.BLEND_MODE_MUL
	torch_mask.material = multiply
	world_viewport.add_child(torch_mask)

	var embers := CPUParticles2D.new()
	embers.texture = Art.pixel_texture
	embers.amount = 6
	embers.lifetime = 1.1
	embers.position = Vector2(3, -5)
	embers.direction = Vector2(0, -1)
	embers.spread = 30.0
	embers.gravity = Vector2(0, -8)
	embers.initial_velocity_min = 3.0
	embers.initial_velocity_max = 8.0
	embers.color_ramp = _gradient(Color(1.0, 0.75, 0.3, 1.0), Color(0.9, 0.3, 0.1, 0.0))
	player.add_child(embers)

	camera = Camera2D.new()
	camera.position_smoothing_enabled = true
	camera.position_smoothing_speed = 9.0
	player.add_child(camera)

	var dust := CPUParticles2D.new()
	dust.texture = Art.pixel_texture
	dust.amount = 36
	dust.lifetime = 7.0
	dust.preprocess = 7.0
	dust.local_coords = false
	dust.emission_shape = CPUParticles2D.EMISSION_SHAPE_RECTANGLE
	dust.emission_rect_extents = Vector2(180, 110)
	dust.direction = Vector2(1, 0.3)
	dust.spread = 60.0
	dust.gravity = Vector2(0.6, 0.4)
	dust.initial_velocity_min = 1.0
	dust.initial_velocity_max = 3.0
	dust.color = Color(0.85, 0.85, 1.0, 0.35)
	camera.add_child(dust)


func _add_parallax(texture: Texture2D, scroll_scale: Vector2, autoscroll: Vector2, tint: Color) -> void:
	var layer := Parallax2D.new()
	layer.scroll_scale = scroll_scale
	layer.repeat_size = texture.get_size()
	layer.repeat_times = 3
	layer.autoscroll = autoscroll
	var sprite := Sprite2D.new()
	sprite.texture = texture
	sprite.centered = false
	sprite.modulate = tint
	layer.add_child(sprite)
	world_viewport.add_child(layer)


func _gradient(from: Color, to: Color) -> Gradient:
	var g := Gradient.new()
	g.set_color(0, from)
	g.set_color(1, to)
	return g


func _make_entity(symbol: String) -> Node2D:
	var node := Node2D.new()
	var shadow := Sprite2D.new()
	shadow.texture = Art.shadow_texture
	shadow.position = Vector2(0, 3)
	node.add_child(shadow)
	var body := Sprite2D.new()
	body.name = "Body"
	body.texture = Art.entity_texture(symbol)
	body.position = Vector2(0, -1)
	node.add_child(body)
	node.set_meta("phase", randf() * TAU)
	return node


static func _cell_center(cell: Vector2i) -> Vector2:
	return Vector2(cell.x * TILE + TILE / 2, cell.y * TILE + TILE / 2)


# --- per frame ----------------------------------------------------------------------

func _process(delta: float) -> void:
	var frame_start := Time.get_ticks_usec()
	anim_time += delta
	settle_time += delta
	_animate(delta)

	if game == null:
		return

	if game.poll():
		settle_time = 0.0
		script_wait = false
		var started := Time.get_ticks_usec()
		_apply_snapshot()
		if trace:
			print("[godot] snapshot waiting=%s map=%s depth=%d apply=%dus next=%s" % [game.is_waiting(), game.has_map(), game.get_depth(), Time.get_ticks_usec() - started, str(script_keys.slice(0, 1))])

	if was_running and not game.is_running():
		get_tree().quit()
	was_running = was_running or game.is_running()

	_run_script()

	if trace:
		trace_us += Time.get_ticks_usec() - frame_start
		trace_frames += 1
		if trace_frames == 120:
			print("[godot] fps=%d avg_process=%.2fms draw_calls=%d" % [Engine.get_frames_per_second(), trace_us / 120000.0, Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)])
			trace_us = 0
			trace_frames = 0


func _animate(_delta: float) -> void:
	# 1px idle bob, in steps so it stays pixel perfect
	for node in monsters.values():
		_bob(node)
	_bob(player)
	# torch flicker: tiny scale jitter of the light mask, in whole pixels
	var flicker := sin(anim_time * 9.0) * 0.012 + sin(anim_time * 23.0) * 0.008
	torch_mask.scale = Vector2.ONE * (1.0 + flicker)
	torch_mask.position = player.position.round()


func _bob(node: Node2D) -> void:
	var body: Sprite2D = node.get_node("Body")
	var phase: float = node.get_meta("phase", 0.0)
	body.position.y = -1.0 - (1.0 if sin(anim_time * 3.0 + phase) > 0.55 else 0.0)


func _apply_snapshot() -> void:
	overlay.update_screen(game.get_screen_text(), game.get_screen_tiles(), game.get_cursor(), game.is_waiting(), game.has_map())

	if not game.has_map():
		player.visible = false
		return

	var size: Vector2i = game.get_map_size()
	var level: int = game.get_depth()
	if size != map_size or level != depth:
		_reset_level(size, level)

	_update_map(game.get_map(), game.get_map_light())
	_update_player(game.get_player_position())
	_update_monsters(game.get_monsters())


func _reset_level(size: Vector2i, level: int) -> void:
	map_size = size
	depth = level
	known = PackedByteArray()
	known.resize(size.x * size.y)
	last_map = PackedByteArray()
	last_light = PackedByteArray()
	floor_layer.clear()
	object_layer.clear()
	wall_layer.clear()
	for node in monsters.values():
		node.queue_free()
	monsters.clear()
	last_player = Vector2i(-1, -1)
	darkness.color = TOWN_DAYLIGHT if level == 0 else Color.WHITE
	torch_mask.visible = level != 0
	camera.limit_left = -TILE * 2
	camera.limit_top = -TILE * 2
	camera.limit_right = size.x * TILE + TILE * 2
	camera.limit_bottom = size.y * TILE + TILE * 2


static func _is_wall(c: int) -> bool:
	return Art.WALL_SYMBOLS.contains(char(c))


static func _is_creature(c: int) -> bool:
	return c == 64 or (c >= 65 and c <= 90) or (c >= 97 and c <= 122)


func _update_map(map: PackedByteArray, light: PackedByteArray) -> void:
	var full := last_map.size() != map.size()
	for i in map.size():
		var c := map[i]
		var l := light[i]
		if not full and c == last_map[i] and l == last_light[i]:
			continue

		var cell := Vector2i(i % map_size.x, i / map_size.x)
		var visible := c != SPACE

		# Remember terrain: Moria itself forgets unlit corridors.
		if visible:
			if _is_wall(c) or c == 46 or Art.object_coords.has(char(c)):
				known[i] = c
			elif known[i] == 0:
				known[i] = 46 # a creature or item stands on floor
		var terrain := known[i]

		var alt := Art.ALT_REMEMBERED
		if visible:
			if l & LIGHT_PERMANENT:
				alt = Art.ALT_LIT_ROOM
			elif l & LIGHT_TEMPORARY:
				alt = Art.ALT_TORCH

		if terrain == 0:
			floor_layer.erase_cell(cell)
			wall_layer.erase_cell(cell)
		elif _is_wall(terrain):
			floor_layer.erase_cell(cell)
			wall_layer.set_cell(cell, 0, Art.wall_coords(char(terrain), cell.x, cell.y), alt)
		else:
			wall_layer.erase_cell(cell)
			floor_layer.set_cell(cell, 0, Art.floor_coords(cell.x, cell.y), alt)

		# Items and dungeon features (doors, stairs, traps, rubble)
		var obj := c if visible else terrain
		if obj != 0 and obj != 46 and not _is_wall(obj) and not _is_creature(obj) and Art.object_coords.has(char(obj)):
			object_layer.set_cell(cell, 0, Art.object_coords[char(obj)], alt)
		else:
			object_layer.erase_cell(cell)

	last_map = map
	last_light = light


func _move_entity(node: Node2D, cell: Vector2i) -> void:
	var target := _cell_center(cell)
	if node.has_meta("tween"):
		var old: Tween = node.get_meta("tween")
		if old and old.is_valid():
			old.kill()
	if node.position.distance_to(target) > TILE * 1.6:
		node.position = target # teleport, new level...
		return
	var tween := create_tween()
	tween.tween_property(node, "position", target, 0.09).set_trans(Tween.TRANS_SINE)
	node.set_meta("tween", tween)


func _update_player(cell: Vector2i) -> void:
	player.visible = true
	if cell == last_player:
		return
	var jump := last_player.x < 0 or (cell - last_player).length() > 1.6
	_move_entity(player, cell)
	if jump:
		player.position = _cell_center(cell)
		camera.reset_smoothing()
	last_player = cell


func _update_monsters(data: PackedInt32Array) -> void:
	var seen := {}
	for k in range(0, data.size(), 5):
		var id := data[k]
		var cell := Vector2i(data[k + 1], data[k + 2])
		var symbol := char(data[k + 3])
		seen[id] = true
		var node: Node2D = monsters.get(id)
		if node == null or node.get_meta("symbol", "") != symbol:
			if node != null:
				node.queue_free()
			node = _make_entity(symbol)
			node.set_meta("symbol", symbol)
			node.position = _cell_center(cell)
			world.add_child(node)
			monsters[id] = node
		else:
			_move_entity(node, cell)
	for id in monsters.keys():
		if not seen.has(id):
			monsters[id].queue_free()
			monsters.erase(id)


# --- input ----------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if game == null or not (event is InputEventKey) or not event.pressed:
		return
	var key := event as InputEventKey
	if key.keycode == KEY_F12:
		_save_screenshot()
		return
	var code := _key_code(key)
	if code >= 0:
		game.send_key(code)
		get_viewport().set_input_as_handled()


func _key_code(event: InputEventKey) -> int:
	if event.ctrl_pressed and event.keycode >= KEY_A and event.keycode <= KEY_Z:
		return event.keycode - KEY_A + 1
	match event.keycode:
		KEY_ESCAPE: return 27
		KEY_ENTER, KEY_KP_ENTER: return 13
		KEY_BACKSPACE: return 127
		KEY_TAB: return 9
		KEY_UP: return 56     # '8' - arrows move like the numeric keypad
		KEY_DOWN: return 50   # '2'
		KEY_LEFT: return 52   # '4'
		KEY_RIGHT: return 54  # '6'
		KEY_HOME: return 55   # '7' - diagonals
		KEY_PAGEUP: return 57 # '9'
		KEY_END: return 49    # '1'
		KEY_PAGEDOWN: return 51 # '3'
	if event.unicode >= 32 and event.unicode < 127:
		return event.unicode
	return -1


func _save_screenshot() -> void:
	var dir := OS.get_environment("UMORIA_GODOT_SHOT_DIR")
	if dir.is_empty():
		dir = ProjectSettings.globalize_path("user://")
	var path := "%s/godot_shot_%02d.png" % [dir, shot_counter]
	shot_counter += 1
	get_viewport().get_texture().get_image().save_png(path)
	print("Saved screenshot: ", path)


# --- scripted input (testing) -------------------------------------------------------------

func _parse_script_keys(spec: String) -> void:
	var i := 0
	while i < spec.length():
		if spec[i] == "{" and i + 3 < spec.length() and spec[i + 1] == "^" and spec[i + 3] == "}":
			script_keys.append(spec.unicode_at(i + 2) & 0x1F)
			i += 4
			continue
		if spec[i] == "{" and i + 2 < spec.length() and spec[i + 2] == "}":
			match spec[i + 1]:
				"R": script_keys.append(13)
				"E": script_keys.append(27)
				"S": script_keys.append("shot")
				"Q": script_keys.append("quit")
			i += 3
			continue
		script_keys.append(spec.unicode_at(i))
		i += 1


func _run_script() -> void:
	if script_keys.is_empty():
		return
	var next = script_keys[0]
	if next is String:
		# Screenshots/quit don't need the game to be waiting; just let
		# tweens and the camera settle (or give up waiting after 2s).
		if settle_time < 0.6 or (script_wait and settle_time < 2.0):
			return
		script_keys.pop_front()
		if next == "shot":
			_save_screenshot()
		else:
			get_tree().quit()
		return
	if script_wait or not game.is_waiting() or settle_time < 0.05:
		return
	script_keys.pop_front()
	game.send_key(next)
	script_wait = true
