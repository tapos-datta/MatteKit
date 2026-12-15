# MatteKit

Edge refinement and foreground color decontamination for any mask, on the Apple GPU.

A segmentation mask tells you *where* the subject is. At soft edges (hair, fur, motion blur) the pixels
still mix the subject color with the old background, so a cutout placed on a new background shows a halo.
MatteKit estimates the true foreground color of every edge pixel and removes the background spill.
It works with any mask: Vision, a CoreML model, or one painted by hand.

- Swift Package, iOS 17+ and macOS 14+, Swift 6
- No third-party dependencies (Metal, Metal Performance Shaders, Core Image, Vision, Accelerate)
- `matte` command-line tool

![Close-ups of hair and fur: Vision only shows a fringe of the old sky or grass, Vision + MatteKit shows the subject's own color](Docs/images/hero.jpg)

*Same Vision mask, same alpha. Left of each pair: the cutout from Vision alone. Right: after MatteKit. More in
[Examples](#examples).*

**Try it in your browser:** the [live demo](https://tapos-datta.github.io/mattekit-web/) runs
[MatteKit Web](https://github.com/tapos-datta/mattekit-web), a WebGPU port of this package. It needs a browser
with WebGPU, and your photos stay on your device.

## Installation

Add the package in Xcode (File > Add Package Dependencies) with the URL
`https://github.com/tapos-datta/MatteKit.git`, or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/tapos-datta/MatteKit.git", .upToNextMinor(from: "0.4.0")),
],
targets: [
    .target(name: "MyApp", dependencies: ["MatteKit"]),
]
```

Before 1.0, a minor version can change the output, as 0.4 did with new edge colors. `.upToNextMinor` takes
bug fixes only; move to the next minor version on purpose.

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

The mask is read as stored values (black or transparent = background, white or opaque = foreground): from
its alpha channel when it has transparency, such as a cutout PNG or an alpha-only image, otherwise from its red
channel, such as a gray mask file or a Vision mask. `configuration.maskChannel` can choose the channel. The
mask's color space does not change its values: a linear gray 0.5 stays 0.5. It is scaled to the image size
when the sizes differ. `result.mask` follows the same convention. The image's own alpha is ignored.

One `MatteProcessor` runs one refinement on the GPU at a time; concurrent calls wait in order, so their
memory never adds up. On iOS a refinement first estimates the memory it needs and throws
`MatteError.insufficientMemory` instead of starting when the app has too little. Errors have readable
descriptions, and a cancelled task throws `CancellationError`.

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
| `colorEstimation` | `.consistent()` | Edge color method; see [Method](#method). `.consistent(protectsSubject: false)` removes more halo; `.blurFusion` is the 0.3 method |
| `edgeTint` | `0.5` | Strength of the [edge tint](#edge-tint), 0 to 1; Vision masks use 1 |
| `largeBlurSize` | `.automatic` | Blur-Fusion only: kernel of the large pass, 12 % of the short image side (131 px at 1080 px) |
| `smallBlurSize` | `7` | Blur-Fusion only: kernel of the small pass |
| `largePassScale` | `1.0` | Blur-Fusion only: resolution of the large pass (0.25–1.0); lower is faster |
| `maskRefinement` | `nil` | `.guidedFilter(radius:epsilon:)`: radius 3 % of the short side, epsilon 0.0001 |
| `edge` | `.none` | `EdgeAdjustment(shift:feather:inwardFeather:)` in pixels; leave it off for precise soft masks. `inwardFeather` affects colors only |
| `colorMaskExponent` | `1.0` | Blur-Fusion only: mask exponent for color estimation, 1 to 4. The output alpha stays the mask. |
| `outputsForeground` | `false` | Fill `result.foreground` with the decontaminated colors |
| `alphaFormat` | `.straight` | Alpha of `cgImage()` and of video frames; PNG output is always straight |
| `temporalSmoothing` | `0.0` | Share of the previous frame's mask that a video frame keeps, 0 to 0.95 (`.video`: 0.6) |

## Examples

Each photo is cut out with its Vision mask by the `matte` command with default settings, and shown over a
new plain color. "Vision only" is the photo multiplied by the same mask: the same alpha, the original edge
colors. The close-ups are where the two differ most.

![Loose hair against sky, Vision person mask](Docs/images/example-hair-sky.jpg)

![Dog on grass, Vision foreground mask](Docs/images/example-dog-grass.jpg)

![Cat on grass, Vision foreground mask](Docs/images/example-cat-grass.jpg)

![Long hair against a wall, Vision person mask](Docs/images/example-hair-wall.jpg)

### Limits

MatteKit changes colors, never the mask. Where the mask itself is wrong, the error stays visible, and the
edge tint can make it stand out:

![Two mask errors: wall inside the person mask gets the skin hue; grass blades inside the dog mask give streaks](Docs/images/limits.jpg)

- **Background inside the mask.** The Vision person mask includes a shadowed piece of wall next to the arm.
  The edge tint takes it for a blend of skin and wall and gives it the skin hue.
- **Thin objects in front of the subject.** Grass blades lie over the paw, and the mask cuts through them.
  The tint smears them into streaks.

Set `edgeTint` lower, or improve the mask (for example with the guided filter), when such errors matter.

Photo credits: [Docs/images/CREDITS.md](Docs/images/CREDITS.md). All four photos are CC0.

## Method

All math runs on `rgba16Float` textures in linear Display P3, so sRGB and P3 sources keep their gamut.

The output alpha is the input mask. Only the edits that you ask for change it: the guided filter, `edge.shift`,
`edge.feather` and, for video, temporal smoothing. One exception: a hard 0/1 mask, such as one from a drawing
tool or a thresholded model, gets a 0.8 px antialias at its steps, so it blends with a new background. The
decision is made for the whole mask: when fewer than 5 % of the pixels next to its steps are graded, the mask
is hard; above 15 % it is graded and stays exactly as given. Vision masks, mattes with fine strands and masks
with a 1 px antialiased edge are graded.

### Consistent colors (default)

An edge pixel is a mix `I = a·F + (1 − a)·B` of a subject color and a background color. A mask only says
where the subject is, and segmentation masks are often too thin, too wide or unsure at the edge. A method
that takes `a` from the mask removes background that is not there wherever the mask is too low: edges turn
dark or take the color of nearby subject parts. So MatteKit asks the photo:

1. Sure subject and sure background: pixels whose 5 × 5 window is at least 0.98, or at most 0.02, opaque.
   The sure subject keeps its photo color.
2. A pull-push fill (S. Gortler, R. Grzeszczuk, R. Szeliski and M. Cohen, *The Lumigraph*, SIGGRAPH 1996)
   spreads both outward, so every pixel gets the nearest real subject color `S` and background color `B`.
3. The position of `I` on the line from `B` to `S` gives the subject share `a` that the photo shows. With
   `protectsSubject` (the default), `a` is never below the mask where the mask is soft.
4. A pixel far from that line is no mix of `S` and `B`, for example a dark shirt next to bright skin and a
   bright wall: it keeps its photo color. This trust is smoothed over 5 × 5 pixels.
5. `F = S + a·(I − a·S − (1 − a)·B)`, the Blur-Fusion correction with the photo's `a`. The step from `I` to
   `F` is scaled back as a whole to stay inside the color range, so the hue never shifts by clipping.

### Edge tint

Consistent colors change a pixel only where they can measure the mix. Background hue stays where they
cannot: in blends that a too-wide mask calls opaque, and in pixels with unclear colors. The edge tint runs
after the color method and gives the edge the hue of the subject next to it:

1. The core is the surely-opaque mask (at least 0.98) eroded by 4 px at a short side of 1080 px, scaled with
   the image size (2 to 16 px). The same pull-push fill spreads the core colors outward, and the clear
   background colors inward.
2. A pixel is tinted only if the photo shows it as a mix of the core color and the clear background color,
   the same test as in step 4 above. A dark shirt next to skin keeps its color.
3. The tinted color has the hue of the nearest core color and the brightness of the pixel, but never more
   than the brightest core pixel nearby: a blend with a light background must not glow. A darker pixel keeps
   its brightness, because lifting it would paint dark subject parts in the core color.
4. The tint rises from 0 inside the core to `edgeTint` at the core boundary and beyond.

The alpha does not change, so background that a too-wide mask shows as opaque stays visible; only a
better mask, for example with the guided filter, removes it.

### Blur-Fusion (`.blurFusion`)

The method of MatteKit 0.3, two-pass Blur-Fusion driven by the mask alpha:

> M. Forte and F. Pitié, *Approximate Fast Foreground Colour Estimation*, IEEE ICIP 2021.

Each pass estimates local mean foreground and background colors with box blurs that are weighted by
alpha, then corrects the foreground with the compositing residual.

### Mask preparation

The optional mask refinement is a color guided filter:

> K. He, J. Sun and X. Tang, *Guided Image Filtering*, ECCV 2010 / IEEE TPAMI 2013.

Above a short side of 1080 px, its statistics run at reduced resolution and the coefficients are
interpolated back (K. He and J. Sun, *Fast Guided Filter*, 2015).

The result stays between the eroded and dilated input mask, with the filter radius, so the filter
changes the mask only near its edges. Use it for coarse masks, such as the Vision foreground-subject
mask. On a detailed mask, such as the accurate Vision person mask, it can lower alpha where the
subject and background have similar colors near the edge.

With `.blurFusion`, `colorMaskExponent` takes colors from `mask^exponent` but keeps the mask as alpha. Above 1, soft
pixels take more color from the nearby subject. Use 2 when a mask is too opaque at the edge, which is
common for segmentation masks on hair against a bright sky. On a blurred low-resolution mask, which is
also too transparent in places, it can make colors slightly worse.

`edge.inwardFeather` fades the mask boundary toward the inside, for the color stages only: a 0.8 px
antialias, a Gaussian with sigma = width / 2, then the minimum of the two. The color estimation and the edge
tint treat the faded band as unsure; the output alpha keeps the mask. `.automatic` uses 0.5 % of the long
side, from 2 to 24 px. It is off by default: on PPM-100 with the Vision foreground mask it more than doubled
the changed subject edge pixels (2.6 % → 6.3 %) for a small halo gain (0.233 → 0.224).

`cutout` uses the provider's `recommendedConfiguration` when no configuration is given:

| Mask source | `edgeTint` | `colorMaskExponent` (Blur-Fusion only) |
|---|---|---|
| `VisionMaskProvider` (foreground subjects or person) | 1 | 2 |
| Your own provider, or `refine` with your own mask | 0.5 | 1 |

With a Vision mask MatteKit makes the whole edge, so it removes background hue at full strength. With your own
mask it is more careful, because your mask may already be precise. With Blur-Fusion, exponent 2 reduces the
halo of Vision masks on 99 of 100 images, but darkens the edge of precise mattes on half of them.

Tests on your own photos (the photos stay outside the repository):

```bash
MATTEKIT_SAMPLE_PHOTOS=~/Pictures/a.jpg:~/Pictures/b.png swift test --filter SamplePhotoTests
```

## Measured results

### Consistent colors against Blur-Fusion

True foreground colors: the 10 images GT01, 04, 07, 10, 13, 16, 19, 22, 25 and 26 of the alphamatting.com
training set (C. Rhemann et al., *A Perceptually Motivated Online Benchmark for Image Matting*, CVPR 2009;
not included in this repository), with their true foreground composited over 4 new backgrounds (40
images, short side 800 px). Each method gets the same mask. Values: mean color error against the true
foreground where the mask shows the edge, and in brackets the share of those pixels with a clearly visible
wrong color (alpha × largest channel error above 0.1):

| Mask | Plain cutout | Blur-Fusion, exp 1 | Blur-Fusion, exp 2 | Consistent | Consistent, photo only | Consistent + edge tint 0.5 |
|---|---|---|---|---|---|---|
| True alpha | 0.112 (51 %) | 0.041 (12 %) | 0.049 (16 %) | **0.031** (4.9 %) | 0.036 (7.0 %) | **0.031 (3.6 %)** |
| Too opaque (dilated 3 px) | 0.156 (74 %) | 0.148 (71 %) | 0.141 (68 %) | 0.119 (65 %) | **0.095** (58 %) | 0.102 (**58 %**) |
| Too thin (eroded 3 px) | 0.028 (8.7 %) | 0.055 (17 %) | 0.066 (24 %) | **0.018** (2.5 %) | 0.020 (3.2 %) | **0.018 (2.0 %)** |
| Blurred 1/8-resolution | 0.066 (33 %) | 0.066 (35 %) | 0.073 (41 %) | 0.033 (11 %) | **0.028** (7.4 %) | 0.031 (**7.1 %**) |
| Hard (threshold 0.5) | 0.096 (64 %) | 0.096 (64 %) | 0.096 (64 %) | 0.056 (43 %) | 0.056 (43 %) | **0.054 (38 %)** |

These values come from a reference implementation; the GPU output matches it within 0.006 (alpha-weighted
mean) on sample photos. The reference does not antialias the hard mask, which MatteKit now does.

Real masks: the 100 PPM-100 portraits (see below), cut out by the `matte` command with its Vision
masks and default settings, short side 1080 px. Where the true alpha is 1 the true foreground is the photo
color, so a visible change there is damage. Values: share of those edge pixels whose color changes visibly
(median, 90th percentile); visible halo (median of the halo score in the true soft band, weighted by the
alpha that is shown; 0 = subject color, 1 = background color); and the mean alpha error at the edge:

| Mask | Version | Damage | Visible halo | Edge alpha error |
|---|---|---|---|---|
| Vision person | Plain cutout | 0 %, 0 % | 0.379 | 0.210 |
| Vision person | 0.3 (Blur-Fusion) | 5.5 %, 17 % | 0.207 | 0.210 |
| Vision person | **0.4** | **4.9 %, 15 %** | **0.163** | 0.210 |
| Vision foreground | Plain cutout | 0 %, 0 % | 0.419 | 0.234 |
| Vision foreground | 0.3 (Blur-Fusion, inward feather) | 12.5 %, 26 % | **0.200** | **0.197** |
| Vision foreground | **0.4** | **2.6 %, 7.2 %** | 0.233 | 0.234 |

With the person mask, 0.4 has less halo than 0.3 on 70 of 100 portraits. With the foreground mask it
changes less subject on 94 of 100, but leaves more visible halo: that mask is often a few pixels too wide,
and 0.3 hid part of it by fading the alpha inward. 0.4 keeps the Vision mask as alpha, as its equal edge
alpha error shows. Without the edge tint, 0.4 damages 2.2 % (person) but leaves a halo of 0.221.

From `swift test`, on synthetic scenes with known foreground, background and alpha (256 × 256, soft
disk with hair-like strands). The error is the alpha-weighted mean absolute error of the foreground color
where 0.05 < α < 0.95:

| Background | Raw image | Blur-Fusion | Consistent |
|---|---|---|---|
| Green screen | 0.182 | 0.052 | 0.029 |
| Smooth texture | 0.110 | 0.038 | 0.029 |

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

The inward feather, the edge tint and the hard-step antialias match their CPU references within 0.01.

### Blur-Fusion details

The following measurements describe `.blurFusion` and its options.

#### Real portraits (PPM-100)

[PPM-100](https://github.com/ZHKKKe/PPM) has 100 portraits with hand-made alpha mattes (CC BY-NC-SA 4.0;
not included in this repository). Every method ran on copies with a short side of 1080 px. The dataset
has no true foreground colors, so the halo score is an estimate: for each soft pixel of the true alpha,
the color is projected between the local mean of the opaque pixels (0) and of the clear pixels (1).
0 means subject color, 1 means background color, and below about −0.1 the edge turns darker than the
subject. Scores are weighted by the alpha that is shown.

Median halo score, and in brackets the number of images darker than −0.1:

| Mask | Plain cutout | Exponent 1 | Exponent 2 | Exponent 3 |
|---|---|---|---|---|
| Vision person mask | 0.55 | 0.28 | 0.19 (1) | 0.14 (3) |
| True alpha | 0.56 | −0.02 (26) | −0.10 (50) | −0.11 (52) |
| True alpha dilated by 2 px | 0.61 | 0.46 | 0.40 | 0.36 |
| Blurred 1/8-resolution alpha | 0.61 | 0.09 (11) | −0.03 (29) | −0.06 (34) |

With Vision masks, exponent 2 has less halo than exponent 1 on 99 of 100 images. With true alpha,
exponent 1 is already close to 0 and exponent 2 visibly darkens the edge on some images.

In 0.3 the inward feather also faded the output alpha: it lowered the visible halo on all 100 images, but
removed true soft coverage. Since 0.4 it affects colors only.

#### Speed

Consistent colors take about as long as Blur-Fusion: the `matte` command at 3024 × 4032 (decode, refine,
PNG) took 432 ms against 450 ms, and at 1920 × 1080 140 ms against 136 ms (Apple M2 Pro, median). The edge
tint adds about 18 ms at 3024 × 4032: `refine` plus `cgImage()` took 93 ms with it and 76 ms without it
(Blur-Fusion: 88 ms).

Blur-Fusion, Apple M2 Pro, release build, warm, median of 20 runs, input already decoded. `refine` plus
export to `CGImage`:

| Image | Exponent 1 | Exponent 2 |
|---|---|---|
| 1080 × 1619 | 14 ms | 14 ms |
| 3024 × 4535 | 90 ms | 98 ms |
| 3238 × 4856 | 116 ms | 96 ms |

The exponent costs no measurable time; the differences above are run-to-run noise. Writing a PNG adds
about 50 ms at 1080 × 1619 and about 350 ms at 12–16 MP.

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
- Change every setting, including the color method and the edge tint; the photo is processed again after a
  short pause, without running Vision again.
  Each mask source starts from its recommended configuration.
- The metrics bar shows the image size, the mask time, the refine and export time, and the peak memory.
- The benchmark runs 3 warm-up and 20 measured runs for both consistent methods and for Blur-Fusion with
  exponent 1 and 2 at large-pass scale 1.0, 0.5 and 0.25, with an optional maximum image side. "Copy
  results" copies a text table.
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

Version 0.4.0, the first public release: consistent edge colors and the edge tint as the default; the
output alpha keeps the input mask. Version 0.3.0: demo app for photos, `VideoMatteSession` with temporal smoothing, and a live
camera view. Version 0.2: photo refinement with your mask or a Vision mask, guided-filter mask refinement,
edge controls, color mask exponent, inward feather, and settings per mask source.

## License

MIT. See [LICENSE](LICENSE).
