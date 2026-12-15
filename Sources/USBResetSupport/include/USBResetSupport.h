#ifndef USB_RESET_SUPPORT_H
#define USB_RESET_SUPPORT_H

#include <stdint.h>
#include "NetXDModemUSB.h"

// Returns an IOKit status code. Zero is kIOReturnSuccess.
int32_t USBReenumerateDevice(uint16_t vendorID, uint16_t productID);

#endif
