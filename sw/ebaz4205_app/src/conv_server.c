/*
 * conv_server.c - TCP server that receives an image + kernel from the PC
 * (sw/host/conv_client.py), runs it through the conv3x3 accelerator and
 * sends the result back.
 *
 * Drop-in replacement for echo.c of the Vitis "lwIP Echo Server" template:
 * it provides start_application(), print_app_header() and transfer_data(),
 * which the template's main.c calls. Board IP: 192.168.1.10 (template
 * default), port 7000.
 *
 * Protocol (little-endian):
 *   request  header, 32 bytes:
 *     char     magic[4]   = "C3X3"
 *     uint16   version    = 1
 *     uint16   flags      bit0 = replicate border (0 = zero padding)
 *     uint16   width, height
 *     uint8    channels   1 (gray) or 3 (RGB, planar R then G then B)
 *     uint8    shift
 *     int16    bias
 *     int8     kernel[9]  row-major
 *     uint8    reserved[7]
 *   followed by width*height*channels pixel bytes (planar)
 *
 *   response header, 16 bytes:
 *     char     magic[4]   = "C3R1"
 *     int32    status     0 = OK, < 0 = error code
 *     uint32   cycles     PL clock cycles (sum over channels, 100 MHz)
 *     uint32   length     number of payload bytes that follow
 *   followed by the output pixels (same layout as the input)
 *
 * LCD (optional, 3.5" ILI9488 on header DATA1): every gray frame and its
 * result are kept and shown on the screen; the touch buttons pick another
 * kernel / border mode and re-run the accelerator on the last frame, or
 * switch between the input and the result. If no LCD is found the server
 * works exactly as before.
 */
#include <string.h>
#include "lwip/err.h"
#include "lwip/tcp.h"
#include "xil_printf.h"
#include "conv3x3_hw.h"
#include "lcd_ili9488.h"
#include "ui.h"
#include "xtime_l.h"

#define CONV_PORT      7000
#define REQ_HDR_LEN    32
#define RSP_HDR_LEN    16
#define MAX_CHANNELS   3

/* Image buffers in DDR, away from the program (lscript.ld puts code/heap/
 * stack in the first MBs of DDR). 3 x 2048 x 4095 bytes < 32 MB each. */
#define IN_BUF_ADDR    0x08000000u
#define OUT_BUF_ADDR   0x0A000000u
#define BUF_SIZE       0x02000000u

static uint8_t * const in_buf  = (uint8_t *)IN_BUF_ADDR;
static uint8_t * const out_buf = (uint8_t *)OUT_BUF_ADDR;

/* last gray frame kept for the LCD (touch re-runs the core on it) */
#define LAST_IN_ADDR   0x0C000000u
#define LAST_OUT_ADDR  0x0D000000u
#define LAST_MAX       0x01000000u     /* 16 MB, enough for 2048 x 4095 */
static uint8_t * const last_in  = (uint8_t *)LAST_IN_ADDR;
static uint8_t * const last_out = (uint8_t *)LAST_OUT_ADDR;
static conv3x3_cfg_t last_cfg;
static int      have_last;
static int      lcd_ok;
static XTime    t_prev_frame, t_prev_status;
static uint32_t fps_x10;

static void show_last(void)
{
    ui_show_frame(ui_show_input() ? last_in : last_out, last_cfg.width, last_cfg.height);
}

/* frame rate from the time between two shown frames, status twice a second */
static void frame_shown(uint32_t cycles)
{
    XTime now;
    XTime_GetTime(&now);
    if (t_prev_frame && now > t_prev_frame)
        fps_x10 = (uint32_t)(10ull * COUNTS_PER_SECOND / (now - t_prev_frame));
    t_prev_frame = now;
    if (now - t_prev_status > COUNTS_PER_SECOND / 2) {
        ui_set_status(cycles, fps_x10);
        t_prev_status = now;
    }
}

