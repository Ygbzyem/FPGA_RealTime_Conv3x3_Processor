/*
 * conv3x3_hw.c - driver for the conv3x3 accelerator on EBAZ4205.
 */
#include "conv3x3_hw.h"
#include "xaxidma.h"
#include "xil_cache.h"
#include "xil_io.h"
#include "xil_printf.h"

static XAxiDma dma;

static inline void wr(uint32_t off, uint32_t v) { Xil_Out32(CONV3X3_BASEADDR + off, v); }
static inline uint32_t rd(uint32_t off)         { return Xil_In32(CONV3X3_BASEADDR + off); }

int conv3x3_init(void)
{
    XAxiDma_Config *c = XAxiDma_LookupConfig(CONV3X3_DMA_DEV_ID);
    if (!c || XAxiDma_CfgInitialize(&dma, c) != XST_SUCCESS) {
        xil_printf("conv3x3: AXI DMA init failed\r\n");
        return -1;
    }
    if (XAxiDma_HasSg(&dma)) {
        xil_printf("conv3x3: DMA must be built without scatter-gather\r\n");
        return -1;
    }
    XAxiDma_IntrDisable(&dma, XAXIDMA_IRQ_ALL_MASK, XAXIDMA_DEVICE_TO_DMA);
    XAxiDma_IntrDisable(&dma, XAXIDMA_IRQ_ALL_MASK, XAXIDMA_DMA_TO_DEVICE);

    uint32_t id = rd(CONV3X3_REG_ID);
    if (id != CONV3X3_ID_VALUE) {
        xil_printf("conv3x3: wrong ID 0x%08x (bitstream loaded?)\r\n", id);
        return -1;
    }
    wr(CONV3X3_REG_CTRL, CONV3X3_CTRL_SOFT_RESET);
    xil_printf("conv3x3: core ID 0x%08x OK\r\n", id);
    return 0;
}

int conv3x3_run(const conv3x3_cfg_t *cfg, const uint8_t *in, uint8_t *out,
                uint32_t *cycles)
{
    uint32_t n = (uint32_t)cfg->width * cfg->height;
    const uint8_t *k = (const uint8_t *)cfg->kernel;

    if (cfg->width < 2 || cfg->width > CONV3X3_MAX_WIDTH ||
        cfg->height < 2 || cfg->height > CONV3X3_MAX_HEIGHT ||
        n > CONV3X3_MAX_DMA_LEN || cfg->shift > 15)
        return -1;
    if (rd(CONV3X3_REG_STATUS) & CONV3X3_STATUS_BUSY)
        return -2;

    /* configuration (applied by the core at the next frame start) */
    wr(CONV3X3_REG_WIDTH,  cfg->width);
    wr(CONV3X3_REG_HEIGHT, cfg->height);
    wr(CONV3X3_REG_KER0, k[0] | k[1] << 8 | k[2] << 16 | (uint32_t)k[3] << 24);
    wr(CONV3X3_REG_KER1, k[4] | k[5] << 8 | k[6] << 16 | (uint32_t)k[7] << 24);
    wr(CONV3X3_REG_KER2, k[8]);
    wr(CONV3X3_REG_SHIFT, cfg->shift);
    wr(CONV3X3_REG_BIAS, (uint16_t)cfg->bias);
    wr(CONV3X3_REG_CTRL, cfg->replicate ? CONV3X3_CTRL_REPLICATE : 0);
    wr(CONV3X3_REG_STATUS, CONV3X3_STATUS_DONE);            /* clear done */

    /* caches: DMA reads 'in' from DDR, CPU later reads 'out' from DDR */
    Xil_DCacheFlushRange((UINTPTR)in, n);
    Xil_DCacheInvalidateRange((UINTPTR)out, n);

    /* receive channel first, so no output pixel is ever dropped */
    if (XAxiDma_SimpleTransfer(&dma, (UINTPTR)out, n, XAXIDMA_DEVICE_TO_DMA) != XST_SUCCESS)
        return -3;
    if (XAxiDma_SimpleTransfer(&dma, (UINTPTR)in, n, XAXIDMA_DMA_TO_DEVICE) != XST_SUCCESS)
        return -4;

    uint32_t guard = 0;
    while (XAxiDma_Busy(&dma, XAXIDMA_DMA_TO_DEVICE) ||
           XAxiDma_Busy(&dma, XAXIDMA_DEVICE_TO_DMA)) {
        if (++guard > 200000000u) {
            xil_printf("conv3x3: DMA timeout, status 0x%08x\r\n", rd(CONV3X3_REG_STATUS));
            wr(CONV3X3_REG_CTRL, CONV3X3_CTRL_SOFT_RESET);
            XAxiDma_Reset(&dma);
            while (!XAxiDma_ResetIsDone(&dma)) ;
            return -5;
        }
    }
    Xil_DCacheInvalidateRange((UINTPTR)out, n);

    if (!(rd(CONV3X3_REG_STATUS) & CONV3X3_STATUS_DONE))
        return -6;
    if (cycles)
        *cycles = rd(CONV3X3_REG_CYCLES);
    return 0;
}
