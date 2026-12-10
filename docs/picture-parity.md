# Picture parity: OpenCine picture path → ViewfinderPicture

Milestone 4 moves the picture pipeline into Viewfinder's own module, `Sources/ViewfinderPicture`.
That pipeline covers the LUT, false colour, peaking, zebras, scopes and transfer curves.

The rules below are the ones the app followed through OpenCine (revision
80247e711f82520f64fb2d35420eba78ca353268). They were read from:
- the app's `Monitoring.swift`, `ScopeViews.swift` and `ContentView.swift`;
- the OpenCine sources those files call.

Each row says where the rule lives in the new module. "Parity test" names the check that compared
it with OpenCine as the oracle. Until milestone 5 those checks ran against vendored OpenCine in
`Tests/ViewfinderPictureParityTests`. OpenCine has since left the package. The same checks, under the
same names, now compare against OpenCine's output recorded at that revision
(`Tests/ViewfinderPictureTests/OpenCineBaselineTests.swift`; §11 says what freezing them changed). A
rule with no parity test is reproduced by reading the source, and is covered only by the unit tests
in `Tests/ViewfinderPictureTests`.

Everything here is display only. Nothing reaches the camera or the recording.

## 1. Signal: transfer curves

The app picks the transfer from `MonitorSignal` (Auto, Rec.709, N-Log, HLG). Auto follows the
camera tone, and Log3G10 arrives only through Auto. That choice stays in the app. The module receives
a `PictureTransfer`.

| Rule | Where now |
|---|---|
| Four transfers: Rec.709 (BT.709-6 OETF), HLG (BT.2100, linear 1.0 = BT.2408 75 % reference white), N-Log (Nikon N-Log spec 1.0.0, curve axis = 10-bit code / 1023), Log3G10 (RED 915-0187 Rev C). Constants copied from OpenCine `TransferCurves.swift`. | `PictureTransfer` (`.rec709 .hlg .nlog .log3G10`); raw curves in `Rec709Curve`, `HLGCurve`, `NLogCurve`, `Log3G10Curve` (`PictureTransfer.swift`). Parity test: `transferCurvesMatch` |
| Labels "Rec.709", "HLG", "N-Log", "Log3G10" | `PictureTransfer.label` |
| `encode(linear)`: linear clamped to ≥ 0, result clamped to 0…1, non-finite → 0 | `PictureTransfer.encode(linear:)`. Parity test: `transferCurvesMatch` (1001 log-spaced linear values up to 1.25 × peak, plus out-of-range and non-finite input) |
| `linearize(encoded)`: code clamped to 0…1, result clamped to ≥ 0, non-finite → 0 | `PictureTransfer.decode(encoded:)`. Parity test: `transferCurvesMatch` (1001 codes) |
| Mid grey = `encode(0.18)`; paper IRE = encoded × 100 (N-Log 0.3637 → 36.37; Rec.709 40.9) | `PictureTransfer.middleGrayEncoded`, `.middleGrayPaperIRE` |
| Scene stops = log2(linear / 0.18), −∞ for no light | `PictureTransfer.stops(encoded:)`, `PictureTransfer.stops(linear:)` |
| Encoded-domain luma weights per transfer: BT.709 (Rec.709), BT.2020 (HLG, N-Log), REDWideGamutRGB row 0.286694 / 0.842979 / −0.129673 (Log3G10). Used by the scope histogram/waveform luma and the false-colour key. | `PictureTransfer.lumaWeights` |

## 2. Level axes (where a code sits on the scopes)

The app passes `clipByte = 255` everywhere: to the effects, the scope request and the level tables.
With 255 the live ceiling is the curve top (`clip = 1.0`). That leaves no headroom above 100.

| Rule | Where now |
|---|---|
| Anchors: `black = encode(0)` (N-Log 0.1244, others 0), `mid = encode(0.18)`, `clip = clipByte / 255`. The clip shelf is 7 codes under the ceiling (`max(1, clipByte − 7)`). | `LevelAnchors` (`SignalLevels.swift`). Parity tests: `levelTablesMatch` (anchors), `clipShelfMatches` |
| **Waveform / parade / histogram axis** (`WaveformIre.ire`, no margins): 0 at or below the byte-rounded black, 100 at or above the clip, and piecewise linear through (black, 0), (mid, paper IRE) and (clip, 100). It forms a 256-entry table, one entry per tap code. | `LevelAxis(transfer:clipByte:)`, `.table`, `LevelAxis.ire(_:transfer:clipByte:)`, cached `LevelAxis.table(for:clipByte:)`. Parity test: `levelTablesMatch` |
| Histogram remap onto that axis: bucket = round(table[code] / 100 × 255). Total count is conserved. | `LevelAxis.remapHistogram(_:)` |
| **Plot level with margins** (`ScopeDisplayScale.waveformLevel`). 0 IRE sits at 0.05 and 100 IRE at 0.95. Below black: `v / black × 0.05`. Above clip: linear to 1.0 at code 255. Mid grey sits at the paper IRE. | `LevelScale.plotLevel(_:anchors:)`, `LevelScale.plotLevel(_:transfer:clipByte:)`. Parity test: `levelTablesMatch` |
| Monitor percent = plot level rescaled to 0…100 and clamped. False colour and zebras read this. | `LevelScale.monitorPercent(_:transfer:clipByte:)` |
| Inverse: the code a monitor percent names (`signalNative`) | `LevelScale.code(monitorPercent:transfer:clipByte:)` |

