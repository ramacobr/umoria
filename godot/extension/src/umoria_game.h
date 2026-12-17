// SPDX-License-Identifier: GPL-3.0-or-later

#pragma once

#include "umoria_bridge.h"

#include <godot_cpp/classes/node.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2i.hpp>

namespace godot {

// Runs the Umoria game engine on a background thread and exposes read-only
// snapshots of its state to GDScript. Call poll() once per frame.
class UmoriaGame : public Node {
    GDCLASS(UmoriaGame, Node)

public:
    UmoriaGame() = default;
    ~UmoriaGame() override;

    bool start_game(const String &data_dir, const String &save_path, bool new_game, int64_t seed, bool wizard);
    void stop_game();
    void send_key(int64_t key);

    bool poll();
    bool is_running() const;
    bool is_waiting() const;
    bool has_map() const;

    PackedByteArray get_screen_text() const;
    PackedByteArray get_screen_tiles() const;
    Vector2i get_cursor() const;

    Vector2i get_map_size() const;
    PackedByteArray get_map() const;
    PackedByteArray get_map_light() const;
    Vector2i get_player_position() const;
    int64_t get_depth() const;

    // Flattened groups of 5 ints: [id, x, y, symbol, creature_id, ...]
    PackedInt32Array get_monsters() const;

protected:
    static void _bind_methods();
    void _notification(int what);

private:
    umoria_bridge::Snapshot snapshot;
    bool started = false;
};

} // namespace godot
