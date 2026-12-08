<p align="center">
  <img src="brand/icon/viewfinder-icon-256.png" alt="Viewfinder app icon" width="128">
</p>

<h1 align="center">Viewfinder</h1>

<p align="center">
  <b>Live view and remote for the Nikon ZR, on a Mac.</b><br>
  A free, open-source monitor and remote for Nikon Z cameras, over Wi-Fi or USB-C, for macOS 14 and later.
</p>

<p align="center">
  <img src="docs/screenshots/monitor-recording.jpg" alt="Viewfinder recording: the live picture with the REC tally, timecode and a red rule along the top strip, the exposure strip along the bottom, and the inspector on the right" width="49%">
  <img src="docs/screenshots/connect.jpg" alt="The connect screen: an orange film leader with the steps to take on the camera, and the camera address field with an orange Connect button" width="49%">
</p>

Viewfinder turns a Mac into a monitor and remote for a Nikon ZR (and other Nikon Z bodies) over
Wi-Fi or a USB-C cable. You see the picture as the camera sees it, judge it with proper monitoring tools, start and
stop recording, and change exposure without touching the camera.

- **Live view** with size and detail presets, rotation that follows the body, and click-to-focus.
- **Wi-Fi or USB-C:** the camera's own network, a shared one, or a cable, which is steadier and
  still lets the camera record.
- **Record** start and stop, always sent as an explicit command from the state the camera reports.
- **Exposure:** ISO, shutter angle or speed, iris, white balance and focus mode, each a menu along
  the bottom of the picture.
- **Monitoring:** LUTs (including your own `.cube` files), focus peaking, zebras, false colour,
  histogram, waveform, RGB parade, vectorscope and frame guides.
- **Status:** tally, timecode, frame rate, battery, card, format, lens and temperature warnings.
- **Keyboard first:** every action has a shortcut and works with the sidebar hidden.

