// Fingers — trackpad multitouch in the browser.
//
// Load it in Hydra with:     await loadScript('http://localhost:8765/touch.js')
// or anywhere else with:     await import('http://localhost:8765/touch.js')
//
// Then use the global `touch`:
//   touch.x(0), touch.y(0)        position of finger 0, 0…1 (y is 0 at the bottom). Holds its last value after lifting.
//   touch.pressure(0)             0…1, drops to 0 when lifted
//   touch.size(0)                 contact size 0…1, drops to 0 when lifted
//   touch.angle(0)                radians 0…π; only a flat thumb has one, a fingertip keeps its last angle
//   touch.down(0)                 1 while the finger is on the pad, else 0
//   touch.count()                 number of fingers down
//   touch.fingers                 array of the fingers down right now: {slot, x, y, pressure, size, angle, down, rawPressure, rawSize}
//   touch.onFrame(fn)             call fn(touch.fingers) on every frame
//   touch.connected               true while the Fingers app is reachable
//
// Finger numbers ("slots") are stable: the first finger down is 0, the next is 1, and so on.
// Running this script again (live coding!) replaces the old connection instead of adding another.

(() => {
  const SOCKET_URL = 'ws://localhost:8765'
  const SLOTS = 10   // the most fingers the app tracks (TouchInput.maxSlots)

  if (globalThis.touch && globalThis.touch._close) globalThis.touch._close()

  const slots = Array.from({ length: SLOTS }, (_, slot) => ({
    slot, x: 0.5, y: 0.5, pressure: 0, size: 0, angle: 0, down: 0, rawPressure: 0, rawSize: 0,
  }))
  const listeners = []
  let socket = null
  let retry = null
  let closed = false

  // Hydra calls functions with ({time, bpm}), so treat anything that isn't a number as finger 0.
  const pick = (i) => slots[typeof i === 'number' ? i : 0] || slots[0]

  const touch = {
    connected: false,
    fingers: [],
    x: (i) => pick(i).x,
    y: (i) => pick(i).y,
    pressure: (i) => pick(i).pressure,
    size: (i) => pick(i).size,
    angle: (i) => pick(i).angle,
    down: (i) => pick(i).down,
    count: () => touch.fingers.length,
    slots,
    onFrame(fn) { listeners.push(fn); return touch },
    _close() {
      closed = true
      clearTimeout(retry)
      if (socket) socket.close()
    },
  }

  function apply(msg) {
    // The message uses short names to stay small: s slot, p pressure, z size, a angle,
    // rp / rz raw pressure and size, and r the slots that just lifted.
    const down = msg.f.filter((f) => slots[f.s])
    for (const f of down) {
      Object.assign(slots[f.s], {
        x: f.x, y: f.y, pressure: f.p, size: f.z, angle: f.a, down: 1, rawPressure: f.rp, rawSize: f.rz,
      })
    }
    for (const slot of msg.r) {
      if (slots[slot]) Object.assign(slots[slot], { pressure: 0, size: 0, down: 0 })
    }
    touch.fingers = down.map((f) => slots[f.s])
    for (const fn of listeners) {
      try { fn(touch.fingers) } catch (e) { console.error('touch.onFrame:', e) }
    }
  }

  function connect() {
    if (closed) return
    socket = new WebSocket(SOCKET_URL)
    socket.onopen = () => { touch.connected = true; console.log('[touch] connected to Fingers') }
    socket.onmessage = (e) => apply(JSON.parse(e.data))
    socket.onclose = () => {
      if (touch.connected) console.log('[touch] lost connection to Fingers, retrying…')
      touch.connected = false
      // Nothing will report these fingers lifting now, so lift them here (position holds, as usual).
      for (const slot of slots) Object.assign(slot, { pressure: 0, size: 0, down: 0 })
      touch.fingers = []
      if (!closed) retry = setTimeout(connect, 1000)
    }
  }

  globalThis.touch = touch
  connect()
})()
