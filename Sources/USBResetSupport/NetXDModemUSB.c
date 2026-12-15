#include "NetXDModemUSB.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <IOKit/usb/USB.h>
#include <IOKit/usb/USBSpec.h>
#include <ctype.h>
#include <dispatch/dispatch.h>
#include <limits.h>
#include <mach/mach_error.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define NETXD_AT_INTERFACE 2
#define NETXD_ENDPOINT_IN 0x84
#define NETXD_ENDPOINT_OUT 0x03
#define NETXD_IO_SLICE_MS 180
#define NETXD_QUIET_SLICE_MS 40
#define NETXD_QUIET_WINDOW_MS 120
#define NETXD_QUIET_DEADLINE_MS 1000
#define NETXD_STACK_CMD_SIZE 256

struct NetXDModemHandle {
    pthread_mutex_t lock;
    IOUSBInterfaceInterface550 **interface;
    UInt8 pipe_in;
    UInt8 pipe_out;
    char last_error[256];
};

static uint64_t monotonic_ms(void) {
    struct timespec ts = {0, 0};
    (void)clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * UINT64_C(1000) + (uint64_t)ts.tv_nsec / UINT64_C(1000000);
}

static int is_timeout_error(IOReturn code) {
    return code == kIOUSBTransactionTimeout || code == kIOReturnTimeout;
}

static void set_error(NetXDModemHandle *handle, const char *msg) {
    if (handle == NULL) return;
    if (msg == NULL) {
        handle->last_error[0] = '\0';
        return;
    }
    snprintf(handle->last_error, sizeof(handle->last_error), "%s", msg);
}

static void set_io_error(NetXDModemHandle *handle, const char *op, IOReturn code) {
    if (handle == NULL) return;
    const char *desc = mach_error_string(code);
    snprintf(
        handle->last_error,
        sizeof(handle->last_error),
        "%s: %s (0x%08x)",
        op,
        desc ? desc : "IOKit error",
        (unsigned int)code
    );
}

static int read_int_property(io_service_t service, CFStringRef key, int *out_value) {
    CFTypeRef prop = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (prop == NULL) return 0;
    int ok = 0;
    if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
        ok = CFNumberGetValue((CFNumberRef)prop, kCFNumberIntType, out_value) ? 1 : 0;
    }
    CFRelease(prop);
    return ok;
}

static int is_known_at_service(io_service_t service) {
    int vid = 0;
    int pid = 0;
    int iface = -1;
    read_int_property(service, CFSTR("idVendor"), &vid);
    read_int_property(service, CFSTR("idProduct"), &pid);
    read_int_property(service, CFSTR("bInterfaceNumber"), &iface);

    int is_known = (vid == 0x2CA3 && pid == 0x4006) || (vid == 0x2C7C && pid == 0x0125);
    return is_known && iface == NETXD_AT_INTERFACE;
}

static io_service_t find_at_interface(void) {
    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBInterfaceClassName);
    if (matching == NULL) return IO_OBJECT_NULL;

    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) != kIOReturnSuccess) {
        return IO_OBJECT_NULL;
    }

    io_service_t found = IO_OBJECT_NULL;
    io_service_t service = IO_OBJECT_NULL;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        if (is_known_at_service(service)) {
            found = service;
            break;
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return found;
}

