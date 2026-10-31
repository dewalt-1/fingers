#include "CMultitouch.h"

#include <CoreFoundation/CoreFoundation.h>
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
    int n = count < MAX_CONTACTS ? count : MAX_CONTACTS;
    for (int i = 0; i < n; i++) {
        MTTouch *t = &touches[i];
        out[i] = (MTContact){
            .identifier = t->identifier,
            .state = t->state,
            .x = t->normalizedPosition.position.x,
            .y = t->normalizedPosition.position.y,
            .vx = t->normalizedPosition.velocity.x,
            .vy = t->normalizedPosition.velocity.y,
            .size = t->total,
            .pressure = t->pressure,
            .angle = t->angle,
            .majorAxis = t->majorAxis,
            .minorAxis = t->minorAxis,
            .density = t->density,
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
    userCallback = callback;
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
