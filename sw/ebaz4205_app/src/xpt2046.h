/*
 * xpt2046.h - resistive touch controller of the 3.5" ILI9488 module,
 * connected to PS SPI1 through EMIO (pins on header DATA1, see
 * constraint/ebaz4205.xdc). The pen-down pin T_IRQ is read through the
 * LCD controller's STATUS register (lcd_touch_down()).
 */
#ifndef XPT2046_H
#define XPT2046_H

#include <stdint.h>

/* raw 12-bit readings at the screen edges, landscape 480 x 320.
 * Defaults fit most modules; print raw values with xpt2046_read_raw()
 * while touching the four corners and put your own numbers here. */
typedef struct {
    uint16_t raw_x_left, raw_x_right;   /* raw value at screen x = 0 / 479 */
    uint16_t raw_y_top,  raw_y_bottom;  /* raw value at screen y = 0 / 319 */
    uint8_t  swap_xy;                   /* 1 = panel X axis is screen Y */
} xpt2046_cal_t;

int  xpt2046_init(void);
void xpt2046_set_cal(const xpt2046_cal_t *cal);

/* one filtered sample of the panel ADCs; returns 0 if no pen is detected */
int  xpt2046_read_raw(uint16_t *rx, uint16_t *ry, uint16_t *z);

/* screen coordinates (0..479, 0..319); returns 0 if not touched */
int  xpt2046_read(uint16_t *x, uint16_t *y);

#endif
