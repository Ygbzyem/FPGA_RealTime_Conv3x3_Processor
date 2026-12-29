/*
 * ui.c - screen layout and touch buttons on the 320x240 ILI9341 LCD.
 *
 * The control panel is drawn into an RGB565 frame buffer in DDR and sent
 * with the LCD DMA (raw mode); the image area is sent as 8-bit grey (the LCD
 * controller turns each grey byte into the 2 RGB565 bytes of R = G = B).
 */
#include <string.h>
#include "ui.h"
#include "lcd_ili9341.h"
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

/* ---------------- layout (panel coordinates, x 0 = screen x 240) -------- */
#define PAD        2
#define FULL_W     (UI_PANEL_W - 2 * PAD)               /* 76 */
#define NAME_Y     22                                   /* kernel name box */
#define NAME_H     30
#define ARROW_Y    (NAME_Y + NAME_H + 4)                /* < and > buttons */
#define ARROW_H    40
#define ARROW_W    37
#define NEXT_X     (UI_PANEL_W - PAD - ARROW_W)
#define VIEW_Y     (ARROW_Y + ARROW_H + 6)              /* Show: IN / OUT */
#define BORDER_Y   (VIEW_Y + TOGGLE_H + 4)              /* Pad: REPL / ZERO */
#define TOGGLE_H   34
#define STATUS_Y   (BORDER_Y + TOGGLE_H + 4)            /* status band to the bottom */

/* a press must be seen on this many polls in a row before it counts: the
 * first readings of a resistive touch (light pressure) land off target */
#define PRESS_POLLS 2

/* ---------------- colours (RGB565) ---------------- */
#define C_BG    LCD_RGB565(24, 24, 32)
#define C_BTN   LCD_RGB565(64, 64, 76)
#define C_SEL   LCD_RGB565(0, 112, 220)
#define C_TEXT  LCD_RGB565(240, 240, 240)
#define C_DIM   LCD_RGB565(160, 160, 170)

/* ---------------- buffers (DDR, read by the LCD DMA) ---------------- */
static uint8_t panel_fb[UI_PANEL_W * UI_PANEL_H * 2] __attribute__((aligned(64)));
static uint8_t disp_buf[2][UI_IMG_W * UI_IMG_H]     __attribute__((aligned(64)));
static uint8_t black[UI_IMG_W * UI_IMG_H]           __attribute__((aligned(64)));
static int     disp_idx;

static int  sel = 1;               /* Sharpen */
static int  view_input = 0;
static int  replicate = 1;
static int  down_polls = 0;        /* polls in a row with a valid touch */
static uint16_t last_x = 0xFFFF, last_y, last_w, last_h;

/* ---------------- drawing into panel_fb ---------------- */
static inline void fb_px(int x, int y, uint16_t c)
{
    uint8_t *p = &panel_fb[(y * UI_PANEL_W + x) * 2];
    p[0] = c >> 8;
    p[1] = c & 0xFF;
}

static void fb_rect(int x, int y, int w, int h, uint16_t c)
{
    for (int j = y; j < y + h; j++)
        for (int i = x; i < x + w; i++)
            fb_px(i, j, c);
}

static void fb_text(int x, int y, const char *s, uint16_t c)
{
    for (; *s; s++, x += FONT_W) {
        unsigned ch = (unsigned char)*s;
        if (ch < FONT_FIRST || ch > FONT_LAST || x < 0 || x + FONT_W > UI_PANEL_W)
            continue;
        const uint8_t *g = font8x16[ch - FONT_FIRST];
        for (int j = 0; j < FONT_H; j++)
            for (int i = 0; i < FONT_W; i++)
                if (g[j] & (0x80 >> i))
                    fb_px(x + i, y + j, c);
    }
}

static void fb_text_c(int x, int y, int w, int h, const char *s, uint16_t c)
{
    fb_text(x + (w - (int)strlen(s) * FONT_W) / 2, y + (h - FONT_H) / 2, s, c);
}

static void fb_button(int x, int y, int w, int h, const char *label, uint16_t bg)
{
    fb_rect(x, y, w, h, bg);
    fb_text_c(x, y, w, h, label, C_TEXT);
}

