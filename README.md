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
  <img src="docs/screenshots/connect.jpg" alt="The welcome window: the app icon and three ways in on the left (USB-C, Wi-Fi, set up the camera), and the cameras on the cable, used recently and on this network on the right" width="49%">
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

It is a native SwiftUI app with its own camera layer and picture pipeline, written for this app.
See [How it's built](#how-its-built).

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

- macOS 14 Sonoma or later, on Apple silicon or Intel. Tested on Apple silicon (macOS 26); the
  Intel build hasn't been tried on an Intel Mac yet.
- To build from source: the Xcode command line tools, with Swift 6 (`xcode-select --install`).
  Full Xcode isn't needed.
- A Nikon ZR, or another Nikon Z body whose Network menu offers **Connect to computer**. Without
  a camera, the [simulator](#testing-without-a-camera) stands in.
- For USB-C, a USB-C data cable. A charge-only cable doesn't carry data, so the camera never
  shows up.

## Install

### Download

Download the latest `Viewfinder-<version>.dmg` from
[Releases](https://github.com/kirxndinesh/viewfinder-mac/releases), open it, and drag Viewfinder
onto Applications. One app runs on both Apple silicon and Intel Macs.

The download is signed ad hoc, not with an Apple Developer ID, so the first time you open it
macOS says it can't check it for malicious software. Close that message, open System Settings →
Privacy & Security, and click **Open Anyway** next to Viewfinder. After that it opens normally.

### Build from source

It takes a minute or two:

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
a Gatekeeper warning. (`./build-app.sh debug` builds a debug version.) `Tools/make-dmg.sh` makes
the download: a universal build in `build/Viewfinder-<version>.dmg`.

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
3. Plug the camera into the Mac with a USB-C data cable while Viewfinder is open, or open
   Viewfinder with the camera plugged in. It connects by itself and the picture comes up first;
   the readouts fill in a moment later.

There is no pairing over the cable. After **Disconnect**, the camera stays listed under **On the
cable** in the welcome window until you press **Connect** or plug it in again. If two cameras are plugged
in at once, pick one there.

macOS reads the camera's card before it lets any app talk to the camera, each time the cable goes
in. Viewfinder starts that read the moment you plug in and shows its progress. It usually takes
about 20 s; a card with more clips on it takes longer. If Photos or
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

Before a camera is connected, the welcome window lists every camera Viewfinder can reach: on the
cable, used before over Wi-Fi (**Recent**, newest first), and found on this network by **Search**.
Double-click one, or select it and press Return. **Connect over Wi-Fi…** takes an address, and
**Set up the camera** shows the camera's menus for USB-C and Wi-Fi. The welcome window carries the
film-base orange; that orange never appears beside the picture.

## Using it

- **Record:** the button or ⌘R. It always sends an explicit start or stop, based on what the
  camera reports, never a blind toggle.
- **Exposure:** the bottom strip's menus. Each lists what the camera advertises for its current
  mode. Shutter changes stay on the camera's current circuit: the menu offers angles or speeds,
  whichever the camera is set to.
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
- **Connection log:** in the inspector and in the welcome window, with a copy button. Include it
  when reporting a problem.

## Monitoring

Everything here is drawn on the Mac only. Nothing is sent to the camera or recorded. Settings are
in the inspector's Monitoring section and in the **Monitoring** menu, so they work with the
inspector hidden.

- **LUT** (⌥⌘L turns the last one on and off):
  - **N-Log → Rec.709 (generated)** is built in the app from Nikon's published N-Log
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
lists (recording formats, codecs, tones, shutter, focus, audio, stabilisation), events, record
start/stop, AF area, autofocus and manual focus drives with an end of travel, two cards, and live
view at 30 fps from test-pattern JPEGs that `Tools/make_frames.swift` renders on first run. The
live-view header carries a slowly rocking horizon and moving audio meters, and the body's clock
starts four minutes slow so Set camera clock has something to fix.

```bash
python3 Tools/fake_zr.py            # unpaired: shows PIN 4821, "confirms" on the body after 5 s
python3 Tools/fake_zr.py --paired   # skip pairing, as if the Mac was paired before
```

Then connect Viewfinder to `127.0.0.1`. The simulator logs every command it receives. To mimic
someone turning the ISO dial on the body, run `kill -USR1 <pid>` and watch the app follow.
`kill -USR2 <pid>` turns the body a quarter turn (landscape, vertical grip up, vertical grip
down, upside down) for testing Auto rotation; `--orientation` sets where it starts. `kill -HUP
<pid>` during a recording makes the body stop on its own, as a full card would. The body starts in
AF-F, where the app's focus drive is off; `--focus-mode af-s` starts it where drives work. `--pin`
and `--confirm-after` change the pairing, and `--port` moves it off 15740. By default it describes
only the settings that have a value list, which is what the current app was checked against;
`--describe-all` describes every setting, as a real body does. Events go out on the event socket;
`--event-delivery poll` queues them for GetEventEx instead, and `both` does both, since which one a
ZR uses is not known.

To test Search and a real network address instead of loopback, listen on all interfaces and
advertise the simulator the way a camera does. Then press Search, or type the Mac's own IP:

```bash
python3 Tools/fake_zr.py --host 0.0.0.0
dns-sd -R "Nikon ZR simulated" _ptp._tcp local 15740   # in a second terminal
```

The simulator was written from OpenCine's protocol code and tests (read as reference), not from a
real camera, so it checks the app against what that code expects. It can't find places where a real ZR differs. The
screenshots above are of the simulator. It speaks PTP-IP only, so USB-C needs a real camera.

### Tests and the probe

```bash
Tools/test.sh                                       # every test in the package; the camera-layer ones start the simulator
swift run vf-probe --host 127.0.0.1 --json probe.json
```

`Tools/test.sh` runs `swift test`; with only the Command Line Tools installed it also points the
compiler at Swift Testing, which they ship outside the default paths. Each simulator test starts
its own `fake_zr.py --describe-all` on a free port. `vf-probe` is a read-only first look at a
camera: it lists everything the body advertises, describes and reads every setting, and reads the
cards. It can only send read operations; that is enforced in code. `--app-mode` adds the one mode
change the app makes to take control, and is off unless asked for. Text settings such as owner
name and copyright appear only as their length unless you pass `--show-text`.

## Status and known issues

Version 0.2.1. It works, and it has been used with a real ZR, but it is young.

- Builds with the Swift 6.3 command line tools on macOS 26 (Apple Silicon).
- `Tools/test.sh` runs every test in the package, and all pass (see [Tests and the probe](#tests-and-the-probe)).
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
    - a 65-point `.cube` file passes the importer and is resampled to 64, and a file in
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
  properties the app polls, but the simulator doesn't report them, so that part is untested. If the picture is N-Log and Auto still says Rec.709, pick N-Log by hand.
- **Seen on the real body (Wi-Fi) with the earlier, OpenCine-based build:** live view restarted every
  8 to 30 s, each time the camera answered a frame request with deviceBusy, and the picture froze
  for 1.5 to 3.5 s while it restarted. The app's own live-view loop skips a busy frame and asks
  again 50 ms later; it restarts live view only after 6 s without a frame or 4 s of the same
  frame. That hasn't been checked on the real body yet.
- **Search uses its own Bonjour browser** (`BonjourCameraSearch.swift`), created and serviced on
  the main run loop, so results arrive on macOS.

## How it's built

Viewfinder has its own camera layer and picture pipeline, written for this app. Nothing in the
package depends on another camera library.

- `Sources/ViewfinderPTP` holds PTP datasets, PTP-IP and sessions, and the read-only gate the probe
  uses.
- `Sources/ViewfinderNikon` builds the Nikon side on it: pairing, the live-view loop and its
  header, events from both channels, keep-alive, watched settings, the settings catalogue, focus
  drive and the AF point, recording, stills, the card and the clock.
- `Sources/ViewfinderPicture` is the picture pipeline: transfer curves, LUTs, false colour, peaking,
  zebras, broadcast safe, geometry and the scope sampler. It uses Apple frameworks only.
- `Sources/ZRRemote` is the Mac app: windows, controls, connection bookkeeping and drawing the
  scopes.

Over USB-C, the same session runs over `MacUSBCameraTransport.swift` instead of PTP-IP. It wraps
each command in a PTP USB container and sends it through ImageCaptureCore's
`ICCameraDevice.requestSendPTPCommand`.

[OpenCine](https://github.com/erik-sutton95/OpenCine) (Apache-2.0) was the starting point. Its
protocol code was read as reference for `docs/protocol-notes.md`, which cites it at revision
`80247e7`. Some picture code in `ViewfinderPicture` and the USB device handling in
`MacUSBCameraTransport.swift` are adapted from it; [NOTICE](NOTICE) lists those files, and each
file's header names its source. OpenCine was vendored in this repository until the picture pipeline
was checked against it. Its results at that revision are kept as test data, so the checks still run
without it ([docs/picture-parity.md](docs/picture-parity.md)).

| Path | What's in it |
|---|---|
| `Sources/ZRRemote/ZRRemoteApp.swift` | the app, its windows, menus and shortcuts |
| `Sources/ZRRemote/CameraController.swift` | the connection: pairing, live view, properties, recording |
| `Sources/ZRRemote/ConnectView.swift` | the welcome window, its sheets, and pairing |
| `Sources/ZRRemote/RecentCameras.swift` | the welcome window's Recent list |
| `Sources/ZRRemote/ContentView.swift` | the monitor: picture, edge strips, inspector |
| `Sources/ZRRemote/Monitoring.swift` | monitoring settings, LUTs, and the renderer that draws the assists |
| `Sources/ZRRemote/ScopeViews.swift` | histogram, waveform, parade, vectorscope and the frame guides |
| `Sources/ZRRemote/BonjourCameraSearch.swift` | Search, with a Bonjour browser that works on macOS |
| `Sources/ZRRemote/MacUSBCameraTransport.swift` | USB-C: finds Nikon cameras on USB and carries the session over ImageCaptureCore |
| `Sources/ZRRemote/Theme.swift` | the app's colour and type roles, and its custom controls |
| `Sources/ZRRemote/DesignTokens.swift` | generated from the design tokens; don't edit by hand |
| `Sources/ViewfinderPTP` | Viewfinder's own camera layer: datasets, PTP-IP, sessions, the read-only gate |
| `Sources/ViewfinderNikon` | the Nikon runtime on that layer: pairing, live view, events, focus, recording, stills, card, clock |
| `Sources/ViewfinderPicture` | the picture pipeline: transfer curves, LUTs, assists, geometry, scopes |
| `Sources/vf-probe` | the read-only probe |
| `Tests/ViewfinderPTPTests` | tests for the camera layer, some against the simulator |
| `Tests/ViewfinderPictureTests` | tests for the picture pipeline, including the checks against OpenCine's recorded output |
| `Tests/ViewfinderAppTests` | tests for the app's own logic: saved settings, layouts, warnings |
| `Tools/fake_zr.py`, `Tools/make_frames.swift` | the simulated camera and its test frames |
| `Tools/test.sh` | runs the tests, with or without Xcode |
| `Tools/make_brand.swift` | draws the app icon and everything in `brand/` |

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
     welcome window, the LUT folder and the Local Network message all read these.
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

Then `./build-app.sh`. If you change the camera code, run `Tools/test.sh`: the camera-layer tests
start the simulator. `docs/protocol-notes.md` says where each wire fact comes from and how sure it
is.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build,
test against the simulator, and keep the design consistent. When you report a camera problem,
include the connection log (it has a copy button) and the camera's model and firmware.

## Credits

- [OpenCine](https://github.com/erik-sutton95/OpenCine) by Erik Sutton and contributors
  (Apache-2.0): the reference for the camera protocol, and the source of the picture code and USB
  device handling adapted here (see [NOTICE](NOTICE)). Viewfinder's `LICENSE` and `NOTICE` ship
  inside the app.
- [OpenZCine](https://github.com/erik-sutton95/OpenZCine): the phone apps whose monitoring tools
  and pairing flow Viewfinder follows.
- The app icon is drawn from its owner's mark.

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for what's adapted from OpenCine.

Nikon, Nikon Z and ZR are trademarks of Nikon Corporation. Viewfinder is an independent
open-source project and is not affiliated with, endorsed by or supported by Nikon. Nikon's
official LUTs are not included and never will be; download them from Nikon.
