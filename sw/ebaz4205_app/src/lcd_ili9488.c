/*
 * lcd_ili9488.c - driver for the 3.5" ILI9488 480x320 SPI LCD on EBAZ4205.
 */
#include "lcd_ili9488.h"
#include "xaxidma.h"
#include "xil_cache.h"
#include "xil_io.h"
#include "xil_printf.h"
#include "xparameters.h"
#include "sleep.h"

#ifdef XPAR_AXI_DMA_LCD_DEVICE_ID
#define LCD_DMA_DEV_ID  XPAR_AXI_DMA_LCD_DEVICE_ID
#else
#define LCD_DMA_DEV_ID  1          /* second AXI DMA in xparameters.h */
#endif

static XAxiDma  lcd_dma;
static uint32_t ctrl_shadow;       /* CTRL without the soft-reset bit */

static inline void wr(uint32_t off, uint32_t v) { Xil_Out32(LCD_BASEADDR + off, v); }
static inline uint32_t rd(uint32_t off)         { return Xil_In32(LCD_BASEADDR + off); }

static void set_ctrl(uint32_t v) { ctrl_shadow = v; wr(LCD_REG_CTRL, v); }

/* command byte followed by n parameter bytes */
static void cmd(uint8_t c, const uint8_t *p, int n)
{
    wr(LCD_REG_CMD, c);
    for (int i = 0; i < n; i++)
        wr(LCD_REG_DATA, p[i]);     /* the bus waits while the FIFO is full */
}

/* ILI9488 power-on sequence for 4-wire SPI, 18-bit colour, landscape.
 * Values follow the panel vendor's reference code used by most ILI9488
 * drivers (gamma, power, VCOM). */
static void panel_init(void)
{
    static const uint8_t pgamma[] = {0x00, 0x03, 0x09, 0x08, 0x16, 0x0A, 0x3F, 0x78,
                                     0x4C, 0x09, 0x0A, 0x08, 0x16, 0x1A, 0x0F};
    static const uint8_t ngamma[] = {0x00, 0x16, 0x19, 0x03, 0x0F, 0x05, 0x32, 0x45,
                                     0x46, 0x04, 0x0E, 0x0D, 0x35, 0x37, 0x0F};
    static const uint8_t pwr1[]   = {0x17, 0x15};
    static const uint8_t pwr2[]   = {0x41};
    static const uint8_t vcom[]   = {0x00, 0x12, 0x80};
    static const uint8_t madctl[] = {0x28};     /* MV (landscape) + BGR order */
    static const uint8_t colmod[] = {0x66};     /* 18 bit/pixel: 3 bytes over SPI */
    static const uint8_t ifmode[] = {0x00};
    static const uint8_t frate[]  = {0xA0};     /* 60 Hz */
    static const uint8_t inv[]    = {0x02};     /* 2-dot inversion */
    static const uint8_t dfunc[]  = {0x02, 0x02, 0x3B};
    static const uint8_t entry[]  = {0xC6};
    static const uint8_t adj3[]   = {0xA9, 0x51, 0x2C, 0x82};

    cmd(0x01, 0, 0);                /* software reset */
    lcd_wait_idle();
    usleep(120000);
    cmd(0xE0, pgamma, sizeof pgamma);
    cmd(0xE1, ngamma, sizeof ngamma);
    cmd(0xC0, pwr1, sizeof pwr1);
    cmd(0xC1, pwr2, sizeof pwr2);
    cmd(0xC5, vcom, sizeof vcom);
    cmd(0x36, madctl, sizeof madctl);
    cmd(0x3A, colmod, sizeof colmod);
    cmd(0xB0, ifmode, sizeof ifmode);
    cmd(0xB1, frate, sizeof frate);
    cmd(0xB4, inv, sizeof inv);
    cmd(0xB6, dfunc, sizeof dfunc);
    cmd(0xB7, entry, sizeof entry);
    cmd(0xF7, adj3, sizeof adj3);
    cmd(0x11, 0, 0);                /* sleep out */
    lcd_wait_idle();
    usleep(120000);
    cmd(0x29, 0, 0);                /* display on */
    lcd_wait_idle();
    usleep(25000);
}

