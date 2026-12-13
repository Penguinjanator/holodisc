# Optical tests on macOS, Windows and Linux

Use Node.js 24 and run `npm install --ignore-scripts` in the open-source checkout.
Generate an ISO locally. Select it in the burn sheet and confirm the drive.
Each write requires its own blank disc. The normal project path keeps its stereo encoder.

## Compare speeds

Start at 2×. Use 4× or 6× only if the drive offers it for the loaded media.
The app checks the requested fast rate before writing. A drive can start below
its nominal end rate. Compare elapsed time and measured throughput on identical
jobs. Compare contrast and motion under the same light. Data readback alone
cannot measure the hologram. No 4× or 6× optical result is certified.

## Calibrate a BD-R drive

A drive can write readable files and still produce a faint image. Use this
test to check contrast and find a spiral adjustment on one blank, unformatted
25 GB BD-R. It uses 8 GiB and ends near a radius of 39 mm. The remaining
space is outside the test. Use a new disc for the artwork.

1. Choose a starting preset. For CMCMAG BA5, use the example below. For
   unknown media such as VERBAT IMe, try `standard` as an unverified baseline.
   Other options are `verbatimHTL`, `verbatimMKM` and `ritekHTL`.
2. Run the first command to see the test layout. Run the second to make the
   ISO. Allow at least 8.25 GiB of free space on a volume with hard links.
   The tool verifies the file and prints its SHA-256 hash.
3. In the burn sheet, select the physical drive and a fixed speed.
   Choose the test ISO and confirm the drive and file. This consumes one
   blank disc. The CLI alone never writes to the drive.
4. Under one small white light, tilt and rotate the disc. Look for five
   solid rings, then three steps with 25%, 50% and 75% bright frames. These
   percentages describe the encoding. Actual brightness depends on the drive,
   disc and light.
5. Find the straightest group of spokes. Count its bars and select that number
   in the completed burn. Save only if you see a clear result.

```sh
npm run holodisc -- drive-test --stock cmcmagBA5 --plan
npm run holodisc -- drive-test --stock cmcmagBA5 --out test.iso
```

| Bars in the group | Spiral adjustment |
| --- | --- |
| 1 | −12° |
| 2 | −6° |
| 3 | −3° |
| 4 | 0° |
| 5 | +6° |

If all the rings look alike, check the light and try a different disc type
before another full burn. If the rings differ but no group looks straight,
leave the profile unsaved. A file check cannot confirm visible contrast.
This test does not measure parallax or verify the outer rim.

### Saved drive profiles

HoloDisc keeps a local database on each device. A matching burn uses the
saved preset and spiral adjustment. The drive vendor, model, firmware,
media ID and requested speed must all match. A drive can negotiate a
different speed. Check the reported speed when you compare results.

Choose **Use project settings** for a manual override or **Forget profile**
to remove the record. The project and exported ISO keep their own settings.
Profiles do not sync between computers. No reports or disc contents are
uploaded automatically.

## Straight edges

A 2× solid-pane test on an HL-DT-ST BP71N with firmware 1.03 and CMCMAG BA5
showed a repeatable bend at the outer corners. Fitting the opposite edges to
the spiral model gave an estimated −10° trim. The estimate applies to full
stereo burns on that combination when the project trim is zero and there is
no saved profile. Choose **Use project settings** to disable it. The estimate
has not yet been verified on a second physical disc. Media batches can differ.

## Analyze the test photo

Photograph the data side straight on. Include all five groups. Crop the image
to a square with the rim touching each edge. Use at least 640 pixels per side.
Import the photo after a successful drive test or run the local analyzer.

```sh
npm run holodisc -- analyze-photo --input disc.jpg
```

The CLI accepts JPEG, PNG and WebP. The result gives the straightest group,
the group setting (`trimDegrees`), the fitted correction (`fittedTrimDegrees`), contrast and a fit score. Confirm the group by eye
before saving. If glare hides a group or the score is ambiguous, retake the
photo. A photo cannot measure submicron slip. For a full-parallax ISO pass the
confirmed trim as `--shear` when generating the file. The app cannot change
an ISO after generation.

## Experimental BA5 images

This offline command writes a new ISO file. It cannot select a drive or start a
burn. Neither desktop app uses this encoder for normal burns. Use a local
filesystem that supports hard links. Allow 256 MiB of free space beyond the image
size. The command rereads the file and checks SHA-256 before publishing it.

```sh
npm run holodisc -- full-parallax --calibration --out controls.iso
```

The 512 MiB control image uses the fitted CMCMAG BA5 spiral. The first 32
sectors hold ISO metadata. Read the pattern from the data side. Nine sectors
span 36° each. Start at the index gap and move counterclockwise in 40° steps.
The following radii are in mm.

- 24.05–24.30 checks byte contrast. The targets after scrambling are 09, 9E,
  AA, 44 and 11 in hex, then 48T, 64T and 96T gratings and a noise reference.
- 24.30–24.65 tests 41 alignment corrections from −0.20 to +0.20 µm per turn
  in 0.01 µm steps. Count across the active sectors and skip the gaps.
- 24.65–25.05 tests 4.768 µm gratings at 0°, +15°, −15°, +30°, −30°, +45°,
  −45°, +60° and 90° from the local tangent toward the outer edge.
- 25.05–25.20 provides a second noise reference.

For a bench test, compare the two contrast controls and the noise floor.
Identify the correction that gives the narrowest bright diffraction peak.
Confirm the grating directions before trying a full image. If no correction
works or the controls are indistinguishable, stop. The example uses zero
correction for simulation only.

```sh
npm run holodisc -- full-parallax --input core/schema/fixtures/solid.json --slip-um-per-turn 0 --out full.iso
```

The full image occupies 12,219,392 sectors (23.31 GiB). Each 192 µm cell
contains 49 directional tiles. A separate depth buffer resolves each view from
−3° to +3° in 1° steps on each axis. The model assumes a 532 nm point source
at (60, 0, 530) mm and a viewing plane 530 mm above the disc. These settings apply to the generated image.

The encoder sets user bytes before scrambling. The drive controls parity,
sync and modulation. A matching file hash confirms file integrity only.
The angular tests use ideal tile intensities. Real brightness, interference,
alignment across the full disc and visible motion still need physical tests.
