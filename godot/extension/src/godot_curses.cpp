// SPDX-License-Identifier: GPL-3.0-or-later
//
// curses-compatible layer for the Godot front end (see src/curses_shim.h)
// plus the game thread and snapshot publishing (see umoria_bridge.h).

#include "umoria_bridge.h"

#include "headers.h"
#include "curses_shim.h"

#include <pthread.h>
#include <unistd.h>

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mutex>
#include <thread>

// Game entry points (game_run.cpp / scores.cpp)
void startMoria(uint32_t seed, bool start_new_game, bool roguelike_keys);
bool initializeScoreFile();

namespace {

using umoria_bridge::SCREEN_COLS;
using umoria_bridge::SCREEN_ROWS;

struct Cell {
    char ch = ' ';
    bool tile = false;
};

// Shared state between the game thread and the Godot main thread
std::mutex state_mutex;
std::condition_variable key_available;
std::deque<int> key_queue;
bool quit_requested = false;
bool game_running = false;
umoria_bridge::Snapshot published;
std::thread game_thread;

std::chrono::steady_clock::time_point last_map_publish;

// UMORIA_GODOT_TRACE=1 logs the game thread's input calls (debugging aid)
bool trace_enabled = std::getenv("UMORIA_GODOT_TRACE") != nullptr;
long trace_checks = 0;

} // namespace

struct WINDOW {
    Cell cells[SCREEN_ROWS][SCREEN_COLS];
    int cy = 0;
    int cx = 0;
};

static WINDOW screen_window;
static WINDOW curscr_window;

WINDOW *stdscr = &screen_window;
WINDOW *curscr = &curscr_window;
int LINES = SCREEN_ROWS;
int COLS = SCREEN_COLS;

// --- Snapshot publishing (game thread only) ---------------------------------

// Same as caveGetTileSymbol(), minus the hallucination branch which would
// consume random numbers and change the game.
static char mapSymbol(int y, int x) {
    Tile_t const &tile = dg.floor[y][x];

    if (tile.creature_id == 1) {
        return '@';
    }
    if ((py.flags.status & config::player::status::PY_BLIND) != 0u) {
        return ' ';
    }
    if (tile.creature_id > 1 && monsters[tile.creature_id].lit) {
        return (char) creatures_list[monsters[tile.creature_id].creature_id].sprite;
    }
    if (!tile.permanent_light && !tile.temporary_light && !tile.field_mark) {
        return ' ';
    }
    if (tile.treasure_id != 0 && game.treasure.list[tile.treasure_id].category_id != TV_INVIS_TRAP) {
        return (char) game.treasure.list[tile.treasure_id].sprite;
    }
    if (tile.feature_id <= MAX_CAVE_FLOOR) {
        return '.';
    }
    if (tile.feature_id == TILE_GRANITE_WALL || tile.feature_id == TILE_BOUNDARY_WALL || !config::options::highlight_seams) {
        return '#';
    }
    return '%';
}

// Must be called with state_mutex held.
static void publishScreenLocked() {
    for (int y = 0; y < SCREEN_ROWS; y++) {
        for (int x = 0; x < SCREEN_COLS; x++) {
            published.screen[y * SCREEN_COLS + x] = (uint8_t) (stdscr->cells[y][x].ch & 0x7F);
            published.screen_tiles[y * SCREEN_COLS + x] = stdscr->cells[y][x].tile ? 1 : 0;
        }
    }
    published.cursor_y = stdscr->cy;
    published.cursor_x = stdscr->cx;
}

