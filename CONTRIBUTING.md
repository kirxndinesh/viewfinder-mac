# Contributing to Viewfinder

Thanks for helping. Bug reports, fixes, camera test reports and design improvements are all
welcome.

## Reporting a problem

Open an issue with:

- what you did, what you expected, and what happened;
- the camera's model and firmware, and how it was connected (the camera's own Wi-Fi, a router, a
  phone's hotspot, or USB-C);
- the **connection log**: it is in the inspector and on the connect screen, with a copy button;
- your macOS version and Mac.

Reports from real cameras are especially useful: the simulator was written from OpenCine's protocol
code, not from a camera, so only a real body can show where the two differ. Before you paste a log, check it for anything
you'd rather not publish, such as network names.

## Building

You need macOS 14 or later and the Xcode command line tools with Swift 6.

```bash
./build-app.sh          # release build in build/Viewfinder.app
./build-app.sh debug    # debug build
open build/Viewfinder.app
```

## Testing without a camera

Run the simulated ZR, then connect the app to `127.0.0.1`:

```bash
python3 Tools/fake_zr.py
```

README's [Testing without a camera](README.md#testing-without-a-camera) lists its options. Before
you open a pull request that touches the connection, controls or monitoring, run through what you
changed against the simulator: pairing, live view, record, the exposure menus and whatever
monitoring tool you touched.

## Camera code

The camera layer is Viewfinder's own: `Sources/ViewfinderPTP` (PTP and PTP-IP) and
`Sources/ViewfinderNikon` (the Nikon side). [docs/protocol-notes.md](docs/protocol-notes.md) is the
wire reference. Each fact there says where it comes from and whether a real body has confirmed it.
When you add or change a command:
- cite your source in the notes, and mark it unconfirmed until a real body has shown it;
- add a test, against the simulator (`Tools/fake_zr.py`) where it can answer;
- if it changes anything on the camera, make sure the read-only probe can't send it.

Some files are adapted from [OpenCine](https://github.com/erik-sutton95/OpenCine) (Apache-2.0):
`MacUSBCameraTransport.swift` and parts of `Sources/ViewfinderPicture`, listed in
[NOTICE](NOTICE). Each one's header names its OpenCine source. If you change one, keep that header.
The picture pipeline is checked against OpenCine's recorded output
([docs/picture-parity.md](docs/picture-parity.md)). If you change it on purpose and one of those
checks fails, say why in your pull request.

## Design

Viewfinder has a small design system. Read [BRANDING.md](BRANDING.md) and the "Viewfinder in
practice" section at the end of [DESIGN.md](DESIGN.md) before changing how it looks.

- **Take values from the system.** Views use `Theme` and `DS` (`Theme.swift`,
  `DesignTokens.swift`), never colour literals, point sizes or spacing numbers.
- **`DesignTokens.swift` is generated** from `opendesigner/tokens`. If you change a token, change
  it in both places so they agree, and say so in the pull request.
- **The picture comes first.** No hue beside the picture except for state: tally red while
  recording, focus green, warning yellow. The film-base orange belongs to the connect screen and
  the icon.
- **Keep it native and accessible.** Every control has a keyboard path and a VoiceOver label,
  state is never shown by colour alone, and Reduce Motion and Increase Contrast are honoured.
- **Brand images are generated.** Change `Tools/make_brand.swift` and run it, rather than editing
  the files in `brand/` by hand.

## Pull requests

- Keep each pull request to one change, and describe how you tested it.
- Match the surrounding code's style. Comments say why, not what.
- Write copy in Viewfinder's voice (BRANDING.md, "Voice"): short, exact, sentence case.

By contributing you agree that your contribution is licensed under the
[Apache License 2.0](LICENSE), as the rest of the project is.
