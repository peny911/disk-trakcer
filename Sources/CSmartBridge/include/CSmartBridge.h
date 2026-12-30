#ifndef C_SMART_BRIDGE_H
#define C_SMART_BRIDGE_H

#include <stdint.h>
#include <stdbool.h>
#include <IOKit/IOKitLib.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    DT_SMART_CHANNEL_NONE = 0,
    DT_SMART_CHANNEL_NVME = 1,
    DT_SMART_CHANNEL_ATA  = 2
} DTSmartChannel;

typedef struct {
    bool            valid;
    bool            hasTemperature;
    DTSmartChannel  channel;
    int32_t         temperatureCelsius;
    uint8_t         criticalWarning;
    uint8_t         availableSpare;
    uint8_t         availableSpareThreshold;
    uint8_t         percentageUsed;
    uint64_t        dataUnitsRead;
    uint64_t        dataUnitsWritten;
    uint64_t        powerCycles;
    uint64_t        powerOnHours;
    uint64_t        unsafeShutdowns;
    uint64_t        mediaErrors;
    uint64_t        errorInfoLogEntries;
    int32_t         statusCode;
} DTRawSmartReading;

/// Reads native NVMe SMART data from an IOKit service node (e.g. IONVMeBlockStorageDevice / IOEmbeddedNVMeBlockDevice).
/// Guarantees strict release of all IOCFPlugInInterface & IONVMeSMARTInterface handles on every code path.
DTRawSmartReading dt_read_nvme_smart(io_service_t service);

/// Reads native ATA SMART data from an IOKit service node (e.g. IOATABlockStorageDevice).
/// Guarantees strict release of all IOCFPlugInInterface & IOATASMARTInterface handles on every code path.
DTRawSmartReading dt_read_ata_smart(io_service_t service);

#ifdef __cplusplus
}
#endif

#endif /* C_SMART_BRIDGE_H */
