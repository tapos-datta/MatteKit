# Changelog

## 0.4.0 — 2026-12-11

- New default edge colors, `ColorEstimation.consistent(protectsSubject:)`: an edge color changes only where
  the photo shows background in it. Masks that are too thin or unsure no longer turn edges dark red or fill
  dark subject parts with nearby colors.
- Edge tint, `MatteConfiguration.edgeTint` (default 0.5; 1 for Vision masks): the edge takes the hue of the
  subject next to it and keeps its brightness, where the photo shows a mix with the background. CLI
  `--edge-tint`, MatteDemo slider. On PPM-100 with Vision masks, the `matte` command changes visibly fewer
  subject edge pixels than 0.3 (person 4.9 % against 5.5 %, foreground subject 2.6 % against 12.5 %, medians)
  and leaves less halo with the person mask (0.163 against 0.207).
- The output alpha keeps the input mask. `edge.inwardFeather` now affects colors only, and the Vision
  foreground-subject mask no longer uses it. Only the guided filter, `edge.shift`, `edge.feather` and video
  smoothing change the alpha.
- A hard 0/1 mask gets a 0.8 px antialias at its steps. Graded masks, including masks with a 1 px
  antialiased edge, stay exactly as given.
- Masks with transparency are read from their alpha: cutout PNGs and alpha-only images no longer give an
  empty cutout. `MatteConfiguration.maskChannel` (`.automatic`, `.red`, `.alpha`) can choose the channel.
- A mask's color space no longer changes its values: a linear gray mask of 0.5 gave alpha 0.74.
- The image's own alpha is ignored, as documented; half-transparent pixels kept only part of their color.
- One `MatteProcessor` runs one refinement on the GPU at a time, so concurrent calls no longer add up their
  memory. On iOS a refinement estimates its memory first and throws `MatteError.insufficientMemory` instead
  of risking the app; pooled textures that it reuses count as free. A failed texture allocation throws it too.
- `MatteError` has readable descriptions (`LocalizedError`) and new cases `insufficientMemory(required:available:)`
  and `gpuNotPermitted` (GPU work in the background on iOS). A switch over `MatteError` needs the new cases.
- Cancellation: a cancelled task throws `CancellationError` from `refine`, `cutout` and `VisionMaskProvider`.
- `VideoMatteSession`: a frame is validated before the session changes, so a bad frame keeps the previous mask;
  output buffers drop the attachments of earlier frames; `purgeCaches()` also releases the frame textures and
  the pixel buffer pool. One-component masks skip the alpha search on each frame.
- README: install with `.upToNextMinor(from: "0.4.0")`.
- `MatteConfiguration.colorEstimation`; `.blurFusion` keeps the 0.3 method. `largeBlurSize`,
  `smallBlurSize`, `largePassScale` and `colorMaskExponent` apply to `.blurFusion` only.
- CLI: `--colors consistent|consistent-photo|blur-fusion`.
- MatteDemo: color method picker; the benchmark times both consistent methods and Blur-Fusion. Its memory
  check allows 90 bytes per pixel for the first run and 35 for later runs (was 85 and 25).
- The texture pool keeps, per size, only as many textures as the last refinement used.

## 0.3.0 — not released separately

- `Examples/MatteDemo`: iOS demo app for photos, with Vision or own masks, a split comparison with zoom,
  background choices, every setting, a metrics bar (times and peak memory), a benchmark sheet, and PNG
  export.
- `VideoMatteSession`: the same pipeline for video frames (`CVPixelBuffer` in and out), with no new textures
  or pixel buffers after the first frame. `MatteConfiguration.temporalSmoothing` and `.video`.
- Masks from `32BGRA` pixel buffers are read by their red channel.
- MatteDemo: Live tab with the camera, a Vision person mask, and frame times.
- Lower memory for large photos: `cgImage()` and `pngData()` render in bands of 256 rows, and the texture
  pool keeps only the sizes of the last refine. A 24.5 MP refine peaks at 2.5 GB instead of 3.1 GB.

## 0.2.0 — not released separately

- `MaskProvider` protocol and `VisionMaskProvider` (foreground subjects or people); `MatteProcessor.cutout`.
- Optional color guided filter for rough or low-resolution masks (`MaskRefinement.guidedFilter`).
  Its result is limited to the eroded and dilated input mask, so it changes only the edge band.
- Optional edge shift and feather (`EdgeAdjustment`).
- `MatteConfiguration.colorMaskExponent`: colors from `mask^exponent`, alpha unchanged. CLI `--color-exponent`.
- `EdgeAdjustment.inwardFeather` (`FeatherWidth`): fade the boundary inward only. CLI `--inward-feather`.
- `MaskProvider.recommendedConfiguration`; `cutout` uses it when no configuration is given. Vision masks
  use exponent 2, and the foreground-subject mask also uses the automatic inward feather.
- `MatteResult.foreground` (opt-in) and `MatteResult.mask`, which is now the final mask.
- New errors: `noForegroundFound`, `segmentationFailed`, `unsupportedPixelFormat`.
- CLI: `--mask` is optional; new `--subject`, `--guided-filter`, `--guided-radius`, `--guided-epsilon`,
  `--edge-shift`, `--feather`, `--foreground-output`, `--mask-output`.
- Tests: Vision tests skip on the iOS Simulator; opt-in real-photo tests through `MATTEKIT_SAMPLE_PHOTOS`.

## 0.1.0 — not released separately

- Two-pass Blur-Fusion foreground color estimation on Metal, in linear Display P3.
- `MatteProcessor` actor with `CIImage` and `CGImage` input; `UIImage` input on iOS.
- `MatteResult` with `cgImage()` (straight or premultiplied alpha) and `pngData()`.
- Reduced-resolution large pass (`largePassScale`).
- `matte` command-line tool.