It is a small SwiftUI app around [OpenCine](https://github.com/erik-sutton95/OpenCine), the
open-source camera library behind the [OpenZCine](https://github.com/erik-sutton95/OpenZCine)
phone apps. See [How it's built](#how-its-built).

> Viewfinder is an independent project. It is not made, endorsed or supported by Nikon.

## Contents

- [Requirements](#requirements)
- [Install](#install)
- [Connect the camera](#connect-the-camera)
- [The window](#the-window)
- [Using it](#using-it)
- [Monitoring](#monitoring)
- [Testing without a camera](#testing-without-a-camera)
- [Status and known issues](#status-and-known-issues)
- [How it's built](#how-its-built)
- [Design and brand](#design-and-brand)
- [Make it your own](#make-it-your-own)
- [Contributing](#contributing)
- [Credits](#credits)
- [License](#license)

## Requirements

- macOS 14 Sonoma or later. Tested on Apple silicon (macOS 26).
- The Xcode command line tools, with Swift 6 (`xcode-select --install`). Full Xcode isn't needed.
- A Nikon ZR, or another Nikon Z body whose Network menu offers **Connect to computer**. Without
  a camera, the [simulator](#testing-without-a-camera) stands in.
- For USB-C, a USB-C data cable. A charge-only cable doesn't carry data, so the camera never
  shows up.

## Install

There is no prebuilt download yet. Build it from source; it takes a minute or two:

```bash
git clone https://github.com/kirxndinesh/viewfinder-mac.git
cd viewfinder-mac
./build-app.sh
```

```bash
ditto build/Viewfinder.app /Applications/Viewfinder.app
open /Applications/Viewfinder.app
```

`build-app.sh` builds a release binary, wraps it in `build/Viewfinder.app` with its icon and
licences, and signs it ad hoc for your Mac. Because you built it yourself, macOS opens it without
a Gatekeeper warning. (`./build-app.sh debug` builds a debug version.)

The first time it connects, macOS asks for permission to find devices on the local network.
Allow it. If you denied it, turn it back on in System Settings → Privacy & Security → Local
Network.

## Connect the camera

There are two links: Wi-Fi, below, or [a USB-C cable](#over-usb-c). For Wi-Fi, open the camera's
**Network menu → Connect to computer**. Then choose one of two ways:

1. **The camera's own Wi-Fi (access point).** The camera shows a network name and password. Join
   that network from the Mac's Wi-Fi menu, then connect to `192.168.1.1` (the default address).
2. **A shared network.** Put the camera on the same Wi-Fi as the Mac, either a router or a
   phone's hotspot. Press **Search**: the camera advertises itself over Bonjour (`_ptp._tcp`). If
   it doesn't appear, type the address the camera shows in its Network menu.

### On a phone's hotspot

This works the same as any shared network: the phone's hotspot is the router, and both the Mac
and the camera join it.

- **iPhone:** if the camera doesn't list the hotspot, turn on **Maximize Compatibility** in
  Personal Hotspot, which puts it on 2.4 GHz. Keeping the Personal Hotspot screen open while the
  camera searches also helps, because an idle iPhone hotspot can stop appearing in scans.
- **Android:** some phones isolate hotspot clients from each other, so the Mac and the camera can
  each reach the internet but not each other. If Search finds nothing and typing the camera's
  address times out, this is the likely cause. Try another phone or the camera's own Wi-Fi.
- Live view runs Mac ↔ phone ↔ camera, so it is slower than a direct link. If the picture
  stutters, pick **Fast** under Size.
- If the phone also runs OpenZCine, disconnect it first. The camera accepts one controller at a
  time.

**The first connection pairs.** The camera and Viewfinder show the same code. Confirm it on the
camera. The camera then drops that first link, and Viewfinder reconnects automatically on the new
profile, the same flow OpenZCine uses. Later connections skip pairing. **Forget pairing** under
the address field starts it over.

Only one device can control the camera at a time. Disconnect the phone app before connecting the
Mac.

### Over USB-C

The cable carries the same remote-control session as Wi-Fi, so the picture arrives sooner and
steadier, and the camera still records. This is how RED Control, ZineControl and Parallax connect
over a cable. It is not the camera's webcam mode (UVC), which stops the camera recording.

1. On the camera, set **Network menu → USB** to **MTP/PTP**.
2. Optional: set **Setup menu → USB connection priority** to **Shooting**, so the camera's own
   screen stays on while it is plugged in.
3. Plug the camera into the Mac with a USB-C data cable. It appears under **USB-C** on the connect
   screen. Press **Connect**.

There is no pairing over the cable. The first connect after plugging in takes about 20 s while
macOS opens the camera and reads its card; the connect screen shows progress. If Photos or
Image Capture opens when you plug in, quit it: only one app can use the camera's USB connection at
a time. The camera may grey out its Wi-Fi while USB is set to MTP/PTP.

Over USB-C, Size and Detail start at **Quality**, and the app remembers them apart from the Wi-Fi
settings. If you unplug the cable, Viewfinder notices at once and tries three times to reconnect,
in case you plug it back in.

## The window

The picture fills the window on a neutral near-black ground, so nothing around it tints how you
judge colour and exposure. Everything else sits along its edges, like the edge print on a strip of
film:

- **Top strip:** the tally (REC, WAIT, STBY, or "REC ?" before the camera has reported), the
  timecode, the camera, then temperature, frame rate, card and battery. The window has no title
  bar, so drag the strip to move it. While the camera records, a red rule runs along both strips
  where they meet the picture.
- **Bottom strip:** ISO, shutter, iris, white balance and focus mode. Each value is a menu: click it
  to change it. The monitoring tools that are on (LUT, peaking, zebras, false colour, guides) are
  listed at its right.
- **Inspector** (right): Record, then Camera, Picture and Monitoring, with Disconnect kept apart at
  the foot. ⌃⌘S (View → Hide Inspector) or the button at the right of the top strip hides it, and
  a Record button joins the top strip.

The connect screen carries the film-base orange and the steps to take on the camera. That orange
never appears beside the picture.

## Using it

- **Record:** the button or ⌘R. It always sends an explicit start or stop, based on what the
  camera reports, never a blind toggle.
- **Exposure:** the bottom strip's menus. Each lists what the camera advertises for its current
  mode. Shutter changes stay on the camera's current circuit (angle or speed). OpenCine refuses a
  value that would silently switch the circuit.
- **Focus:** click the picture to move the AF point. In AF-S, or in photo mode, this also runs
  AF. The camera's own AF boxes are drawn over the picture.
- **Live view:** Size and Detail trade picture quality against frame rate. **Hide picture**
  (⇧⌘H) stops the stream but keeps control live, which saves camera heat and Wi-Fi bandwidth.
- **Rotate:** turns the picture on the Mac only (the recording is unchanged). **Auto** follows
  the orientation the camera reports, so a body rigged vertically shows upright; 0° to 270° fix
  the angle. ⌘[ and ⌘] turn it a quarter turn. The AF boxes and click-to-focus follow the
  rotation.
- **Inspector:** ⌃⌘S (View → Hide Inspector) or the button at the right of the top strip hides
  it so the picture fills the window. A Record button appears in the top strip while it is
  hidden.
- **Disconnect or quit:** ends live view and sends CloseSession so the camera frees its slot
  straight away. Over USB-C there is no CloseSession: macOS keeps its own session with the camera
  while the cable is in. It never stops a recording in progress.
- **Connection log:** in the inspector and on the connect screen, with a copy button. Include it
  when reporting a problem.

## Monitoring

Everything here is drawn on the Mac only. Nothing is sent to the camera or recorded. Settings are
in the inspector's Monitoring section and in the **Monitoring** menu, so they work with the
inspector hidden.

- **LUT** (⌥⌘L turns the last one on and off):
  - **N-Log → Rec.709 (generated)** is OpenCine's conversion, built from Nikon's published N-Log
    specification. It is not Nikon's official LUT.
  - **Looks**: Mono, Contrast, Warm and Cool.
  - **Load .cube LUT…** adds your own 3D `.cube` files, up to 16 MB, for example Nikon's official
    N-Log LUTs, which you download from Nikon after accepting its terms. They aren't included here.
  - Loaded files are copied to `~/Library/Application Support/Viewfinder/LUTs`. **Show LUT
    Folder** opens it, and files dropped there appear when you come back to the app.
  - 65-point cubes are resampled to 64, the most Core Image accepts.
- **Focus peaking** (⌥⌘1): colour, plus Low, Med or High sensitivity.
- **Zebras** (⌥⌘2): stripes above 70 to 99 IRE, with an optional 55 IRE band for skin tones.
- **False colour** (⌥⌘3): IRE, Stops, Scene stops or Limits scales.
- **Scopes** (⌥⌘4 to ⌥⌘7): histogram, waveform, RGB parade and vectorscope, along the bottom of the
  picture. They measure the camera's signal, never the LUT. On N-Log the vectorscope reads through
  the N-Log → Rec.709 conversion, as OpenZCine's does.
- **Signal** tells peaking, zebras, false colour and the scopes how to read the picture: Rec.709,
  N-Log or HLG. **Auto** follows the tone the camera reports for the selected codec, and reads
  Rec.709 until the camera has reported one.
- **Guides**: rule-of-thirds grid, centre mark, and 2.39:1, 1.85:1, 16:9, 4:3, 1:1, 4:5 or 9:16
  frame guides. The guides follow the picture as shown, so a 9:16 guide fits a body rigged
  vertically.
- The processing runs off the main thread, newest frame first. A slow frame is dropped rather than
  queued, so the picture never falls behind the camera.

### What's not here

OpenZCine's post-production features are left out: playback, the media browser, Frame.io and
streaming. So are the anamorphic de-squeeze and the mirror flip, which would move the AF boxes.

## Testing without a camera

`Tools/fake_zr.py` is a simulated ZR on PTP-IP port 15740. It needs only the Python 3 that ships
with macOS. It does the handshake, pairing, property reads and writes with the camera's value
lists, events, record start/stop, AF area and AF drive, storage info, and live view at 30 fps
from test-pattern JPEGs that `Tools/make_frames.swift` renders on first run.

```bash
python3 Tools/fake_zr.py            # unpaired: shows PIN 4821, "confirms" on the body after 5 s
python3 Tools/fake_zr.py --paired   # skip pairing, as if the Mac was paired before
```

Then connect Viewfinder to `127.0.0.1`. The simulator logs every command it receives. To mimic
someone turning the ISO dial on the body, run `kill -USR1 <pid>` and watch the app follow.
`kill -USR2 <pid>` turns the body a quarter turn (landscape, vertical grip up, vertical grip
down, upside down) for testing Auto rotation; `--orientation` sets where it starts. `--pin` and
`--confirm-after` change the pairing.

To test Search and a real network address instead of loopback, listen on all interfaces and
advertise the simulator the way a camera does. Then press Search, or type the Mac's own IP:

```bash
python3 Tools/fake_zr.py --host 0.0.0.0
dns-sd -R "Nikon ZR simulated" _ptp._tcp local 15740   # in a second terminal
```

The simulator is written from OpenCine's protocol code and tests, not from a real camera, so it
checks the app against what OpenCine expects. It can't find places where a real ZR differs. The
screenshots above are of the simulator. It speaks PTP-IP only, so USB-C needs a real camera.

## Status and known issues

Version 0.1.0. It works, and it has been used with a real ZR, but it is young.

- Builds with the Swift 6.3 command line tools on macOS 26 (Apple Silicon).
- OpenCine's own `OpenCineNikon` suite (939 tests of the PTP-IP wire, pairing, live-view parsing
  and command scheduling, against scripted cameras) passes.
- Checked end to end against the simulator:
  - first-time pairing, including the dropped link and automatic reconnect;
  - reconnect after the camera vanishes;
  - record by button and ⌘R;
  - ISO, iris, shutter angle, white balance and focus mode writes, each confirmed in the camera
    log;
  - a body-side ISO change showing up in the app;
  - tap-to-focus, plus AF drive in AF-S;
  - live view Size and Detail;
  - Hide picture, which ends live view after 30 s and restarts it on unhide;
  - disconnect and quit, which end live view and close the session;
  - over the Mac's network address instead of 127.0.0.1: Search lists the simulator (advertised
    with `dns-sd`) and a real ZR that was on the same network, and pairing and live view work
    from the list's Connect button on the simulator;
  - monitoring:
    - the LUT, peaking, zebras, false colour, all four scopes and the guides together hold the
      same 26 to 28 fps as with nothing on (on the simulator's 1024 × 576 frames);
    - click-to-focus lands on the clicked point with a LUT and peaking on and the picture at 90°;
    - turning on an assist that doesn't paint an area leaves its colours unchanged (checked at
      sample points on the test pattern);
    - the vectorscope puts the test pattern's bars on their targets;
    - a 65-point `.cube` file passes OpenCine's importer and is resampled to 64, and a file in
      the LUT folder shows up in the LUT menu;
    - the inspector hides and shows from the menu, ⌃⌘S and the top strip's button.
- **First real-camera session (ZR firmware 1.11):** Search found the body, pairing and live
  view worked, and its settings read back. Rotation was checked on it: the body reported
  "vertical, grip down" and 90° turned the picture upright, which is what Auto picks. Recording
  and settings writes haven't been watched on the real body yet.
- **USB-C on the real body (ZR firmware 1.11), two sessions, about 5½ minutes of live view:**
  each connected about 20 s after the camera was plugged in. Live view ran at Quality, Auto
  rotation followed the body between landscape and vertical, and pulling the cable was noticed at
  once, followed by three reconnect tries. Live view stalled once (the camera answered deviceBusy
  and the picture was back within a second); the second session ran 4 minutes without a stall.
  Recording, settings writes and monitoring haven't been watched over USB-C yet.
- **Monitoring hasn't been tried on the real body yet.** Signal Auto reads the movie tone
  properties that OpenCine already polls, but the simulator doesn't report them, so that part is
  untested. If the picture is N-Log and Auto still says Rec.709, pick N-Log by hand.
- **Known issue on the real body (Wi-Fi):** live view restarts every 8 to 30 s, each time the camera
  answers a frame request with deviceBusy. OpenCine's live-view pump treats any error after
  start-up as a stall, so the picture freezes for 1.5 to 3.5 s while it restarts.
- **Search uses its own Bonjour browser** (`BonjourCameraSearch.swift`), not OpenCine's.
  OpenCine's `NikonAppleDiscoverySources.bonjour` returns nothing on macOS: it creates its
  `NetServiceBrowser` on a Swift concurrency thread whose run loop never runs, so results are
  never delivered. Worth reporting upstream.

## How it's built

Every byte sent to the camera comes from OpenCine's `OpenCineNikon` module, vendored unmodified in
[`Vendor/OpenCine`](Vendor/OpenCine) at the exact revision OpenZCine pins (`80247e7`, see
`Vendor/OpenCine/VENDORED_REVISION`). That covers the PTP-IP handshake, pairing, the live-view
pump, keep-alive and the command queue. The monitoring tools are OpenCine's too
(`OpenCineMedia` and `OpenCineApple`: the LUT, peaking, zebra and false colour compositor and the
scope sampler). This repository adds the Mac shell: windows, controls, connection bookkeeping and
drawing the scopes.

Over USB-C, the same OpenCine session runs over `MacUSBCameraTransport.swift` instead of PTP-IP.
OpenCine's own USB transport is iOS-only, so this file adapts it to macOS's ImageCaptureCore: it
wraps each of OpenCine's commands in a PTP USB container with OpenCine's own encoder and sends it
through `ICCameraDevice.requestSendPTPCommand`. It is derived from OpenCine's
`USBCameraTransport.swift` (Apache-2.0), and its header lists the changes.

| Path | What's in it |
|---|---|
| `Sources/ZRRemote/ZRRemoteApp.swift` | the app, its windows, menus and shortcuts |
| `Sources/ZRRemote/CameraController.swift` | the connection: pairing, live view, properties, recording |
| `Sources/ZRRemote/ConnectView.swift` | the connect screen and pairing |
| `Sources/ZRRemote/ContentView.swift` | the monitor: picture, edge strips, inspector |
| `Sources/ZRRemote/Monitoring.swift` | monitoring settings, LUTs, and the renderer that draws the assists |
| `Sources/ZRRemote/ScopeViews.swift` | histogram, waveform, parade, vectorscope and the frame guides |
| `Sources/ZRRemote/BonjourCameraSearch.swift` | Search, with a Bonjour browser that works on macOS |
| `Sources/ZRRemote/MacUSBCameraTransport.swift` | USB-C: finds Nikon cameras on USB and carries OpenCine's session over ImageCaptureCore |
| `Sources/ZRRemote/Theme.swift` | the app's colour and type roles, and its custom controls |
| `Sources/ZRRemote/DesignTokens.swift` | generated from the design tokens; don't edit by hand |
| `Tools/fake_zr.py`, `Tools/make_frames.swift` | the simulated camera and its test frames |
| `Tools/make_brand.swift` | draws the app icon and everything in `brand/` |
| `Vendor/OpenCine` | the camera library, unmodified |

The Swift package and its executable are still called `ZRRemote`, the app's first name.

## Design and brand

- [`BRANDING.md`](BRANDING.md): the name, the mark, the icon, colour, type, voice, and how to use
  them. The files are in [`brand/`](brand).
- [`PRODUCT.md`](PRODUCT.md): who it's for, what it must do, and the five principles the interface
  follows.
- [`DESIGN.md`](DESIGN.md) and [`opendesigner/`](opendesigner): the design tokens.
  `DesignTokens.swift` is generated from them, and `Theme.swift` maps them to the app's roles.
- [`docs/ui-audit.md`](docs/ui-audit.md): the accessibility and platform audit, before and after
  the redesign.

## Make it your own

Fork it, change it, ship your own version: the [licence](#license) allows it. If you publish your
fork as an app, give it its own name, icon and bundle identifier, so people can tell the two
apart (see [BRANDING.md](BRANDING.md#using-the-name-and-the-mark)). These are all the places:

1. **Name and tagline**
   - `AppInfo.name` and `AppInfo.tagline` in `Sources/ZRRemote/Theme.swift`. The window, the
     connect screen, the LUT folder and the Local Network message all read these.
   - `CFBundleName`, `CFBundleDisplayName` and `NSLocalNetworkUsageDescription` in
     `Resources/Info.plist`.
   - `APP="build/Viewfinder.app"` in `build-app.sh`.
2. **Bundle identifier:** `CFBundleIdentifier` in `Resources/Info.plist`. It is
   `local.zrremote.mac`, kept from the app's first name so pairing survived the rename. Use your
   own reverse-DNS name. Pairing and saved settings start fresh under a new one.
3. **Icon, mark and brand images:** edit `Brand`, `Palette` and `markPath` at the top of
   `Tools/make_brand.swift`, then run `swift Tools/make_brand.swift`. It rewrites
   `Resources/AppIcon.icns` and everything in `brand/`.
4. **Colours, spacing and type in the app:** the values live in `opendesigner/tokens/` and are
   generated into `Sources/ZRRemote/DesignTokens.swift` with
   [OpenDesigner](DESIGN.md), a design-system skill for Claude Code. Without it, change the
   values in `DesignTokens.swift` directly, or remap roles in `Theme.swift`. Every view takes its
   colours from `Theme`, so that one file recolours the app.
5. **Docs:** this README, `BRANDING.md` and `PRODUCT.md`.

Then `./build-app.sh`. If you change the camera code, keep it in OpenCine's shape (or contribute
it upstream), so your fork can follow OpenCine's fixes.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build,
test against the simulator, and keep the design consistent. When you report a camera problem,
include the connection log (it has a copy button) and the camera's model and firmware.

## Credits

- [OpenCine](https://github.com/erik-sutton95/OpenCine) by Erik Sutton and contributors: the
  camera protocol and monitoring code, Apache-2.0. Its `LICENSE` and `NOTICE` ship inside the app.
- [OpenZCine](https://github.com/erik-sutton95/OpenZCine): the phone apps whose monitoring tools
  and pairing flow Viewfinder follows.
- The app icon is drawn from its owner's mark.

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for what's included from OpenCine.

Nikon, Nikon Z and ZR are trademarks of Nikon Corporation. Viewfinder is an independent
open-source project and is not affiliated with, endorsed by or supported by Nikon. Nikon's
official LUTs are not included and never will be; download them from Nikon.