int lcd_init(void)
{
    uint32_t id = rd(LCD_REG_ID);
    if (id != LCD_ID_VALUE) {
        xil_printf("lcd: wrong ID 0x%08x (bitstream with lcd_0 loaded?)\r\n", id);
        return -1;
    }
    XAxiDma_Config *c = XAxiDma_LookupConfig(LCD_DMA_DEV_ID);
    if (!c || XAxiDma_CfgInitialize(&lcd_dma, c) != XST_SUCCESS || XAxiDma_HasSg(&lcd_dma)) {
        xil_printf("lcd: AXI DMA %d init failed\r\n", LCD_DMA_DEV_ID);
        return -1;
    }
    XAxiDma_IntrDisable(&lcd_dma, XAXIDMA_IRQ_ALL_MASK, XAXIDMA_DMA_TO_DEVICE);

    wr(LCD_REG_CTRL, LCD_CTRL_SOFT_RESET);
    lcd_set_clkdiv(LCD_CLKDIV_DEFAULT);

    /* hardware reset pulse on the RESET pin */
    set_ctrl(0);
    usleep(20000);
    set_ctrl(LCD_CTRL_RST_N);
    usleep(120000);

    panel_init();
    lcd_fill(0, 0, LCD_WIDTH, LCD_HEIGHT, 0, 0, 0);
    set_ctrl(LCD_CTRL_RST_N | LCD_CTRL_BACKLIGHT | LCD_CTRL_ENABLE);
    xil_printf("lcd: ILI9488 ready, SCK %d kHz\r\n", 50000 / (LCD_CLKDIV_DEFAULT + 1));
    return 0;
}

void lcd_set_clkdiv(uint8_t div) { wr(LCD_REG_CLKDIV, div); }

void lcd_backlight(int on)
{
    set_ctrl(on ? (ctrl_shadow | LCD_CTRL_BACKLIGHT) : (ctrl_shadow & ~LCD_CTRL_BACKLIGHT));
}

int lcd_busy(void)
{
    return XAxiDma_Busy(&lcd_dma, XAXIDMA_DMA_TO_DEVICE) ||
           (rd(LCD_REG_STATUS) & LCD_STATUS_BUSY);
}

void lcd_wait_idle(void)
{
    while (lcd_busy())
        ;
}

static void set_window(uint16_t x, uint16_t y, uint16_t w, uint16_t h)
{
    uint16_t x1 = x + w - 1, y1 = y + h - 1;
    uint8_t ca[4] = {x >> 8, x & 0xFF, x1 >> 8, x1 & 0xFF};
    uint8_t pa[4] = {y >> 8, y & 0xFF, y1 >> 8, y1 & 0xFF};
    cmd(0x2A, ca, 4);               /* column address set */
    cmd(0x2B, pa, 4);               /* page (row) address set */
    cmd(0x2C, 0, 0);                /* memory write: pixels follow */
}

static int clip_ok(uint16_t x, uint16_t y, uint16_t w, uint16_t h)
{
    return w > 0 && h > 0 && x + w <= LCD_WIDTH && y + h <= LCD_HEIGHT;
}

static int draw(uint16_t x, uint16_t y, uint16_t w, uint16_t h,
                const uint8_t *buf, uint32_t len, int raw)
{
    if (!clip_ok(x, y, w, h))
        return -1;
    lcd_wait_idle();
    set_ctrl((ctrl_shadow & ~LCD_CTRL_RAW) | (raw ? LCD_CTRL_RAW : 0) | LCD_CTRL_ENABLE);
    set_window(x, y, w, h);
    Xil_DCacheFlushRange((UINTPTR)buf, len);
    /* the controller sends the queued window commands before any pixel */
    if (XAxiDma_SimpleTransfer(&lcd_dma, (UINTPTR)buf, len, XAXIDMA_DMA_TO_DEVICE) != XST_SUCCESS)
        return -2;
    return 0;
}

int lcd_draw_gray(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint8_t *gray)
{
    return draw(x, y, w, h, gray, (uint32_t)w * h, 0);
}

int lcd_draw_rgb(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint8_t *rgb)
{
    return draw(x, y, w, h, rgb, (uint32_t)w * h * 3, 1);
}

void lcd_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h,
              uint8_t r, uint8_t g, uint8_t b)
{
    if (!clip_ok(x, y, w, h))
        return;
    lcd_wait_idle();
    set_window(x, y, w, h);
    for (uint32_t i = (uint32_t)w * h; i > 0; i--) {
        wr(LCD_REG_DATA, r);
        wr(LCD_REG_DATA, g);
        wr(LCD_REG_DATA, b);
    }
    lcd_wait_idle();
}

int lcd_touch_down(void)
{
    return (rd(LCD_REG_STATUS) & LCD_STATUS_TOUCH) != 0;
}