// Must be called with state_mutex held, from the game thread.
static void publishMapLocked() {
    bool has_map = game.character_generated && dg.height > 0 && dg.width > 0;
    published.has_map = has_map;
    published.monsters.clear();
    if (!has_map) {
        return;
    }

    int rows = dg.height < umoria_bridge::MAP_MAX_ROWS ? dg.height : umoria_bridge::MAP_MAX_ROWS;
    int cols = dg.width < umoria_bridge::MAP_MAX_COLS ? dg.width : umoria_bridge::MAP_MAX_COLS;
    published.map_rows = rows;
    published.map_cols = cols;

    for (int y = 0; y < rows; y++) {
        for (int x = 0; x < cols; x++) {
            Tile_t const &tile = dg.floor[y][x];
            int index = y * umoria_bridge::MAP_MAX_COLS + x;
            published.map[index] = (uint8_t) mapSymbol(y, x);

            uint8_t light = 0;
            if (tile.permanent_light) {
                light |= umoria_bridge::LIGHT_PERMANENT;
            }
            if (tile.temporary_light) {
                light |= umoria_bridge::LIGHT_TEMPORARY;
            }
            if (tile.field_mark) {
                light |= umoria_bridge::LIGHT_FIELD_MARK;
            }
            published.light[index] = light;

            if (tile.creature_id > 1 && monsters[tile.creature_id].lit) {
                Monster_t const &monster = monsters[tile.creature_id];
                published.monsters.push_back(umoria_bridge::MonsterInfo{
                    (int) tile.creature_id,
                    x,
                    y,
                    (int) creatures_list[monster.creature_id].sprite,
                    (int) monster.creature_id,
                });
            }
        }
    }

    published.player_x = py.pos.x;
    published.player_y = py.pos.y;
    published.depth = dg.current_level;
    last_map_publish = std::chrono::steady_clock::now();
}

// Publishes the screen, and the map when `force_map` or when the last map
// publish is older than ~30ms (keeps running/resting animated, but cheap).
static void publish(bool force_map) {
    std::lock_guard<std::mutex> lock(state_mutex);
    publishScreenLocked();
    auto now = std::chrono::steady_clock::now();
    if (force_map || now - last_map_publish > std::chrono::milliseconds(30)) {
        publishMapLocked();
    }
    published.version++;
}

// --- curses API (game thread) ----------------------------------------------

WINDOW *initscr() {
    *stdscr = WINDOW();
    return stdscr;
}

int endwin() {
    return OK;
}

WINDOW *newwin(int, int, int, int) {
    return new WINDOW();
}

int raw() { return OK; }
int noecho() { return OK; }
int nonl() { return OK; }
int keypad(WINDOW *, bool) { return OK; }
int set_escdelay(int) { return OK; }
int timeout(int) { return OK; }

int clear() {
    *stdscr = WINDOW();
    return OK;
}

int refresh() {
    publish(false);
    return OK;
}

int wrefresh(WINDOW *) {
    return refresh();
}

int move(int y, int x) {
    if (y < 0 || y >= SCREEN_ROWS || x < 0 || x >= SCREEN_COLS) {
        return ERR;
    }
    stdscr->cy = y;
    stdscr->cx = x;
    return OK;
}

int clrtoeol() {
    for (int x = stdscr->cx; x < SCREEN_COLS; x++) {
        stdscr->cells[stdscr->cy][x] = Cell();
    }
    return OK;
}

int clrtobot() {
    clrtoeol();
    for (int y = stdscr->cy + 1; y < SCREEN_ROWS; y++) {
        for (auto &cell : stdscr->cells[y]) {
            cell = Cell();
        }
    }
    return OK;
}

static int putCell(int ch, bool tile) {
    if (stdscr->cy >= SCREEN_ROWS || stdscr->cx >= SCREEN_COLS) {
        return ERR;
    }
    stdscr->cells[stdscr->cy][stdscr->cx] = Cell{(char) ch, tile};
    if (stdscr->cx < SCREEN_COLS - 1) {
        stdscr->cx++;
    } else if (stdscr->cy < SCREEN_ROWS - 1) {
        stdscr->cx = 0;
        stdscr->cy++;
    }
    return OK;
}

int addch(int ch) {
    return putCell(ch, false);
}

int mvaddch(int y, int x, int ch) {
    if (move(y, x) == ERR) {
        return ERR;
    }
    return putCell(ch, false);
}

int shimMvAddTile(int y, int x, int ch) {
    if (move(y, x) == ERR) {
        return ERR;
    }
    return putCell(ch, true);
}

int addstr(const char *str) {
    for (const char *p = str; *p != '\0'; p++) {
        if (putCell(*p, false) == ERR) {
            return ERR;
        }
    }
    return OK;
}

int mvaddstr(int y, int x, const char *str) {
    if (move(y, x) == ERR) {
        return ERR;
    }
    return addstr(str);
}

