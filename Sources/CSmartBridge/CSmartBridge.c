#include "CSmartBridge.h"

#include <string.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <IOKit/storage/ata/ATASMARTLib.h>

DTRawSmartReading dt_read_nvme_smart(io_service_t service) {
    DTRawSmartReading result;
    memset(&result, 0, sizeof(result));
    result.channel = DT_SMART_CHANNEL_NONE;

    if (service == IO_OBJECT_NULL) {
        result.statusCode = kIOReturnBadArgument;
        return result;
    }

    IOCFPlugInInterface **plugInInterface = NULL;
    IONVMeSMARTInterface **smartInterface = NULL;
    SInt32 score = 0;

    kern_return_t kr = IOCreatePlugInInterfaceForService(
        service,
        kIONVMeSMARTUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &plugInInterface,
        &score
    );

    if (kr != kIOReturnSuccess || plugInInterface == NULL) {
        result.statusCode = kr;
        return result;
    }

    HRESULT hr = (*plugInInterface)->QueryInterface(
        plugInInterface,
        CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
        (LPVOID *)&smartInterface
    );

    if (hr != S_OK || smartInterface == NULL) {
        IODestroyPlugInInterface(plugInInterface);
        result.statusCode = (int32_t)hr;
        return result;
    }

    NVMeSMARTData smartData;
    memset(&smartData, 0, sizeof(smartData));

    IOReturn ioRet = (*smartInterface)->SMARTReadData(smartInterface, &smartData);

    // Strictly release COM interface and plugin before returning
    (*smartInterface)->Release(smartInterface);
    IODestroyPlugInInterface(plugInInterface);

    result.statusCode = ioRet;
    if (ioRet != kIOReturnSuccess) {
        return result;
    }

    // NVMe composite temperature is in Kelvin (uint16 LE)
    int32_t tempK = (int32_t)smartData.TEMPERATURE;
    bool hasTemp = (tempK > 150 && tempK < 500);
    int32_t tempC = hasTemp ? (tempK - 273) : 0;

    result.valid                   = true;
    result.hasTemperature          = hasTemp;
    result.channel                 = DT_SMART_CHANNEL_NVME;
    result.temperatureCelsius      = tempC;
    result.criticalWarning         = smartData.CRITICAL_WARNING;
    result.availableSpare          = smartData.AVAILABLE_SPARE;
    result.availableSpareThreshold = smartData.AVAILABLE_SPARE_THRESHOLD;
    result.percentageUsed          = smartData.PERCENTAGE_USED;
    // 128-bit little-endian counters: low 64-bit word at index 0
    result.dataUnitsRead           = smartData.DATA_UNITS_READ[0];
    result.dataUnitsWritten        = smartData.DATA_UNITS_WRITTEN[0];
    result.powerCycles             = smartData.POWER_CYCLES[0];
    result.powerOnHours            = smartData.POWER_ON_HOURS[0];
    result.unsafeShutdowns         = smartData.UNSAFE_SHUTDOWNS[0];
    result.mediaErrors             = smartData.MEDIA_ERRORS[0];
    result.errorInfoLogEntries     = smartData.NUM_ERROR_INFO_LOG_ENTRIES[0];

    return result;
}

DTRawSmartReading dt_read_ata_smart(io_service_t service) {
    DTRawSmartReading result;
    memset(&result, 0, sizeof(result));
    result.channel = DT_SMART_CHANNEL_NONE;

    if (service == IO_OBJECT_NULL) {
        result.statusCode = kIOReturnBadArgument;
        return result;
    }

    IOCFPlugInInterface **plugInInterface = NULL;
    IOATASMARTInterface **smartInterface = NULL;
    SInt32 score = 0;

    kern_return_t kr = IOCreatePlugInInterfaceForService(
        service,
        kIOATASMARTUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &plugInInterface,
        &score
    );

    if (kr != kIOReturnSuccess || plugInInterface == NULL) {
        result.statusCode = kr;
        return result;
    }

    HRESULT hr = (*plugInInterface)->QueryInterface(
        plugInInterface,
        CFUUIDGetUUIDBytes(kIOATASMARTInterfaceID),
        (LPVOID *)&smartInterface
    );

    if (hr != S_OK || smartInterface == NULL) {
        IODestroyPlugInInterface(plugInInterface);
        result.statusCode = (int32_t)hr;
        return result;
    }

    ATASMARTData smartData;
    memset(&smartData, 0, sizeof(smartData));

    IOReturn ioRet = (*smartInterface)->SMARTReadData(smartInterface, &smartData);

    (*smartInterface)->Release(smartInterface);
    IODestroyPlugInInterface(plugInInterface);

    result.statusCode = ioRet;
    if (ioRet != kIOReturnSuccess) {
        return result;
    }

    // Parse standard 12-byte ATA SMART vendor attribute table:
    // vendorSpecific1[0..1] = 2-byte structure revision; vendorSpecific1[2..361] = 30 x 12-byte entries
    const uint8_t *entries = (const uint8_t *)&smartData.vendorSpecific1[2];
    int32_t tempC = 0;
    uint64_t powerOnHours = 0;
    uint64_t powerCycles = 0;
    uint8_t percentageUsed = 0;
    uint64_t mediaErrors = 0;
    bool foundTemp = false;

    for (int i = 0; i < 30; i++) {
        const uint8_t *attr = entries + (i * 12);
        uint8_t attrId = attr[0];
        if (attrId == 0) continue;

        uint8_t currentVal = attr[3];
        uint64_t raw =
            ((uint64_t)attr[5]) |
            ((uint64_t)attr[6] << 8) |
            ((uint64_t)attr[7] << 16) |
            ((uint64_t)attr[8] << 24) |
            ((uint64_t)attr[9] << 32) |
            ((uint64_t)attr[10] << 40);

        if (attrId == 194 || (attrId == 190 && !foundTemp)) {
            int32_t candidate = (int32_t)(raw & 0xFF);
            if (candidate > 0 && candidate < 120) {
                tempC = candidate;
                foundTemp = true;
            }
        } else if (attrId == 9) {
            powerOnHours = raw & 0xFFFFFFFFULL;
        } else if (attrId == 12) {
            powerCycles = raw & 0xFFFFFFFFULL;
        } else if (attrId == 231 || attrId == 233) {
            // SSD Life Left / Media Wearout Indicator
            if (currentVal <= 100) {
                percentageUsed = (uint8_t)(100 - currentVal);
            }
        } else if (attrId == 5 || attrId == 197 || attrId == 198) {
            // Reallocated / Current Pending / Offline Uncorrectable Sectors
            mediaErrors += (raw & 0xFFFFFFFFULL);
        }
    }

    result.valid                   = true;
    result.hasTemperature          = foundTemp;
    result.channel                 = DT_SMART_CHANNEL_ATA;
    result.temperatureCelsius      = foundTemp ? tempC : 0;
    result.availableSpare          = 100;
    result.availableSpareThreshold = 10;
    result.percentageUsed          = percentageUsed;
    result.powerOnHours            = powerOnHours;
    result.powerCycles             = powerCycles;
    result.mediaErrors             = mediaErrors;

    return result;
}
