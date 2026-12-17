// SPDX-License-Identifier: GPL-3.0-or-later

#include "umoria_game.h"

#include <godot_cpp/core/class_db.hpp>

#include <cstring>

using namespace godot;

UmoriaGame::~UmoriaGame() {
    stop_game();
}

void UmoriaGame::_bind_methods() {
    ClassDB::bind_method(D_METHOD("start_game", "data_dir", "save_path", "new_game", "seed", "wizard"), &UmoriaGame::start_game);
    ClassDB::bind_method(D_METHOD("stop_game"), &UmoriaGame::stop_game);
    ClassDB::bind_method(D_METHOD("send_key", "key"), &UmoriaGame::send_key);
    ClassDB::bind_method(D_METHOD("poll"), &UmoriaGame::poll);
    ClassDB::bind_method(D_METHOD("is_running"), &UmoriaGame::is_running);
    ClassDB::bind_method(D_METHOD("is_waiting"), &UmoriaGame::is_waiting);
    ClassDB::bind_method(D_METHOD("has_map"), &UmoriaGame::has_map);
    ClassDB::bind_method(D_METHOD("get_screen_text"), &UmoriaGame::get_screen_text);
    ClassDB::bind_method(D_METHOD("get_screen_tiles"), &UmoriaGame::get_screen_tiles);
    ClassDB::bind_method(D_METHOD("get_cursor"), &UmoriaGame::get_cursor);
    ClassDB::bind_method(D_METHOD("get_map_size"), &UmoriaGame::get_map_size);
    ClassDB::bind_method(D_METHOD("get_map"), &UmoriaGame::get_map);
    ClassDB::bind_method(D_METHOD("get_map_light"), &UmoriaGame::get_map_light);
    ClassDB::bind_method(D_METHOD("get_player_position"), &UmoriaGame::get_player_position);
    ClassDB::bind_method(D_METHOD("get_depth"), &UmoriaGame::get_depth);
    ClassDB::bind_method(D_METHOD("get_monsters"), &UmoriaGame::get_monsters);
}

void UmoriaGame::_notification(int what) {
    if (what == NOTIFICATION_PREDELETE || what == NOTIFICATION_WM_CLOSE_REQUEST) {
        stop_game();
    }
}

bool UmoriaGame::start_game(const String &data_dir, const String &save_path, bool new_game, int64_t seed, bool wizard) {
    umoria_bridge::StartOptions options;
    options.data_dir = data_dir.utf8().get_data();
    options.save_path = save_path.utf8().get_data();
    options.new_game = new_game;
    options.seed = (uint32_t) seed;
    options.wizard = wizard;
    started = umoria_bridge::start(options);
    return started;
}

void UmoriaGame::stop_game() {
    if (started) {
        umoria_bridge::stop();
        started = false;
    }
}

void UmoriaGame::send_key(int64_t key) {
    umoria_bridge::sendKey((int) key);
}

bool UmoriaGame::poll() {
    return umoria_bridge::latestSnapshot(snapshot.version, snapshot);
}

bool UmoriaGame::is_running() const {
    return snapshot.running;
}

bool UmoriaGame::is_waiting() const {
    return snapshot.waiting;
}

bool UmoriaGame::has_map() const {
    return snapshot.has_map;
}

static PackedByteArray toBytes(const uint8_t *data, int64_t size) {
    PackedByteArray bytes;
    bytes.resize(size);
    std::memcpy(bytes.ptrw(), data, (size_t) size);
    return bytes;
}

PackedByteArray UmoriaGame::get_screen_text() const {
    return toBytes(snapshot.screen, umoria_bridge::SCREEN_ROWS * umoria_bridge::SCREEN_COLS);
}

PackedByteArray UmoriaGame::get_screen_tiles() const {
    return toBytes(snapshot.screen_tiles, umoria_bridge::SCREEN_ROWS * umoria_bridge::SCREEN_COLS);
}

Vector2i UmoriaGame::get_cursor() const {
    return Vector2i(snapshot.cursor_x, snapshot.cursor_y);
}

Vector2i UmoriaGame::get_map_size() const {
    return Vector2i(snapshot.map_cols, snapshot.map_rows);
}

// Map rows are stored with a stride of MAP_MAX_COLS; return them packed.
static PackedByteArray packMap(const uint8_t *data, int rows, int cols) {
    PackedByteArray bytes;
    bytes.resize((int64_t) rows * cols);
    uint8_t *out = bytes.ptrw();
    for (int y = 0; y < rows; y++) {
        std::memcpy(out + (size_t) y * cols, data + (size_t) y * umoria_bridge::MAP_MAX_COLS, (size_t) cols);
    }
    return bytes;
}

PackedByteArray UmoriaGame::get_map() const {
    return packMap(snapshot.map, snapshot.map_rows, snapshot.map_cols);
}

PackedByteArray UmoriaGame::get_map_light() const {
    return packMap(snapshot.light, snapshot.map_rows, snapshot.map_cols);
}

Vector2i UmoriaGame::get_player_position() const {
    return Vector2i(snapshot.player_x, snapshot.player_y);
}

int64_t UmoriaGame::get_depth() const {
    return snapshot.depth;
}

PackedInt32Array UmoriaGame::get_monsters() const {
    PackedInt32Array result;
    result.resize((int64_t) snapshot.monsters.size() * 5);
    int64_t i = 0;
    for (const auto &monster : snapshot.monsters) {
        result.set(i++, monster.id);
        result.set(i++, monster.x);
        result.set(i++, monster.y);
        result.set(i++, monster.symbol);
        result.set(i++, monster.creature_id);
    }
    return result;
}