## 3. The effects graph

### Context, colour spaces, sizes

| Rule | Where now |
|---|---|
| The source JPEG is decoded as a `CIImage` with `colorSpace: NSNull()`, so the camera codes enter unmanaged. | `PictureRenderer.imageOptions`, `PictureRenderer.sourceImage(jpeg:)` |
| CIContext options: `workingFormat .BGRA8`, `workingColorSpace NSNull`, `outputColorSpace NSNull`, `cacheIntermediates false`. The app built it on the default Metal device. | `PictureRenderer.contextOptions`, `PictureRenderer.makeContext()` (the caller may pass its own context) |
| Output is `createCGImage(…, format: .RGBA8, colorSpace: sRGB)`. With the NSNull working space the codes pass through unchanged and are only tagged sRGB, the colour space of the plain decode path. Switching an assist on therefore doesn't shift colours. | `PictureRenderer.render(_:effects:)`, `PictureRenderer.outputColorSpace`. Unit test: `renderKeepsCodes` |
| Wider pictures are scaled down first to a **1920 px working width**, uniformly, before any effect runs. Narrower pictures are untouched. | `PictureRenderer.maxWorkingWidth` (1920), `PictureCompositor.workingExtent(of:maxWidth:)` |
| Kernels can grow the extent, so every stage crops back to the working extent. The app cropped to `(minX·s, minY·s, ⌊w·s⌋, ⌊h·s⌋)`. | `PictureCompositor.workingExtent` (floored); every stage crops to it |
| Nothing processed when nothing is on: the plain decoded JPEG is shown | `PictureEffects.isActive` (the app keeps its `.shown` path) |

### Order and what each effect measures

The order is **LUT → false colour → peaking → zebra**, then the new **broadcast-safe** assist,
then the new **geometry**.

False colour, peaking and zebra all **measure the camera codes before the LUT**: the scaled,
unmanaged source. They paint over the *displayed* picture, which is the LUT output when a LUT is on
and the camera picture otherwise. So changing the LUT never changes what the assists flag. The order
lives in `PictureCompositor.apply(to:effects:maps:maxWorkingWidth:)`.

Parity test: `compositorMatchesOnFrames` renders our graph and OpenCine's `applyProduct`, called and
cropped the way the app does. Both go through the same unmanaged context, on six frames from
`Tools/frames`. The cases with no peaking show **no channel difference at all**: N-Log LUT;
false colour IRE, CineStop and Limits; zebras at 90 % with the midtone band; and LUT + Limits +
zebras together. The peaking cases are under Peaking below.

| Effect | Measures | Paints | Where now |
|---|---|---|---|
| LUT | camera codes | `CIColorCube` (Float32 RGBA, red fastest) on `clampedToExtent()` input, cropped to the extent; replaces the picture | `PictureCompositor.applyColorCube` (internal), `PictureEffects.lut: PackedLUT?` |
| False colour | encoded luma of the camera codes with the transfer's weights, keyed on the monitor percent (or scene stops) | 64³ paint cube and 64³ weight cube on the camera codes; `CIBlendWithMask` paints over the displayed picture by weight | `PictureCompositor.applyFalseColour`, `FalseColourMaps` |
| Peaking | grey = (R+G+B)/3 of the camera codes | stroke colour plus a dark under-hairline | `PictureCompositor.applyPeaking`, `PeakingDetector` |
| Zebra highlight | max(R, G, B) of the camera codes (`CIMaximumComponent`) | white diagonal stripes | `PictureCompositor.applyZebra`, `ZebraCodes` |
| Zebra midtone | BT.709-weighted luma of the camera codes (always 709 weights, whatever the transfer) | amber stripes | same |
| Broadcast safe (new) | the Rec.709 picture, see §6 | magenta stripes at −45° | `PictureCompositor.applyBroadcastSafe`, `BroadcastSafe` |
| Geometry (new) | none | moves pixels; see §7 | `PictureCompositor.applyGeometry`, `PictureGeometry` |