static int discover_bulk_pipes(NetXDModemHandle *handle) {
    UInt8 num_endpoints = 0;
    IOReturn kr = (*handle->interface)->GetNumEndpoints(handle->interface, &num_endpoints);
    if (kr != kIOReturnSuccess) {
        set_io_error(handle, "GetNumEndpoints", kr);
        return (int)kr;
    }

    UInt8 fallback_in = 0;
    UInt8 fallback_out = 0;
    for (UInt8 pipe = 1; pipe <= num_endpoints; pipe++) {
        UInt8 direction = 0;
        UInt8 number = 0;
        UInt8 transfer_type = 0;
        UInt16 max_packet = 0;
        UInt8 interval = 0;
        kr = (*handle->interface)->GetPipeProperties(
            handle->interface, pipe, &direction, &number, &transfer_type, &max_packet, &interval
        );
        if (kr != kIOReturnSuccess || transfer_type != kUSBBulk) continue;

        uint8_t address = (uint8_t)(number | (direction == kUSBIn ? 0x80U : 0U));
        if (direction == kUSBIn) {
            if (address == NETXD_ENDPOINT_IN) handle->pipe_in = pipe;
            else if (fallback_in == 0) fallback_in = pipe;
        } else if (direction == kUSBOut) {
            if (address == NETXD_ENDPOINT_OUT) handle->pipe_out = pipe;
            else if (fallback_out == 0) fallback_out = pipe;
        }
    }

    if (handle->pipe_in == 0) handle->pipe_in = fallback_in;
    if (handle->pipe_out == 0) handle->pipe_out = fallback_out;

    if (handle->pipe_in == 0 || handle->pipe_out == 0) {
        set_error(handle, "AT interface 2 missing bulk IN/OUT pipes");
        return NETXD_MODEM_NOT_FOUND;
    }
    return NETXD_MODEM_OK;
}

static int line_is_terminal(const char *line, size_t len) {
    while (len > 0 && isspace((unsigned char)*line)) {
        line++;
        len--;
    }
    while (len > 0 && isspace((unsigned char)line[len - 1])) {
        len--;
    }
    if (len == 0) return 0;
    if (len == 2 && memcmp(line, "OK", 2) == 0) return 1;
    if (len == 5 && memcmp(line, "ERROR", 5) == 0) return 1;
    if (len >= 11 && memcmp(line, "+CME ERROR:", 11) == 0) return 1;
    if (len >= 11 && memcmp(line, "+CMS ERROR:", 11) == 0) return 1;
    return 0;
}

static int response_is_complete(const char *buffer) {
    const char *line = buffer;
    for (const char *p = buffer; *p != '\0'; p++) {
        if (*p != '\r' && *p != '\n') continue;
        if (*p == '\r' && p[1] == '\0') continue;
        if (line_is_terminal(line, (size_t)(p - line))) {
            return 1;
        }
        line = p + 1;
    }
    return 0;
}

static void drain_quiet(NetXDModemHandle *handle) {
    char discard[2048];
    uint64_t started = monotonic_ms();
    uint64_t quiet_since = started;

    while (monotonic_ms() - started < NETXD_QUIET_DEADLINE_MS) {
        UInt32 size = (UInt32)sizeof(discard);
        IOReturn kr = (*handle->interface)->ReadPipeTO(
            handle->interface,
            handle->pipe_in,
            discard,
            &size,
            NETXD_QUIET_SLICE_MS,
            NETXD_QUIET_SLICE_MS
        );
        uint64_t now = monotonic_ms();
        if (kr == kIOReturnSuccess && size > 0) {
            quiet_since = now;
            continue;
        }
        if (is_timeout_error(kr) || (kr == kIOReturnSuccess && size == 0)) {
            if (now - quiet_since >= NETXD_QUIET_WINDOW_MS) {
                return;
            }
            continue;
        }
        return;
    }
}

NetXDModemHandle *netxd_modem_create(void) {
    NetXDModemHandle *handle = (NetXDModemHandle *)calloc(1, sizeof(NetXDModemHandle));
    if (handle == NULL) return NULL;
    if (pthread_mutex_init(&handle->lock, NULL) != 0) {
        free(handle);
        return NULL;
    }
    return handle;
}

void netxd_modem_close(NetXDModemHandle *handle) {
    if (handle == NULL) return;
    pthread_mutex_lock(&handle->lock);
    IOUSBInterfaceInterface550 **iface = handle->interface;
    UInt8 pipe_in = handle->pipe_in;
    UInt8 pipe_out = handle->pipe_out;
    handle->interface = NULL;
    handle->pipe_in = 0;
    handle->pipe_out = 0;
    pthread_mutex_unlock(&handle->lock);

    if (iface != NULL) {
        if (pipe_in != 0) {
            (void)(*iface)->AbortPipe(iface, pipe_in);
        }
        if (pipe_out != 0) {
            (void)(*iface)->AbortPipe(iface, pipe_out);
        }
        (*iface)->USBInterfaceClose(iface);
        (*iface)->Release(iface);
    }
}

