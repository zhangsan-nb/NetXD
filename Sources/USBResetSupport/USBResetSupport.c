#include "USBResetSupport.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>

static void setNumber(CFMutableDictionaryRef dictionary, CFStringRef key, int value) {
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &value);
    if (number != NULL) {
        CFDictionarySetValue(dictionary, key, number);
        CFRelease(number);
    }
}

int32_t USBReenumerateDevice(uint16_t vendorID, uint16_t productID) {
    CFMutableDictionaryRef matching = IOServiceMatching("IOUSBHostDevice");
    if (matching == NULL) {
        return kIOReturnNoMemory;
    }
    setNumber(matching, CFSTR("idVendor"), vendorID);
    setNumber(matching, CFSTR("idProduct"), productID);

    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (service == IO_OBJECT_NULL) {
        return kIOReturnNoDevice;
    }

    IOCFPlugInInterface **plugIn = NULL;
    SInt32 score = 0;
    IOReturn result = IOCreatePlugInInterfaceForService(
        service,
        kIOUSBDeviceUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &plugIn,
        &score
    );
    IOObjectRelease(service);
    if (result != kIOReturnSuccess || plugIn == NULL) {
        return result;
    }

    IOUSBDeviceInterface187 **device = NULL;
    HRESULT queryResult = (*plugIn)->QueryInterface(
        plugIn,
        CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID187),
        (LPVOID *)&device
    );
    (*plugIn)->Release(plugIn);
    if (queryResult != S_OK || device == NULL) {
        return kIOReturnUnsupported;
    }

    result = (*device)->USBDeviceOpen(device);
    if (result != kIOReturnSuccess) {
        (*device)->Release(device);
        return result;
    }

    // This emulates a detach/attach at the USB layer without rebooting LTE.
    result = (*device)->USBDeviceReEnumerate(device, 0);
    if (result != kIOReturnSuccess) {
        (*device)->USBDeviceClose(device);
        (*device)->Release(device);
    }
    // On success the current user client is terminated by re-enumeration, so
    // its interface must not be called again.
    return result;
}
