# MatteKit

Edge refinement and foreground color decontamination for any mask, on the Apple GPU.

A segmentation mask tells you *where* the subject is. At soft edges (hair, fur, motion blur) the pixels
still mix the subject color with the old background, so a cutout placed on a new background shows a halo.
MatteKit estimates the true foreground color of every edge pixel and removes the background spill.
It works with any mask: Vision, a CoreML model, or one painted by hand.

- Swift Package, iOS 17+ and macOS 14+, Swift 6
- No third-party dependencies (Metal, Metal Performance Shaders, Core Image, Vision, Accelerate)
- `matte` command-line tool

## Usage

```swift
import MatteKit

let processor = try MatteProcessor()          // create once, reuse
let result = try await processor.refine(image: photo, mask: mask)
let png = try result.pngData()                // straight alpha, source color space
let cgImage = try result.cgImage()            // alpha format from the configuration

// No mask: Apple Vision finds the subject.
let cutout = try await processor.cutout(image: photo)

// Rough or low-resolution mask: snap it to image edges, shrink it a little, and keep the clean colors.
var configuration = MatteConfiguration.photo
configuration.maskRefinement = .guidedFilter()
configuration.edge = EdgeAdjustment(shift: -0.5, feather: 0.75)
configuration.outputsForeground = true
let tuned = try await processor.refine(image: photo, mask: roughMask, configuration: configuration)
```

```bash
swift build -c release
.build/release/matte photo.heic --mask mask.png -o cutout.png
.build/release/matte photo.heic -o cutout.png --subject person --mask-output mask.png
.build/release/matte photo.heic --mask rough.png -o cutout.png --guided-filter --edge-shift -0.5
```

The mask is read from its red channel as stored values (black = background, white = foreground).
It is scaled to the image size when the sizes differ. `result.mask` follows the same convention.

Any segmentation model can supply masks through the `MaskProvider` protocol:

```swift
struct MyModelMaskProvider: MaskProvider {
    func mask(for image: CIImage) async throws -> CIImage { /* run the model */ }
}
let result = try await processor.cutout(image: photo, provider: MyModelMaskProvider())
```

### Video

`VideoMatteSession` runs the same pipeline on a stream of frames. Create one per stream and call it from one
serial queue, such as the capture queue. After the first frame of a size it allocates no new textures or
pixel buffers.

```swift
let session = try VideoMatteSession(configuration: .video)   // large pass at 0.5, premultiplied, smoothing 0.6

func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard let frame = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }   // 32BGRA
    let cutout = try? session.process(image: frame, mask: personMask)             // 32BGRA, from a pool
}
```

The mask can be `OneComponent8`, `OneComponent16Half`, `OneComponent32Float` (for example a Vision person
mask) or `32BGRA` (red channel), at any size. Temporal smoothing mixes each mask with the previous one where
they differ by less than 0.1, fades out up to 0.3, and lets larger changes through at once, so moving edges
leave no ghost. Call `reset()` after a cut or a camera switch.

### Configuration

| Property | Default | Meaning |
|---|---|---|
| `largeBlurSize` | `.automatic` | Kernel of the large pass: 12 % of the short image side (131 px at 1080 px) |
| `smallBlurSize` | `7` | Kernel of the small pass |
| `largePassScale` | `1.0` | Resolution of the large pass (0.25–1.0); lower is faster |
| `maskRefinement` | `nil` | `.guidedFilter(radius:epsilon:)`: radius 3 % of the short side, epsilon 0.0001 |
| `edge` | `.none` | `EdgeAdjustment(shift:feather:inwardFeather:)` in pixels; leave it off for precise soft masks |
| `colorMaskExponent` | `1.0` | Mask exponent for color estimation only, 1 to 4. The output alpha stays the mask. |
| `outputsForeground` | `false` | Fill `result.foreground` with the decontaminated colors |
| `alphaFormat` | `.straight` | Alpha of `cgImage()` and of video frames; PNG output is always straight |
| `temporalSmoothing` | `0.0` | Share of the previous frame's mask that a video frame keeps, 0 to 0.95 (`.video`: 0.6) |

## Method

MatteKit implements two-pass Blur-Fusion foreground estimation in linear light:

> M. Forte and F. Pitié, *Approximate Fast Foreground Colour Estimation*, IEEE ICIP 2021.

Each pass estimates local mean foreground and background colors with box blurs that are weighted by
alpha, then corrects the foreground with the compositing residual. All math runs on `rgba16Float`
textures in linear Display P3, so sRGB and P3 sources keep their gamut.

The optional mask refinement is a color guided filter:

