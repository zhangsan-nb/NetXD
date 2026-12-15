#ifndef NETXD_MODEM_USB_H
#define NETXD_MODEM_USB_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct NetXDModemHandle NetXDModemHandle;
typedef struct NetXDUSBHotplug NetXDUSBHotplug;

typedef void (*NetXDUSBHotplugCallback)(void *context, int is_present);

enum {
    NETXD_MODEM_OK = 0,
    NETXD_MODEM_NOT_FOUND = 1,
    NETXD_MODEM_NOT_OPEN = 2,
    NETXD_MODEM_BUFFER_TOO_SMALL = 3,
    NETXD_MODEM_BUSY = 4
};

NetXDModemHandle *netxd_modem_create(void);
void netxd_modem_destroy(NetXDModemHandle *handle);

/*
 * Opens only USB Interface 2 (AT bulk IN 0x84 / OUT 0x03) on DJI 4G (2ca3:4006)
 * or Quectel EG25-G (2c7c:0125), never disturbing the parent device or ECM NIC.
 */
int netxd_modem_open(NetXDModemHandle *handle);
void netxd_modem_close(NetXDModemHandle *handle);
int netxd_modem_is_open(const NetXDModemHandle *handle);

/*
 * Sends one AT command (appending CR) and reads until a terminal line
 * (OK / ERROR / +CME ERROR / +CMS ERROR) or timeout.
 */
int netxd_modem_command(
    NetXDModemHandle *handle,
    const char *command,
    int timeout_ms,
    char *output,
    size_t output_capacity
);

/*
 * Two-phase AT+CMGS=<tpdu_length> PDU submission:
 * waits for '>' prompt, then transmits <pdu_hex> + Ctrl-Z (0x1A) and waits for OK/ERROR.
 */
int netxd_modem_send_sms_pdu(
    NetXDModemHandle *handle,
    int tpdu_length,
    const char *pdu_hex,
    int timeout_ms,
    char *output,
    size_t output_capacity
);

const char *netxd_modem_last_error(const NetXDModemHandle *handle);

/*
 * Event-driven IOKit USB hot-plug monitor for DJI 4G / EG25-G AT interface.
 * Fires immediately with initial presence and on every plug/unplug with zero polling.
 */
NetXDUSBHotplug *netxd_usb_hotplug_start(
    NetXDUSBHotplugCallback callback,
    void *context
);
void netxd_usb_hotplug_stop(NetXDUSBHotplug *monitor);

#ifdef __cplusplus
}
#endif

#endif
