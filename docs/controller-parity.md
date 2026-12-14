# Controller parity: OpenCine controller → Viewfinder's own

Every rule the old `CameraController` + `CameraSettings` (built on OpenCine's `NativeCameraSession`
and `NikonMonitorRuntime`) followed, and where it lives now. "Dropped" lines say why.

## Connect and pairing

| Rule | Now |
|---|---|
| Wi-Fi identity: the 16-byte GUID and name "WTU-iPhone" the camera already paired with | `NikonCamera.viewfinderIdentity` (same bytes, so an existing pairing keeps working) |
| A host in `pairedHosts` connects quietly; a refused saved profile falls back to pairing | `CameraController.openSession` (`needsPairing`, closed link or init refusal → pair) |
| Pairing: the body shows a code, the operator confirms on the body | `PairingPrompt` delegate → `.pairing(pin:)` phase |
| After OK the body may drop the first link: that is success, reconnect quietly for up to 120 s | `pairAndReconnect` treats a link error after the code was shown as paired; `.awaitingCameraConfirm` |
| A body with no pairing step is ready at once | `establish(pairing:)` returns without asking for a code |
| One silent retry for a transient establish failure | `establishWithRetry` |
| Body asleep: keep dialling for about 20 s before saying no camera answered | `dialWithWake` (re-dials the PTP-IP port; never sends a byte until the body answers) |
| Camera held by another device (InitFail busy) → its own message; reconnect stops | `failureMessage`, `reconnect` |
| Local-network permission denied → its own message | `failureMessage` (POSIX EPERM / "not permitted") |
| Initiator rejected → "open Connect to computer" message | `failureMessage` (`initRefused(1)`) |
| UserDefaults keys: `lastHost`, `pairedHosts`, `streamPreset`(`.usb`), `qualityBias`(`.usb`), `previewRotation`, `sidebarVisible` | unchanged keys and raw values |

## USB-C

| Rule | Now |
|---|---|
| Only Nikon (vendor 0x04B0) devices; session opened at plug-in; card-scan progress shown | `MacUSBCameraBrowser` unchanged |
| One PTP transaction per `requestSendPTPCommand`; response found by its shape | `MacUSBCameraTransport` on `PTPUSBContainer` (ViewfinderPTP) — **untested on cable** |
| Failed first attempt retried once on a fresh (recycled) session | `openUSBCamera` |
| Unplug fails the in-flight command and closes the link | `close()` unchanged |
| No pairing over a cable | `establish(pairing: nil)` with kind `.usb` |
| Reconnect takes the only Nikon on the bus if the device ID changed | `reconnectUSB` |
| New in Viewfinder: a camera that appears on USB-C (or is found at launch) connects by itself when nothing else is connected or under way; one left plugged in after Disconnect, or two at once, wait for Connect | `refreshUSBCameras` → `cameraToConnectOnPlugIn` |

## Session lifetime

| Rule | Now |
|---|---|
| New in Viewfinder: picture first. Live view starts as soon as the camera accepts remote control, and the settings are read while it runs (the log notes how long the first picture took) | `attach` |
| Disconnect ends live view and sends CloseSession; never stops a recording | `NikonCamera.close()` |
| Link lost → 3 attempts at 2, 4, 6 s; never re-pairs, never sends a record command | `reconnect` |
| Keep-alive while idle | `NikonCamera` loop (GetEventEx or DeviceReady every 10 s) |
| Live view stalled → restart it; did not start → reconnect | `.liveViewStalled` → `restartLiveView`; start failure → `linkLost` |

## Picture

| Rule | Now |
|---|---|
| Stream size/compression per link (USB defaults Quality/Detail); a change restarts live view | `StreamSize`/`StreamDetail` (same raw values) → `restartLiveView` |
| Hidden picture keeps the link and the header (record flag, timecode, meters, AF boxes) | live view keeps running at 4 frames/s, JPEG not decoded |
| AF boxes, level, audio meters, timecode, rotation from the header | `LiveFeed` from `NikonLiveViewHeader` |
| Record state from header byte 828 when present | `NikonCamera.isRecording` + header |
| LUT/assists/scopes off the main thread, late frames never replace newer ones | `AssistRenderer` unchanged until milestone 4 |
| Camera's tone sets the monitor's input transfer | `monitor.setCameraTransfer` from `NikonTone` |

## Writes and reads

| Rule | Now |
|---|---|
| Writes coalesced per property; only the last choice goes out | `pendingWrites` keyed by code |
| Every write checked against the camera's own descriptor | `PTPSession.set` |
| Read back after a write | `afterWrite` re-reads the code |
| WB fine-tune re-read when the WB mode changes or a tune is written | `whiteBalanceTuneStale` |
| The other shutter list read after a circuit switch | descriptor refresh on 0x1D074 change |
| Screen sizes and tones re-described after a codec change | descriptor refresh on 0xD0AF change |
| Format, codec, tone and clock refused while recording | `recordingRefusal` |
| Event 0x4006 → re-read that property | `NikonCamera.handle` flags it |
| Storage every 10 s, card slots every 20 s | `refreshStorage` timer |

## Recording

| Rule | Now |
|---|---|
| Explicit start or stop from the camera-reported state, never a toggle; one at a time | `toggleRecording` + `recordPending` |
| Refusal → notice | `toggleRecording` |
| 0xC105 interrupted → notice with the camera's code, shown as sent | `handle(.event)` |

## Focus

| Rule | Now |
|---|---|
| Tap: move the AF point; drive AF only in AF-S (MF never; AF-C/AF-F chase on their own) | `focus(atNormalized:)` |
| Drive refused in AF-F (keeps refocusing) and MF | `manualFocusEligibility` |
| A new drive replaces drives still waiting | `send(_:)` |
| End of travel / step too small / refused → notices | `run(_:)` |

## Dropped on purpose

- OpenCine's `CameraAnnouncedPropertyQueue` pacing and `LiveViewPollPacing`: the new loop reads
  flagged properties first and a fixed batch every few frames (milestone 2 runtime).
- OpenCine's ISO "dual base" option list: the ISO list is now the camera's own descriptor.
- OpenCine's hard-coded fallback option lists: a control with no descriptor shows only the value
  the camera reports.
