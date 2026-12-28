#ifndef NVME_SMART_BRIDGE_H
#define NVME_SMART_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    bool valid;
    uint8_t criticalWarning;
    int32_t temperatureCelsius;
    uint8_t availableSpare;
    uint8_t percentageUsed;
    uint64_t totalReadBytes;
    uint64_t totalWrittenBytes;
    uint64_t powerCycles;
    uint64_t powerOnHours;
    uint64_t unsafeShutdowns;
    uint64_t mediaErrors;
} KernoNVMeSMART;

KernoNVMeSMART kerno_read_nvme_smart(void);

#endif
