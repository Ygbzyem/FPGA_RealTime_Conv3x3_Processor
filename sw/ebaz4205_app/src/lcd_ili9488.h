/*
 * lcd_ili9488.h - driver for the 3.5" ILI9488 480x320 SPI LCD on EBAZ4205.
 *
 * Hardware: RTL/lcd/ili9488_spi_ctrl.v (AXI4-Lite registers at
 * LCD_BASEADDR) fed by its own AXI DMA (MM2S only, axi_dma_lcd).
 * The ARM sends commands through the CMD/DATA registers; pixels go
 * DDR -> DMA -> controller -> SPI without CPU work.
 *
 * Screen orientation: landscape, 480 x 320, (0,0) = top left.
 */
#ifndef LCD_ILI9488_H
#define LCD_ILI9488_H

#include <stdint.h>

#define LCD_BASEADDR        0x43C10000u      /* lcd_0 in the block design */
#define LCD_WIDTH           480
#define LCD_HEIGHT          320

/* registers (see the header of RTL/lcd/ili9488_spi_ctrl.v) */
#define LCD_REG_CTRL        0x00
#define LCD_REG_STATUS      0x04
#define LCD_REG_CLKDIV      0x08
#define LCD_REG_CMD         0x0C
#define LCD_REG_DATA        0x10
#define LCD_REG_PIXCNT      0x14
#define LCD_REG_ID          0x18

#define LCD_CTRL_ENABLE     (1u << 0)
#define LCD_CTRL_RST_N      (1u << 1)
#define LCD_CTRL_BACKLIGHT  (1u << 2)
#define LCD_CTRL_RAW        (1u << 3)
#define LCD_CTRL_CS_HOLD    (1u << 4)
#define LCD_CTRL_SOFT_RESET (1u << 31)

#define LCD_STATUS_BUSY     (1u << 0)
#define LCD_STATUS_FULL     (1u << 1)
#define LCD_STATUS_EMPTY    (1u << 2)
#define LCD_STATUS_TOUCH    (1u << 4)

#define LCD_ID_VALUE        0x94880100u

/* SCK = 100 MHz / (2 * (div + 1)): 0 = 50 MHz, 1 = 25 MHz, 2 = 16.7 MHz */
#define LCD_CLKDIV_DEFAULT  1

int  lcd_init(void);
void lcd_set_clkdiv(uint8_t div);
void lcd_backlight(int on);

/* Blocking: wait until the previous drawing has fully left the SPI pins. */
void lcd_wait_idle(void);
int  lcd_busy(void);

/* Start drawing; return as soon as the DMA is running (lcd_wait_idle() or
 * lcd_busy() tell when it is done). The buffer must stay valid until then.
 *   gray : w*h bytes, 8-bit grey, shown as R = G = B
 *   rgb  : w*h*3 bytes, R,G,B per pixel (6 upper bits of each are used) */
int  lcd_draw_gray(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint8_t *gray);
int  lcd_draw_rgb(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint8_t *rgb);

/* Blocking fill of a rectangle with one colour (uses the DATA register). */
void lcd_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h,
              uint8_t r, uint8_t g, uint8_t b);

/* XPT2046 T_IRQ pin as seen by the controller: 1 while the screen is touched */
int  lcd_touch_down(void);

#endif
