#include "MacPulseSensors.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <pthread.h>
#include <string.h>

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t must be 80 bytes");

static const uint32_t kSMCUserClientOpen = 2;
static const uint8_t kSMCReadKey = 5;
static const uint8_t kSMCGetKeyInfo = 9;

/* Private IOHID APIs used only as temperature fallback when SMC keys are unavailable. */
typedef void *MPHIDEventSystemClientRef;
typedef void *MPHIDServiceClientRef;
typedef void *MPHIDEventRef;

extern MPHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(MPHIDEventSystemClientRef client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(MPHIDEventSystemClientRef client);
extern CFTypeRef IOHIDServiceClientCopyProperty(MPHIDServiceClientRef service, CFStringRef key);
extern MPHIDEventRef IOHIDServiceClientCopyEvent(MPHIDServiceClientRef service, int64_t type, int32_t options, int64_t timeout);
extern double IOHIDEventGetFloatValue(MPHIDEventRef event, int32_t field);

#define MP_MAX_HID_CPU_SERVICES 32
#define MP_MAX_HID_BAT_SERVICES 8

static pthread_mutex_t g_smc_lock = PTHREAD_MUTEX_INITIALIZER;
static io_connect_t g_smc_conn = IO_OBJECT_NULL;
static int g_smc_attempted = 0;

static MPHIDEventSystemClientRef g_hid_client = NULL;
static MPHIDServiceClientRef g_hid_cpu_services[MP_MAX_HID_CPU_SERVICES];
static int g_hid_cpu_count = 0;
static MPHIDServiceClientRef g_hid_bat_services[MP_MAX_HID_BAT_SERVICES];
static int g_hid_bat_count = 0;
static int g_hid_initialized = 0;

typedef struct {
    char key[5];
    uint32_t dataType;
    uint32_t dataSize;
    int state; /* 0 = unknown, 1 = valid, -1 = missing */
} SMCCacheEntry;

static SMCCacheEntry g_smc_cache[32];
static int g_smc_cache_count = 0;

static SMCCacheEntry *mp_smc_cache_get_locked(const char *keyName) {
    for (int i = 0; i < g_smc_cache_count; i++) {
        if (strcmp(g_smc_cache[i].key, keyName) == 0) {
            return &g_smc_cache[i];
        }
    }
    if (g_smc_cache_count >= (int)(sizeof(g_smc_cache) / sizeof(g_smc_cache[0]))) {
        return NULL;
    }
    SMCCacheEntry *entry = &g_smc_cache[g_smc_cache_count++];
    memset(entry, 0, sizeof(*entry));
    strncpy(entry->key, keyName, 4);
    entry->key[4] = '\0';
    return entry;
}

static uint32_t mp_fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8) |
           ((uint32_t)(uint8_t)s[3]);
}

static int mp_valid_temp(float v) {
    return isfinite(v) && v >= 5.0f && v <= 120.0f;
}

static void mp_open_smc_locked(void) {
    if (g_smc_conn != IO_OBJECT_NULL || g_smc_attempted) {
        return;
    }
    g_smc_attempted = 1;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (svc == IO_OBJECT_NULL) {
        return;
    }
    io_connect_t conn = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr == KERN_SUCCESS) {
        g_smc_conn = conn;
    }
}

static int mp_smc_read_float_locked(const char *keyName, float *outVal) {
    if (g_smc_conn == IO_OBJECT_NULL || !keyName || !outVal) {
        return 0;
    }

    SMCKeyData_t in;
    SMCKeyData_t out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));

    in.key = mp_fourcc(keyName);
    SMCCacheEntry *cached = mp_smc_cache_get_locked(keyName);
    uint32_t dataType = 0;
    uint32_t dataSize = 0;
    size_t outSize = sizeof(SMCKeyData_t);
    kern_return_t kr;

    if (cached && cached->state == -1) {
        return 0;
    } else if (cached && cached->state == 1) {
        dataType = cached->dataType;
        dataSize = cached->dataSize;
    } else {
        in.data8 = (char)kSMCGetKeyInfo;
        kr = IOConnectCallStructMethod(g_smc_conn, kSMCUserClientOpen, &in, sizeof(in), &out, &outSize);
        if (kr != KERN_SUCCESS || out.keyInfo.dataSize == 0 || out.keyInfo.dataSize > 32) {
            if (cached) cached->state = -1;
            return 0;
        }
        dataType = out.keyInfo.dataType;
        dataSize = out.keyInfo.dataSize;
        if (cached) {
            cached->dataType = dataType;
            cached->dataSize = dataSize;
            cached->state = 1;
        }
    }

    memset(&out, 0, sizeof(out));
    in.keyInfo.dataSize = dataSize;
    in.data8 = (char)kSMCReadKey;
    outSize = sizeof(SMCKeyData_t);
    kr = IOConnectCallStructMethod(g_smc_conn, kSMCUserClientOpen, &in, sizeof(in), &out, &outSize);
    if (kr != KERN_SUCCESS) {
        return 0;
    }

    char dt[5] = {
        (char)((dataType >> 24) & 0xff),
        (char)((dataType >> 16) & 0xff),
        (char)((dataType >> 8) & 0xff),
        (char)(dataType & 0xff),
        '\0'
    };

    if (strcmp(dt, "flt ") == 0 && dataSize >= 4) {
        float f = 0.0f;
        memcpy(&f, out.bytes, 4);
        if (!isfinite(f)) {
            return 0;
        }
        *outVal = f;
        return 1;
    }
    if (strcmp(dt, "fpe2") == 0 && dataSize >= 2) {
        uint16_t raw = ((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1];
        *outVal = (float)raw / 4.0f;
        return 1;
    }
    if (strcmp(dt, "sp78") == 0 && dataSize >= 2) {
        int16_t raw = (int16_t)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]);
        *outVal = (float)raw / 256.0f;
        return 1;
    }
    if (strcmp(dt, "ui8 ") == 0 && dataSize >= 1) {
        *outVal = (float)out.bytes[0];
        return 1;
    }
    return 0;
}

