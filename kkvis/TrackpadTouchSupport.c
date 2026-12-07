#include "TrackpadTouchSupport.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <os/log.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define KK_MAX_DEVICES 8
#define KK_MAX_CONTACTS 16
#define KK_FRAMEWORK_PATH "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

typedef void *MTDeviceRef;

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint pos;
    MTPoint vel;
} MTVector;

/*
 * MultitouchSupport 的 Finger 结构（macOS 26.7.3 实测 sizeof == 96）。
 * 这里刻意保留完整字段，让 _Static_assert 能拦住结构变化；
 * 实际只读取 identifier / state / normalized.pos / size。
 */
typedef struct {
    int32_t frame;
    double timestamp;
    int32_t identifier;
    int32_t state;
    int32_t fingerID;
    int32_t handID;
    MTVector normalized;
    float size;
    int32_t zero1;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector mm;
    int32_t zero2[2];
    float density;
} MTFinger;

_Static_assert(sizeof(MTFinger) == 96, "MultitouchSupport Finger layout changed");

typedef int (*MTContactCallback)(MTDeviceRef, MTFinger *, int, double, int);
typedef CFMutableArrayRef (*MTDeviceCreateListFn)(void);
typedef void (*MTRegisterContactFrameCallbackFn)(MTDeviceRef, MTContactCallback);
typedef void (*MTUnregisterContactFrameCallbackFn)(MTDeviceRef, MTContactCallback);
typedef void (*MTDeviceStartFn)(MTDeviceRef, int);
typedef void (*MTDeviceStopFn)(MTDeviceRef);

typedef struct {
    MTDeviceRef device;
} KKDevice;

typedef struct {
    KKTouchFrameHandler handler;
    void *context;
    KKDevice devices[KK_MAX_DEVICES];
    int deviceCount;
    CFMutableArrayRef deviceList;
    int running;
    pthread_mutex_t lock;
} KKTouchMonitor;

static pthread_once_t gLoadOnce = PTHREAD_ONCE_INIT;
static void *gFrameworkHandle = NULL;
static MTDeviceCreateListFn gCreateList = NULL;
static MTRegisterContactFrameCallbackFn gRegisterCallback = NULL;
static MTUnregisterContactFrameCallbackFn gUnregisterCallback = NULL;
static MTDeviceStartFn gStartDevice = NULL;
static MTDeviceStopFn gStopDevice = NULL;
static os_log_t gLog = NULL;

static _Atomic(KKTouchMonitor *) gActiveMonitor = NULL;

static void KKLoadFramework(void) {
    gLog = os_log_create("win.widcard.kkvis", "TrackpadTouch");
    gFrameworkHandle = dlopen(KK_FRAMEWORK_PATH, RTLD_NOW | RTLD_LOCAL);
    if (gFrameworkHandle == NULL) {
        os_log_error(gLog, "MultitouchSupport load failed: %{public}s", dlerror());
        return;
    }

    *(void **)(&gCreateList) = dlsym(gFrameworkHandle, "MTDeviceCreateList");
    *(void **)(&gRegisterCallback) = dlsym(gFrameworkHandle, "MTRegisterContactFrameCallback");
    *(void **)(&gUnregisterCallback) = dlsym(gFrameworkHandle, "MTUnregisterContactFrameCallback");
    *(void **)(&gStartDevice) = dlsym(gFrameworkHandle, "MTDeviceStart");
    *(void **)(&gStopDevice) = dlsym(gFrameworkHandle, "MTDeviceStop");

    if (gCreateList == NULL || gRegisterCallback == NULL ||
        gStartDevice == NULL || gStopDevice == NULL) {
        os_log_error(gLog, "MultitouchSupport symbols missing");
        dlclose(gFrameworkHandle);
        gFrameworkHandle = NULL;
        gCreateList = NULL;
        gRegisterCallback = NULL;
        gStartDevice = NULL;
        gStopDevice = NULL;
        return;
    }

    os_log(gLog, "MultitouchSupport loaded");
}

static int KKDeviceIndex(KKTouchMonitor *monitor, MTDeviceRef device) {
    for (int i = 0; i < monitor->deviceCount; i++) {
        if (monitor->devices[i].device == device) {
            return i;
        }
    }
    return -1;
}

