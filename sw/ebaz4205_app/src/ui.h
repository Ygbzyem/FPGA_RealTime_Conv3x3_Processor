/*
 * ui.h - screen layout and touch buttons on the 480x320 ILI9488 LCD.
 *
 *   x 0..255   image area: the last frame (input or result), centred
 *   x 256..479 control panel: 9 kernel buttons + Custom, view and border
 *              toggles, status lines (PL cycles, frames per second)
 */
#ifndef UI_H
#define UI_H

#include <stdint.h>
#include "conv3x3_hw.h"

#define UI_IMG_W     256
#define UI_IMG_H     320
#define UI_PANEL_X   256
#define UI_PANEL_W   224
#define UI_PANEL_H   320

#define UI_NUM_KERNELS 9
#define UI_CUSTOM      (-1)

typedef enum {
    UI_EV_NONE = 0,
    UI_EV_KERNEL,          /* a kernel button was pressed: ui_kernel() */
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

/* draw one 8-bit frame in the image area (scaled down if larger) */
int  ui_show_frame(const uint8_t *img, uint16_t w, uint16_t h);

/* status lines: PL cycles of the last frame and measured frame rate x10 */
void ui_set_status(uint32_t cycles, uint32_t fps_x10);

#endif