> K. He, J. Sun and X. Tang, *Guided Image Filtering*, ECCV 2010 / IEEE TPAMI 2013.

Above a short side of 1080 px, its statistics run at reduced resolution and the coefficients are
interpolated back (K. He and J. Sun, *Fast Guided Filter*, 2015).

The result stays between the eroded and dilated input mask, with the filter radius, so the filter
changes the mask only near its edges. Use it for coarse masks, such as the Vision foreground-subject
mask. On a detailed mask, such as the accurate Vision person mask, it can lower alpha where the
subject and background have similar colors near the edge.

`colorMaskExponent` takes colors from `mask^exponent` but keeps the mask as alpha. Above 1, soft
pixels take more color from the nearby subject. Use 2 when a mask is too opaque at the edge, which is
common for segmentation masks on hair against a bright sky. On a blurred low-resolution mask, which is
also too transparent in places, it can make colors slightly worse.

`edge.inwardFeather` fades the mask boundary toward the inside only: a 0.8 px antialias, a Gaussian
with sigma = width / 2, then the minimum of the two. The subject never grows. It hides the stepped,
blobby edges of segmentation masks and their halo, but it also fades true soft hair. `.automatic` uses
0.5 % of the long side, from 2 to 24 px.

`cutout` uses the provider's `recommendedConfiguration` when no configuration is given:

| Mask source | `colorMaskExponent` | `inwardFeather` |
|---|---|---|
| `VisionMaskProvider(target: .foregroundSubjects)` | 2 | `.automatic` |
| `VisionMaskProvider(target: .person(quality:))` | 2 | off |
| Your own provider, or `refine` with your own mask | 1 | off |

Measured on PPM-100 (100 portraits with true alpha): exponent 2 reduces the halo of Vision masks on
99 of 100 images, but darkens the edge of precise mattes on half of them. The inward feather reduces
the visible halo on all 100 images and blurs the strands of the detailed person mask, which is why
only the foreground-subject mask uses it.

Tests on your own photos (the photos stay outside the repository):

```bash
MATTEKIT_SAMPLE_PHOTOS=~/Pictures/a.jpg:~/Pictures/b.png swift test --filter SamplePhotoTests
```

## Measured results

From `swift test`, on synthetic scenes with known foreground, background and alpha (256 × 256, soft
disk with hair-like strands). The error is the alpha-weighted mean absolute error of the foreground color
where 0.05 < α < 0.95:

| Background | Raw image | MatteKit |
|---|---|---|
| Green screen | 0.182 | 0.052 |
| Smooth texture | 0.110 | 0.038 |

Guided filter on a mask with 1/8 resolution (mean absolute alpha error where 0.05 < α < 0.95):

| Background | Low-resolution mask | After guided filter |
|---|---|---|
| Green screen | 0.122 | 0.078 |
| Smooth texture | 0.122 | 0.084 |

The GPU foreground estimation, guided filter and edge shift match CPU reference implementations
(within 0.01, 0.01 and 0.005), borders included.

Color mask exponent on synthetic scenes (same error measure, 256 × 256):

| Mask | Exponent 1 | Exponent 2 |
|---|---|---|
| Too opaque (true alpha dilated by 2 px), green screen | 0.243 | 0.185 |
| Too opaque, smooth texture | 0.152 | 0.120 |
| Blurred 1/8-resolution mask, green screen | 0.055 | 0.059 |
| Blurred 1/8-resolution mask, smooth texture | 0.036 | 0.040 |

The inward feather matches its CPU reference within 0.01.

### Real portraits (PPM-100)

[PPM-100](https://github.com/ZHKKKe/PPM) has 100 portraits with hand-made alpha mattes (CC BY-NC-SA 4.0;
not included in this repository). Every method ran on copies with a short side of 1080 px. The dataset
has no true foreground colors, so the halo score is an estimate: for each soft pixel of the true alpha,
the color is projected between the local mean of the opaque pixels (0) and of the clear pixels (1).
0 means subject color, 1 means background color, and below about −0.1 the edge turns darker than the
subject. Scores are weighted by the alpha that is shown.

Median halo score, and in brackets the number of images darker than −0.1:

| Mask | Plain cutout | Inpainting baseline | Exponent 1 | Exponent 2 | Exponent 3 |
|---|---|---|---|---|---|
| Vision person mask | 0.55 | 0.31 | 0.28 | 0.19 (1) | 0.14 (3) |
| True alpha | 0.56 | 0.14 | −0.02 (26) | −0.10 (50) | −0.11 (52) |
| True alpha dilated by 2 px | 0.61 | 0.43 | 0.46 | 0.40 | 0.36 |
| Blurred 1/8-resolution alpha | 0.61 | 0.19 | 0.09 (11) | −0.03 (29) | −0.06 (34) |

