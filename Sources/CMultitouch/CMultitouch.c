#include "CMultitouch.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <string.h>

// Private struct layout, matching OpenMultitouchSupport (Kyome22) and older reverse-engineering work.
typedef struct { float x, y; } MTPoint;
typedef struct { MTPoint position, velocity; } MTVector;

typedef struct {
    int frame;
    double timestamp;
    int identifier;
    int state;
    int fingerId;
    int handId;
    MTVector normalizedPosition;
    float total;
    float pressure;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absolutePosition;
    int field14;
    int field15;
    float density;
} MTTouch;

typedef void *MTDeviceRef;
typedef void (*MTFrameCallbackFunction)(MTDeviceRef, MTTouch *, int, double, int);

static CFMutableArrayRef (*pMTDeviceCreateList)(void);
static void (*pMTRegisterContactFrameCallback)(MTDeviceRef, MTFrameCallbackFunction);
static void (*pMTUnregisterContactFrameCallback)(MTDeviceRef, MTFrameCallbackFunction);
static int (*pMTDeviceStart)(MTDeviceRef, int);
static int (*pMTDeviceStop)(MTDeviceRef);

static MTContactCallback userCallback;
static CFMutableArrayRef devices;

#define MAX_CONTACTS 32

static void frameCallback(MTDeviceRef device, MTTouch *touches, int count, double timestamp, int frame) {
    (void)frame;
    if (!userCallback) return;
    MTContact out[MAX_CONTACTS];
    // A count that makes no sense (possible if a macOS update changes this private API) is treated as empty.
    int n = (!touches || count < 0) ? 0 : count < MAX_CONTACTS ? count : MAX_CONTACTS;
    for (int i = 0; i < n; i++) {
        MTTouch *t = &touches[i];
        out[i] = (MTContact){
            .identifier = t->identifier,
            .state = t->state,
            .x = t->normalizedPosition.position.x,
            .y = t->normalizedPosition.position.y,
            .size = t->total,
            .pressure = t->pressure,
            .angle = t->angle,
            .majorAxis = t->majorAxis,
            .minorAxis = t->minorAxis,
        };
    }
    userCallback(out, n, timestamp, (long)device);
}

static bool loadFramework(void) {
    if (pMTDeviceCreateList) return true;
    void *lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW);
    if (!lib) return false;
    pMTDeviceCreateList = dlsym(lib, "MTDeviceCreateList");
    pMTRegisterContactFrameCallback = dlsym(lib, "MTRegisterContactFrameCallback");
    pMTUnregisterContactFrameCallback = dlsym(lib, "MTUnregisterContactFrameCallback");
    pMTDeviceStart = dlsym(lib, "MTDeviceStart");
    pMTDeviceStop = dlsym(lib, "MTDeviceStop");
    return pMTDeviceCreateList && pMTRegisterContactFrameCallback && pMTUnregisterContactFrameCallback
        && pMTDeviceStart && pMTDeviceStop;
}

int mt_start(MTContactCallback callback) {
    if (!loadFramework()) return 0;
    mt_stop();
    // Written once, before any device runs: the trackpad thread reads it, so it must not change later.
    if (userCallback != callback) userCallback = callback;
    devices = pMTDeviceCreateList();
    if (!devices) return 0;
    CFIndex n = CFArrayGetCount(devices);
    for (CFIndex i = 0; i < n; i++) {
        MTDeviceRef d = (MTDeviceRef)CFArrayGetValueAtIndex(devices, i);
        pMTRegisterContactFrameCallback(d, frameCallback);
        pMTDeviceStart(d, 0);
    }
    return (int)n;
}

void mt_stop(void) {
    if (!devices) return;
    CFIndex n = CFArrayGetCount(devices);
    for (CFIndex i = 0; i < n; i++) {
        MTDeviceRef d = (MTDeviceRef)CFArrayGetValueAtIndex(devices, i);
        pMTUnregisterContactFrameCallback(d, frameCallback);
        pMTDeviceStop(d);
    }
    CFRelease(devices);
    devices = NULL;
}

// --- Watching for trackpads being plugged in or removed (public IOKit, not the private framework) ---

static void (*devicesChanged)(void);

// IOKit only keeps notifying after its iterator has been emptied.
static bool drain(io_iterator_t iterator) {
    bool any = false;
    io_object_t service;
    while ((service = IOIteratorNext(iterator))) {
        IOObjectRelease(service);
        any = true;
    }
    return any;
}

static void deviceNotification(void *context, io_iterator_t iterator) {
    (void)context;
    if (drain(iterator) && devicesChanged) devicesChanged();
}

void mt_watch_devices(void (*changed)(void)) {
    if (devicesChanged) return;
    devicesChanged = changed;
    IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port), kCFRunLoopCommonModes);

    // "AppleMultitouchDevice" is the IOKit class behind every trackpad MultitouchSupport lists.
    const char *events[] = { kIOFirstMatchNotification, kIOTerminatedNotification };
    for (int i = 0; i < 2; i++) {
        io_iterator_t iterator;
        if (IOServiceAddMatchingNotification(port, events[i], IOServiceMatching("AppleMultitouchDevice"),
                                             deviceNotification, NULL, &iterator) == KERN_SUCCESS) {
            drain(iterator);  // the trackpads already attached aren't news
        }
    }
}