### False colour

| Rule | Where now |
|---|---|
| Lattice 64³. Each lattice point's encoded luma `y = w·rgb` is turned into a monitor percent on the plot axis, or into scene stops for SceneStops. | `FalseColourLattice` (`FalseColour.swift`) |
| Scales and saved raw values: `SceneStops`, `CineStop` (labelled "Stops", video-mode IRE bands), `IRE`, `Limits` | `FalseColourScale` (identical `rawValue`s and case order). Parity test: `optionRawValuesRoundTrip` |
| IRE bands: BDL 0–2.5, NBDL 2.5–10, 18 %MG 38–42, MG+1 52–56, 80 %WC 80–95, 95 %WC 95+. CineStop: nine bands, 0–5 … 99+. Limits: 0–5, 5–10, 94–99, 99+. SceneStops: crush < −6.5, shadows −6.5…−2.5, −2…+2 stop zones, highlights, and clip from the clip shelf. | `FalseColourBands.bands(_:transfer:clipEncoded:latticeSize:)` |
| Band edges are smoothstep-softened: ±0.5 IRE, or ±0.05 stop for SceneStops. A band whose lower bound is 0 has no rising edge. | `FalseColourBands.weight(value:band:width:)` |
| IRE, CineStop and SceneStops paint the whole frame (weight 1): band colour inside a band, the monitor percent as grey in the gaps, blended `base·max(0, 1 − Σw) + Σ colour·w`, divided by `max(1, Σw)`. Limits paints holes only: colour normalised by Σw, weight = min(1, Σw). | `FalseColourLattice.overlay(red:green:blue:)` |
| The clip shelf (ceiling − 7 codes) snaps down to a lattice point. With ceiling 1.0 on 64³ that is 61/63. Limits moves its 94–99 / 99+ edge to the shelf's monitor percent − 0.5. SceneStops starts its clip band at the shelf's stops − 0.05. | `FalseColourBands.clipShelf(ceiling:latticeSize:)` |
| The "Read 709" option is unused: the app never sets `falseColorRec709`. | not reproduced (§8) |

