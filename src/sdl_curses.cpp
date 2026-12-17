// SPDX-License-Identifier: GPL-3.0-or-later
//
// curses-compatible screen layer rendered with SDL2 (see curses_shim.h).

#include "curses_shim.h"
#include "sdl_assets.h"

#include <SDL.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>

namespace {

constexpr int SCREEN_ROWS = 24;
constexpr int SCREEN_COLS = 80;
constexpr int CELL = 8;          // art pixels per cell
constexpr int DEFAULT_SCALE = 2; // initial window scale

struct Cell {
    char ch = ' ';
    bool tile = false; // true when written by shimMvAddTile()
};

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

static SDL_Window *sdl_window = nullptr;
static SDL_Renderer *sdl_renderer = nullptr;
static SDL_Texture *glyph_textures[128] = {nullptr};
static SDL_Texture *sprite_textures[128] = {nullptr};
static SDL_Texture *floor_texture = nullptr;
static std::deque<int> key_queue;
static std::deque<int> script_queue; // UMORIA_SDL_KEYS; only read by blocking getch()
static bool quit_requested = false;
static bool waiting_for_input = false;
static int screenshot_counter = 0;

// Pseudo keys used by the scripted input (UMORIA_SDL_KEYS) test helper.
constexpr int KEY_SCRIPT_SCREENSHOT = 0x1000;
constexpr int KEY_SCRIPT_QUIT = 0x1001;

static const SDL_Color COLOR_BACKGROUND = {14, 12, 20, 255};
static const SDL_Color COLOR_TEXT = {204, 204, 214, 255};
static const SDL_Color COLOR_MONSTER_LOWER = {240, 150, 60, 255};
static const SDL_Color COLOR_MONSTER_UPPER = {236, 72, 72, 255};
static const SDL_Color COLOR_OTHER_TILE = {240, 214, 90, 255};

// --- Asset creation ---------------------------------------------------------

static bool paletteLookup(char key, SDL_Color &out) {
    for (const auto &entry : sdl_palette) {
        if (entry.key == key) {
            out = SDL_Color{entry.r, entry.g, entry.b, 255};
            return true;
        }
    }
    return false;
}

static SDL_Texture *createTextureFromPixels(const uint32_t *pixels) {
    SDL_Texture *texture = SDL_CreateTexture(sdl_renderer, SDL_PIXELFORMAT_RGBA32, SDL_TEXTUREACCESS_STATIC, CELL, CELL);
    if (texture == nullptr) {
        return nullptr;
    }
    SDL_UpdateTexture(texture, nullptr, pixels, CELL * (int) sizeof(uint32_t));
    SDL_SetTextureBlendMode(texture, SDL_BLENDMODE_BLEND);
    return texture;
}

static uint32_t packRGBA(SDL_Color c) {
    // SDL_PIXELFORMAT_RGBA32 is byte order R,G,B,A in memory
    uint8_t bytes[4] = {c.r, c.g, c.b, c.a};
    uint32_t value;
    std::memcpy(&value, bytes, sizeof(value));
    return value;
}

static SDL_Texture *createSpriteTexture(const char *const rows[8], char roof = 0) {
    uint32_t pixels[CELL * CELL];
    for (int y = 0; y < CELL; y++) {
        for (int x = 0; x < CELL; x++) {
            char key = rows[y][x];
            if (key == 'X') {
                key = roof;
            }
            SDL_Color color{0, 0, 0, 0};
            if (key != '.' && !paletteLookup(key, color)) {
                color = SDL_Color{255, 0, 255, 255}; // make mistakes obvious
            }
            pixels[y * CELL + x] = packRGBA(color);
        }
    }
    return createTextureFromPixels(pixels);
}

static void createAssets() {
    SDL_Color white{255, 255, 255, 255};
    SDL_Color clear{0, 0, 0, 0};

    for (int ch = 0x20; ch <= 0x7E; ch++) {
        uint32_t pixels[CELL * CELL];
        const uint8_t *glyph = sdl_font8x8[ch - 0x20];
        for (int y = 0; y < CELL; y++) {
            for (int x = 0; x < CELL; x++) {
                bool set = ((glyph[y] >> x) & 1) != 0;
                pixels[y * CELL + x] = packRGBA(set ? white : clear);
            }
        }
        glyph_textures[ch] = createTextureFromPixels(pixels);
    }

    for (const auto &sprite : sdl_sprites) {
        sprite_textures[(uint8_t) sprite.symbol] = createSpriteTexture(sprite.rows);
    }

    for (int i = 0; i < 6; i++) {
        sprite_textures['1' + i] = createSpriteTexture(sdl_store_rows, sdl_store_roofs[i]);
    }

    floor_texture = createSpriteTexture(sdl_floor_sprite.rows);
}

// --- Rendering --------------------------------------------------------------

static void drawTexture(SDL_Texture *texture, int row, int col) {
    if (texture == nullptr) {
        return;
    }
    SDL_Rect dst{col * CELL, row * CELL, CELL, CELL};
    SDL_RenderCopy(sdl_renderer, texture, nullptr, &dst);
}

static void drawGlyph(char ch, int row, int col, SDL_Color color) {
    SDL_Texture *texture = glyph_textures[(uint8_t) ch & 0x7F];
    if (texture == nullptr) {
        return;
    }
    SDL_SetTextureColorMod(texture, color.r, color.g, color.b);
    drawTexture(texture, row, col);
}

static bool isWall(char ch) {
    return std::strchr(sdl_wall_symbols, ch) != nullptr;
}

static void drawTile(char ch, int row, int col) {
    if (ch == ' ') {
        return; // unknown / unlit
    }

    SDL_Texture *sprite = sprite_textures[(uint8_t) ch];

    if (isWall(ch)) {
        drawTexture(sprite, row, col);
        return;
    }

    drawTexture(floor_texture, row, col);

    if (ch == '.') {
        return;
    }

    if (sprite != nullptr) {
        drawTexture(sprite, row, col);
        return;
    }

    // No sprite for this symbol yet: draw a coloured glyph over the floor.
    SDL_Color color = COLOR_OTHER_TILE;
    if (ch >= 'a' && ch <= 'z') {
        color = COLOR_MONSTER_LOWER;
    } else if (ch >= 'A' && ch <= 'Z') {
        color = COLOR_MONSTER_UPPER;
    }
    drawGlyph(ch, row, col, color);
}

static void sdlDrawCanvas() {
    SDL_SetRenderDrawColor(sdl_renderer, COLOR_BACKGROUND.r, COLOR_BACKGROUND.g, COLOR_BACKGROUND.b, 255);
    SDL_RenderClear(sdl_renderer);

    for (int row = 0; row < SCREEN_ROWS; row++) {
        for (int col = 0; col < SCREEN_COLS; col++) {
            const Cell &cell = stdscr->cells[row][col];
            char ch = (char) (cell.ch & 0x7F);
            if (cell.tile) {
                drawTile(ch, row, col);
            } else if (ch != ' ') {
                drawGlyph(ch, row, col, COLOR_TEXT);
            }
        }
    }

    if (waiting_for_input) {
        // simple underline cursor
        SDL_SetRenderDrawColor(sdl_renderer, 255, 255, 255, 255);
        SDL_Rect cursor{stdscr->cx * CELL, stdscr->cy * CELL + CELL - 1, CELL, 1};
        SDL_RenderFillRect(sdl_renderer, &cursor);
    }
}

static void renderScreen() {
    if (sdl_renderer == nullptr) {
        return;
    }
    sdlDrawCanvas();
    SDL_RenderPresent(sdl_renderer);
}

// --- Screenshots ------------------------------------------------------------

// Saves the low resolution (unscaled) canvas as a BMP file.
static void saveScreenshot() {
    renderScreen();

    int width = SCREEN_COLS * CELL;
    int height = SCREEN_ROWS * CELL;

    // Render to an off-screen texture at native resolution, then read it back.
    SDL_Texture *target = SDL_CreateTexture(sdl_renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_TARGET, width, height);
    if (target == nullptr) {
        return;
    }
    SDL_SetRenderTarget(sdl_renderer, target);
    SDL_RenderSetLogicalSize(sdl_renderer, 0, 0);
    sdlDrawCanvas();

    SDL_Surface *surface = SDL_CreateRGBSurfaceWithFormat(0, width, height, 32, SDL_PIXELFORMAT_ARGB8888);
    if (surface != nullptr) {
        SDL_RenderReadPixels(sdl_renderer, nullptr, SDL_PIXELFORMAT_ARGB8888, surface->pixels, surface->pitch);

        const char *dir = std::getenv("UMORIA_SDL_SHOT_DIR");
        char path[1024];
        std::snprintf(path, sizeof(path), "%s/umoria_shot_%02d.bmp", dir != nullptr ? dir : ".", screenshot_counter++);
        if (SDL_SaveBMP(surface, path) == 0) {
            std::fprintf(stderr, "Saved screenshot: %s\n", path);
        }
        SDL_FreeSurface(surface);
    }

    SDL_SetRenderTarget(sdl_renderer, nullptr);
    SDL_RenderSetLogicalSize(sdl_renderer, width, height);
    SDL_DestroyTexture(target);
    renderScreen();
}

// Test helper: UMORIA_SDL_KEYS="abc{S}{E}{R}{Q}" queues keys at start-up.
// {S} screenshot, {E} escape, {R} return, {Q} close the window, {^X} Ctrl-X.
static void queueScriptedKeys() {
    const char *script = std::getenv("UMORIA_SDL_KEYS");
    if (script == nullptr) {
        return;
    }
    for (const char *p = script; *p != '\0'; p++) {
        if (p[0] == '{' && p[1] == '^' && p[2] != '\0' && p[3] == '}') {
            script_queue.push_back((p[2] & 0x1F)); // control key, e.g. {^L}
            p += 3;
            continue;
        }
        if (p[0] == '{' && p[1] != '\0' && p[2] == '}') {
            switch (p[1]) {
                case 'S':
                    script_queue.push_back(KEY_SCRIPT_SCREENSHOT);
                    break;
                case 'E':
                    script_queue.push_back(27);
                    break;
                case 'R':
                    script_queue.push_back('\r');
                    break;
                case 'Q':
                    script_queue.push_back(KEY_SCRIPT_QUIT);
                    break;
                default:
                    break;
            }
            p += 2;
            continue;
        }
        script_queue.push_back((unsigned char) *p);
    }
}

// Pops the next real key, handling scripted pseudo keys along the way.
// Returns -1 when the queue holds no real key.
static int popKey(std::deque<int> &queue) {
    while (!queue.empty()) {
        int ch = queue.front();
        queue.pop_front();
        if (ch == KEY_SCRIPT_SCREENSHOT) {
            saveScreenshot();
            continue;
        }
        if (ch == KEY_SCRIPT_QUIT) {
            quit_requested = true;
            return -1;
        }
        return ch;
    }
    return -1;
}

// --- Input ------------------------------------------------------------------

static void handleKeyDown(const SDL_KeyboardEvent &event) {
    SDL_Keycode key = event.keysym.sym;
    bool ctrl = (event.keysym.mod & KMOD_CTRL) != 0;

    if (ctrl && key >= SDLK_a && key <= SDLK_z) {
        key_queue.push_back((int) (key - SDLK_a) + 1);
        return;
    }

    switch (key) {
        case SDLK_F12:
            saveScreenshot();
            break;
        case SDLK_ESCAPE:
            key_queue.push_back(27);
            break;
        case SDLK_RETURN:
        case SDLK_KP_ENTER:
            key_queue.push_back('\r');
            break;
        case SDLK_BACKSPACE:
            key_queue.push_back(127);
            break;
        case SDLK_TAB:
            key_queue.push_back('\t');
            break;
        // arrow keys move like the numeric keypad
        case SDLK_UP:
            key_queue.push_back('8');
            break;
        case SDLK_DOWN:
            key_queue.push_back('2');
            break;
        case SDLK_LEFT:
            key_queue.push_back('4');
            break;
        case SDLK_RIGHT:
            key_queue.push_back('6');
            break;
        default:
            break; // printable characters arrive via SDL_TEXTINPUT
    }
}

static void handleEvent(const SDL_Event &event) {
    switch (event.type) {
        case SDL_QUIT:
            quit_requested = true;
            break;
        case SDL_KEYDOWN:
            handleKeyDown(event.key);
            break;
        case SDL_TEXTINPUT:
            for (const char *p = event.text.text; *p != '\0'; p++) {
                auto c = (unsigned char) *p;
                if (c >= 0x20 && c < 0x7F) {
                    key_queue.push_back(c);
                }
            }
            break;
        case SDL_WINDOWEVENT:
            renderScreen();
            break;
        default:
            break;
    }
}

// --- curses API -------------------------------------------------------------

WINDOW *initscr() {
    if (SDL_Init(SDL_INIT_VIDEO) != 0) {
        std::fprintf(stderr, "SDL_Init failed: %s\n", SDL_GetError());
        return nullptr;
    }

    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "0"); // nearest neighbour: crisp pixels

