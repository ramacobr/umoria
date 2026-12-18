# Umoria 2.5D (Godot 4 front end) — prototype

A pixel-art, 2.5D front end for Umoria built with Godot 4. The original game
engine runs unchanged inside a GDExtension; Godot only draws it.

## Build and run

Requirements: Godot 4.5+ (tested with 4.8), CMake 3.17+, a C++17 compiler.

```sh
cd godot/extension
git clone --depth 1 -b 4.5 https://github.com/godotengine/godot-cpp.git   # once
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j8

# first time only: let Godot import the project (registers the extension)
godot --headless --path ../project --import

# play
godot --path ../project
```

The build writes `project/bin/libumoria.*` and copies Umoria's data files to
`project/umoria_data/`. Saves go to Godot's `user://umoria.sav`.

Controls are the classic Umoria keys (`?` for help). Arrow keys and
Home/End/PageUp/PageDown move (including diagonals); `F12` saves a screenshot.

## How it works

```
 Godot main thread                         Umoria game thread
 ─────────────────                         ──────────────────
 main.gd  ── send_key() ──────────────▶   getch() (blocking)
          ◀── poll(): snapshot ────────   publishes screen + map + monsters
 TileMapLayers, sprites, overlay           whenever it waits for a key
```

* **Engine as a library** — `extension/` compiles every Umoria source file
  except `main.cpp` together with `godot_curses.cpp`, a thread-safe implementation
  of the small curses API used by `src/ui_io.cpp` (`src/curses_shim.h`).
  The game runs on its own thread and publishes snapshots (80x24 text screen,
  full map symbols and light flags, player, visible monsters with stable ids);
  GDScript only reads those snapshots, never live game data.
* **Style** — warm, candle-lit medieval pixel art: 16x16 masonry, worn
  flagstones with moss, grass, timber-framed houses with tiled roofs and lit
  windows, outlined and top-lit sprites, a knight in a red tabard as the player.
* **World** — rendered at 320x180 in a SubViewport and scaled x2 to a 640x360
  UI, which Godot scales by whole numbers to the window: crisp pixels, low cost.
* **2.5D** — walls are 16x24 tiles (raised top face + block front face) y-sorted
  together with creatures, so creatures can stand behind walls.
* **Moving background** — three Parallax2D layers (castle masonry, rising
  embers, drifting smoke) show through the unexplored parts of the dungeon.
* **Light** — a light map rendered in its own small viewport (cool ambient
  darkness, lit rooms, a banded flickering torch, candle sconces placed on the
  walls of lit rooms) is multiplied over the world; flames get an additive warm
  halo and the screen a stepped vignette. Town levels use warm daylight.
* **Motion** — turn based, but the player and monsters slide between cells with
  short tweens; idle 1px bobbing, torch embers and floating dust particles.
* **Text** — menus, inventory, stores and messages come from Umoria's own text
  screen and are drawn with the 8x8 bitmap font on panels over the world.
* **Art** — no binary assets: textures are generated at start-up from the same
  pixel strings as the SDL2 front end (`tools/gen_art_data.py` converts
  `src/sdl_assets.h` into `project/scripts/art_data.gd`) plus noise.

Measured on an Apple M4: 120 fps (vsync), 0.4–0.8 ms of script time per frame,
20–45 draw calls.

## Testing helpers

Environment variables read by `project/scripts/main.gd`:

| Variable | Meaning |
|---|---|
| `UMORIA_GODOT_NEW=1` | start a new game |
| `UMORIA_GODOT_SEED=n` | game seed |
| `UMORIA_GODOT_WIZARD=1` | wizard (debug) mode |
| `UMORIA_GODOT_SAVE=path` | save file |
| `UMORIA_GODOT_KEYS=...` | scripted keys: `{R}` Return, `{E}` Escape, `{^X}` Ctrl-X, `{S}` screenshot, `{Q}` quit |
| `UMORIA_GODOT_SHOT_DIR=dir` | where screenshots are written |
| `UMORIA_GODOT_TRACE=1` | log snapshots, fps and frame time (C++ and GDScript) |

Example: walk into the dungeon with wizard mode and take a screenshot:

```sh
UMORIA_GODOT_NEW=1 UMORIA_GODOT_WIZARD=1 UMORIA_GODOT_SEED=777 \
UMORIA_GODOT_KEYS="  yam{E}aTester{R} {^D}2{R}we {^T}{^T}{^T}{^T}{^T}{^T}{S}{Q}" \
godot --path godot/project
```

## Known limitations

* One game per process (Umoria uses global state); quitting the game closes the app.
* Spell bolts and other effects drawn only on the text screen are not shown in the world yet.
* Monsters and items without dedicated 16x16 art are upscaled from the 8x8
  sprites (Scale2x); monsters without any art are drawn as outlined letters.
* Only macOS arm64 has been built and tested; Linux/Windows entries in
  `umoria.gdextension` are placeholders.
* Exporting a release build would need the data files packaged outside the `.pck`.
