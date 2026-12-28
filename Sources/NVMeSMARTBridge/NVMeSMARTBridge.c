#include "NVMeSMARTBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <string.h>

KernoNVMeSMART kerno_read_nvme_smart(void) {
    KernoNVMeSMART out;
    memset(&out, 0, sizeof(out));

    const char *classes[] = { "IOBlockStorageDevice", "IONVMeController", "AppleANS3NVMeController" };
    for (int c = 0; c < 3 && !out.valid; c++) {
        CFMutableDictionaryRef matching = IOServiceMatching(classes[c]);
        if (!matching) continue;

        io_iterator_t iter = 0;
        if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) {
            continue;
        }

        io_service_t service = 0;
        while ((service = IOIteratorNext(iter)) != 0) {
            IOCFPlugInInterface **plugIn = NULL;
            SInt32 score = 0;
            kern_return_t kr = IOCreatePlugInInterfaceForService(
                service,
                kIONVMeSMARTUserClientTypeID,
                kIOCFPlugInInterfaceID,
                &plugIn,
                &score
            );
            IOObjectRelease(service);
            if (kr != KERN_SUCCESS || !plugIn) continue;

            IONVMeSMARTInterface **smartIf = NULL;
            HRESULT res = (*plugIn)->QueryInterface(
                plugIn,
                CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
                (LPVOID *)&smartIf
            );
            IODestroyPlugInInterface(plugIn);
            if (res != S_OK || !smartIf) continue;

            NVMeSMARTData raw;
            memset(&raw, 0, sizeof(raw));
            IOReturn rr = (*smartIf)->SMARTReadData(smartIf, &raw);
            (*smartIf)->Release(smartIf);

            if (rr == kIOReturnSuccess) {
                out.valid = true;
                out.criticalWarning = raw.CRITICAL_WARNING;
                int32_t tempK = (int32_t)raw.TEMPERATURE;
                out.temperatureCelsius = (tempK > 200 && tempK < 450) ? (tempK - 273) : 0;
                out.availableSpare = raw.AVAILABLE_SPARE;
                out.percentageUsed = raw.PERCENTAGE_USED;
                out.totalReadBytes = raw.DATA_UNITS_READ[0] * 512000ULL;
                out.totalWrittenBytes = raw.DATA_UNITS_WRITTEN[0] * 512000ULL;
                out.powerCycles = raw.POWER_CYCLES[0];
                out.powerOnHours = raw.POWER_ON_HOURS[0];
                out.unsafeShutdowns = raw.UNSAFE_SHUTDOWNS[0];
                out.mediaErrors = raw.MEDIA_ERRORS[0];
                break;
            }
        }

        IOObjectRelease(iter);
    }
    return out;
}
