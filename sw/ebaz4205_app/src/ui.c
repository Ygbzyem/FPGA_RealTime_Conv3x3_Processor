/*
 * ui.c - screen layout and touch buttons on the 480x320 ILI9488 LCD.
 *
 * The control panel is drawn into an RGB frame buffer in DDR and sent with
 * the LCD DMA (raw mode); the image area is sent as 8-bit grey (the LCD
 * controller turns each grey byte into R = G = B).
 */
#include <string.h>
#include "ui.h"
#include "lcd_ili9488.h"
#include "xpt2046.h"
#include "font8x16.h"

/* same presets as sw/host/conv3x3_golden.py (name, kernel, shift, bias) */
const ui_kernel_t ui_kernels[UI_NUM_KERNELS] = {
    {"Identity",  { 0,  0,  0,  0,  1,  0,  0,  0,  0}, 0,   0},
    {"Sharpen",   { 0, -1,  0, -1,  5, -1,  0, -1,  0}, 0,   0},
    {"Box blur",  { 1,  1,  1,  1,  1,  1,  1,  1,  1}, 3,   0},
    {"Gaussian",  { 1,  2,  1,  2,  4,  2,  1,  2,  1}, 4,   0},
    {"Sobel X",   {-1,  0,  1, -2,  0,  2, -1,  0,  1}, 0, 128},
    {"Sobel Y",   {-1, -2, -1,  0,  0,  0,  1,  2,  1}, 0, 128},
    {"Laplacian", { 0,  1,  0,  1, -4,  1,  0,  1,  0}, 0, 128},
    {"Emboss",    {-2, -1,  0, -1,  1,  1,  0,  1,  2}, 0,   0},
    {"Edge",      {-1, -1, -1, -1,  8, -1, -1, -1, -1}, 0,   0},
};

/* ---------------- layout (panel coordinates, x 0 = screen x 256) -------- */
#define BTN_W      104
#define BTN_H      34
#define COL0_X     6
#define COL1_X     114
#define ROW0_Y     26
#define ROW_STEP   38
#define TOGGLE_Y   (ROW0_Y + 5 * ROW_STEP)          /* row 6: view, border */
#define STATUS_Y   (TOGGLE_Y + ROW_STEP + 2)        /* status band to the bottom */

/* ---------------- colours ---------------- */
typedef struct { uint8_t r, g, b; } rgb_t;
static const rgb_t C_BG    = {24, 24, 32};
static const rgb_t C_BTN   = {64, 64, 76};
static const rgb_t C_SEL   = {0, 112, 220};
static const rgb_t C_TEXT  = {240, 240, 240};
static const rgb_t C_DIM   = {160, 160, 170};

/* ---------------- buffers (DDR, read by the LCD DMA) ---------------- */
static uint8_t panel_fb[UI_PANEL_W * UI_PANEL_H * 3] __attribute__((aligned(64)));
static uint8_t disp_buf[2][UI_IMG_W * UI_IMG_H]     __attribute__((aligned(64)));
static uint8_t black[UI_IMG_W * UI_IMG_H]           __attribute__((aligned(64)));
static int     disp_idx;

static int  sel = 1;               /* Sharpen */
static int  view_input = 0;
static int  replicate = 1;
static int  was_down = 0;
static uint16_t last_x = 0xFFFF, last_y, last_w, last_h;

/* ---------------- drawing into panel_fb ---------------- */
static void fb_rect(int x, int y, int w, int h, rgb_t c)
{
    for (int j = y; j < y + h; j++)
        for (int i = x; i < x + w; i++) {
            uint8_t *p = &panel_fb[(j * UI_PANEL_W + i) * 3];
            p[0] = c.r; p[1] = c.g; p[2] = c.b;
        }
}

static void fb_text(int x, int y, const char *s, rgb_t c)
{
    for (; *s; s++, x += FONT_W) {
        unsigned ch = (unsigned char)*s;
        if (ch < FONT_FIRST || ch > FONT_LAST || x + FONT_W > UI_PANEL_W)
            continue;
        const uint8_t *g = font8x16[ch - FONT_FIRST];
        for (int j = 0; j < FONT_H; j++)
            for (int i = 0; i < FONT_W; i++)
                if (g[j] & (0x80 >> i)) {
                    uint8_t *p = &panel_fb[((y + j) * UI_PANEL_W + x + i) * 3];
                    p[0] = c.r; p[1] = c.g; p[2] = c.b;
                }
    }
}

static void fb_button(int x, int y, const char *label, int selected)
{
    fb_rect(x, y, BTN_W, BTN_H, selected ? C_SEL : C_BTN);
    int tx = x + (BTN_W - (int)strlen(label) * FONT_W) / 2;
    fb_text(tx, y + (BTN_H - FONT_H) / 2, label, C_TEXT);
}

static void btn_pos(int i, int *x, int *y)          /* kernel i, or 9 = Custom */
{
    *x = (i & 1) ? COL1_X : COL0_X;
    *y = ROW0_Y + (i >> 1) * ROW_STEP;
}

static void draw_panel(void)
{
    fb_rect(0, 0, UI_PANEL_W, STATUS_Y, C_BG);
    fb_text(6, 5, "Conv3x3 on EBAZ4205", C_TEXT);
    for (int i = 0; i < UI_NUM_KERNELS; i++) {
        int x, y;
        btn_pos(i, &x, &y);
        fb_button(x, y, ui_kernels[i].name, sel == i);
    }
    int x, y;
    btn_pos(9, &x, &y);
    fb_button(x, y, "Custom", sel == UI_CUSTOM);
    fb_button(COL0_X, TOGGLE_Y, view_input ? "Show: IN" : "Show: OUT", 0);
    fb_button(COL1_X, TOGGLE_Y, replicate ? "Pad: REPL" : "Pad: ZERO", 0);
    lcd_draw_rgb(UI_PANEL_X, 0, UI_PANEL_W, STATUS_Y, panel_fb);
}

