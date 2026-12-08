---
version: 1
slug: "sources-zrremote-contentview-swift"
primary_target: "Sources/ZRRemote/ContentView.swift"
related_targets: ["Sources/ZRRemote/ConnectView.swift"]
---

# Viewfinder: monitor and connect surfaces

Mode: Operate. Native macOS (SwiftUI). The monitor (`ContentView.swift`) and the connect screen (`ConnectView.swift`) share one world; `ScopeViews.swift` and `Theme.swift` serve both.

## Direction contract

THESIS: The window is a strip of 35 mm film: the picture is the frame and everything else is edge print along its margins. It refuses the category default of capsules and HUD badges floating on the picture, and the boxed-card sidebar.

OWN-WORLD: Neutral near-black ground (#0A0A0A) round the picture, sunken strips (#151515), panel #1D1D1D. Edge-print ink in amber (#E79B5A), small condensed labels and monospaced figures. Sprocket-hole perforations separate groups. Film-base orange (#D9822B) with a sprocket column appears only on the connect screen and the icon, never beside the picture. Hue elsewhere means state only: tally red, focus green, warning yellow. Hairline seams, no cards, no shadows on chrome.

STORY: Connect: the shooter sees the next step only (choose a camera, wait, or match the pairing code). Monitor: they trust the picture, know at a glance from across the room whether the camera is recording, and change exposure without opening anything.

FIRST VIEWPORT: Monitor: 28 pt top strip (window buttons, tally, timecode, camera, status), picture filling the middle, 40 pt bottom strip of exposure values that are menus, optional 320 pt inspector on the right with Record first and Disconnect pinned at the foot. Connect: 320 pt orange film leader left (wordmark, tagline, three camera steps), one panel right whose primary action is Connect.

FORM: Edge strips around a full-bleed picture, first on the ordered list. seed:38dc5a15c631bc5f

FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance

## Notes

- DESIGN.md and the tokens are owned by OpenDesigner (`opendesigner/`); `DesignTokens.swift` is generated from them. Change values with `engine.py set`, never in Swift.
- Shipping raster: `Resources/AppIcon.icns`, drawn by `Tools/make_brand.swift` (no generated imagery).
- The app forces the dark appearance; the light token mode is unused pending the owner's decision.
