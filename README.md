# F ● Ingers

Play your Mac's trackpad like an instrument. F ● Ingers (Fingers for short: the app file, MIDI port and code all use that) is a Mac app that sends every finger's position, pressure and size to your live coding and performance tools over **OSC**, **MIDI**, and a **browser** connection, all at once.

No terminal, no Node, no certificates. Download, open, play.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
  <img src="docs/images/window-light.png" alt="The F ● Ingers window: output switches at the top and three fingers drawn as ASCII circles below.">
</picture>

## Requirements

- macOS 13 or later, on Apple Silicon or Intel
- A built-in trackpad or a Magic Trackpad
- For browser tools: Chrome (Firefox and Safari are untested)

## Install

1. Download `Fingers.zip` from the releases page and unzip it.
2. Drag **Fingers.app** to Applications and open it.
   The first time, macOS may say it can't check the app. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
3. The Fingers window opens. It shows your fingers live and has switches for each output, Performance Mode, and copyable snippets for each tool.

Close the window and Fingers keeps running in the menu bar (hand icon). Bring the window back with **⌃⌥⌘F**, by clicking the Dock icon, or by opening Fingers.app again. On MacBooks with a camera notch and a full menu bar, macOS may hide the menu-bar icon; everything still works through the window. The same view is also available in any browser at `http://localhost:8765`.

### Reading the view

![Three fingers drawn in ASCII: each is a ring of ○ filled with f, F and ●, with its number in the middle.](docs/images/ascii-pad.png)

Each finger is a ring of `○`, filled with `f`, then `F`, then `●` as you press harder, and it grows with the size of the contact. The number in the middle is the finger's slot, the same number you use in code (`touch.x(0)`, `/multitouch/slot/0`, CC 20…). The line through it shows the angle. Moving fingers leave a fading trail.

## Use it with…

### Hydra (browser)

