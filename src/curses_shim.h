// SPDX-License-Identifier: GPL-3.0-or-later
//
// Minimal curses-compatible layer implemented on top of SDL2.
//
// Only the subset of curses used by ui_io.cpp is provided. Text is drawn
// with an 8x8 bitmap font, and dungeon tiles (written via shimMvAddTile())
// are drawn as 8x8 pixel-art sprites. Everything is rendered onto a
// low resolution 80x24 cell canvas, then scaled up with nearest-neighbour
// filtering to give a chunky, pixelated look.

#pragma once

struct WINDOW;

extern WINDOW *stdscr;
extern WINDOW *curscr;
extern int LINES;
extern int COLS;

#ifndef ERR
#define ERR (-1)
#endif
#ifndef OK
#define OK 0
#endif

WINDOW *initscr();
int endwin();
WINDOW *newwin(int lines, int cols, int y, int x);

int raw();
int noecho();
int nonl();
int keypad(WINDOW *win, bool enable);
int set_escdelay(int ms);
int timeout(int ms);

int clear();
int refresh();
int wrefresh(WINDOW *win);
int move(int y, int x);
int clrtoeol();
int clrtobot();
int addch(int ch);
int mvaddch(int y, int x, int ch);
int addstr(const char *str);
int mvaddstr(int y, int x, const char *str);
int getch();
int mvcur(int old_y, int old_x, int new_y, int new_x);
int overwrite(const WINDOW *src, WINDOW *dst);
int touchwin(WINDOW *win);

int shimGetY(const WINDOW *win);
int shimGetX(const WINDOW *win);
#define getyx(win, y, x) ((y) = shimGetY(win), (x) = shimGetX(win))

// --- Front end extensions -------------------------------------------------------

// Writes a dungeon tile (drawn as a sprite instead of a text glyph).
int shimMvAddTile(int y, int x, int ch);

// Waits up to `microseconds` for a key press, consuming it if found.
// Returns 1 if a key was read, 0 if not, and -1 if the window was closed.
int shimCheckForKeyPress(int microseconds);

#ifdef UMORIA_GODOT
// Ends the game thread without terminating the host process.
[[noreturn]] void shimExitGameThread();
#endif