void netxd_modem_destroy(NetXDModemHandle *handle) {
    if (handle == NULL) return;
    netxd_modem_close(handle);
    pthread_mutex_destroy(&handle->lock);
    free(handle);
}

int netxd_modem_is_open(const NetXDModemHandle *handle) {
    if (handle == NULL) return 0;
    pthread_mutex_t *lock = (pthread_mutex_t *)&handle->lock;
    pthread_mutex_lock(lock);
    int open = handle->interface != NULL;
    pthread_mutex_unlock(lock);
    return open;
}

int netxd_modem_open(NetXDModemHandle *handle) {
    if (handle == NULL) return NETXD_MODEM_NOT_OPEN;
    if (netxd_modem_is_open(handle)) return NETXD_MODEM_OK;

    set_error(handle, NULL);
    io_service_t service = find_at_interface();
    if (service == IO_OBJECT_NULL) {
        set_error(handle, "未检测到 DJI 4G 模块");
        return NETXD_MODEM_NOT_FOUND;
    }

    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn kr = IOCreatePlugInInterfaceForService(
        service,
        kIOUSBInterfaceUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &plugin,
        &score
    );
    IOObjectRelease(service);
    if (kr != kIOReturnSuccess || plugin == NULL) {
        set_io_error(handle, "IOCreatePlugInInterfaceForService", kr);
        return (int)(kr == kIOReturnSuccess ? kIOReturnUnsupported : kr);
    }

    IOUSBInterfaceInterface550 **iface = NULL;
    HRESULT hr = (*plugin)->QueryInterface(
        plugin,
        CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID550),
        (LPVOID *)&iface
    );
    IODestroyPlugInInterface(plugin);
    if (hr != S_OK || iface == NULL) {
        set_error(handle, "QueryInterface IOUSBInterfaceInterface550 failed");
        return NETXD_MODEM_NOT_OPEN;
    }

    kr = (*iface)->USBInterfaceOpen(iface);
    if (kr != kIOReturnSuccess) {
        (*iface)->Release(iface);
        if (kr == kIOReturnExclusiveAccess) {
            set_error(handle, "AT 接口被其他进程占用");
            return NETXD_MODEM_BUSY;
        }
        set_io_error(handle, "USBInterfaceOpen", kr);
        return (int)kr;
    }

    pthread_mutex_lock(&handle->lock);
    handle->interface = iface;
    pthread_mutex_unlock(&handle->lock);

    int pipe_status = discover_bulk_pipes(handle);
    if (pipe_status != NETXD_MODEM_OK) {
        netxd_modem_close(handle);
        return pipe_status;
    }

    drain_quiet(handle);

    char probe[512] = {0};
    int probe_status = netxd_modem_command(handle, "ATE0", 1200, probe, sizeof(probe));
    if (probe_status != NETXD_MODEM_OK) {
        netxd_modem_close(handle);
        return probe_status;
    }

    set_error(handle, NULL);
    return NETXD_MODEM_OK;
}

