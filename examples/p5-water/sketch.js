// F ● Ingers: water
//
// A surface of drifting Perlin noise that your fingers float on. Each finger
// presses a dent into the water (deeper when you press harder), drops ripples
// behind it as it moves, and bobs on the waves.
//
// Paste this into editor.p5js.org with the F ● Ingers app running. Chrome asks once
// to let the page reach apps on your Mac: click Allow.
// Without the app, drag the mouse to play.

// Load the touch library from the app (the same as a <script> tag in index.html).
const touchScript = document.createElement('script')
touchScript.src = 'http://localhost:8765/touch.js'
document.head.appendChild(touchScript)

// Water
const LINE_GAP = 12        // pixels between the water lines
const STEP = 8             // pixels between points along a line
const SWELL = 26           // height of the noise waves
const NOISE_SCALE = 0.0035 // smaller = broader waves
const FLOW = 0.22          // how fast the noise drifts

// Ripples
const RIPPLE_SPEED = 200   // pixels per second
const RIPPLE_LIFE = 3.5    // seconds
const RIPPLE_WIDTH = 36    // pixels
const WAVELENGTH = 64      // pixels between ripple crests
const DROP_EVERY = 45      // a new ripple every this many pixels a finger travels

let ripples = []
let lastDrop = {}          // where each finger last dropped a ripple

function setup() {
  createCanvas(windowWidth, windowHeight)
  textFont('monospace')
  textAlign(CENTER, CENTER)
}

function windowResized() {
  resizeCanvas(windowWidth, windowHeight)
}

// Fingers in canvas pixels. Falls back to the mouse when the app isn't connected.
// `label` is what's drawn on the finger: its slot number, or a dot for the mouse.
function currentFingers() {
  if (window.touch && touch.connected) {
    return touch.fingers.map((f) => ({
      label: String(f.slot),
      x: f.x * width,
      y: (1 - f.y) * height,   // trackpad y goes up, canvas y goes down
      pressure: f.pressure,
      size: f.size,
    }))
  }
  if (mouseIsPressed) return [{ label: '●', x: mouseX, y: mouseY, pressure: 0.6, size: 0.6 }]
  return []
}

// Height of the water at (x, y): noise swell + ripples + finger dents.
// Positive values push the line down the screen.
function surface(x, y, t, fingers) {
  let h = (noise(x * NOISE_SCALE, y * NOISE_SCALE * 1.8, t * FLOW) - 0.5) * 2 * SWELL

  for (const r of ripples) {
    const age = t - r.born
    const dx = x - r.x, dy = y - r.y
    const off = Math.sqrt(dx * dx + dy * dy) - age * RIPPLE_SPEED   // distance from the ring
    if (off > 3 * RIPPLE_WIDTH || off < -3 * RIPPLE_WIDTH) continue
    const fade = Math.exp(-age * 1.1)
    const band = Math.exp(-(off * off) / (2 * RIPPLE_WIDTH * RIPPLE_WIDTH))
    h += r.strength * fade * band * Math.sin(off * TWO_PI / WAVELENGTH)
  }

  for (const f of fingers) {
    const radius = 40 + f.size * 70
    const dx = x - f.x, dy = y - f.y
    h += (10 + f.pressure * 45) * Math.exp(-(dx * dx + dy * dy) / (2 * radius * radius))
  }
  return h
}

function draw() {
  background(12)
  const t = millis() / 1000
  const fingers = currentFingers()

  // Drop ripples: one when a finger lands, then more as it travels.
  for (const f of fingers) {
    const last = lastDrop[f.label]
    if (!last || dist(last.x, last.y, f.x, f.y) > DROP_EVERY) {
      ripples.push({ x: f.x, y: f.y, born: t, strength: 5 + f.pressure * 15 })
      lastDrop[f.label] = { x: f.x, y: f.y }
    }
  }
  for (const label in lastDrop) {
    if (!fingers.some((f) => f.label === label)) delete lastDrop[label]
  }
  ripples = ripples.filter((r) => t - r.born < RIPPLE_LIFE).slice(-40)

  // The water: horizontal lines, each bent by the surface height.
  noFill()
  stroke(235)
  strokeWeight(1)
  for (let y = -SWELL * 2; y < height + SWELL * 2; y += LINE_GAP) {
    beginShape()
    for (let x = 0; x <= width + STEP; x += STEP) {
      vertex(x, y + surface(x, y, t, fingers))
    }
    endShape()
  }

  // The fingers, floating on the water.
  for (const f of fingers) {
    const bob = surface(f.x, f.y, t, []) * 0.6
    const d = 18 + f.pressure * 26
    fill(12)
    stroke(255)
    strokeWeight(1.5)
    circle(f.x, f.y + bob, d)
    noStroke()
    fill(255)
    textSize(11)
    text(f.label, f.x, f.y + bob)
  }
}
