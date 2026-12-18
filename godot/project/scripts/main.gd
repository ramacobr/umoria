# SPDX-License-Identifier: GPL-3.0-or-later
#
# Umoria 2.5D front end.
#
# The game engine runs inside the UmoriaGame GDExtension (on its own thread).
# Every frame we poll for a new snapshot of the game state and turn it into a
# pixel-art scene:
#
#   * the world is rendered at 320x180 with 16x16 tiles and scaled x2 to the
#     640x360 UI (itself scaled by whole numbers to the window): crisp, cheap
#   * parallax layers of castle masonry, rising embers and smoke sit behind
#     the dungeon, so the background moves with the camera
#   * walls are 2.5D (top face raised above a block front face) and y-sorted
#     with the creatures, so creatures walk behind walls
#   * lighting is a light map rendered in its own small viewport (ambient
#     darkness + lit rooms + flickering torch + wall candles) and multiplied
#     over the world; flames get an additive warm halo, the screen a vignette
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

const TILE := Art.TILE
const WORLD_SIZE := Vector2i(320, 180)
const UI_SIZE := Vector2i(640, 360)
const SPACE := 32

const LIGHT_PERMANENT := 1

const DUNGEON_AMBIENT := Color(0.20, 0.22, 0.34) # cool blue shadows
const TOWN_AMBIENT := Color(0.96, 0.90, 0.80)    # warm daylight
const ROOM_LIGHT := Color(0.46, 0.37, 0.26)      # lit rooms (added to the ambient)
const TORCH_LIGHT := Color(1.0, 0.68, 0.38)
const CANDLE_LIGHT := Color(0.80, 0.48, 0.20)
const TORCH_SCALE := 4.0
const CANDLE_SCALE := 1.4

var game: Object
var overlay: Control
var world_viewport: SubViewport
var light_viewport: SubViewport
var ambient: ColorRect
var light_layer: TileMapLayer
var lights_root: Node2D
var glow_layer: CanvasLayer
var torch_light: Sprite2D
var player_glow: Sprite2D
var floor_layer: TileMapLayer
var object_layer: TileMapLayer
var wall_layer: TileMapLayer
var world: Node2D
var player: Node2D
var camera: Camera2D

var monsters := {} # monster id -> Node2D
var decorations := {} # map index -> [node, flame, light, glow] of a wall candle
var is_town := false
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
	process_priority = 100 # after the camera, so the light map follows it exactly
	Art.init()
	_build_world()
	var vignette := TextureRect.new()
	vignette.texture = Art.make_vignette(160, 90)
	vignette.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	vignette.stretch_mode = TextureRect.STRETCH_SCALE
	vignette.size = Vector2(UI_SIZE)
	vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(vignette)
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

	# Background: three parallax layers, from far to near. They sit under the
	# light map too, so they are tinted brighter to stay faintly visible.
	_add_parallax(Art.make_castle_background(), Vector2(0.3, 0.3), Vector2.ZERO, Color(0.85, 0.82, 0.85))
	_add_parallax(Art.make_ember_layer(), Vector2(0.55, 0.55), Vector2(3.0, -9.0), Color(3.0, 3.0, 3.0))
	_add_parallax(Art.make_haze_layer(), Vector2(0.8, 0.8), Vector2(6.0, -1.5), Color(1.6, 1.6, 1.6))

	floor_layer = TileMapLayer.new()
	floor_layer.tile_set = Art.floor_tileset
	world_viewport.add_child(floor_layer)

	object_layer = TileMapLayer.new()
	object_layer.tile_set = Art.object_tileset
	world_viewport.add_child(object_layer)

	# Walls, candles and creatures share a y-sorted parent so creatures go behind walls.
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

	var embers := CPUParticles2D.new()
	embers.texture = Art.pixel_texture
	embers.amount = 8
	embers.lifetime = 1.2
	embers.position = Vector2(-6, -4)
	embers.direction = Vector2(0, -1)
	embers.spread = 30.0
	embers.gravity = Vector2(0, -10)
	embers.initial_velocity_min = 4.0
	embers.initial_velocity_max = 10.0
	embers.color_ramp = _gradient(Color(1.0, 0.78, 0.35, 1.0), Color(0.9, 0.3, 0.1, 0.0))
	player.add_child(embers)

	camera = Camera2D.new()
	camera.position_smoothing_enabled = true
	camera.position_smoothing_speed = 9.0
	player.add_child(camera)

	var dust := CPUParticles2D.new()
	dust.texture = Art.pixel_texture
	dust.amount = 36
	dust.lifetime = 8.0
	dust.preprocess = 8.0
	dust.local_coords = false
	dust.emission_shape = CPUParticles2D.EMISSION_SHAPE_RECTANGLE
	dust.emission_rect_extents = Vector2(180, 110)
	dust.direction = Vector2(1, -0.3)
	dust.spread = 60.0
	dust.gravity = Vector2(0.6, -0.4)
	dust.initial_velocity_min = 1.0
	dust.initial_velocity_max = 4.0
	dust.color = Color(1.0, 0.86, 0.62, 0.40)
	camera.add_child(dust)

	_build_lighting()


