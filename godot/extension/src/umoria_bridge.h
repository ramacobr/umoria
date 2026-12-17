// SPDX-License-Identifier: GPL-3.0-or-later
//
// Bridge between the Umoria game thread and the Godot main thread.
//
// Umoria is written as a blocking program: deep inside its call stack it
// waits for a key press. It therefore runs on its own thread, talking to
// the outside world only through the curses-compatible shim (godot_curses.cpp).
//
// Whenever the game is about to wait for input (or periodically while it
// is busy, e.g. running or resting) it publishes a snapshot of everything a
// renderer needs: the 80x24 text screen, the dungeon symbols, light flags,
// the player position and the visible monsters. The Godot side only ever
// reads these snapshots, so it never touches live game data.

#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace umoria_bridge {

constexpr int SCREEN_ROWS = 24;
constexpr int SCREEN_COLS = 80;
constexpr int MAP_MAX_ROWS = 66;
constexpr int MAP_MAX_COLS = 198;

// Light flags per map cell
constexpr uint8_t LIGHT_PERMANENT = 1; // lit room / remembered wall
constexpr uint8_t LIGHT_TEMPORARY = 2; // currently lit by the player's light
constexpr uint8_t LIGHT_FIELD_MARK = 4;

struct MonsterInfo {
    int id;          // index into the monster table, stable while it lives
    int x;
    int y;
    int symbol;      // ASCII symbol of the creature
    int creature_id; // index into the creature list (kind of monster)
};

struct Snapshot {
    uint64_t version = 0;
    bool running = false; // game thread alive
    bool waiting = false; // blocked waiting for a key
    bool has_map = false; // a character exists and a level is loaded

    uint8_t screen[SCREEN_ROWS * SCREEN_COLS] = {};
    uint8_t screen_tiles[SCREEN_ROWS * SCREEN_COLS] = {};
    int cursor_y = 0;
    int cursor_x = 0;

    int map_rows = 0;
    int map_cols = 0;
    uint8_t map[MAP_MAX_ROWS * MAP_MAX_COLS] = {};
    uint8_t light[MAP_MAX_ROWS * MAP_MAX_COLS] = {};
    int player_x = 0;
    int player_y = 0;
    int depth = 0;
    std::vector<MonsterInfo> monsters;
};

struct StartOptions {
    std::string data_dir;  // directory holding data/, scores.dat, LICENSE
    std::string save_path; // absolute path of the save game file
    bool new_game = false;
    uint32_t seed = 0;
    bool wizard = false;
};

bool start(const StartOptions &options);
void stop();
bool isRunning();
void sendKey(int key);

// Copies the latest snapshot if it is newer than `known_version`.
bool latestSnapshot(uint64_t known_version, Snapshot &out);

} // namespace umoria_bridge