int netxd_modem_command(
    NetXDModemHandle *handle,
    const char *command,
    int timeout_ms,
    char *output,
    size_t output_capacity
) {
    if (output != NULL && output_capacity > 0) {
        output[0] = '\0';
    }
    if (!netxd_modem_is_open(handle) || command == NULL) {
        return NETXD_MODEM_NOT_OPEN;
    }
    if (output == NULL || output_capacity < 2) {
        return NETXD_MODEM_BUFFER_TOO_SMALL;
    }
    if (timeout_ms <= 0) {
        timeout_ms = 2000;
    }

    size_t cmd_len = strlen(command);
    char stack_wire[NETXD_STACK_CMD_SIZE];
    char *wire = stack_wire;
    int heap_allocated = 0;

    if (cmd_len + 1 > sizeof(stack_wire)) {
        wire = (char *)malloc(cmd_len + 1);
        if (wire == NULL) {
            set_error(handle, "Out of memory");
            return (int)kIOReturnNoMemory;
        }
        heap_allocated = 1;
    }
    memcpy(wire, command, cmd_len);
    wire[cmd_len] = '\r';

    IOReturn kr = (*handle->interface)->WritePipeTO(
        handle->interface,
        handle->pipe_out,
        wire,
        (UInt32)(cmd_len + 1),
        1000,
        1000
    );
    if (heap_allocated) {
        free(wire);
    }
    if (kr != kIOReturnSuccess) {
        set_io_error(handle, "WritePipeTO", kr);
        netxd_modem_close(handle);
        return (int)kr;
    }

    size_t used = 0;
    uint64_t deadline = monotonic_ms() + (uint64_t)timeout_ms;
    while (used + 1 < output_capacity) {
        uint64_t now = monotonic_ms();
        if (now >= deadline) break;

        uint64_t remaining = deadline - now;
        UInt32 slice = remaining < NETXD_IO_SLICE_MS ? (UInt32)remaining : (UInt32)NETXD_IO_SLICE_MS;
        if (slice == 0) break;

        size_t avail = output_capacity - used - 1;
        UInt32 received = avail > UINT32_MAX ? UINT32_MAX : (UInt32)avail;
        kr = (*handle->interface)->ReadPipeTO(
            handle->interface,
            handle->pipe_in,
            output + used,
            &received,
            slice,
            slice
        );
        if (kr == kIOReturnSuccess) {
            if ((size_t)received > avail) {
                output[used] = '\0';
                set_error(handle, "USB read overrun");
                netxd_modem_close(handle);
                return (int)kIOReturnOverrun;
            }
            used += received;
            output[used] = '\0';
            if (response_is_complete(output)) {
                set_error(handle, NULL);
                return NETXD_MODEM_OK;
            }
            continue;
        }
        if (is_timeout_error(kr)) {
            continue;
        }
        set_io_error(handle, "ReadPipeTO", kr);
        netxd_modem_close(handle);
        return (int)kr;
    }

    output[used] = '\0';
    if (used + 1 >= output_capacity) {
        set_error(handle, "AT response exceeded buffer");
        netxd_modem_close(handle);
        return NETXD_MODEM_BUFFER_TOO_SMALL;
    }
    set_error(handle, "AT command timed out");
    netxd_modem_close(handle);
    return (int)kIOUSBTransactionTimeout;
}

