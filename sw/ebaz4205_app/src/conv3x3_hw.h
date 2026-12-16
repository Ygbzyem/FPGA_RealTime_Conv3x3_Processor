/*
 * conv3x3_hw.h - driver for the conv3x3 accelerator on EBAZ4205
 * (conv3x3_axis_top AXI-Lite registers + AXI DMA simple mode).
 * Register map: see RTL/axi_wrapper/conv3x3_axi_lite_regs.v
 */
#ifndef CONV3X3_HW_H
#define CONV3X3_HW_H

#include <stdint.h>

#define CONV3X3_BASEADDR     0x43C00000u   /* conv3x3_0 in the block design */
#define CONV3X3_DMA_DEV_ID   0             /* XPAR_AXIDMA_0_DEVICE_ID       */

#define CONV3X3_REG_CTRL     0x00
#define CONV3X3_REG_STATUS   0x04
#define CONV3X3_REG_WIDTH    0x08
#define CONV3X3_REG_HEIGHT   0x0C
#define CONV3X3_REG_KER0     0x10
#define CONV3X3_REG_KER1     0x14
#define CONV3X3_REG_KER2     0x18
#define CONV3X3_REG_SHIFT    0x1C
#define CONV3X3_REG_BIAS     0x20
#define CONV3X3_REG_CYCLES   0x24
#define CONV3X3_REG_ID       0x28

#define CONV3X3_CTRL_IRQ_EN      (1u << 0)
#define CONV3X3_CTRL_REPLICATE   (1u << 1)
#define CONV3X3_CTRL_TLAST_LINE  (1u << 2)
#define CONV3X3_CTRL_SOFT_RESET  (1u << 31)
#define CONV3X3_STATUS_BUSY      (1u << 0)
#define CONV3X3_STATUS_DONE      (1u << 1)

#define CONV3X3_ID_VALUE     0xC0A30100u
#define CONV3X3_MAX_WIDTH    2048
#define CONV3X3_MAX_HEIGHT   4095
#define CONV3X3_MAX_DMA_LEN  ((1u << 23) - 1)  /* c_sg_length_width = 23 */

typedef struct {
    uint16_t width, height;
    int8_t   kernel[9];      /* row-major, kernel[0] multiplies p11 */
    uint8_t  shift;          /* 0..15 */
    int16_t  bias;
    uint8_t  replicate;      /* 0 = zero padding, 1 = replicate edge */
} conv3x3_cfg_t;

int  conv3x3_init(void);
/* Runs one 8-bit plane of width*height pixels: in -> FPGA -> out.
 * Returns 0 on success; *cycles = PL clock cycles spent on the frame. */
int  conv3x3_run(const conv3x3_cfg_t *cfg, const uint8_t *in, uint8_t *out,
                 uint32_t *cycles);

#endif
