// F ● Ingers: ink on water
//
// Every finger drops ink. Press harder for a bigger drop. The ink spreads
// outward and wobbles through drifting noise, then slowly fades, so moving
// fingers leave trails that drift like ink on water.
//
// Paste into hydra.ojack.xyz with the F ● Ingers app running and press
// Ctrl+Shift+Enter. Chrome asks once to let the page reach apps on your Mac:
// click Allow.

await loadScript('http://localhost:8765/touch.js')

// Where finger n is, in Hydra's scroll units (0 = middle of the screen).
const px = (n) => () => 0.5 - touch.x(n)
const py = (n) => () => touch.y(n) - 0.5

// How big finger n's drop is: nothing when it's lifted, bigger when you press.
const drop = (n) => () => touch.down(n) * (0.02 + touch.pressure(n) * 0.06)

// One soft disc per finger, kept round on a wide screen.
const ink = (n) => shape(48, drop(n), 0.3)
  .scale(1, () => height / width, 1)
  .scrollX(px(n))
  .scrollY(py(n))

src(o0)                                  // last frame…
  .modulate(noise(2.5, 0.08), 0.003)     // …wobbled by drifting noise
  .scale(1.004)                          // …spreading outward
  .blend(solid(0, 0, 0), 0.06)           // …fading to black
  .add(ink(0), 0.3)                      // a little ink every frame, so it builds up where you hold
  .add(ink(1), 0.3)
  .add(ink(2), 0.3)
  .add(ink(3), 0.3)
  .saturate(0)
  .out()
