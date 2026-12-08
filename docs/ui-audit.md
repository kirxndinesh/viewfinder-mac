# UI audit

Impeccable's native audit (five dimensions, 0–4 each), run from source on the SwiftUI code. Two passes: the old "ZR Remote" interface, and the redesign, now named Viewfinder.

## Before: ZR Remote (ContentView.swift as of the monitoring release)

| # | Dimension | Score | Key finding |
|---|-----------|-------|-------------|
| 1 | Accessibility | 2 | The Record button looks the same whether the camera is recording or not. The notice close button has no label. |
| 2 | Performance | 3 | Frames are processed off the main thread with latest-frame-wins. The whole overlay stack re-renders on every frame. |
| 3 | Appearance & Theming | 1 | No tokens: 21 ad-hoc colours, opacities and point sizes in one file. There are two unrelated darks: the picture's black and the sidebar's window grey. |
| 4 | Platform Conformance | 2 | The controls are native, but sections use uppercase tracked captions and boxed cards, which look like a web page. The button styles are mixed for the same kind of action. |
| 5 | Adaptivity | 3 | Scopes fit the width, the sidebar hides and the picture rotates. With the sidebar hidden, exposure is unreachable. |
| **Total** | | **11/20** | **Acceptable: significant work needed** |

**Platform verdict:** it reads as a native app, but a plain one: system grey, boxed cards, capsules floating on the picture. Nothing says what it is for or who it is for, and the name is the camera's model number plus "Remote".

### Findings