static void lcd_new_frame(const conv3x3_cfg_t *cfg, uint32_t cycles)
{
    uint32_t n = (uint32_t)cfg->width * cfg->height;
    if (!lcd_ok || n > LAST_MAX)
        return;
    memcpy(last_in, in_buf, n);        /* channel 0 (gray, or R of RGB) */
    memcpy(last_out, out_buf, n);
    last_cfg = *cfg;
    have_last = 1;
    ui_sync_cfg(cfg);
    show_last();
    frame_shown(cycles);
}

/* touch: another kernel / border on the last frame, or input <-> result */
static void lcd_poll(void)
{
    ui_event_t ev = ui_poll();
    if (ev == UI_EV_NONE || !have_last)
        return;
    uint32_t cyc = 0;
    if (ev == UI_EV_KERNEL || ev == UI_EV_BORDER) {
        ui_apply_kernel(&last_cfg);
        if (conv3x3_run(&last_cfg, last_in, last_out, &cyc) != 0)
            return;
        xil_printf("lcd: kernel %d, border %d -> %d cycles\r\n",
                   ui_selected(), last_cfg.replicate, cyc);
    }
    show_last();
    if (cyc)
        ui_set_status(cyc, fps_x10);
}

typedef enum { ST_HEADER, ST_PIXELS, ST_SENDING } conn_state_t;

typedef struct {
    conn_state_t  state;
    uint8_t       hdr[REQ_HDR_LEN];
    uint32_t      hdr_len;
    conv3x3_cfg_t cfg;
    uint8_t       channels;
    uint32_t      total;         /* payload bytes expected / to send */
    uint32_t      received;
    uint8_t       rsp[RSP_HDR_LEN];
    uint32_t      rsp_sent;      /* bytes of rsp header + payload queued */
} conn_t;

static conn_t conn;              /* one client at a time */

static void put_u32(uint8_t *p, uint32_t v)
{
    p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24;
}

static uint16_t get_u16(const uint8_t *p) { return p[0] | p[1] << 8; }

static int parse_header(conn_t *c)
{
    const uint8_t *h = c->hdr;
    if (memcmp(h, "C3X3", 4) != 0 || get_u16(h + 4) != 1)
        return -10;
    c->cfg.replicate = get_u16(h + 6) & 1;
    c->cfg.width     = get_u16(h + 8);
    c->cfg.height    = get_u16(h + 10);
    c->channels      = h[12];
    c->cfg.shift     = h[13];
    c->cfg.bias      = (int16_t)get_u16(h + 14);
    memcpy(c->cfg.kernel, h + 16, 9);
    if (c->channels < 1 || c->channels > MAX_CHANNELS)
        return -11;
    c->total = (uint32_t)c->cfg.width * c->cfg.height * c->channels;
    if (c->total == 0 || c->total > BUF_SIZE)
        return -12;
    return 0;
}

/* queue as much of the response as the TCP send buffer allows */
static void send_more(struct tcp_pcb *pcb, conn_t *c)
{
    uint32_t len_all = RSP_HDR_LEN + c->total;
    while (c->rsp_sent < len_all) {
        u16_t room = tcp_sndbuf(pcb);
        if (room == 0)
            break;
        const uint8_t *src;
        uint32_t chunk;
        if (c->rsp_sent < RSP_HDR_LEN) {
            src   = c->rsp + c->rsp_sent;
            chunk = RSP_HDR_LEN - c->rsp_sent;
        } else {
            src   = out_buf + (c->rsp_sent - RSP_HDR_LEN);
            chunk = len_all - c->rsp_sent;
        }
        if (chunk > room) chunk = room;
        if (tcp_write(pcb, src, chunk, 0) != ERR_OK)
            break;
        c->rsp_sent += chunk;
    }
    tcp_output(pcb);
    if (c->rsp_sent >= len_all) {
        c->state = ST_HEADER;          /* ready for the next request */
        c->hdr_len = 0;
    }
}