int netxd_modem_send_sms_pdu(
    NetXDModemHandle *handle,
    int tpdu_length,
    const char *pdu_hex,
    int timeout_ms,
    char *output,
    size_t output_capacity
) {
    if (output != NULL && output_capacity > 0) {
        output[0] = '\0';
    }
    if (!netxd_modem_is_open(handle) || pdu_hex == NULL || tpdu_length <= 0) {
        return NETXD_MODEM_NOT_OPEN;
    }
    if (output == NULL || output_capacity < 2) {
        return NETXD_MODEM_BUFFER_TOO_SMALL;
    }
    if (timeout_ms <= 0) {
        timeout_ms = 15000;
    }

    char header[64];
    int header_len = snprintf(header, sizeof(header), "AT+CMGS=%d\r", tpdu_length);
    if (header_len <= 0 || (size_t)header_len >= sizeof(header)) {
        set_error(handle, "Invalid TPDU length");
        return (int)kIOReturnBadArgument;
    }

    IOReturn kr = (*handle->interface)->WritePipeTO(
        handle->interface,
        handle->pipe_out,
        header,
        (UInt32)header_len,
        1000,
        1000
    );
    if (kr != kIOReturnSuccess) {
        set_io_error(handle, "WritePipeTO CMGS header", kr);
        netxd_modem_close(handle);
        return (int)kr;
    }

    char prompt_buf[1024] = {0};
    size_t prompt_used = 0;
    uint64_t prompt_deadline = monotonic_ms() + 3000;
    int got_prompt = 0;

    while (prompt_used + 1 < sizeof(prompt_buf)) {
        uint64_t now = monotonic_ms();
        if (now >= prompt_deadline) break;
        uint64_t rem = prompt_deadline - now;
        UInt32 slice = rem < NETXD_IO_SLICE_MS ? (UInt32)rem : (UInt32)NETXD_IO_SLICE_MS;
        UInt32 received = (UInt32)(sizeof(prompt_buf) - prompt_used - 1);
        kr = (*handle->interface)->ReadPipeTO(
            handle->interface,
            handle->pipe_in,
            prompt_buf + prompt_used,
            &received,
            slice,
            slice
        );
        if (kr == kIOReturnSuccess) {
            prompt_used += received;
            prompt_buf[prompt_used] = '\0';
            if (strchr(prompt_buf, '>') != NULL) {
                got_prompt = 1;
                break;
            }
            if (response_is_complete(prompt_buf)) {
                snprintf(output, output_capacity, "%s", prompt_buf);
                set_error(handle, "模块拒绝进入短信发送模式");
                return (int)kIOReturnError;
            }
            continue;
        }
        if (is_timeout_error(kr)) continue;
        set_io_error(handle, "ReadPipeTO CMGS prompt", kr);
        netxd_modem_close(handle);
        return (int)kr;
    }

    if (!got_prompt) {
        char esc = 0x1B;
        (void)(*handle->interface)->WritePipeTO(handle->interface, handle->pipe_out, &esc, 1, 500, 500);
        set_error(handle, "等待短信发送提示符超时");
        netxd_modem_close(handle);
        return (int)kIOUSBTransactionTimeout;
    }

    size_t hex_len = strlen(pdu_hex);
    char stack_payload[512];
    char *payload = stack_payload;
    int heap_allocated = 0;
    if (hex_len + 1 > sizeof(stack_payload)) {
        payload = (char *)malloc(hex_len + 1);
        if (payload == NULL) {
            set_error(handle, "Out of memory");
            return (int)kIOReturnNoMemory;
        }
        heap_allocated = 1;
    }
    memcpy(payload, pdu_hex, hex_len);
    payload[hex_len] = 0x1A;

    kr = (*handle->interface)->WritePipeTO(
        handle->interface,
        handle->pipe_out,
        payload,
        (UInt32)(hex_len + 1),
        2000,
        2000
    );
    if (heap_allocated) {
        free(payload);
    }
    if (kr != kIOReturnSuccess) {
        set_io_error(handle, "WritePipeTO CMGS payload", kr);
        netxd_modem_close(handle);
        return (int)kr;
    }

    size_t used = 0;
    uint64_t deadline = monotonic_ms() + (uint64_t)timeout_ms;
    while (used + 1 < output_capacity) {
        uint64_t now = monotonic_ms();
        if (now >= deadline) break;
        uint64_t rem = deadline - now;
        UInt32 slice = rem < NETXD_IO_SLICE_MS ? (UInt32)rem : (UInt32)NETXD_IO_SLICE_MS;
        if (slice == 0) break;

        size_t avail = output_capacity - used - 1;
        UInt32 received = avail > UINT32_MAX ? UINT32_MAX : (UInt32)avail;
        kr = (*handle->interface)->ReadPipeTO(
            handle->interface,
            handle->pipe_in,
            output + used,
            &received,
            slice,
            slice
        );
        if (kr == kIOReturnSuccess) {
            if ((size_t)received > avail) {
                output[used] = '\0';
                set_error(handle, "USB read overrun");
                netxd_modem_close(handle);
                return (int)kIOReturnOverrun;
            }
            used += received;
            output[used] = '\0';
            if (response_is_complete(output)) {
                set_error(handle, NULL);
                return NETXD_MODEM_OK;
            }
            continue;
        }
        if (is_timeout_error(kr)) continue;
        set_io_error(handle, "ReadPipeTO CMGS result", kr);
        netxd_modem_close(handle);
        return (int)kr;
    }

    output[used] = '\0';
    set_error(handle, "短信发送等待运营商确认超时");
    netxd_modem_close(handle);
    return (int)kIOUSBTransactionTimeout;
}

const char *netxd_modem_last_error(const NetXDModemHandle *handle) {
    if (handle == NULL) return "";
    return handle->last_error;
}

// ============================================================================
// Event-driven IOKit USB Hot-Plug Watcher (Zero polling!)
// ============================================================================

struct NetXDUSBHotplug {
    dispatch_queue_t queue;
    IONotificationPortRef notify_port;
    io_iterator_t matched_iter;
    io_iterator_t terminated_iter;
    NetXDUSBHotplugCallback callback;
    void *context;
    int last_present;
};

