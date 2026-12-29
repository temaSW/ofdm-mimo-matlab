/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Included by the dedicated libiio 0.21 USB backend. Each device owns its
 * pair, serialized by dev->pdata->lock. Control and register I/O are unchanged.
 */
#include <limits.h>
#include <stdlib.h>

static void LIBUSB_CALL sdr_complete(struct libusb_transfer *t)
{
    int *done = t->user_data;
    *done = 1;
}

static int sdr_error(enum libusb_transfer_status status)
{
    switch (status) {
    case LIBUSB_TRANSFER_COMPLETED: return 0;
    case LIBUSB_TRANSFER_TIMED_OUT: return -ETIMEDOUT;
    case LIBUSB_TRANSFER_STALL: return -EPIPE;
    case LIBUSB_TRANSFER_NO_DEVICE: return -ENODEV;
    case LIBUSB_TRANSFER_CANCELLED: return -EBADF;
    default: return -EIO;
    }
}

/* Queue both requests before servicing either. Never release a submitted
 * transfer or its buffer before the terminal callback, even on partial submit.
 * No lock used by usb_cancel is held while pumping the libusb event loop. */
static int sdr_pair(struct iio_context_pdata *ctx, struct iio_usb_io_context *io,
                    int both_in, void *first, int n, void *second, int m)
{
    int done[2] = {0,0}, submitted = 0, rc = 0, j;
    struct libusb_transfer *tr[2] = {NULL,NULL};
    iio_mutex_lock(io->lock);
    if (io->cancelled) rc = -EBADF;
    for (j = 0; j < 2 && !rc; j++) {
        tr[j] = libusb_alloc_transfer(0);
        if (!tr[j]) { rc = -ENOMEM; break; }
        libusb_fill_bulk_transfer(tr[j], ctx->hdl,
            (j || both_in) ? io->ep->addr_in : io->ep->addr_out,
            j ? second : first, j ? m : n, sdr_complete, &done[j],
            ctx->timeout_ms);
        int err = libusb_submit_transfer(tr[j]);
        if (err) { rc = -(int)libusb_to_errno(err); break; }
        io->pending[j] = tr[j];
        submitted++;
    }
    iio_mutex_unlock(io->lock);
    for (j = 0; j < submitted; j++) {
        if (rc) libusb_cancel_transfer(tr[j]);
        while (!done[j]) {
            int err = libusb_handle_events_completed(ctx->ctx, &done[j]);
            if (err < 0 && err != LIBUSB_ERROR_INTERRUPTED) {
                if (!rc) rc = -(int)libusb_to_errno(err);
                libusb_cancel_transfer(tr[j]);
            }
        }
        if (!rc) rc = sdr_error(tr[j]->status);
        if (!rc && (!j || both_in) && tr[j]->actual_length != (j ? m : n))
            rc = -EIO;
    }
    iio_mutex_lock(io->lock);
    if (!rc && io->cancelled) rc = -EBADF;
    if (!rc) rc = tr[1]->actual_length;
    for (j = 0; j < 2; j++) {
        io->pending[j] = NULL;
        if (tr[j]) libusb_free_transfer(tr[j]);
    }
    iio_mutex_unlock(io->lock);
    return rc;
}

static int sdr_reply(struct iio_context_pdata *ctx, struct iio_usb_io_context *io,
                     const void *out, int length)
{
    char line[1025], *end;
    int n = sdr_pair(ctx, io, 0, (void *)out, length, line, 1024);
    if (n < 0) return n;
    if (!n || n > 1024 || line[n-1] != '\n') return -EIO;
    line[n] = 0;
    errno = 0;
    long val = strtol(line, &end, 10);
    if (errno || end == line || val < INT_MIN || val > INT_MAX) return -EIO;
    while (end < line+n && (*end == '\r' || *end == '\n')) end++;
    return end == line+n ? (int)val : -EIO;
}

/* E316: one complete block per IIOD command, one scan-mask line.
 * Never issue TX data speculatively: WRITEBUF must first accept the request.
 * RX mask and payload use the same ordered bulk IN pipe, with separate buffers. */
static ssize_t sdr_block(const struct iio_device *dev, const void *data, size_t len,
                         uint32_t *mask, size_t words, int rx)
{
    char cmd[128], hex[9];
    struct iio_context_pdata *ctx = dev->ctx->pdata;
    struct iio_usb_io_context *io = &dev->pdata->io_ctx;
    if ((len != 16384 && len != 32768) || (rx && (!mask || words != 1)))
        return -EINVAL;
    int n = snprintf(cmd, sizeof(cmd), "%s %s %lu\r\n", rx ? "READBUF" : "WRITEBUF",
                     dev->id, (unsigned long)len);
    if (n <= 0 || (size_t)n >= sizeof(cmd)) return -EINVAL;
    int rc = sdr_reply(ctx, io, cmd, n);
    if (rc < 0) return rc;
    if (rx) {
        if ((size_t)rc != len) return -EIO;
        rc = sdr_pair(ctx, io, 1, hex, sizeof(hex), (void *)data, (int)len);
        if (rc < 0) return rc;
        if (hex[8] != '\n') return -EIO;
        for (int i = 0; i < 8; i++) if (!isxdigit((unsigned char)hex[i])) return -EIO;
        hex[8] = 0;
        mask[0] = (uint32_t)strtoul(hex, NULL, 16);
    } else {
        rc = sdr_reply(ctx, io, data, (int)len);
        if (rc < 0) return rc;
        if (rc != 0 && (size_t)rc != len) return -EIO;
    }
    return (ssize_t)len;
}