static void process_and_reply(struct tcp_pcb *pcb, conn_t *c, int status)
{
    uint32_t cycles_total = 0;
    uint32_t plane = (uint32_t)c->cfg.width * c->cfg.height;

    for (int ch = 0; status == 0 && ch < c->channels; ch++) {
        uint32_t cyc = 0;
        status = conv3x3_run(&c->cfg, in_buf + ch * plane, out_buf + ch * plane, &cyc);
        cycles_total += cyc;
    }
    xil_printf("conv3x3: %dx%dx%d shift %d bias %d -> status %d, %d cycles\r\n",
               c->cfg.width, c->cfg.height, c->channels, c->cfg.shift,
               c->cfg.bias, status, cycles_total);

    if (status == 0)
        lcd_new_frame(&c->cfg, cycles_total);

    memcpy(c->rsp, "C3R1", 4);
    put_u32(c->rsp + 4, (uint32_t)status);
    put_u32(c->rsp + 8, cycles_total);
    if (status != 0) c->total = 0;     /* no payload on error */
    put_u32(c->rsp + 12, c->total);
    c->rsp_sent = 0;
    c->state = ST_SENDING;
    send_more(pcb, c);
}

static err_t sent_cb(void *arg, struct tcp_pcb *pcb, u16_t len)
{
    (void)len;
    conn_t *c = (conn_t *)arg;
    if (c->state == ST_SENDING)
        send_more(pcb, c);
    return ERR_OK;
}

static err_t recv_cb(void *arg, struct tcp_pcb *pcb, struct pbuf *p, err_t err)
{
    conn_t *c = (conn_t *)arg;
    if (!p) {                           /* client closed */
        tcp_close(pcb);
        tcp_recv(pcb, NULL);
        return ERR_OK;
    }
    tcp_recved(pcb, p->tot_len);

    for (struct pbuf *q = p; q; q = q->next) {
        const uint8_t *d = q->payload;
        uint32_t len = q->len;
        while (len > 0) {
            if (c->state == ST_HEADER) {
                uint32_t n = REQ_HDR_LEN - c->hdr_len;
                if (n > len) n = len;
                memcpy(c->hdr + c->hdr_len, d, n);
                c->hdr_len += n; d += n; len -= n;
                if (c->hdr_len == REQ_HDR_LEN) {
                    int st = parse_header(c);
                    if (st != 0) { process_and_reply(pcb, c, st); len = 0; break; }
                    c->received = 0;
                    c->state = ST_PIXELS;
                }
            } else if (c->state == ST_PIXELS) {
                uint32_t n = c->total - c->received;
                if (n > len) n = len;
                memcpy(in_buf + c->received, d, n);
                c->received += n; d += n; len -= n;
                if (c->received == c->total)
                    process_and_reply(pcb, c, 0);
            } else {
                len = 0;                /* ignore data while sending */
            }
        }
    }
    pbuf_free(p);
    return ERR_OK;
}

static err_t accept_cb(void *arg, struct tcp_pcb *newpcb, err_t err)
{
    memset(&conn, 0, sizeof(conn));
    conn.state = ST_HEADER;
    tcp_arg(newpcb, &conn);
    tcp_recv(newpcb, recv_cb);
    tcp_sent(newpcb, sent_cb);
    xil_printf("conv3x3: client connected\r\n");
    return ERR_OK;
}

void print_app_header(void)
{
    xil_printf("\r\n----- conv3x3 accelerator server (EBAZ4205) -----\r\n");
    xil_printf("TCP port %d, run sw/host/conv_client.py on the PC\r\n", CONV_PORT);
}

int start_application(void)
{
    if (conv3x3_init() != 0)
        return -1;
    lcd_ok = (lcd_init() == 0) && (ui_init() == 0);
    if (!lcd_ok)
        xil_printf("lcd: not found, running without the screen\r\n");
    struct tcp_pcb *pcb = tcp_new_ip_type(IPADDR_TYPE_ANY);
    if (!pcb || tcp_bind(pcb, IP_ANY_TYPE, CONV_PORT) != ERR_OK) {
        xil_printf("conv3x3: cannot bind port %d\r\n", CONV_PORT);
        return -1;
    }
    pcb = tcp_listen(pcb);
    tcp_accept(pcb, accept_cb);
    xil_printf("conv3x3: listening on port %d\r\n", CONV_PORT);
    return 0;
}

int transfer_data(void)
{
    if (lcd_ok)
        lcd_poll();                     /* touch buttons; network is in callbacks */
    return 0;
}
