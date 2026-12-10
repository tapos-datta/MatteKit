# Changelog

## 0.3.0 — 2026-12-10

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