The inpainting baseline is a common OpenCV approach: Telea inpainting of the background at 384 × 384,
then one Blur-Fusion pass (kernel 17) with the squared mask. With Vision masks, exponent 2 has less
halo than exponent 1 on 99 of 100 images and less than the baseline on 95. With true alpha, exponent 1
is already close to 0 and exponent 2 visibly darkens the edge on some images.

Inward feather on Vision masks (medians; edge band = 15 px around the true soft edge; visible halo is the
background-ward score times the shown alpha):

| Mask | Edge alpha error | Missing alpha | Visible halo, exponent 1 | Visible halo, exponent 2 |
|---|---|---|---|---|
| Vision person | 0.084 | 0.018 | 0.114 | 0.105 |
| Vision person, inward feather | 0.100 | 0.050 | 0.082 | 0.066 |
| Vision foreground subject | 0.123 | 0.018 | 0.140 | 0.123 |
| Vision foreground subject, inward feather | 0.133 | 0.044 | 0.116 | 0.092 |

The inward feather lowers the visible halo on all 100 images but removes true soft coverage, so the
edge alpha error rises on most of them.

### Speed

Apple M2 Pro, release build, warm, median of 20 runs, input already decoded. `refine` plus export to
`CGImage`:

| Image | Exponent 1 | Exponent 2 | Inpainting baseline (OpenCV, CPU) |
|---|---|---|---|
| 1080 × 1619 | 14 ms | 14 ms | 556 ms |
| 3024 × 4535 | 90 ms | 98 ms | 1,444 ms |
| 3238 × 4856 | 116 ms | 96 ms | 1,583 ms |

The exponent costs no measurable time; the differences above are run-to-run noise. Writing a PNG adds
about 50 ms at 1080 × 1619 and about 350 ms at 12–16 MP. The baseline spends about 516 ms in inpainting
at every size.

Reduced resolution, 3238 × 4856, foreground layer only. The difference is the 99th percentile over soft
pixels, alpha-weighted, against full resolution, in 8-bit levels:

| Setting | Time | Difference |
|---|---|---|
| Full resolution | 40 ms | — |
| `largePassScale = 0.5` | 31 ms | 1.2 |
| `largePassScale = 0.25` | 28 ms | 1.0 |
| Whole pipeline at short side 1080, scaled up | 17 ms | 26 |
| Whole pipeline at short side 512, scaled up | 14 ms | 38 |

Keep the mask and the small pass at full resolution and reduce only the large pass. Shrinking the whole
pipeline blurs the colors of fine strands.

A Vision foreground mask takes about 22 ms after a first call of about 170 ms. Creating a
`MatteProcessor` compiles the shaders once (about 40 ms).

## Demo app

`Examples/MatteDemo` is an iOS app (iPhone and iPad, iOS 17+) that runs MatteKit on your own photos. It
uses the package from this folder, so it always builds the working copy.

- Pick a photo and a mask source: Vision subject, Vision person, or your own mask image from Photos or Files.
- Compare the plain cutout (original pixels with the final mask as alpha) and the MatteKit cutout with a
  split slider. Pinch to zoom up to 32× and drag to pan; double tap resets.
- Change the background (checkerboard, white, black, dark green, magenta, custom) and show the final mask.
- Change every setting; the photo is processed again after a short pause, without running Vision again.
  Each mask source starts from its recommended configuration.
- The metrics bar shows the image size, the mask time, the refine and export time, and the peak memory.
- The benchmark runs 3 warm-up and 20 measured runs for exponent 1 and 2 at large-pass scale 1.0, 0.5 and
  0.25, with an optional maximum image side. "Copy results" copies a text table.
- Save the PNG cutout to Photos, or share it.
- The Live tab refines the camera image with a Vision person mask (balanced quality) and
  `VideoMatteSession`, in the same split view. It shows the median and p95 time of the mask and of the
  refine over the last 60 frames. Switch between the back and front cameras; the settings include
  the temporal smoothing.

Open `Examples/MatteDemo/MatteDemo.xcodeproj`, then set your team and a bundle identifier of your own
before you run it on a device. Vision does not run in the Simulator; use your own mask there. The Live tab
needs a camera, so it runs on a device only.
The app bundles no sample photos.

## Status

Version 0.3 (in progress): demo app for photos, `VideoMatteSession` with temporal smoothing, and a live
camera view. Version 0.2: photo refinement with your mask or a Vision mask, guided-filter mask refinement,
edge controls, color mask exponent, inward feather, and settings per mask source.

## License

MIT. See [LICENSE](LICENSE).