# The light map: ambient colour + additive lights, rendered in its own
# viewport with the world's camera transform and multiplied over the world.
func _build_lighting() -> void:
	light_viewport = SubViewport.new()
	light_viewport.size = WORLD_SIZE
	light_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	light_viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	light_viewport.snap_2d_transforms_to_pixel = true
	add_child(light_viewport)

	var ambient_layer := CanvasLayer.new()
	ambient_layer.layer = -1
	light_viewport.add_child(ambient_layer)
	ambient = ColorRect.new()
	ambient.size = Vector2(WORLD_SIZE)
	ambient.color = DUNGEON_AMBIENT
	ambient_layer.add_child(ambient)

	light_layer = TileMapLayer.new()
	light_layer.tile_set = Art.light_tileset
	light_layer.material = _additive()
	light_layer.modulate = ROOM_LIGHT
	light_viewport.add_child(light_layer)

	lights_root = Node2D.new()
	light_viewport.add_child(lights_root)

	torch_light = _light_sprite(TORCH_LIGHT, TORCH_SCALE)
	light_viewport.add_child(torch_light)

	var shade_layer := CanvasLayer.new()
	shade_layer.layer = 1
	world_viewport.add_child(shade_layer)
	var shade := TextureRect.new()
	shade.texture = light_viewport.get_texture()
	shade.size = Vector2(WORLD_SIZE)
	var multiply := CanvasItemMaterial.new()
	multiply.blend_mode = CanvasItemMaterial.BLEND_MODE_MUL
	shade.material = multiply
	shade_layer.add_child(shade)

	# Warm halos around flames, added on top of the lit scene.
	glow_layer = CanvasLayer.new()
	glow_layer.layer = 2
	glow_layer.follow_viewport_enabled = true
	world_viewport.add_child(glow_layer)
	player_glow = Sprite2D.new()
	player_glow.texture = Art.glow_texture
	player_glow.material = _additive()
	player_glow.scale = Vector2(1.3, 1.3)
	glow_layer.add_child(player_glow)


static func _additive() -> CanvasItemMaterial:
	var mat := CanvasItemMaterial.new()
	mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	return mat


func _light_sprite(color: Color, scale: float) -> Sprite2D:
	var sprite := Sprite2D.new()
	sprite.texture = Art.light_texture
	sprite.material = _additive()
	sprite.modulate = color
	sprite.scale = Vector2.ONE * scale
	return sprite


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
	shadow.position = Vector2(0, 6)
	node.add_child(shadow)
	var body := Sprite2D.new()
	body.name = "Body"
	body.texture = Art.entity_texture(symbol)
	body.position = Vector2(0, -2)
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
	light_viewport.canvas_transform = world_viewport.canvas_transform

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
	# torch and candle flicker
	var flicker := sin(anim_time * 9.0) * 0.03 + sin(anim_time * 23.0) * 0.02
	torch_light.position = player.position.round()
	torch_light.scale = Vector2.ONE * TORCH_SCALE * (1.0 + flicker)
	player_glow.position = torch_light.position + Vector2(-6, -4)
	player_glow.modulate.a = 0.35 + flicker * 2.0
	for deco in decorations.values():
		var phase: float = deco[0].get_meta("phase")
		var f := sin(anim_time * 11.0 + phase) * 0.06 + sin(anim_time * 27.0 + phase * 2.0) * 0.04
		deco[1].frame = int(anim_time * 7.0 + phase) % 2
		deco[2].scale = Vector2.ONE * CANDLE_SCALE * (1.0 + f)
		deco[3].modulate.a = 0.45 + f * 2.5