- **[P1] Record state is ambiguous.** `RecordButton` tints red in both states (`.tint(recording ? .red : Color(red: 0.75, …))`), so only the label changes. "Not reported yet" (`isRecording == nil`) also looks like "ready". *Fix: a different shape and fill for idle, pending, unknown and recording; solid red only while recording.*
- **[P1] Overlays sit on the picture.** REC, timecode, fps, Record and the sidebar button cover the top 40 pt of the frame, where headroom is judged. *Fix: move status off the picture into its own strip.*
- **[P1] Exposure needs the sidebar.** With the sidebar hidden, only Record moves into the picture. ISO, shutter, iris and white balance are gone. *Fix: exposure readouts that are also menus, outside the sidebar.*
- **[P2] No design system.** `Color.white.opacity(0.05)`, `.black.opacity(0.6)`, `Color(red: 0.75, green: 0.1, blue: 0.1)` and point sizes are scattered across ContentView. *Fix: one token file.*
- **[P2] The connect screen buries the next step.** Four bordered cards in a column: instructions, address and search, then status, then the log. Pairing and errors appear below the fold of the form the user just used. *Fix: one panel that shows only the next decision for the current phase.*
- **[P2] The section headers aren't macOS.** `Card` and `SidebarSection` use small uppercase tracked captions. *Fix: sentence-case section headings and hairline seams, as in an inspector.*
- **[P2] Disconnect sits at the top,** beside the camera name and above Record. *Fix: isolate it at the foot of the inspector.*
- **[P2] Unlabelled icon control.** The notice's close button (`xmark`) has no accessibility label.
- **[P3] Battery and card are text only,** with no glanceable symbol.
- **[P3] Identity.** There is no app icon (the system's generic one) and no product name.

### Positive findings

- Native menus, pickers, toggles and keyboard shortcuts for every monitoring tool and for recording.
- Frames are processed off the main thread, and slow frames are dropped rather than queued.
- Click-to-focus and the AF boxes follow rotation correctly.

### ui-ux-pro-max

Its `--design-system` result was rejected: an indigo SaaS palette on a light lavender ground, Be Vietnam Pro, and a landing-page pattern, for a dark on-set camera tool. Its checklist was kept: 4.5:1 text contrast, labels on icon controls, Reduce Motion, tabular figures for changing numbers, one primary action per screen, and isolated destructive actions.

## After: Viewfinder

The same five dimensions, run on the redesigned sources (`Theme.swift`, `ConnectView.swift`,
`ContentView.swift`, `ScopeViews.swift`) and checked on the simulated camera.

| # | Dimension | Score | Key finding |
|---|-----------|-------|-------------|
| 1 | Accessibility | 3 | Recording state is carried by word and shape as well as colour: REC (solid red), WAIT, STBY (outline) and "REC ?" (dashed) while the camera hasn't reported. Every icon control has a label, each exposure menu reads as one element ("ISO 800"), and motion steps aside under Reduce Motion. |
| 2 | Performance | 3 | Unchanged pipeline: off the main thread, newest frame wins. Status moved off the picture, so fewer views redraw over it. |
| 3 | Appearance & Theming | 4 | Every colour, space, radius, type style and duration in the app's code comes from the OpenDesigner tokens; `engine.py review --project Sources/ZRRemote` finds nothing hard-coded. One neutral near-black family; hue is kept for the picture, state and the edge print. |
| 4 | Platform Conformance | 3 | Inspector pattern with sentence-case headings and hairline seams, no cards. Window buttons sit centred in the top strip. Native menus, toggles and pickers; SF Symbols for battery, card and temperature. |
| 5 | Adaptivity | 3 | Exposure lives in the bottom strip, so it works with the inspector hidden; Record joins the top strip then. The assist tags drop out when the strip runs short. Checked at the default window size only. |
| **Total** | | **16/20** | **Good: a few items left** |

### The findings from the first pass

- **[P1] Record state is ambiguous: fixed.** `RecordControl` and `TallyBadge` take their look from `TallyState`; only recording is solid red. Checked on the simulator.
- **[P1] Overlays sit on the picture: fixed.** Tally, timecode, camera and status sit in the top edge strip; nothing but the camera's AF boxes, the monitoring tools and notices is drawn on the frame.
- **[P1] Exposure needs the sidebar: fixed.** The bottom strip's values are menus.
- **[P2] No design system: fixed.** `DesignTokens.swift` (generated) and `Theme.swift` (roles).
- **[P2] The connect screen buries the next step: fixed.** One panel shows only the current phase: choose a camera, working, or the pairing code.
- **[P2] The section headers aren't macOS: fixed.**
- **[P2] Disconnect sits at the top: fixed.** It is pinned at the inspector's foot, with ⇧⌘D in the Camera menu.
- **[P2] Unlabelled icon control: fixed.** The notice's close button reads "Dismiss".
- **[P3] Battery and card are text only: fixed.** SF Symbols, with the battery turning to the warning colour at 15 % or less.
- **[P3] Identity: fixed.** The name Viewfinder and an app icon drawn from the owner's mark (`Tools/make_brand.swift`).

### Finish review

A fresh Impeccable reviewer checked the build against the direction contract and asked for these, now done:

- The Mac's blue accent is gone from beside the picture: segmented choices, checkboxes and scope chips are drawn in the edge-print style (a raised cell in edge ink), and the connect screen's Connect button is film-base orange. The keyboard focus ring stays the system's.
- Scopes are square panels docked flush to the picture's bottom-left corner, separated by seams, instead of rounded boxes floating on it. "Waiting for picture" is edge-print text, not a capsule.
- Recording reads from across the room: a larger REC badge, and a red rule along both strips where they meet the picture.
- The inspector's readouts and labels use the edge-print lettering.
- No "0 FPS" or timecode before the first frame arrives.
- DESIGN.md has a hand-written section on where the orange goes and how selection is drawn.

### Left open

- **The wordmark is set in the system font.** A lettered "Viewfinder" in the edge-print voice needs a licensed condensed typeface or a drawn wordmark, which only the owner can supply or choose.

- **The app is dark only.** It forces the dark appearance, as the old app did, because a neutral dark surround is what picture evaluation wants. OpenDesigner's house standard asks for light and dark, so the tokens carry a light mode that the app does not use yet; its action colour misses 4.5:1 on light grounds. Decide whether to keep dark only (and record the override) or ship the light mode.
- **Secondary text scores Lc 54 to 55 on APCA** (advisory; it passes WCAG 2 at 4.5:1).
- **Increase Contrast** strengthens the seams and separators only.
- **Dragging the window by the top strip** uses `WindowDragGesture`, which needs macOS 15. On macOS 14 the title bar region still moves the window, but that hasn't been checked.
- **Not tried on the real camera yet.** Every check above ran against `Tools/fake_zr.py`.
