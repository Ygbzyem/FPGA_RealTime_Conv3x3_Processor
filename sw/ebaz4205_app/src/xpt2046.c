/*
 * xpt2046.c - XPT2046 resistive touch controller on PS SPI1 (EMIO).
 *
 * Each conversion is one 3-byte SPI transfer: the control byte, then 12
 * result bits MSB first ((rx[1] << 8 | rx[2]) >> 3). Control bytes use
 * 12-bit differential mode with power-down between conversions (PD = 00),
 * which keeps the PENIRQ (T_IRQ) output active.
 */
#include "xpt2046.h"
#include "lcd_ili9341.h"
#include "xspips.h"
#include "xparameters.h"

#ifdef XPAR_PS7_SPI_1_DEVICE_ID
#define TOUCH_SPI_DEV_ID  XPAR_PS7_SPI_1_DEVICE_ID
#else
#define TOUCH_SPI_DEV_ID  XPAR_XSPIPS_0_DEVICE_ID
#endif

#define CMD_X   0xD0    /* A2..A0 = 101: X position  */
#define CMD_Y   0x90    /* A2..A0 = 001: Y position  */
#define CMD_Z1  0xB0    /* A2..A0 = 011: pressure Z1 */
#define CMD_Z2  0xC0    /* A2..A0 = 100: pressure Z2 */

#define SAMPLES        7
/* pressure = 4095 + Z1 - Z2. On the 2.8" module a firm press reads
 * 1400..2400; readings under ~1000 come from a light or sliding touch and
 * land away from the pen (measured on an ESP32-S3, 2026-12-29). */
#define Z_THRESHOLD    1000

static XSpiPs spi;
/* measured on the 2.8" ILI9341 module (ESP32-S3 test, 2026-12-29): both
 * axes run opposite to the screen in landscape (MADCTL 0x28) */
static xpt2046_cal_t cal = {
    .raw_x_left = 3701, .raw_x_right = 616,
    .raw_y_top  = 3767, .raw_y_bottom = 828,
    .swap_xy = 1,
};

int xpt2046_init(void)
{
    XSpiPs_Config *c = XSpiPs_LookupConfig(TOUCH_SPI_DEV_ID);
    if (!c || XSpiPs_CfgInitialize(&spi, c, c->BaseAddress) != XST_SUCCESS)
        return -1;
    /* master, mode 0, chip select driven by the driver per transfer */
    XSpiPs_SetOptions(&spi, XSPIPS_MASTER_OPTION | XSPIPS_FORCE_SSELECT_OPTION);
    /* SPI reference 166.7 MHz / 128 = 1.3 MHz (XPT2046 max 2.5 MHz) */
    XSpiPs_SetClkPrescaler(&spi, XSPIPS_CLK_PRESCALE_128);
    XSpiPs_SetSlaveSelect(&spi, 0);
    return 0;
}

void xpt2046_set_cal(const xpt2046_cal_t *c) { cal = *c; }

static uint16_t convert(uint8_t ctrl)
{
    uint8_t tx[3] = {ctrl, 0, 0}, rx[3] = {0, 0, 0};
    XSpiPs_PolledTransfer(&spi, tx, rx, 3);
    return ((rx[1] << 8) | rx[2]) >> 3;
}

static uint16_t median(uint16_t *v, int n)
{
    for (int i = 1; i < n; i++)                 /* insertion sort, n is tiny */
        for (int j = i; j > 0 && v[j - 1] > v[j]; j--) {
            uint16_t t = v[j]; v[j] = v[j - 1]; v[j - 1] = t;
        }
    return v[n / 2];
}

int xpt2046_read_raw(uint16_t *rx, uint16_t *ry, uint16_t *z)
{
    if (!lcd_touch_down())
        return 0;
    uint16_t xs[SAMPLES], ys[SAMPLES];
    uint16_t z1 = convert(CMD_Z1);
    uint16_t z2 = convert(CMD_Z2);
    uint16_t pressure = 4095 + z1 - z2;         /* larger = harder press */
    for (int i = 0; i < SAMPLES; i++) {
        xs[i] = convert(CMD_X);
        ys[i] = convert(CMD_Y);
    }
    convert(CMD_X & 0xFC);                      /* end in power-down, PENIRQ on */
    if (z1 == 0 || pressure < Z_THRESHOLD)
        return 0;                               /* too light or pen lifted */
    *rx = median(xs, SAMPLES);
    *ry = median(ys, SAMPLES);
    if (z) *z = pressure;
    return 1;
}

static int scale(uint16_t raw, uint16_t r0, uint16_t r1, int size)
{
    int v = ((int)raw - r0) * (size - 1) / ((int)r1 - r0);
    return v < 0 ? 0 : (v >= size ? size - 1 : v);
}

int xpt2046_read(uint16_t *x, uint16_t *y)
{
    uint16_t rx, ry;
    if (!xpt2046_read_raw(&rx, &ry, 0))
        return 0;
    if (cal.swap_xy) { uint16_t t = rx; rx = ry; ry = t; }
    *x = scale(rx, cal.raw_x_left, cal.raw_x_right, LCD_WIDTH);
    *y = scale(ry, cal.raw_y_top, cal.raw_y_bottom, LCD_HEIGHT);
    return 1;
}