Paste into [hydra.ojack.xyz](https://hydra.ojack.xyz):

```js
await loadScript('http://localhost:8765/touch.js')

osc(() => 5 + touch.x(0) * 60, 0.1, () => touch.y(0) * 2)
  .rotate(() => touch.angle(0))
  .modulate(noise(3), () => touch.pressure(0))
  .out()
```

The first time, Chrome asks whether the site may access other apps and services on this device. Click **Allow**. That permission is what lets the page talk to Fingers.

### Strudel (browser)

```js
await import('http://localhost:8765/touch.js')

note("c3 e3 g3 b3").s("sawtooth")
  .lpf(signal(() => touch.x(0)).range(200, 4000))
  .gain(signal(() => 0.2 + touch.pressure(0)))
```

### p5.js

Add `<script src="http://localhost:8765/touch.js"></script>` to `index.html`, then:

```js
function setup() { createCanvas(windowWidth, windowHeight) }

function draw() {
  background(0, 20)
  for (const f of touch.fingers) {
    circle(f.x * width, (1 - f.y) * height, 20 + f.pressure * 200)
  }
}
```

### The `touch` object

| | |
|---|---|
| `touch.x(n)`, `touch.y(n)` | position of finger *n*, 0–1 (y is 0 at the bottom). Keeps its last value after you lift. |
| `touch.pressure(n)`, `touch.size(n)` | 0–1, drops to 0 when you lift |
| `touch.angle(n)` | contact angle in radians, 0–π. The trackpad only measures it for elongated contacts, so lay a thumb flat and rotate it; a round fingertip keeps the last angle. |
| `touch.down(n)` | 1 while finger *n* is on the pad |
| `touch.count()` | how many fingers are down |
| `touch.fingers` | the fingers down right now: `{slot, x, y, pressure, size, angle}` |
| `touch.onFrame(fn)` | call `fn(touch.fingers)` on every update |

Finger numbers are stable: the first finger down is `0`, the next is `1`, and a finger keeps its number until it lifts. Re-running the script replaces the old connection, so live re-evaluation is safe.

### SuperCollider, TouchDesigner, Max, Pd, Resolume… (OSC)

Fingers sends OSC to `127.0.0.1:9000`. Switch on **OSC to local network** in the window to reach other computers.

| Address | Arguments |
|---|---|
| `/multitouch/slot/<n>` | `down, x, y, pressure, size`. Sent every frame while down; once with `down = 0` on lift, keeping the last position. |
| `/multitouch/count` | `count` |
| `/multitouch/frame` | `timestamp, count` |
| `/multitouch/finger/<id>` | `x, y, pressure, majorAxis, minorAxis, angle, state` (the old MultitouchOSC layout; pressure is 0–1) |

```supercollider
OSCdef(\finger0, { |msg| msg.postln }, '/multitouch/slot/0');
```

### Ableton, Bitwig, VCV, any synth (MIDI)

Pick **Fingers** as a MIDI input. Everything is on channel 1:

| Finger | x | y | pressure | size | note |
|---|---|---|---|---|---|
| 0 | CC 20 | CC 21 | CC 22 | CC 23 | 60 |
| 1 | CC 24 | CC 25 | CC 26 | CC 27 | 61 |
| 2 | CC 28 | CC 29 | CC 30 | CC 31 | 62 |
| 3 | CC 32 | CC 33 | CC 34 | CC 35 | 63 |
| 4 | CC 36 | CC 37 | CC 38 | CC 39 | 64 |

CC 19 is the number of fingers down. Notes play when a finger lands and stop when it lifts.

## Performance Mode (⌃⌥⌘T)

Normally your fingers also move the cursor and click into your code editor. In Performance Mode the cursor freezes and trackpad clicks, scrolls and gestures are blocked, while touch data keeps flowing and the keyboard keeps working. Press **⌃⌥⌘T** again to get the cursor back. Fingers only switches the mode on when it's sure that shortcut will work. The menu-bar icon shows a raised hand while it's on.

It needs **Accessibility** permission the first time (System Settings → Privacy & Security → Accessibility).

Tip: system gestures like three-finger swipes between desktops are handled by macOS before any app sees them. Turn them off in **System Settings → Trackpad → More Gestures** if they get in the way while you play.

## Troubleshooting

**A browser page says it can't connect.** Chrome asks once per site to let it reach apps on your Mac; if you clicked Block, allow it again from the site settings (the icon left of the address). Also check that **Browser pages** is on in the window.

**My OSC tool receives nothing.** It has to listen on port 9000. If another program already uses that port, the tool can't open it.

**Angle stays at 1.571.** That's normal for fingertips. The trackpad only measures an angle when the contact is stretched, so lay a thumb flat and rotate it.

**The cursor still moves in Performance Mode.** Fingers needs Accessibility permission. After updating Fingers, macOS may ask for it again.

**I can't see the menu-bar icon.** On MacBooks with a camera notch, a full menu bar hides new icons behind the notch. Use the window (⌃⌥⌘F), or turn off some items in System Settings → Menu Bar.

**Trackpads says "can't read its data".** Fingers reads the trackpad through a part of macOS that Apple doesn't document, and a macOS update can change it. Fingers stops sending rather than send nonsense. Check for a newer version of Fingers.

**"Port 8765 is busy".** Another program is using that port. Opening Fingers twice is fine: the second copy just brings up the first one's window.

## Privacy

Everything stays on your Mac. The browser connection only listens on `localhost`, and OSC goes to `127.0.0.1` unless you switch on **OSC to local network**. Fingers collects nothing and sends nothing anywhere else.

## Build from source

Needs Xcode or just the Command Line Tools (`xcode-select --install`).

```bash
./scripts/build-app.sh          # → dist/Fingers.app and dist/Fingers.zip (Apple Silicon + Intel)
swift run Fingers               # run without bundling
swift test                      # check the finger, OSC and browser logic
```

To sign for distribution without the macOS warning, set `SIGN_IDENTITY` to your Developer ID and notarize the zip:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build-app.sh
xcrun notarytool submit dist/Fingers.zip --keychain-profile <profile> --wait
```

## How it works

Fingers reads raw trackpad data from macOS's private `MultitouchSupport` framework, gives each finger a stable slot number, and fans every frame out to three outputs: OSC over UDP, a virtual CoreMIDI source, and a small WebSocket server on `localhost:8765` that also serves `touch.js` and the live view. The app window shows that same live view in an embedded WebKit view, with a message channel back to the app for its switches. Everything is plain Swift and C with no third-party dependencies. See [docs/how-fingers-works.html](docs/how-fingers-works.html) for a walkthrough with diagrams.

`MultitouchSupport` is private and undocumented, so a future macOS update could change it. The memory layout Fingers reads comes from years of community reverse-engineering, in particular [OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) by Takuto Nakamura.

## License

MIT, see [LICENSE](LICENSE).
