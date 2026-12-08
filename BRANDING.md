# Viewfinder brand

<p align="center"><img src="brand/social-preview.png" alt="Viewfinder: live view and remote for the Nikon ZR" width="720"></p>

This is how Viewfinder looks and sounds: the name, the mark, the app icon, colour, type, the film
edge motif and the voice. Every image in [`brand/`](brand) is drawn by one script,
[`Tools/make_brand.swift`](Tools/make_brand.swift), from the numbers on this page, so the files
and this guide can't drift apart:

```bash
swift Tools/make_brand.swift
```

The app itself follows the same system through its design tokens (see [DESIGN.md](DESIGN.md)).

## Contents

- [The name](#the-name)
- [The idea: 35 mm film edge print](#the-idea-35-mm-film-edge-print)
- [The mark](#the-mark)
- [The app icon](#the-app-icon)
- [Lockup](#lockup)
- [Colour](#colour)
- [Type](#type)
- [The film edge](#the-film-edge)
- [Voice](#voice)
- [Do and don't](#do-and-dont)
- [Using the name and the mark](#using-the-name-and-the-mark)
- [Files](#files)

## The name

**Viewfinder.** One word, capital V. Not "ViewFinder", "View Finder" or "VF".

A viewfinder is where a camera operator looks to judge the frame. This app makes a Mac that place
for a camera that is across the room, on a rig or on a gimbal. The app was first called "ZR
Remote"; the owner renamed it.

| | |
|---|---|
| Name | Viewfinder |
| Tagline | Live view and remote for the Nikon ZR |
| One line | A wireless monitor and remote for Nikon Z cameras, on a Mac. |
| Category | Camera monitor and remote, macOS |

Name the camera only to say what the app works with ("for the Nikon ZR"). Viewfinder is not made
by Nikon; see [Using the name and the mark](#using-the-name-and-the-mark).

## The idea: 35 mm film edge print

The picture is the frame. Everything else is printed in its margin, the way a strip of film
carries small edge numbers between its sprocket holes and the image:

- **The grounds are neutral and near-black,** so nothing beside the picture tints how colour and
  exposure are judged.
- **Labels are edge print:** small condensed capitals in a warm light orange (edge ink), with
  sprocket-hole perforations between groups.
- **The film base is orange,** the colour of a film leader. It appears where you begin, on the
  connect screen, and on the icon. It never sits beside the picture.
- **Hue means state.** Tally red only while the camera records, green when focus is found, yellow
  for a warning. Nothing else is coloured.

## The mark

<p align="center"><img src="brand/mark/viewfinder-mark-construction.svg" alt="How the mark is built: a circle of radius r, and a triangle whose point is at the circle's centre and whose upright edge is 1.5 r to the right, 2 r tall. The whole mark is 2.5 r wide and 2 r tall, with clear space of r / 2 around it." width="480"></p>

The owner's mark: a circle, the lens, and a triangle, the view, whose point sits at the lens's
centre. Where they overlap is cut out, so the view opens out of the lens.

**Construction**, in units of the circle's radius r:

| Part | Measure |
|---|---|
| Circle | radius r |
| Triangle's point | at the circle's centre |
| Triangle's upright edge | 1.5 r to the right of the centre, 2 r tall (as tall as the circle) |
| Triangle's corners | softened by a radius of 0.039 r (7 px when r is 180 px) |
| Fill | even-odd: the overlap of circle and triangle is empty |
| Whole mark | 2.5 r wide, 2 r tall |
| Optical centre | the circle's centre sits 0.25 r left of the mark's centre |
| Clear space | r / 2 on every side, kept free of other text and shapes |

**Colours.** The mark is always one flat colour:

| File | Colour | Use it on |
|---|---|---|
| `viewfinder-mark-film` | Film base `#D9822B` | dark grounds: the default |
| `viewfinder-mark-ink` | Ink `#151515` | the film-base orange, or light grounds |
| `viewfinder-mark-white` | `#FFFFFF` | photographs and saturated colour |
| `viewfinder-mark-black` | `#000000` | one-colour print, stamps, engraving |

**Smallest size.** 24 px tall on screen, or 8 mm in print. Below that the cut between circle and
triangle closes up. Where you need it smaller, use the app icon instead.

## The app icon

<p align="center">
  <img src="brand/icon/viewfinder-icon-256.png" alt="Viewfinder app icon: the orange mark on a dark tile" width="160">
  &nbsp;&nbsp;
  <img src="brand/icon/viewfinder-icon-orange-256.png" alt="Alternate icon: a dark mark on an orange tile" width="160">
</p>

**Primary: the dark tile** (left), the owner's choice. The mark in film-base orange on a near-black
tile, so the icon reads as part of the dark monitor it opens. **Alternate: the orange tile**
(right), with the mark in ink. It isn't used in the app; build it with
`swift Tools/make_brand.swift orange`.

| | |
|---|---|
| Grid | Apple's macOS icon grid: an 824 px body centred on a 1024 px canvas |
| Corners | continuous (squircle), radius 185 px |
| Mark | r = 180 px, so the mark is 450 × 360 px, centred optically on the tile |
| Tile, dark | top to bottom `#262626` → `#181818` → `#0E0E0E` |
| Mark on the dark tile | top to bottom `#EDA466` → `#E08A35` → `#D07A26` |
| Tile, orange | top to bottom `#E6923C` → `#D9822B` → `#BF6A1D` |
| Mark on the orange tile | top to bottom `#1C1C1C` → `#151515` → `#0E0E0E` |
| Edge | a 3 px hairline of white inside the body: 10 % on the dark tile, 18 % on the orange |
| Shadow | black at 40 %, 10 px down, 28 px blur |

The gradients are light falling from above. They are the only colours in the brand that are not
design tokens, and they appear only in the icon.

Each size is drawn from the vectors, not scaled down from 1024. The mark reads in full from 32 px;
at 16 px (Finder lists, the menu bar) the cut softens into a notch, which is acceptable there.

## Lockup

<p align="center"><img src="brand/lockup/viewfinder-lockup-on-dark.png" alt="The Viewfinder lockup: the mark beside the wordmark" width="420"></p>

The mark beside the name, for places that need both, such as a website header or a slide.

- **Wordmark:** "Viewfinder" in the system font (SF Pro) Bold, tracking −1 %.
- **Proportion:** the mark is 1.5 times the height of the wordmark's capitals.
- **Gap:** r between the triangle's edge and the V.
- **Clear space:** r / 2 on every side.
- **Grounds:** `-on-dark` has an ink `#E9E9E9` wordmark; `-on-light` has a `#151515` wordmark.
  Both use the film-base mark and a transparent background.

There is only the horizontal lockup. Don't stack the name under the mark.

## Colour

<p align="center"><img src="brand/palette.png" alt="The Viewfinder colour sheet: grounds, lines, ink, film, state and scope colours with their hex values and token names" width="720"></p>

The app is always dark, so the picture is judged against a neutral surround. These are the dark
theme's values from the design tokens in [`opendesigner/tokens`](opendesigner/tokens). The light
values in the tokens are unused.

| Role | Hex | RGB | Token | In Swift | Use |
|---|---|---|---|---|---|
| Picture surround | `#0A0A0A` | 10 10 10 | `color.surface.picture` | `Theme.picture` | around the live picture |
| Strip | `#151515` | 21 21 21 | `color.surface.sunken` | `Theme.strip` | the top and bottom edge strips |
| Panel | `#1D1D1D` | 29 29 29 | `color.surface.base` | `Theme.panel` | inspector, connect screen |
| Cell | `#252525` | 37 37 37 | `color.surface.raised` | `Theme.cell` | selected segments and chips, list wells |
| Overlay | `#2D2D2D` | 45 45 45 | `color.surface.overlay` | `Theme.overlay` | notices that float over the picture |
| Seam | `#363636` | 54 54 54 | `color.border.separator` | `Theme.seam` | hairlines between panels |
| Edge | `#3F3F3F` | 63 63 63 | `color.border.subtle` | `Theme.edge` | control outlines, perforations |
| Strong edge | `#808080` | 128 128 128 | `color.border.strong` | `Theme.strongEdge` | checkbox borders; seams with Increase Contrast on |
| Ink | `#E9E9E9` | 233 233 233 | `color.text.primary` | `Theme.ink` | text |
| Secondary ink | `#ABABAB` | 171 171 171 | `color.text.secondary` | `Theme.inkSecondary` | captions, unselected options |
| Edge ink | `#E79B5A` | 231 155 90 | `color.text.accent` | `Theme.edgeInk` | edge print, selection, links |
| Film base | `#D9822B` | 217 130 43 | `color.bg.brand` | `Theme.filmBase` | the connect screen and the icon only |
| On film base | `#151515` | 21 21 21 | `color.text.on-brand` | `Theme.onFilmBase` | text on the film base |
| Tally red | `#FF3B30` | 255 59 48 | `color.bg.recording` | `Theme.recording` | only while the camera records |
| Focus green | `#34C759` | 52 199 89 | `color.border.focus-confirmed` | `Theme.focusFound` | focus found |
| Warning | `#FCCF83` | 252 207 131 | `color.text.warning` | `Theme.warning` | temperature and other warnings |
| Scope trace | `#99FFA6` | 153 255 166 | `color.chart.scope-trace` | `DS.Colors.chartScopeTrace` | histogram, waveform, vectorscope |
| Scope red | `#FF594D` | 255 89 77 | `color.chart.scope-red` | `DS.Colors.chartScopeRed` | RGB parade |
| Scope green | `#59FF66` | 89 255 102 | `color.chart.scope-green` | `DS.Colors.chartScopeGreen` | RGB parade |
| Scope blue | `#668CFF` | 102 140 255 | `color.chart.scope-blue` | `DS.Colors.chartScopeBlue` | RGB parade |

**Contrast** (WCAG 2 ratios; AA asks 4.5:1 for text, 3:1 for large text and shapes):

| Pair | Ratio |
|---|---|
| Ink on picture surround | 16.3 : 1 |
| Ink on panel | 13.9 : 1 |
| Secondary ink on panel | 7.3 : 1 |
| Edge ink on strip | 8.0 : 1 |
| Edge ink on cell | 6.7 : 1 |
| On film base on film base (the Connect button) | 6.2 : 1 |
| On film base on tally red (the REC badge) | 5.2 : 1 |
| Film-base mark on the icon's dark tile | 6.1 : 1 |
| Film base on white | 2.9 : 1 (a logo only, never text) |

**Rules**

- The film base appears on the connect screen and the icon, and nowhere beside the picture.
- Tally red means the camera is recording, and nothing else. It always comes with the word REC
  and a shape, never colour alone.
- Hue is for state and the scopes. Nothing is coloured for decoration.
- No gradients in the interface. The icon's gradients stay in the icon.

## Type

There are no custom fonts: the app uses the system font, so it follows the Mac's text size and
reads like the rest of macOS.

| Role | Face | Where |
|---|---|---|
| Wordmark | SF Pro Bold, Large Title | the connect screen, the lockup |
| Headings | SF Pro Semibold, Headline, sentence case | inspector sections |
| Edge print | SF Pro Condensed Medium, Subheadline, capitals | labels in the strips and the inspector |
| Values | SF Pro Condensed Semibold, Title 3, monospaced figures | ISO, shutter, iris and other readouts |
| Timecode | SF Mono Medium, Title 3 | the top strip |
| Pairing code | SF Mono Semibold, Large Title | the pairing screen |

Figures that change (timecode, exposure, frame rate) use fixed-width digits, so they don't move as
they count. Capitals are for edge print only. Headings, buttons and menus are in sentence case.

SF Pro comes with macOS and is licensed by Apple for designing for Apple's platforms. To set the
wordmark anywhere else, such as print or a website font, check Apple's terms first, or use an open
font such as Inter Bold (SIL Open Font License), which is close.

## The film edge

The motif behind the layout, used in the margins and never over the picture.

- **Perforations:** small rounded rectangles, 8 × 6 pt in the app, that separate groups along a
  strip. On the connect screen a column of sprocket holes runs down the edge of the orange leader.
- **Edge print:** short runs of condensed capitals in edge ink with open tracking (about 12 % in
  the images), with frame counters such as `▸ 01`. The social preview carries two bands of it.
- **The tally rule:** while the camera records, a 4 pt red rule runs along both strips where they
  meet the picture, like the edge of a frame lit red.

## Voice

Viewfinder talks like a good camera assistant: short, exact, and calm when something goes wrong.

- **Say what happens, in the order it happens.** "Confirm the code on the camera. The camera then
  drops the first link, and Viewfinder reconnects."
- **Use the camera's own words:** ISO, shutter angle, iris, N-Log, AF-S. Don't rename them.
- **Never guess.** If the camera hasn't reported something, say so ("REC ?"), rather than showing
  a value it might not have.
- **Say what is safe.** "Disconnecting never stops a recording." People on set need to know.
- **Sentence case, no exclamation marks, no emoji.**

| Do | Don't |
|---|---|
| None found yet. Search only listens: it never connects or sends anything. | No cameras found! Try again? |
| The camera hasn't reported its tone, so Auto reads the picture as Rec.709. | Unknown tone. |
| Recording runs on the camera. Disconnecting never stops it. | Don't worry, your footage is safe 🎬 |

## Do and don't

**Do**

- Use the files in [`brand/`](brand), or run the script; don't redraw the mark by hand.
- Keep clear space of r / 2 around the mark and the lockup.
- Use the film-base mark on dark grounds and the ink mark on orange or light grounds.
- Keep the mark pointing as drawn: the triangle opens to the right.

**Don't**

- Fill the overlap. The cut-out is the mark.
- Pull the circle and the triangle apart, or change their proportions.
- Stretch, rotate, flip, outline, or add glows, bevels or shadows to the mark (the icon's shadow
  belongs to the icon).
- Recolour the mark outside the four colours above, or put it in a gradient outside the icon.
- Set it on a busy photo without a dark area behind it.
- Put tally red, the scope colours or the film base beside the live picture as decoration.
- Use Nikon's logo, its yellow, its typeface or its product photos, or set Viewfinder's mark next
  to Nikon's.

## Using the name and the mark

The files in [`brand/`](brand), like the rest of this repository, are under the
[Apache License 2.0](LICENSE): you may use, change and share them.

The licence gives no right to the name (section 6). Using "Viewfinder" to refer to this project is
fine. **If you publish a fork as your own app, give it your own name, mark and bundle identifier**
so people can tell the two apart. README's [Make it your own](README.md#make-it-your-own) lists
every place to change.

Nikon, Nikon Z and ZR are trademarks of Nikon Corporation. Viewfinder is an independent open-source
project. It is not made, endorsed or supported by Nikon.

## Files

| Path | What it is |
|---|---|
| `brand/icon/viewfinder-icon-{16…1024}.png` | the app icon, dark tile, at 16, 32, 64, 128, 256, 512 and 1024 px |
| `brand/icon/viewfinder-icon-orange-{256,512,1024}.png` | the alternate orange tile |
| `brand/icon/viewfinder-icon.svg` | the dark-tile icon as vectors, without the drop shadow |
| `brand/mark/viewfinder-mark-{film,ink,white,black}.svg` | the mark alone, 450 × 360 (r = 180) |
| `brand/mark/viewfinder-mark-{film,ink,white,black}.png` | the same, 900 × 720, transparent |
| `brand/mark/viewfinder-mark-construction.svg` | how the mark is built |
| `brand/lockup/viewfinder-lockup-on-{dark,light}.png` | mark and wordmark, transparent |
| `brand/palette.png` | the colour sheet |
| `brand/social-preview.png` | 1280 × 640, for the repository's social preview on GitHub |
| `Resources/AppIcon.icns` | the icon inside the app bundle |
| `docs/screenshots/` | the app, on the simulated camera |