static int KKTouchCallback(MTDeviceRef device, MTFinger *fingers, int count,
                           double timestamp, int frame) {
    (void)frame;
    KKTouchMonitor *monitor = atomic_load_explicit(&gActiveMonitor, memory_order_acquire);
    if (monitor == NULL || monitor->handler == NULL || (fingers == NULL && count > 0)) {
        return 0;
    }

    pthread_mutex_lock(&monitor->lock);
    int deviceIndex = KKDeviceIndex(monitor, device);
    pthread_mutex_unlock(&monitor->lock);
    if (deviceIndex < 0) {
        return 0;
    }

    KKTouchContact output[KK_MAX_CONTACTS];
    int outputCount = 0;
    for (int i = 0; i < count && outputCount < KK_MAX_CONTACTS; i++) {
        MTFinger *finger = &fingers[i];
        // 只做最基本的 ABI/数值校验；接触语义（state/size/palm）交给 Swift。
        if (finger->state < 0 || finger->state > 7) {
            continue;
        }
        float x = finger->normalized.pos.x;
        float y = finger->normalized.pos.y;
        float size = finger->size;
        if (!isfinite(x) || !isfinite(y) || !isfinite(size)) {
            continue;
        }
        if (x < -0.25f || x > 1.25f || y < -0.25f || y > 1.25f) {
            continue;
        }
        if (size < 0.0f || size > 5.0f) {
            continue;
        }
        output[outputCount].identifier = finger->identifier;
        output[outputCount].state = finger->state;
        output[outputCount].x = x;
        output[outputCount].y = y;
        output[outputCount].size = size;
        outputCount++;
    }

    // count == 0 也要回调：Swift 侧据此把该设备的计数归零，
    // 否则设备抬起后旧计数会一直留到兜底定时器。
    monitor->handler(monitor->context, deviceIndex, output, outputCount, timestamp);
    return 0;
}

static void KKStopDevices(KKTouchMonitor *monitor) {
    if (monitor == NULL) {
        return;
    }

    // 在锁内只把设备列表复制出来并清空，真正 Stop 放到锁外：
    // MTDeviceStop 可能等待正在执行的回调，而回调也要拿这把锁。
    MTDeviceRef devices[KK_MAX_DEVICES];
    int count = 0;
    pthread_mutex_lock(&monitor->lock);
    count = monitor->deviceCount;
    for (int i = 0; i < count; i++) {
        devices[i] = monitor->devices[i].device;
        monitor->devices[i].device = NULL;
    }
    monitor->deviceCount = 0;
    pthread_mutex_unlock(&monitor->lock);

    for (int i = 0; i < count; i++) {
        MTDeviceRef device = devices[i];
        if (device == NULL) {
            continue;
        }
        if (gUnregisterCallback != NULL) {
            gUnregisterCallback(device, KKTouchCallback);
        }
        gStopDevice(device);
    }

    monitor->running = 0;
    if (monitor->deviceList != NULL) {
        CFRelease(monitor->deviceList);
        monitor->deviceList = NULL;
    }
}

int KKTouchMonitorIsAvailable(void) {
    pthread_once(&gLoadOnce, KKLoadFramework);
    return gFrameworkHandle != NULL && gCreateList != NULL &&
           gRegisterCallback != NULL && gStartDevice != NULL && gStopDevice != NULL;
}

void *KKTouchMonitorCreate(KKTouchFrameHandler handler, void *context) {
    if (handler == NULL || !KKTouchMonitorIsAvailable()) {
        return NULL;
    }
    KKTouchMonitor *monitor = calloc(1, sizeof(KKTouchMonitor));
    if (monitor == NULL) {
        return NULL;
    }
    monitor->handler = handler;
    monitor->context = context;
    pthread_mutex_init(&monitor->lock, NULL);
    return monitor;
}

int KKTouchMonitorStart(void *opaqueMonitor) {
    KKTouchMonitor *monitor = (KKTouchMonitor *)opaqueMonitor;
    if (monitor == NULL || !KKTouchMonitorIsAvailable()) {
        return 0;
    }

    // 重复 Start 时先停掉旧设备，避免重复注册导致回调翻倍。
    KKTouchMonitorStop(monitor);

    CFMutableArrayRef list = gCreateList();
    if (list == NULL) {
        os_log_error(gLog, "MTDeviceCreateList returned NULL");
        return 0;
    }
    monitor->deviceList = (CFMutableArrayRef)CFRetain(list);

    CFIndex count = CFArrayGetCount(list);
    int started = 0;
    for (CFIndex i = 0; i < count && started < KK_MAX_DEVICES; i++) {
        MTDeviceRef device = (MTDeviceRef)CFArrayGetValueAtIndex(list, i);
        if (device == NULL) {
            continue;
        }
        pthread_mutex_lock(&monitor->lock);
        monitor->devices[started].device = device;
        monitor->deviceCount = started + 1;
        pthread_mutex_unlock(&monitor->lock);
        gRegisterCallback(device, KKTouchCallback);
        gStartDevice(device, 0);
        started++;
    }

    atomic_store_explicit(&gActiveMonitor, monitor, memory_order_release);
    monitor->running = 1;
    CFRelease(list);
    os_log(gLog, "Started %d touch device(s) of %ld", started, (long)count);
    return started;
}

void KKTouchMonitorStop(void *opaqueMonitor) {
    KKTouchMonitor *monitor = (KKTouchMonitor *)opaqueMonitor;
    if (monitor == NULL) {
        return;
    }
    // 先摘掉全局指针：回调可能正在设备线程上执行，看到 NULL 会直接返回。
    KKTouchMonitor *expected = monitor;
    atomic_compare_exchange_strong(&gActiveMonitor, &expected, NULL);
    KKStopDevices(monitor);
}