int getch() {
    if (trace_enabled) {
        std::fprintf(stderr, "[umoria] getch (after %ld key checks)\n", trace_checks);
        trace_checks = 0;
    }
    std::unique_lock<std::mutex> lock(state_mutex);

    if (key_queue.empty() && !quit_requested) {
        publishScreenLocked();
        publishMapLocked();
        published.waiting = true;
        published.version++;

        key_available.wait(lock, [] { return !key_queue.empty() || quit_requested; });

        published.waiting = false;
        published.version++;
    }

    if (quit_requested) {
        return EOF;
    }

    int ch = key_queue.front();
    key_queue.pop_front();
    return ch;
}

int shimCheckForKeyPress(int microseconds) {
    if (trace_enabled && (++trace_checks % 2000) == 1) {
        std::fprintf(stderr, "[umoria] key check #%ld (%d us) level=%d turn=%d\n", trace_checks, microseconds, (int) dg.current_level, (int) dg.game_turn);
    }
    publish(false);

    std::unique_lock<std::mutex> lock(state_mutex);
    if (key_queue.empty() && !quit_requested && microseconds > 0) {
        key_available.wait_for(lock, std::chrono::microseconds(microseconds),
                               [] { return !key_queue.empty() || quit_requested; });
    }
    if (quit_requested) {
        return -1;
    }
    if (!key_queue.empty()) {
        key_queue.pop_front();
        return 1;
    }
    return 0;
}

int mvcur(int, int, int, int) {
    return OK;
}

int overwrite(const WINDOW *src, WINDOW *dst) {
    std::memcpy(dst->cells, src->cells, sizeof(src->cells));
    return OK;
}

int touchwin(WINDOW *) {
    return OK;
}

int shimGetY(const WINDOW *win) {
    return win->cy;
}

int shimGetX(const WINDOW *win) {
    return win->cx;
}

void shimExitGameThread() {
    {
        std::lock_guard<std::mutex> lock(state_mutex);
        game_running = false;
        published.running = false;
        published.waiting = false;
        published.version++;
    }
    pthread_exit(nullptr);
}

// --- Bridge API (Godot main thread) -------------------------------------------

namespace umoria_bridge {

static void gameThreadMain(StartOptions options) {
    // Umoria opens its data files with relative paths.
    if (chdir(options.data_dir.c_str()) != 0) {
        shimExitGameThread();
    }

    if (!initializeScoreFile()) {
        shimExitGameThread();
    }

    config::files::save_game = options.save_path;
    game.to_be_wizard = options.wizard;

    // Sets up the screen and the spare window used to save/restore it.
    if (!terminalInitialize()) {
        shimExitGameThread();
    }
    startMoria(options.seed, options.new_game, false);

    shimExitGameThread();
}

bool start(const StartOptions &options) {
    {
        std::lock_guard<std::mutex> lock(state_mutex);
        if (game_running) {
            return false;
        }
        game_running = true;
        quit_requested = false;
        key_queue.clear();
        published.running = true;
        published.version++;
    }

    if (game_thread.joinable()) {
        game_thread.join();
    }
    game_thread = std::thread(gameThreadMain, options);
    return true;
}

void stop() {
    {
        std::lock_guard<std::mutex> lock(state_mutex);
        quit_requested = true;
    }
    key_available.notify_all();

    if (!game_thread.joinable()) {
        return;
    }

    // The game reacts to end-of-input by saving and ending; give it a moment.
    for (int i = 0; i < 200 && isRunning(); i++) {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    if (isRunning()) {
        game_thread.detach();
    } else {
        game_thread.join();
    }
}

bool isRunning() {
    std::lock_guard<std::mutex> lock(state_mutex);
    return game_running;
}

void sendKey(int key) {
    {
        std::lock_guard<std::mutex> lock(state_mutex);
        key_queue.push_back(key);
    }
    key_available.notify_all();
}

bool latestSnapshot(uint64_t known_version, Snapshot &out) {
    std::lock_guard<std::mutex> lock(state_mutex);
    if (published.version == known_version) {
        return false;
    }
    out = published;
    return true;
}

} // namespace umoria_bridge
