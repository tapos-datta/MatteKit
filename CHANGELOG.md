# Changelog

## 0.2.0 — Unreleased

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

## 0.1.0 — Unreleased

- Two-pass Blur-Fusion foreground color estimation on Metal, in linear Display P3.
- `MatteProcessor` actor with `CIImage` and `CGImage` input; `UIImage` input on iOS.
- `MatteResult` with `cgImage()` (straight or premultiplied alpha) and `pngData()`.
- Reduced-resolution large pass (`largePassScale`).
- `matte` command-line tool.
