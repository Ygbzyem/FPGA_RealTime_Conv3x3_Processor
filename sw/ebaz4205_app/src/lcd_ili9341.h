/*
 * lcd_ili9341.h - driver for the 2.8" ILI9341 240x320 SPI LCD on EBAZ4205.
 *
 * Hardware: RTL/lcd/lcd_spi_ctrl.v (AXI4-Lite registers at LCD_BASEADDR)
 * fed by its own AXI DMA (MM2S only, axi_dma_lcd). The ARM sends commands
 * through the CMD/DATA registers; pixels go DDR -> DMA -> controller -> SPI
 * without CPU work. Colour format: RGB565 (COLMOD 0x55), 2 bytes per pixel,
 * high byte first.
 *
 * Screen orientation: landscape, 320 x 240, (0,0) = top left.
 */
#ifndef LCD_ILI9341_H
#define LCD_ILI9341_H

#include <stdint.h>

#define LCD_BASEADDR        0x43C10000u      /* lcd_0 in the block design */
#define LCD_WIDTH           320
#define LCD_HEIGHT          240

/* registers (see the header of RTL/lcd/lcd_spi_ctrl.v) */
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
#define LCD_CTRL_RGB565     (1u << 5)
#define LCD_CTRL_SOFT_RESET (1u << 31)

#define LCD_STATUS_BUSY     (1u << 0)
#define LCD_STATUS_FULL     (1u << 1)
#define LCD_STATUS_EMPTY    (1u << 2)
#define LCD_STATUS_TOUCH    (1u << 4)

#define LCD_ID_VALUE        0x1CD00200u      /* lcd_spi_ctrl, register map v2.0 */

/* SCK = 100 MHz / (2 * (div + 1)): 0 = 50 MHz, 1 = 25 MHz, 2 = 16.7 MHz,
 * 4 = 10 MHz (ILI9341 datasheet write cycle 100 ns). 25 MHz works on most
 * modules with short wires; use 4 if the picture shows noise. */
#define LCD_CLKDIV_DEFAULT  1

/* RGB565 colour from 8-bit R, G, B */
#define LCD_RGB565(r, g, b) ((uint16_t)((((r) & 0xF8) << 8) | (((g) & 0xFC) << 3) | ((b) >> 3)))

int  lcd_init(void);
void lcd_set_clkdiv(uint8_t div);
void lcd_backlight(int on);

/* Blocking: wait until the previous drawing has fully left the SPI pins. */
void lcd_wait_idle(void);
int  lcd_busy(void);

/* Start drawing; return as soon as the DMA is running (lcd_wait_idle() or
 * lcd_busy() tell when it is done). The buffer must stay valid until then.
 *   gray   : w*h bytes, 8-bit grey, shown as R = G = B (the controller
 *            makes the 2 RGB565 bytes)
 *   rgb565 : w*h*2 bytes, RGB565 per pixel, high byte first */
int  lcd_draw_gray(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint8_t *gray);
int  lcd_draw_rgb565(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint8_t *rgb565);

/* Blocking fill of a rectangle with one colour (uses the DATA register). */
void lcd_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color);

/* XPT2046 T_IRQ pin as seen by the controller: 1 while the screen is touched */
int  lcd_touch_down(void);

#endif
