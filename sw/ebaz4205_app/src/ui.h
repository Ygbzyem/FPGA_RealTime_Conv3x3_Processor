/*
 * ui.h - screen layout and touch buttons on the 320x240 ILI9341 LCD.
 *
 *   x 0..239   image area 240 x 240: the last frame (input or result),
 *              scaled to fit (nearest neighbour) and centred
 *   x 240..319 control panel 80 x 240: kernel name with < > buttons,
 *              view and border toggles, status (PL cycles, frames per second)
 */
#ifndef UI_H
#define UI_H

#include <stdint.h>
#include "conv3x3_hw.h"

#define UI_IMG_W     240
#define UI_IMG_H     240
#define UI_PANEL_X   240
#define UI_PANEL_W   80
#define UI_PANEL_H   240

#define UI_NUM_KERNELS 9
#define UI_CUSTOM      (-1)

typedef enum {
    UI_EV_NONE = 0,
    UI_EV_KERNEL,          /* < or > picked another kernel: ui_selected() */
    UI_EV_VIEW,            /* input / result toggle */
    UI_EV_BORDER           /* zero / replicate toggle */
} ui_event_t;

typedef struct {
    const char *name;
    int8_t      k[9];
    uint8_t     shift;
    int16_t     bias;
} ui_kernel_t;

extern const ui_kernel_t ui_kernels[UI_NUM_KERNELS];

int        ui_init(void);
ui_event_t ui_poll(void);              /* call often; reads the touch panel */

int  ui_selected(void);                /* kernel index or UI_CUSTOM */
int  ui_show_input(void);              /* 1 = show the input frame */
int  ui_replicate(void);               /* 1 = replicate border */

/* select the button that matches cfg (or Custom) and set the border toggle */
void ui_sync_cfg(const conv3x3_cfg_t *cfg);
void ui_apply_kernel(conv3x3_cfg_t *cfg);   /* selected kernel + border -> cfg */

/* draw one 8-bit frame in the image area (scaled to fit 240 x 240) */
int  ui_show_frame(const uint8_t *img, uint16_t w, uint16_t h);

/* status lines: PL cycles of the last frame and measured frame rate x10 */
void ui_set_status(uint32_t cycles, uint32_t fps_x10);

#endif