Parity test: `falseColourOverlayMatches` compares OpenCine's `overlayPaintCube` and
`overlayWeightCube` (the app's request: `rec709: false`) with `FalseColourMaps`. It checks every
entry of both packed 64³ cubes, and about 1000 lattice points through `FalseColourLattice.overlay`.
It covers every scale × every transfer × clip byte 255 and 235. Every value agrees to within 1e-6.

### Peaking (filter chain)

| Rule | Where now |
|---|---|
| Ratio detector: `fine = CIEdges(grey)` and `coarse = CIEdges(CIGaussianBlur(grey, r = 1))`; `ratio = CIDivideBlendMode(fine × 0.25 ÷ coarse)`, which clamps at 1, so the ratio ceiling is 4 | `PeakingDetector`, `PictureCompositor.applyPeaking` |
| Noise gate ramp: `clamp((coarse − 0.7·gate) / (0.3·gate))`. Gate is Low 0.00522, Med 0.00174, High 0.00058, multiplied by 1.57² for Rec.709 and HLG (display-referred) and by 1 for log. | `PeakingSensitivity.noiseGate`, `PeakingDetector.gateScale(for:)` |
| Stroke ramp from the ratio threshold (Low 2.30, Med 2.10, High 1.90) over 0.12; under-hairline ramp starts 0.06 earlier. Both ramps are multiplied by the gate. | `PeakingSensitivity.ratioThreshold`, `PeakingDetector.antialiasWidth`, `.underRampOffset` |
| Stroke mask closed: `CIMorphologyMaximum` then `CIMorphologyMinimum`, radius 1 | `PeakingDetector.maskClosingRadius` |
| No peaking within 6 px of the border | `PeakingDetector.edgeInset` |
| Colours: White (246, 241, 226), Blue (64, 142, 255), Red (255, 72, 64), Green (74, 220, 132) /255. Under-hairline (0.04, 0.04, 0.05). Saved raw values: "White" "Blue" "Red" "Green"; "Low" "Med" "High". | `PeakingColour`, `PeakingSensitivity` (identical `rawValue`s and case order), `PeakingDetector.underColour`. Parity tests: `optionRawValuesRoundTrip`, `peakingConstantsMatch` |

Parity test: `compositorMatchesOnFrames` (peaking cases) renders our graph and OpenCine's filter chain
on six frames from `Tools/frames`. It covers Rec.709 and N-Log, over the camera picture and over
the N-Log look, alone and with false colour and zebras. No channel differs at all. OpenCine's live
path used its fused kernel instead. §8 gives how far that path is from its own chain, and why.

### Zebras

| Rule | Where now |
|---|---|
| Levels are monitor percents (0 = paper black, 100 = the clip ceiling). The app offers 99, 95, 90, 80 and 70, defaulting to 95. The midtone band is 55 ± 5. | `PictureEffects.zebraHighlightIRE`, `.zebraMidtone`, `.zebraMidtoneIRE` |
| Highlight threshold code = min(`code(monitorPercent: level)`, shelf byte / 255). With clipByte 255 the shelf is 248/255, so even a 99 or 100 % zebra starts at code 248. Above 100 with a ceiling under 255, it reaches into the headroom (unused: clipByte is 255). | `ZebraCodes(effects:)`, `LevelScale.zebraHighlightCode(monitorPercent:transfer:clipByte:)`. Parity test: `zebraThresholdsMatch` |
| Midtone band: lo = code(50), hi = code(60), on 709 luma | `ZebraCodes.midtoneLower`, `.midtoneUpper` |
| Mask ramp `clamp(40·(v − t) + 1)`. Full at `v ≥ t`, zero at `v ≤ t − 0.025`, so the soft edge is about 6.4 codes below the threshold. The band's upper edge mirrors this: full up to `upper`, zero at `upper + 0.025`. | `PictureCompositor.thresholdMask`, `.bandMask` |
| Stripes: `CIStripesGenerator` (width 5, sharpness 1, centre 0,0), rotated 45° and multiplied by the mask. Highlight white (1, 1, 1), midtone amber (1, 0.72, 0.2). | `PictureCompositor.stripes`, `ZebraColour` |

Code thresholds at clipByte 255 (code = threshold × 255). At this ceiling every level the app
offers lies above each curve's mid grey, where the axis maps percent to code linearly. So the table
is the same for Rec.709, HLG, N-Log and Log3G10:

| Level | Highlight starts at code (max of R, G, B) |
|---|---|
| 99 % | 248 (the clip shelf; 99 % alone would be 252.45) |
| 95 % | 242.25 |
| 90 % | 229.5 |
| 80 % | 204 |
| 70 % | 178.5 |
| Midtone 55 ± 5 % | 709 luma 127.5 … 153 |

Unit test: `zebraCodeTableAtFullCeiling`. Parity test: `zebraThresholdsMatch` covers these levels and
more (50 … 200 %, midtone 20 … 70 %) at six clip bytes from 220 to 255, and agrees within 1e-12.

## 4. Scopes

| Rule | Where now |
|---|---|
| Scopes measure the **camera signal**, never the operator LUT, assist paint or geometry. The tap is taken from the unprocessed source image. | `PictureRenderer.scopeTap(_:)` reads the source, not the product |
| Tap: `width = min(200, source width)` (at least 1), `height = round(width × h / w)`. The source is translated to the origin and scaled by Core Image (bilinear), then rendered as BGRA8 with `colorSpace: nil`, so the codes are unchanged. | `ScopeTap.maxWidth` (200), `ScopeTap.tapSize(for:)`, `PictureRenderer.scopeTap(_:)` → `TapBuffer`. Parity test: `scopeTapMatchesApp` (byte-identical to the app's tap on all 48 frames) |
| Walk: stride 2 in both directions. Luma is rounded (not floored) from the transfer's weights and clamped 0…255. Histograms count only the walked pixels as native codes. A point stores `xRatio = x / width`, `yRatio = y / height`, R, G, B and luma. | `ScopeTap.walk(…)` → `TapHistograms`, `[TapPoint]`. Parity test: `scopeSamplingMatchesOnFrames`. It feeds the same 48 frame taps, in sequence, to both samplers for each transfer at clip bytes 255 and 240, varying which point sets are asked for. Revision, histograms, points, vectorscope points and the blended histogram curves are all identical (exact `==`). |
| Points are kept only when the waveform or parade is on. The walk still collects them when only the vectorscope is on. | `ScopeTap.sample(…includePoints:includeVectorPoints:…)` |
| **Vectorscope** points go through the source's fixed display look, never the operator LUT. For N-Log that is the generated 33³ N-Log→Rec.709 cube, read with Float trilinear; its luma uses 709 weights. With no look, the codes are used as is. | `ScopeTap.vectorscopeLook(for:)`, `LUTCube.map(red:green:blue:)` |
| Vectorscope plot: Cb = (B − Y)/1.8556, Cr = (R − Y)/1.5748 (BT.709) | `VectorscopeChroma.rec709(red:green:blue:)` (Double and UInt8). Parity test: `vectorscopeChromaMatches` |
| **Histogram display**: remap onto the level axis, blend `0.65·new + 0.35·previous display` (the previous *blurred* curves), then box blur radius 2 | `ScopeTap.histogramCurves(_:previous:axis:)` → `HistogramCurves` |
| **Persistence**: each sample is built against the previous bundle (histogram blend, `revision + 1`). Turning every scope off, or a reset, starts again from `.empty`. The app's `AssistRenderer` lets a due scope sample ride on a frame that replaces it. | `ScopeBundle.empty`, `ScopeTap.sample(…previous:)`; the queue rule stays in the app |
| **Sample interval**: 1/25 s for up to 2 active scopes, 1/10 s for 3 or 4 | `ScopeTap.sampleInterval(activeScopeCount:)`. Parity test: `sampleIntervalMatches` (0…6 scopes, plus `maxWidth` and `pointStride`) |
| Each bundle carries its own transfer and clip byte, so the waveform places points on the axis they were measured with | `ScopeBundle.transfer`, `.clipByte` |

## 5. LUTs

| Rule | Where now |
|---|---|
| Import gate: at most 16 MiB; strict UTF-8; exactly one `LUT_3D_SIZE`; the first three samples of every data line finite and within −0.05…1.05 | `LUTCube.maximumImportBytes`, `LUTCube.validatedImport(_:)` |
| Parse: `LUT_3D_SIZE` 2…65. `DOMAIN_MIN 0 0 0` and `DOMAIN_MAX 1 1 1` only. Data lines start with a digit, `+`, `-` or `.`, and need three Float fields; other lines (TITLE, comments, `LUT_1D_SIZE`) are ignored. The sample count must equal size³. CRLF is accepted. | `LUTCube.parse(_:)`, `LUTCubeError`. Parity tests: `cubeParsingMatches`, `cubeParseErrorsMatch`. Twenty inputs are tried: identity, CRLF, graded 33³ and 65³, domains, values just over 1, out of range, size 1/66, two sizes, short, 1D, 1D+3D, NaN, words, empty, over 16 MiB, not UTF-8, binary. Both sides return the same verdict and the same error case. Accepted cubes have equal tables, equal 64³ `colorCube` RGBA, `packed` bytes equal to the app's packing, and equal `map` at 1000 points. |
| A 1D-only file has no `LUT_3D_SIZE` and fails with missing size. A 1D shaper with data before a 3D table fails the count check. A bare `LUT_1D_SIZE` line with no 1D data is ignored, so that file is accepted by both. | same |
| `CIColorCube` takes at most 64³. A 65³ cube is resampled to 64³ by trilinear Float interpolation through its own lattice. | `LUTCube.colorCubeMaxSize`, `LUTCube.colorCube`, `LUTCube.resampled(to:)` |
| Packing: Float32 RGBA, red fastest, alpha 1, samples **not** clamped (the 8-bit working format clamps them) | `LUTCube.rgbaComponents`, `LUTCube.packed` → `PackedLUT` |
| Saved ids: `""` none, `"nlog709"`, `"look:<rawValue>"`, `"file:<name>"` (app) | app; `CreativeLook(rawValue:)` keeps "Mono", "Contrast", "Warm", "Cool" |
| Built-in looks (`BuiltInLook`): Mono (709 luma), Contrast (`0.5 + 1.35(x − 0.5)`, clamped), Warm, Cool. The lattice size is clamped to 2…64; the app uses 33. | `CreativeLook`, `CreativeLook.cube(size:)`. Parity test: `creativeLooksMatch` |

### Generated display looks (never a bundled Nikon or RED file)

| Rule | Where now |
|---|---|
| Decode each channel with the published curve (Float of a Double decode), multiply by the source→Rec.709 matrix in Float, clamp each channel at 0, then tone map | `DisplayLook.map(red:green:blue:)` |
| N-Gamut (BT.2020) → Rec.709: `1.660491 −0.587641 −0.072850 / −0.124550 1.132900 −0.008349 / −0.018151 −0.100579 1.118730` | `DisplayLook.nLogToRec709` |
| REDWideGamutRGB → Rec.709: `1.981880 −0.900388 −0.081540 / −0.178143 1.500467 −0.322325 / −0.101811 −0.535343 1.637304` | `DisplayLook.log3G10ToRec709` |
| Tone map: mid grey to display linear 0.42^2.4, contrast 1.1, Reinhard white at the curve's decode(1.0), output encoded with 1/2.4 | `SceneToneMap`. Parity test: `sceneToneMapMatches` |
| Lattice red fastest, `Float(i) / Float(size − 1)`; the app uses 33³ | `DisplayLook.rgb(size:)`, `DisplayLook.cube(size:)`. Parity test: `generatedLooksMatchEntryByEntry`. It compares every entry of both looks at 2³, 17³, 33³, 64³ and 65³, and they are bit-identical. `map` is also compared at 1000 off-lattice points. |

## 6. New: broadcast safe

A pixel is marked when its **Rec.709 picture** leaves the limits of the chosen rule.

**The Rec.709 picture** is what the operator sees before any assist paint:
- the LUT output when a LUT is on;
- otherwise, for N-Log and Log3G10, the generated display look (§5), the same look the vectorscope
  measures through;
- otherwise (Rec.709, HLG), the camera codes.

Codes are read on the app's own waveform scale for Rec.709: R′G′B′ = code / 255, so 0 = 0 % and
255 = 100 %.

Let Y′ = 0.2126 R′ + 0.7152 G′ + 0.0722 B′, U = 0.492111 (B′ − Y′), V = 0.877283 (R′ − Y′) and
C = √(U² + V²). The rules (`BroadcastSafeRule`, saved by `rawValue`: `"Composite120"`,
`"Composite110"`, `"VideoLevels"`) are:

| Rule | Marked when | Note |
|---|---|---|
| `composite120` (default) | Y′ + C > 1.20 or Y′ − C < −0.20 | the −20…120 IRE composite limit of "broadcast safe" filters (FCP "Normal", Resolve −20–120) |
| `composite110` | Y′ + C > 1.10 or Y′ − C < −0.10 | the conservative −10…110 IRE limit (Premiere's default 110) |
| `videoLevels` | Y′ outside −1 %…103 % or any of R′, G′, B′ outside −5 %…105 %, **reading codes as narrow range** (code 16 = 0 %, 235 = 100 %): Y′ code < 13.81 or > 241.57, or R′/G′/B′ code < 5.05 or > 245.95 | EBU R103 preferred limits, for a chain that passes the codes unchanged as video levels |

**Implementation.** The rule is evaluated per lattice point of a 33³ `CIColorCube` that stores the
signed excess `e` (positive = outside), encoded as `0.5 + 4e` and clamped. For log transfers with no
LUT the same cube also bakes in the display look.

A colour-matrix step then turns that into a mask, `clamp(32·(s − 0.5 − 1/255))`. The mask is zero
for anything inside the limits, starts one 8-bit step (about 0.1 IRE) past the limit, and is full
about 0.9 IRE past it. The marked pixels get magenta stripes (1, 0.2, 0.8), rotated −45° so they
never read as zebras. This lives in `BroadcastSafe.excess(red:green:blue:rule:)`,
`BroadcastSafe.cube(rule:look:)` and `PictureCompositor.applyBroadcastSafe`.

**Why not "16–235" by default.** The live-view JPEG is full range, and the app's waveform reads code
0–255 as 0–100 IRE for Rec.709. Read that way, a full-range 8-bit R′G′B′ picture can never leave
EBU R103's RGB (−5…105 %) or luma (−1…103 %) limits, so a legal-range check on it would never fire.

The narrow-range reading would fire, but it contradicts the app's own waveform: it would mark every
shadow under 6 IRE and every highlight over 92 IRE on that waveform.

What a full-range camera picture *can* still fail on is chroma excursion: saturated colours whose
composite amplitude passes the limit, such as a 100 % yellow at 139 IRE or a 75 % blue at −29 IRE.
So the default is the composite rule, and `videoLevels` exists for chains that pass the codes
unchanged as narrow range.

## 7. New: geometry

Geometry is applied **after** all assists, in this order. It never touches the scope tap, which is
taken from the source.
1. **De-squeeze** (`PictureGeometry.desqueeze`, horizontal factor, off at ≤ 1.001): the picture is
   stretched horizontally about its left edge. The output is `⌊w·f⌋` wide, so the **caller must use
   the returned image's size**. The app's old crop to the scaled source bounds would cut it.
2. **Flip** (`flipHorizontal`, `flipVertical`): mirror about the picture's centre lines.
3. **Magnify** (`magnify: CGRect?`): a normalised rect with its origin at the **top left** of the
   picture as displayed after steps 1–2, x right and y down, all in 0…1, clamped to the picture.
   The rect is scaled uniformly to **fill** the output (aspect fill, centred, overflow cropped) with
   Core Image's default linear sampling. The output keeps the size from step 1. Assist paint,
   stripes and strokes are magnified with the picture. Magnify works on the working picture
   (≤ 1920 px), so it shows no more source detail than the working width holds.

This lives in `PictureCompositor.applyGeometry` and `PictureGeometry`. Unit tests:
`flipMirrorsPixels`, `desqueezeWidensPicture`, `magnifyFillsWithRect`,
`scopeTapIgnoresGeometry`.

## 8. Deliberate differences

The measurements in the peaking row below come from `fusedPeakingDiagnostic`, which ran against
OpenCine's fused kernel. It left with OpenCine (§11), so they are the last ones taken.

| Difference | Why |
|---|---|
| `PictureTransfer.hlg` (raw value `"hlg"`) replaces `MonitorTransfer.hdr` | The name says what it is. The transfer is never saved; the app saves `MonitorSignal`, whose raw values are unchanged. |
| Peaking is the **filter chain only**. OpenCine preferred a fused `CIKernel(source:)` when its self-check matched the chain within 2/255. That self-check passes on this Mac, but it runs on a synthetic 96×64 frame in a float (`RGBAf`) context. | Built-in filters only, no kernel language. Ours equals OpenCine's `applyPeakingFilterChain` exactly on the test frames (`compositorMatchesOnFrames`). OpenCine's live fused path does not, under the app's 8-bit (`BGRA8`) working format. Counting pixels more than one code off, over 3,538,944 pixels (six 1024×576 frames): Rec.709 peaking 2,925 (0.08 %); N-Log peaking 2,724 (0.08 %), the same over the N-Log look; LUT + Limits + zebras + peaking 22,472 (0.63 %). The largest channel difference is 255. **Cause** (`fusedPeakingDiagnostic`): in a float working format, the fused kernel and the chain agree within one code on every pixel of the same frames and graphs. So the gap comes from 8-bit quantisation of intermediate images. Presumably the chain's longer filter sequence gives Core Image more points to quantise, but the test does not measure stage by stage. Neither 8-bit path is consistently closer to the float picture: N-Log fused 2,480 vs chain 1,941 pixels off it, Rec.709 fused 1,733 vs chain 2,152. Where the two 8-bit paths differ, the chain draws strokes the fused path doesn't on 1,035 Rec.709 pixels (fused alone 174). It draws fewer on N-Log (fused alone 1,097, chain alone 122) and with everything on (fused alone 18,407, chain alone 151). So against today's app, chain-only peaking is slightly busier on Rec.709 and slightly sparser on N-Log. |
| False-colour maps are built **synchronously** on the render queue and cached (`PictureMapCache`, 6 entries). OpenCine returned nil until an async warm landed, so the first frames after switching false colour on showed no false colour. | Deterministic: a frame with false colour on always shows it. The build runs off the main thread on the app's assist queue. `PictureMapCache.warm(for:)` can pre-build. |
| Log3G10 vectorscope reads through the generated Log3G10→Rec.709 look. The app passed a look for N-Log only. | Same rule OpenCine states ("the source's fixed display transform"). Log3G10 chroma collapses without it, just as N-Log's does. |
| The working extent is floored to whole pixels **before** the graph. The app floored only at the end. | No half-pixel edge column. Identical for any picture ≤ 1920 px wide, including the ZR's live view. |
| Dropped from the scope bundle: traffic lights, trail samples, `levelAxis` override | Unused by the app: no view reads them. |
| Dropped: split (50/50) comparison, the Rec.709/HLG "display" identity path, `falseColorRec709` ("Read 709") with `rec709LookCurves`, `assistOverlay`/`place` | Unused by the app (never set, or iOS-only paths). |
| Dropped: `settingProperties([.colorSpace: NSNull()])` on the scaled input | It sets metadata, not a colour space, so it was a no-op. Unmanaged input comes from the image options and the NSNull context. |
| Geometry, broadcast safe and magnify are new | See §6 and §7. |

## 9. Test results

Until milestone 5, `ViewfinderPictureTests` had 37 tests and `ViewfinderPictureParityTests` 18 (44
test cases counting the arguments), and all passed. One of the 18, `fusedPeakingDiagnostic`, printed
measurements and checked only that the frames were read.

Now `ViewfinderPictureTests` holds both: the unit tests, and 17 parity tests (41 test cases) against
the recorded baselines, in the suite "OpenCine baselines" and its three sub-suites. All pass.
`Tools/test.sh` runs them with the rest of the package: 190 tests in 35 suites on 9 Dec.

A parity test shows agreement only for the inputs it tries. Those inputs are listed with each test
above. Nothing outside them is claimed.

Not parity-tested:
- Geometry and broadcast safe are new, with no oracle. Only the unit tests cover them.
- Every test frame is 1024 px wide, so the > 1920 px downscale path is not covered. Nor is the
  extent floored first (§8).
- The whole-graph cases use clip byte 255, with Rec.709 and N-Log only. HLG and Log3G10 are compared
  in the curve, level, zebra, false-colour and scope tests, but not through the rendered graph.
- The app's queueing (a due scope sample riding on the next frame) stays in the app and is not
  tested here.
- Since milestone 5, a parity test checks agreement with OpenCine as it was at revision 80247e7.
  Nothing tracks OpenCine after that.

## 10. Swapping the app over

The type and function map is in the milestone report. The app keeps `MonitorSignal`,
`MonitorOptions`, `FrameGuide`, `MonitorSettings`, the queue in `AssistRenderer` and the views. It
replaces each OpenCine call with its `ViewfinderPicture` counterpart.

## 11. Frozen baselines (milestone 5)

Before OpenCine was removed, a one-off recorder ran in the parity target and wrote OpenCine's side of
every parity check to `Tests/ViewfinderPictureTests/OpenCineBaselines/` (`signal.json`,
`luts.json`, `picture.json`, about 2.6 MB). The format is in `BaselineFormat.swift`. Arrays are
stored as base64 of their little-endian bytes, so every value comes back bit for bit. The recorder
was deleted with the parity target, because it needs OpenCine to run. Both suites, live and frozen,
passed together before anything was removed.

What each kind of check keeps:

| Check | Live, against OpenCine | Frozen |
|---|---|---|
| Transfer curves, scene tone map, chroma, clip shelf, sample interval, option values, peaking and zebra constants | every input listed above | the same inputs, OpenCine's values stored whole, same tolerance (exact or 1e-12) |
| Level axes (plot level, monitor percent, IRE, code for a percent) | 1001 codes per transfer and clip byte, 1e-12 | every fifth code (201 per transfer and clip byte), 1e-12. The tables, mid grey, anchors and histogram remap are stored whole and compared exactly. |
| Generated and creative looks, cube import (every accepted input), what Core Image is given | every entry, exact | a SHA-256 of every entry, plus 64 sampled entries per generated look so a failure shows where |
| False colour | every entry of both packed 64³ cubes, within 1e-6; about 1000 lattice points through the overlay | All 32 cases matched OpenCine bit for bit when recorded, so a SHA-256 of both whole cubes; plus 256 sampled lattice points and the grey diagonal, within 1e-6, through both the packed cubes and the overlay |
| Scope tap | every byte | a SHA-256 of every byte, plus 512 sampled pixels |
| Scope sampling | every histogram, point and curve, each tick | a SHA-256 of each tick's histograms, points, vectorscope points and curves, and their counts |
| Picture graph | every pixel of six frames per graph, within one code | 2048 sampled pixels per frame, plus up to 512 pixels where peaking drew strokes, within one code |

**Same-machine goldens.** The scope tap, scope sampling and picture-graph baselines start from Core
Image decoding and scaling the frames in `Tools/frames`. When OpenCine was here, both sides rendered
in the same context on the same Mac, so any difference in how a Mac rounds cancelled out. Frozen,
they compare against values recorded on one Mac. On another Mac or a later macOS, Core Image may round
differently, and these checks may fail without anything in `ViewfinderPicture` changing. If that
happens, first check the curve, level, LUT and false-colour suites. They are plain arithmetic and do
not depend on the machine.

**Run one at a time.** The baseline suites are serialized. They are synchronous and CPU-heavy, and
run in parallel they held every Swift concurrency thread, so another suite's 0.5 s PTP-IP timeout
took 6.7 s to fire and its test failed. Serialized, that test takes 0.6 s in the full run.

**Dropped:**
- `fusedPeakingDiagnostic` and the check that we differ from OpenCine's fused kernel only where it
  differs from its own chain. Both measured OpenCine's fused kernel, not our code. Our peaking is
  still compared with OpenCine's filter chain.
- The check that OpenCine's zebra mask measured highlights on max(R, G, B) with ramp bias 1. It
  described OpenCine's policy, which `ZebraCodes` and the compositor follow; the zebra thresholds and
  the rendered zebra graphs are still compared.

**Checked to catch change.** Before removal, four deliberate changes were made one at a time, and the
frozen suites failed on each: an N-Log curve constant, a false-colour band edge, a peaking constant
and the zebra stripe width in the compositor. Each was then put back.
