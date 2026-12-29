#ifndef MACPULSE_SENSORS_H
#define MACPULSE_SENSORS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int fanCount;
    float fanRPM[4];
    float fanMinRPM[4];
    float fanMaxRPM[4];
    float cpuTempC;
    float cpuPeakTempC;
    float gpuTempC;
    float batteryTempC;
    int hasCpuTemp;
    int hasGpuTemp;
    int hasBatteryTemp;
    int usedHidFallback;
} MPThermalSnapshot;

void mp_sensors_init(void);
MPThermalSnapshot mp_sensors_read(void);
void mp_sensors_close(void);

#ifdef __cplusplus
}
#endif

#endif /* MACPULSE_SENSORS_H */