func _bob(node: Node2D) -> void:
	var body: Sprite2D = node.get_node("Body")
	var phase: float = node.get_meta("phase", 0.0)
	body.position.y = -2.0 - (1.0 if sin(anim_time * 3.0 + phase) > 0.55 else 0.0)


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
	light_layer.clear()
	for deco in decorations.values():
		for node in deco:
			node.queue_free()
	decorations.clear()
	for node in monsters.values():
		node.queue_free()
	monsters.clear()
	last_player = Vector2i(-1, -1)
	is_town = level == 0
	ambient.color = TOWN_AMBIENT if is_town else DUNGEON_AMBIENT
	torch_light.visible = not is_town
	player_glow.visible = not is_town
	camera.limit_left = -TILE * 2
	camera.limit_top = -TILE * 2
	camera.limit_right = size.x * TILE + TILE * 2
	camera.limit_bottom = size.y * TILE + TILE * 2


static func _is_wall(c: int) -> bool:
	return Art.WALL_SYMBOLS.contains(char(c))


static func _is_creature(c: int) -> bool:
	return c == 64 or (c >= 65 and c <= 90) or (c >= 97 and c <= 122)


func _is_border(cell: Vector2i) -> bool:
	return cell.x == 0 or cell.y == 0 or cell.x == map_size.x - 1 or cell.y == map_size.y - 1


func _update_map(map: PackedByteArray, light: PackedByteArray) -> void:
	var full := last_map.size() != map.size()
	var walls_changed: Array[int] = []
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
		var alt := Art.ALT_NORMAL if visible else Art.ALT_REMEMBERED

		if terrain == 0:
			floor_layer.erase_cell(cell)
			wall_layer.erase_cell(cell)
		elif _is_wall(terrain):
			floor_layer.erase_cell(cell)
			wall_layer.set_cell(cell, 0, Art.wall_coords(char(terrain), cell.x, cell.y, is_town, _is_border(cell)), alt)
			walls_changed.append(i)
		else:
			wall_layer.erase_cell(cell)
			floor_layer.set_cell(cell, 0, Art.floor_coords(cell.x, cell.y, is_town), alt)

		# Permanently lit rooms light up the light map.
		if visible and terrain != 0 and l & LIGHT_PERMANENT and not is_town:
			light_layer.set_cell(cell, 0, Vector2i(1 if _is_wall(terrain) else 0, 0))
		else:
			light_layer.erase_cell(cell)

		# Items and dungeon features (doors, stairs, traps, rubble)
		var obj := c if visible else terrain
		if obj != 0 and obj != 46 and not _is_wall(obj) and not _is_creature(obj) and Art.object_coords.has(char(obj)):
			object_layer.set_cell(cell, 0, Art.object_coords[char(obj)], alt)
		else:
			object_layer.erase_cell(cell)

	last_map = map
	last_light = light
	for i in walls_changed:
		_maybe_add_candle(i, light[i])


# Lit rooms get candle sconces on some of the walls that face the room.
func _maybe_add_candle(i: int, l: int) -> void:
	if is_town or decorations.has(i) or (l & LIGHT_PERMANENT) == 0:
		return
	var below := i + map_size.x
	if below >= known.size() or known[below] == 0 or _is_wall(known[below]):
		return
	var cell := Vector2i(i % map_size.x, i / map_size.x)
	if Art.hash2(cell.x * 3 + 1, cell.y * 7) % 5 != 0:
		return
	var pos := _cell_center(cell) + Vector2(0, 1)
	var node := Node2D.new()
	node.position = pos
	node.set_meta("phase", randf() * TAU)
	var sconce := Sprite2D.new()
	sconce.texture = Art.sconce_texture
	sconce.centered = false
	sconce.position = Vector2(-2, -3)
	node.add_child(sconce)
	var flame := Sprite2D.new()
	flame.texture = Art.flame_texture
	flame.hframes = 2
	flame.centered = false
	flame.position = Vector2(-1, -8)
	node.add_child(flame)
	world.add_child(node)
	var light := _light_sprite(CANDLE_LIGHT, CANDLE_SCALE)
	light.position = pos + Vector2(0, -6)
	lights_root.add_child(light)
	var glow := Sprite2D.new()
	glow.texture = Art.glow_texture
	glow.material = _additive()
	glow.scale = Vector2(0.8, 0.8)
	glow.position = pos + Vector2(0, -6)
	glow_layer.add_child(glow)
	decorations[i] = [node, flame, light, glow]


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
	if trace:
		light_viewport.get_texture().get_image().save_png(path.replace(".png", "_light.png"))
		print("[godot] player=%s canvas=%s light=%s" % [player.position, world_viewport.canvas_transform.origin, light_viewport.canvas_transform.origin])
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