    int width = SCREEN_COLS * CELL * DEFAULT_SCALE;
    int height = SCREEN_ROWS * CELL * DEFAULT_SCALE;
    sdl_window = SDL_CreateWindow("Umoria", SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, width, height,
                                  SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
    if (sdl_window == nullptr) {
        std::fprintf(stderr, "SDL_CreateWindow failed: %s\n", SDL_GetError());
        return nullptr;
    }
    SDL_SetWindowMinimumSize(sdl_window, SCREEN_COLS * CELL, SCREEN_ROWS * CELL);

    sdl_renderer = SDL_CreateRenderer(sdl_window, -1, SDL_RENDERER_ACCELERATED);
    if (sdl_renderer == nullptr) {
        sdl_renderer = SDL_CreateRenderer(sdl_window, -1, SDL_RENDERER_SOFTWARE);
    }
    if (sdl_renderer == nullptr) {
        std::fprintf(stderr, "SDL_CreateRenderer failed: %s\n", SDL_GetError());
        return nullptr;
    }
    SDL_RenderSetLogicalSize(sdl_renderer, SCREEN_COLS * CELL, SCREEN_ROWS * CELL);
    SDL_RenderSetIntegerScale(sdl_renderer, SDL_TRUE);

    createAssets();
    SDL_StartTextInput();
    queueScriptedKeys();

    clear();
    return stdscr;
}

int endwin() {
    for (auto &texture : glyph_textures) {
        if (texture != nullptr) {
            SDL_DestroyTexture(texture);
            texture = nullptr;
        }
    }
    for (auto &texture : sprite_textures) {
        if (texture != nullptr) {
            SDL_DestroyTexture(texture);
            texture = nullptr;
        }
    }
    if (floor_texture != nullptr) {
        SDL_DestroyTexture(floor_texture);
        floor_texture = nullptr;
    }
    if (sdl_renderer != nullptr) {
        SDL_DestroyRenderer(sdl_renderer);
        sdl_renderer = nullptr;
    }
    if (sdl_window != nullptr) {
        SDL_DestroyWindow(sdl_window);
        sdl_window = nullptr;
    }
    SDL_Quit();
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
    // Keep the window responsive while the game is busy (running, resting...)
    SDL_Event event;
    while (SDL_PollEvent(&event) != 0) {
        handleEvent(event);
    }
    renderScreen();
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
    if (quit_requested) {
        return EOF;
    }

    waiting_for_input = true;
    renderScreen();

    int ch = popKey(script_queue);
    if (ch < 0) {
        ch = popKey(key_queue);
    }
    while (ch < 0 && !quit_requested) {
        SDL_Event event;
        if (SDL_WaitEvent(&event) != 0) {
            handleEvent(event);
        }
        ch = popKey(key_queue);
    }

    waiting_for_input = false;

    if (quit_requested) {
        return EOF;
    }
    return ch;
}

int shimCheckForKeyPress(int microseconds) {
    renderScreen();

    uint32_t deadline = SDL_GetTicks() + (uint32_t) (microseconds / 1000);
    while (true) {
        SDL_Event event;
        while (SDL_PollEvent(&event) != 0) {
            handleEvent(event);
        }
        if (quit_requested) {
            return -1;
        }
        if (popKey(key_queue) >= 0) {
            return 1;
        }
        if (quit_requested) {
            return -1;
        }
        if (SDL_TICKS_PASSED(SDL_GetTicks(), deadline)) {
            return 0;
        }
        SDL_Delay(1);
    }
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