static void utoa_pad(char *dst, uint32_t v)
{
    char tmp[12];
    int n = 0;
    do { tmp[n++] = '0' + v % 10; v /= 10; } while (v);
    while (n) *dst++ = tmp[--n];
    *dst = 0;
}

void ui_set_status(uint32_t cycles, uint32_t fps_x10)
{
    char line[32], num[12];
    fb_rect(0, STATUS_Y, UI_PANEL_W, UI_PANEL_H - STATUS_Y, C_BG);

    strcpy(line, "PL: ");
    utoa_pad(num, cycles); strcat(line, num); strcat(line, " clk");
    fb_text(6, STATUS_Y + 4, line, C_DIM);

    strcpy(line, "LCD: ");
    utoa_pad(num, fps_x10 / 10); strcat(line, num); strcat(line, ".");
    utoa_pad(num, fps_x10 % 10); strcat(line, num); strcat(line, " fps");
    fb_text(6, STATUS_Y + 24, line, C_DIM);

    lcd_draw_rgb(UI_PANEL_X, STATUS_Y, UI_PANEL_W, UI_PANEL_H - STATUS_Y,
                 panel_fb + STATUS_Y * UI_PANEL_W * 3);
}

/* ---------------- public ---------------- */
int ui_init(void)
{
    if (xpt2046_init() != 0)
        return -1;
    memset(black, 0, sizeof black);
    draw_panel();
    ui_set_status(0, 0);
    return 0;
}

int ui_selected(void)    { return sel; }
int ui_show_input(void)  { return view_input; }
int ui_replicate(void)   { return replicate; }

void ui_sync_cfg(const conv3x3_cfg_t *cfg)
{
    int found = UI_CUSTOM;
    for (int i = 0; i < UI_NUM_KERNELS; i++)
        if (!memcmp(ui_kernels[i].k, cfg->kernel, 9) &&
            ui_kernels[i].shift == cfg->shift && ui_kernels[i].bias == cfg->bias) {
            found = i;
            break;
        }
    if (found != sel || replicate != cfg->replicate) {
        sel = found;
        replicate = cfg->replicate;
        draw_panel();
    }
}

void ui_apply_kernel(conv3x3_cfg_t *cfg)
{
    if (sel != UI_CUSTOM) {
        memcpy(cfg->kernel, ui_kernels[sel].k, 9);
        cfg->shift = ui_kernels[sel].shift;
        cfg->bias  = ui_kernels[sel].bias;
    }
    cfg->replicate = replicate;
}

ui_event_t ui_poll(void)
{
    uint16_t x, y;
    if (!xpt2046_read(&x, &y)) {
        if (!lcd_touch_down())
            was_down = 0;               /* pen up: next touch is a new press */
        return UI_EV_NONE;
    }
    if (was_down)
        return UI_EV_NONE;              /* act once per press */
    was_down = 1;
    if (x < UI_PANEL_X)
        return UI_EV_NONE;
    int px = x - UI_PANEL_X;

    for (int i = 0; i < UI_NUM_KERNELS; i++) {
        int bx, by;
        btn_pos(i, &bx, &by);
        if (px >= bx && px < bx + BTN_W && y >= by && y < by + BTN_H) {
            sel = i;
            draw_panel();
            return UI_EV_KERNEL;
        }
    }
    if (y >= TOGGLE_Y && y < TOGGLE_Y + BTN_H) {
        if (px >= COL0_X && px < COL0_X + BTN_W) {
            view_input = !view_input;
            draw_panel();
            return UI_EV_VIEW;
        }
        if (px >= COL1_X && px < COL1_X + BTN_W) {
            replicate = !replicate;
            draw_panel();
            return UI_EV_BORDER;
        }
    }
    return UI_EV_NONE;
}

int ui_show_frame(const uint8_t *img, uint16_t w, uint16_t h)
{
    /* integer down-scale so the frame fits 256 x 320 */
    uint16_t f = 1;
    while (w / f > UI_IMG_W || h / f > UI_IMG_H)
        f++;
    uint16_t dw = w / f, dh = h / f;
    if (dw == 0 || dh == 0)
        return -1;

    /* double buffer: the other one may still be read by the LCD DMA, this
     * one was finished before the previous draw started */
    disp_idx ^= 1;
    uint8_t *dst = disp_buf[disp_idx];
    for (uint16_t r = 0; r < dh; r++) {
        const uint8_t *src = img + (uint32_t)r * f * w;
        if (f == 1) {
            memcpy(dst + (uint32_t)r * dw, src, dw);
        } else {
            for (uint16_t c = 0; c < dw; c++)
                dst[(uint32_t)r * dw + c] = src[(uint32_t)c * f];
        }
    }

    uint16_t x = (UI_IMG_W - dw) / 2, y = (UI_IMG_H - dh) / 2;
    if (x != last_x || y != last_y || dw != last_w || dh != last_h) {
        lcd_draw_gray(0, 0, UI_IMG_W, UI_IMG_H, black);   /* clear old borders */
        last_x = x; last_y = y; last_w = dw; last_h = dh;
    }
    return lcd_draw_gray(x, y, dw, dh, dst);
}
