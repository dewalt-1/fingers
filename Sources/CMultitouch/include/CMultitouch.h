#ifndef CMultitouch_h
#define CMultitouch_h

#include <stdbool.h>

/// One contact on a trackpad, copied out of MultitouchSupport's private struct.
typedef struct {
    int identifier;   // stable while the finger stays down
    int state;        // 0 notTouching … 4 touching … 7 leaving
    float x, y;       // 0…1, origin bottom-left
    float vx, vy;     // normalized velocity
    float size;       // "total" capacitance
    float pressure;
    float angle;      // radians
    float majorAxis, minorAxis;
    float density;
} MTContact;

/// Called on MultitouchSupport's own thread once per sensor frame.
/// `device` distinguishes trackpads when more than one is attached.
typedef void (*MTContactCallback)(const MTContact *contacts, int count, double timestamp, long device);

/// Loads the framework and starts every multitouch device. Returns the number started.
int mt_start(MTContactCallback callback);

/// Stops and releases every device started by mt_start.
void mt_stop(void);

/// Calls `changed` on the main run loop whenever a multitouch device appears or disappears
/// (e.g. a Magic Trackpad connecting), so the caller can mt_start again. Call once, from the main thread.
void mt_watch_devices(void (*changed)(void));

#endif