static void draw_panel(void)
{
    fb_rect(0, 0, UI_PANEL_W, STATUS_Y, C_BG);
    fb_text_c(0, 2, UI_PANEL_W, FONT_H, "Conv3x3", C_TEXT);
    fb_button(PAD, NAME_Y, FULL_W, NAME_H,
              sel == UI_CUSTOM ? "Custom" : ui_kernels[sel].name, C_SEL);
    fb_button(PAD, ARROW_Y, ARROW_W, ARROW_H, "<", C_BTN);
    fb_button(NEXT_X, ARROW_Y, ARROW_W, ARROW_H, ">", C_BTN);
    fb_button(PAD, VIEW_Y, FULL_W, TOGGLE_H, view_input ? "Show: IN" : "Show: OUT", C_BTN);
    fb_button(PAD, BORDER_Y, FULL_W, TOGGLE_H, replicate ? "Pad: REPL" : "Pad: ZERO", C_BTN);
    lcd_draw_rgb565(UI_PANEL_X, 0, UI_PANEL_W, STATUS_Y, panel_fb);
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
    char line[16], num[12];
    fb_rect(0, STATUS_Y, UI_PANEL_W, UI_PANEL_H - STATUS_Y, C_BG);

    fb_text(4, STATUS_Y + 2, "PL clk:", C_DIM);
    utoa_pad(num, cycles);
    fb_text(4, STATUS_Y + 18, num, C_DIM);

    utoa_pad(line, fps_x10 / 10); strcat(line, ".");
    utoa_pad(num, fps_x10 % 10);  strcat(line, num); strcat(line, " fps");
    fb_text(4, STATUS_Y + 38, line, C_DIM);

    lcd_draw_rgb565(UI_PANEL_X, STATUS_Y, UI_PANEL_W, UI_PANEL_H - STATUS_Y,
                    panel_fb + STATUS_Y * UI_PANEL_W * 2);
}

static int hit(int px, int py, int x, int y, int w, int h)
{
    return px >= x && px < x + w && py >= y && py < y + h;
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
            down_polls = 0;             /* pen up: next touch is a new press */
        return UI_EV_NONE;
    }
    if (down_polls >= PRESS_POLLS)
        return UI_EV_NONE;              /* already handled: act once per press */
    if (++down_polls < PRESS_POLLS)
        return UI_EV_NONE;              /* wait for a settled reading */
    if (x < UI_PANEL_X)
        return UI_EV_NONE;
    int px = x - UI_PANEL_X, py = y;

    if (hit(px, py, PAD, ARROW_Y, ARROW_W, ARROW_H)) {           /* < */
        sel = (sel == UI_CUSTOM || sel == 0) ? UI_NUM_KERNELS - 1 : sel - 1;
        draw_panel();
        return UI_EV_KERNEL;
    }
    if (hit(px, py, NEXT_X, ARROW_Y, ARROW_W, ARROW_H)) {        /* > */
        sel = (sel == UI_CUSTOM || sel == UI_NUM_KERNELS - 1) ? 0 : sel + 1;
        draw_panel();
        return UI_EV_KERNEL;
    }
    if (hit(px, py, PAD, VIEW_Y, FULL_W, TOGGLE_H)) {
        view_input = !view_input;
        draw_panel();
        return UI_EV_VIEW;
    }
    if (hit(px, py, PAD, BORDER_Y, FULL_W, TOGGLE_H)) {
        replicate = !replicate;
        draw_panel();
        return UI_EV_BORDER;
    }
    return UI_EV_NONE;
}

int ui_show_frame(const uint8_t *img, uint16_t w, uint16_t h)
{
    if (w == 0 || h == 0)
        return -1;
    /* nearest-neighbour scale so the longer side fills 240 px: larger
     * frames shrink (256 x 256 -> 240 x 240), small ones grow by a whole
     * factor (64 x 64 -> 192 x 192) */
    uint16_t m = w > h ? w : h;
    uint32_t dw, dh;
    if (m > UI_IMG_W) {
        dw = (uint32_t)w * UI_IMG_W / m;
        dh = (uint32_t)h * UI_IMG_H / m;
    } else {
        uint16_t k = UI_IMG_W / m;
        dw = (uint32_t)w * k;
        dh = (uint32_t)h * k;
    }
    if (dw == 0) dw = 1;
    if (dh == 0) dh = 1;

    /* double buffer: the other one may still be read by the LCD DMA, this
     * one was finished before the previous draw started */
    disp_idx ^= 1;
    uint8_t *dst = disp_buf[disp_idx];
    for (uint32_t r = 0; r < dh; r++) {
        const uint8_t *src = img + (r * h / dh) * w;
        if (dw == w) {
            memcpy(dst + r * dw, src, dw);
        } else {
            for (uint32_t c = 0; c < dw; c++)
                dst[r * dw + c] = src[c * w / dw];
        }
    }

    uint16_t x = (UI_IMG_W - dw) / 2, y = (UI_IMG_H - dh) / 2;
    if (x != last_x || y != last_y || dw != last_w || dh != last_h) {
        lcd_draw_gray(0, 0, UI_IMG_W, UI_IMG_H, black);   /* clear old borders */
        last_x = x; last_y = y; last_w = dw; last_h = dh;
    }
    return lcd_draw_gray(x, y, dw, dh, dst);
}