static void mp_init_hid_locked(void) {
    if (g_hid_initialized) {
        return;
    }
    g_hid_initialized = 1;

    g_hid_client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!g_hid_client) {
        return;
    }

    int page = 0xff00;
    int usage = 5;
    CFNumberRef pNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
    CFNumberRef uNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
    const void *ks[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    const void *vs[2] = { pNum, uNum };
    CFDictionaryRef match = CFDictionaryCreate(
        kCFAllocatorDefault,
        ks,
        vs,
        2,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );

    if (match) {
        IOHIDEventSystemClientSetMatching(g_hid_client, match);
        CFRelease(match);
    }
    if (pNum) CFRelease(pNum);
    if (uNum) CFRelease(uNum);

    CFArrayRef services = IOHIDEventSystemClientCopyServices(g_hid_client);
    if (services) {
        CFIndex n = CFArrayGetCount(services);
        for (CFIndex i = 0; i < n; i++) {
            MPHIDServiceClientRef s = (MPHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
            CFTypeRef prodObj = IOHIDServiceClientCopyProperty(s, CFSTR("Product"));
            char prod[128] = {0};
            if (prodObj && CFGetTypeID(prodObj) == CFStringGetTypeID()) {
                CFStringGetCString((CFStringRef)prodObj, prod, (CFIndex)sizeof(prod), kCFStringEncodingUTF8);
            }
            if (prodObj) {
                CFRelease(prodObj);
            }
            if (prod[0] == '\0') {
                continue;
            }

            if (strstr(prod, "tdie") != NULL && g_hid_cpu_count < MP_MAX_HID_CPU_SERVICES) {
                CFRetain((CFTypeRef)s);
                g_hid_cpu_services[g_hid_cpu_count++] = s;
            } else if (strstr(prod, "battery") != NULL && g_hid_bat_count < MP_MAX_HID_BAT_SERVICES) {
                CFRetain((CFTypeRef)s);
                g_hid_bat_services[g_hid_bat_count++] = s;
            }
        }
        CFRelease(services);
    }

    if (g_hid_cpu_count == 0 && g_hid_bat_count == 0) {
        CFRelease((CFTypeRef)g_hid_client);
        g_hid_client = NULL;
    }
}

static void mp_read_hid_fallback_locked(MPThermalSnapshot *snap) {
    mp_init_hid_locked();
    if (!g_hid_client) {
        return;
    }

    if (!snap->hasCpuTemp && g_hid_cpu_count > 0) {
        float cpuSum = 0.0f;
        float cpuPeak = 0.0f;
        int cpuCount = 0;
        for (int i = 0; i < g_hid_cpu_count; i++) {
            MPHIDEventRef ev = IOHIDServiceClientCopyEvent(g_hid_cpu_services[i], 15, 0, 0);
            if (!ev) {
                continue;
            }
            float val = (float)IOHIDEventGetFloatValue(ev, 15 << 16);
            CFRelease((CFTypeRef)ev);
            if (!mp_valid_temp(val)) {
                continue;
            }
            cpuSum += val;
            if (val > cpuPeak) {
                cpuPeak = val;
            }
            cpuCount++;
        }
        if (cpuCount > 0) {
            snap->cpuTempC = cpuSum / (float)cpuCount;
            snap->cpuPeakTempC = cpuPeak;
            snap->hasCpuTemp = 1;
            snap->usedHidFallback = 1;
        }
    }

    if (!snap->hasBatteryTemp && g_hid_bat_count > 0) {
        float batSum = 0.0f;
        int batCount = 0;
        for (int i = 0; i < g_hid_bat_count; i++) {
            MPHIDEventRef ev = IOHIDServiceClientCopyEvent(g_hid_bat_services[i], 15, 0, 0);
            if (!ev) {
                continue;
            }
            float val = (float)IOHIDEventGetFloatValue(ev, 15 << 16);
            CFRelease((CFTypeRef)ev);
            if (!mp_valid_temp(val)) {
                continue;
            }
            batSum += val;
            batCount++;
        }
        if (batCount > 0) {
            snap->batteryTempC = batSum / (float)batCount;
            snap->hasBatteryTemp = 1;
            snap->usedHidFallback = 1;
        }
    }
}

void mp_sensors_init(void) {
    pthread_mutex_lock(&g_smc_lock);
    mp_open_smc_locked();
    pthread_mutex_unlock(&g_smc_lock);
}

MPThermalSnapshot mp_sensors_read(void) {
    MPThermalSnapshot snap;
    memset(&snap, 0, sizeof(snap));

    pthread_mutex_lock(&g_smc_lock);
    mp_open_smc_locked();

    if (g_smc_conn != IO_OBJECT_NULL) {
        float fnum = 0.0f;
        if (mp_smc_read_float_locked("FNum", &fnum) && fnum > 0.0f) {
            int count = (int)lroundf(fnum);
            if (count > 4) count = 4;
            snap.fanCount = count;
            for (int i = 0; i < count; i++) {
                char kAc[5] = { 'F', (char)('0' + i), 'A', 'c', '\0' };
                char kMn[5] = { 'F', (char)('0' + i), 'M', 'n', '\0' };
                char kMx[5] = { 'F', (char)('0' + i), 'M', 'x', '\0' };
                float ac = 0.0f, mn = 0.0f, mx = 0.0f;
                if (mp_smc_read_float_locked(kAc, &ac) && ac >= 0.0f) {
                    snap.fanRPM[i] = ac;
                }
                if (mp_smc_read_float_locked(kMn, &mn) && mn >= 0.0f) {
                    snap.fanMinRPM[i] = mn;
                }
                if (mp_smc_read_float_locked(kMx, &mx) && mx >= 0.0f) {
                    snap.fanMaxRPM[i] = mx;
                }
            }
        }

        const char *cpuKeys[] = { "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j", NULL };
        float cpuSum = 0.0f, cpuPeak = 0.0f;
        int cpuCount = 0;
        for (int i = 0; cpuKeys[i] != NULL; i++) {
            float v = 0.0f;
            if (mp_smc_read_float_locked(cpuKeys[i], &v) && mp_valid_temp(v)) {
                cpuSum += v;
                if (v > cpuPeak) cpuPeak = v;
                cpuCount++;
            }
        }
        if (cpuCount > 0) {
            snap.cpuTempC = cpuSum / (float)cpuCount;
            snap.cpuPeakTempC = cpuPeak;
            snap.hasCpuTemp = 1;
        }

        const char *gpuKeys[] = { "Tg0f", "Tg0j", NULL };
        float gpuSum = 0.0f;
        int gpuCount = 0;
        for (int i = 0; gpuKeys[i] != NULL; i++) {
            float v = 0.0f;
            if (mp_smc_read_float_locked(gpuKeys[i], &v) && mp_valid_temp(v)) {
                gpuSum += v;
                gpuCount++;
            }
        }
        if (gpuCount > 0) {
            snap.gpuTempC = gpuSum / (float)gpuCount;
            snap.hasGpuTemp = 1;
        }

        const char *batKeys[] = { "TB0T", "TB1T", "TB2T", NULL };
        float batSum = 0.0f;
        int batCount = 0;
        for (int i = 0; batKeys[i] != NULL; i++) {
            float v = 0.0f;
            if (mp_smc_read_float_locked(batKeys[i], &v) && mp_valid_temp(v)) {
                batSum += v;
                batCount++;
            }
        }
        if (batCount > 0) {
            snap.batteryTempC = batSum / (float)batCount;
            snap.hasBatteryTemp = 1;
        }
    }
    if (!snap.hasCpuTemp || !snap.hasBatteryTemp) {
        mp_read_hid_fallback_locked(&snap);
    }
    pthread_mutex_unlock(&g_smc_lock);

    return snap;
}

void mp_sensors_close(void) {
    pthread_mutex_lock(&g_smc_lock);
    if (g_smc_conn != IO_OBJECT_NULL) {
        IOServiceClose(g_smc_conn);
        g_smc_conn = IO_OBJECT_NULL;
    }
    g_smc_attempted = 0;
    g_smc_cache_count = 0;

    for (int i = 0; i < g_hid_cpu_count; i++) {
        if (g_hid_cpu_services[i]) {
            CFRelease((CFTypeRef)g_hid_cpu_services[i]);
            g_hid_cpu_services[i] = NULL;
        }
    }
    g_hid_cpu_count = 0;

    for (int i = 0; i < g_hid_bat_count; i++) {
        if (g_hid_bat_services[i]) {
            CFRelease((CFTypeRef)g_hid_bat_services[i]);
            g_hid_bat_services[i] = NULL;
        }
    }
    g_hid_bat_count = 0;

    if (g_hid_client) {
        CFRelease((CFTypeRef)g_hid_client);
        g_hid_client = NULL;
    }
    g_hid_initialized = 0;

    pthread_mutex_unlock(&g_smc_lock);
}