static int drain_and_check_known(io_iterator_t iterator) {
    int saw_known = 0;
    io_service_t service = IO_OBJECT_NULL;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        if (is_known_at_service(service)) {
            saw_known = 1;
        }
        IOObjectRelease(service);
    }
    return saw_known;
}

static void hotplug_notify_if_changed(NetXDUSBHotplug *mon) {
    io_service_t found = find_at_interface();
    int present = (found != IO_OBJECT_NULL) ? 1 : 0;
    if (found != IO_OBJECT_NULL) {
        IOObjectRelease(found);
    }
    if (present != mon->last_present) {
        mon->last_present = present;
        if (mon->callback != NULL) {
            mon->callback(mon->context, present);
        }
    }
}

static void on_usb_matched(void *refcon, io_iterator_t iterator) {
    NetXDUSBHotplug *mon = (NetXDUSBHotplug *)refcon;
    if (drain_and_check_known(iterator)) {
        hotplug_notify_if_changed(mon);
    }
}

static void on_usb_terminated(void *refcon, io_iterator_t iterator) {
    NetXDUSBHotplug *mon = (NetXDUSBHotplug *)refcon;
    if (drain_and_check_known(iterator)) {
        hotplug_notify_if_changed(mon);
    }
}

NetXDUSBHotplug *netxd_usb_hotplug_start(
    NetXDUSBHotplugCallback callback,
    void *context
) {
    NetXDUSBHotplug *mon = (NetXDUSBHotplug *)calloc(1, sizeof(NetXDUSBHotplug));
    if (mon == NULL) return NULL;

    mon->callback = callback;
    mon->context = context;
    mon->last_present = -1;
    mon->queue = dispatch_queue_create("dev.zeyaosiyu.NetXD.usb-hotplug", DISPATCH_QUEUE_SERIAL);
    mon->notify_port = IONotificationPortCreate(kIOMainPortDefault);
    if (mon->notify_port == NULL) {
        free(mon);
        return NULL;
    }
    IONotificationPortSetDispatchQueue(mon->notify_port, mon->queue);

    CFMutableDictionaryRef match1 = IOServiceMatching(kIOUSBInterfaceClassName);
    CFMutableDictionaryRef match2 = IOServiceMatching(kIOUSBInterfaceClassName);
    if (match1 == NULL || match2 == NULL) {
        if (match1) CFRelease(match1);
        if (match2) CFRelease(match2);
        IONotificationPortDestroy(mon->notify_port);
        free(mon);
        return NULL;
    }

    IOReturn kr1 = IOServiceAddMatchingNotification(
        mon->notify_port,
        kIOMatchedNotification,
        match1,
        on_usb_matched,
        mon,
        &mon->matched_iter
    );
    IOReturn kr2 = IOServiceAddMatchingNotification(
        mon->notify_port,
        kIOTerminatedNotification,
        match2,
        on_usb_terminated,
        mon,
        &mon->terminated_iter
    );

    if (kr1 != kIOReturnSuccess || kr2 != kIOReturnSuccess) {
        netxd_usb_hotplug_stop(mon);
        return NULL;
    }

    // Arm both iterators and fire initial presence state on the hotplug queue.
    dispatch_async(mon->queue, ^{
        (void)drain_and_check_known(mon->matched_iter);
        (void)drain_and_check_known(mon->terminated_iter);
        hotplug_notify_if_changed(mon);
    });

    return mon;
}

void netxd_usb_hotplug_stop(NetXDUSBHotplug *monitor) {
    if (monitor == NULL) return;
    if (monitor->notify_port != NULL) {
        IONotificationPortDestroy(monitor->notify_port);
        monitor->notify_port = NULL;
    }
    if (monitor->matched_iter != IO_OBJECT_NULL) {
        IOObjectRelease(monitor->matched_iter);
        monitor->matched_iter = IO_OBJECT_NULL;
    }
    if (monitor->terminated_iter != IO_OBJECT_NULL) {
        IOObjectRelease(monitor->terminated_iter);
        monitor->terminated_iter = IO_OBJECT_NULL;
    }
    // Wait for any in-flight callback on the serial queue before freeing.
    if (monitor->queue != NULL) {
        dispatch_sync(monitor->queue, ^{});
        monitor->queue = NULL;
    }
    free(monitor);
}
