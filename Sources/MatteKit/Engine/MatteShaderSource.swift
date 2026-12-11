/// Metal source of the MatteKit kernels.
///
/// The source lives in Swift, not in a `.metal` resource, so the package needs no resource bundle and no
/// build-tool plugin. A command-line binary that SwiftPM builds looks for its resource bundle next to the
/// executable and stops with a fatal error when the bundle is missing, for example after the binary is copied
/// to `/usr/local/bin`. A build-tool plugin would make Xcode ask every client to trust it. The cost is one
/// runtime compile when the engine is created.
enum MatteShaderSource {
    static let code = #"""
#include <metal_stdlib>
using namespace metal;

// All colors are linear Display P3. The first kernels estimate Blur-Fusion foreground colors.
// Weighted textures pack a weighted color with its weight in alpha, so one 4-channel box blur gives
// both the blurred color and the blurred weight that normalizes it.

constant float kEpsilon = 1e-5f;

// When true, fuseAndComposite also writes the decontaminated foreground with alpha 1.
constant bool writesForeground [[function_constant(0)]];

// Alpha that drives color estimation: the mask raised to `exponent`. Exponent 1 skips pow, so the default
// output stays bit-identical; fast-math pow is exp2(log2(x)·y) and is not exact for y = 1.
static float colorAlpha(float maskValue, float exponent) {
    float alpha = saturate(maskValue);
    return exponent == 1.0f ? alpha : powr(alpha, exponent);
}

struct ForegroundEstimate {
    float3 foreground;
    float3 meanBackground;
};

static ForegroundEstimate estimateForeground(float3 color,
                                             float alpha,
                                             float4 blurredForeground,
                                             float4 blurredBackground) {
    float3 meanForeground = blurredForeground.rgb / (blurredForeground.a + kEpsilon);
    float3 meanBackground = blurredBackground.rgb / (blurredBackground.a + kEpsilon);
    float3 residual = color - alpha * meanForeground - (1.0f - alpha) * meanBackground;
    ForegroundEstimate estimate;
    estimate.foreground = saturate(meanForeground + alpha * residual);
    estimate.meanBackground = meanBackground;
    return estimate;
}

// First pass input: F = B = I.
kernel void packInitial(texture2d<float, access::read> image [[texture(0)]],
                        texture2d<float, access::read> mask [[texture(1)]],
                        texture2d<float, access::write> weightedForeground [[texture(2)]],
                        texture2d<float, access::write> weightedBackground [[texture(3)]],
                        constant float &exponent [[buffer(0)]],
                        uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    float3 color = image.read(position).rgb;
    float alpha = colorAlpha(mask.read(position).r, exponent);
    weightedForeground.write(float4(color * alpha, alpha), position);
    weightedBackground.write(float4(color * (1.0f - alpha), 1.0f - alpha), position);
}

// Finishes the first pass and packs the input of the second pass: F = F', B = B̄.
kernel void fuseAndPack(texture2d<float, access::read> image [[texture(0)]],
                        texture2d<float, access::read> mask [[texture(1)]],
                        texture2d<float, access::read> blurredForeground [[texture(2)]],
                        texture2d<float, access::read> blurredBackground [[texture(3)]],
                        texture2d<float, access::write> weightedForeground [[texture(4)]],
                        texture2d<float, access::write> weightedBackground [[texture(5)]],
                        constant float &exponent [[buffer(0)]],
                        uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    float3 color = image.read(position).rgb;
    float alpha = colorAlpha(mask.read(position).r, exponent);
    ForegroundEstimate estimate = estimateForeground(color,
                                                     alpha,
                                                     blurredForeground.read(position),
                                                     blurredBackground.read(position));
    weightedForeground.write(float4(estimate.foreground * alpha, alpha), position);
    weightedBackground.write(float4(estimate.meanBackground * (1.0f - alpha), 1.0f - alpha), position);
}

// Finishes the second pass and writes the premultiplied cutout that Core Image expects. Colors come from the
// exponent alpha of the color mask; the cutout takes its alpha from `alpha`.
kernel void fuseAndComposite(texture2d<float, access::read> image [[texture(0)]],
                             texture2d<float, access::read> mask [[texture(1)]],
                             texture2d<float, access::read> blurredForeground [[texture(2)]],
                             texture2d<float, access::read> blurredBackground [[texture(3)]],
                             texture2d<float, access::write> output [[texture(4)]],
                             texture2d<float, access::read> alphaMask [[texture(5)]],
                             texture2d<float, access::write> foreground [[texture(6), function_constant(writesForeground)]],
                             constant float &exponent [[buffer(0)]],
                             uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    float3 color = image.read(position).rgb;
    float alpha = saturate(alphaMask.read(position).r);
    ForegroundEstimate estimate = estimateForeground(color,
                                                     colorAlpha(saturate(mask.read(position).r), exponent),
                                                     blurredForeground.read(position),
                                                     blurredBackground.read(position));
    output.write(float4(estimate.foreground * alpha, alpha), position);
    if (writesForeground) {
        foreground.write(float4(estimate.foreground, 1.0f), position);
    }
}

// MARK: - Guided filter (He, Sun and Tang, "Guided Image Filtering")
// Statistics are box-filtered with zero padding. The ones channel in statistics3 gives the number of pixels
// inside each window, so every mean divides by its own count and the padding cancels.

kernel void guidedStatistics(texture2d<float, access::read> image [[texture(0)]],
                             texture2d<float, access::read> mask [[texture(1)]],
                             texture2d<float, access::write> statistics0 [[texture(2)]],
                             texture2d<float, access::write> statistics1 [[texture(3)]],
                             texture2d<float, access::write> statistics2 [[texture(4)]],
                             texture2d<float, access::write> statistics3 [[texture(5)]],
                             uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    float3 color = image.read(position).rgb;
    float maskValue = saturate(mask.read(position).r);
    statistics0.write(float4(color, maskValue), position);
    statistics1.write(float4(color.r * color.r, color.r * color.g, color.r * color.b, color.g * color.g), position);
    statistics2.write(float4(color.g * color.b, color.b * color.b, color.r * maskValue, color.g * maskValue), position);
    statistics3.write(float4(color.b * maskValue, 1.0f, 0.0f, 0.0f), position);
}

// Solves (Σ + εI) a = cov(I, p) for each window and writes (a, b) with b = mean(p) − a · mean(I).
kernel void guidedCoefficients(texture2d<float, access::read> blurred0 [[texture(0)]],
                               texture2d<float, access::read> blurred1 [[texture(1)]],
                               texture2d<float, access::read> blurred2 [[texture(2)]],
                               texture2d<float, access::read> blurred3 [[texture(3)]],
                               texture2d<float, access::write> coefficients [[texture(4)]],
                               constant float &epsilon [[buffer(0)]],
                               uint2 position [[thread_position_in_grid]]) {
    if (position.x >= coefficients.get_width() || position.y >= coefficients.get_height()) {
        return;
    }
    float4 sums0 = blurred0.read(position);
    float4 sums1 = blurred1.read(position);
    float4 sums2 = blurred2.read(position);
    float4 sums3 = blurred3.read(position);
    float count = max(sums3.y, 1e-12f);

    float3 meanColor = sums0.rgb / count;
    float meanMask = sums0.a / count;
    float varianceRedRed = sums1.x / count - meanColor.r * meanColor.r + epsilon;
    float varianceRedGreen = sums1.y / count - meanColor.r * meanColor.g;
    float varianceRedBlue = sums1.z / count - meanColor.r * meanColor.b;
    float varianceGreenGreen = sums1.w / count - meanColor.g * meanColor.g + epsilon;
    float varianceGreenBlue = sums2.x / count - meanColor.g * meanColor.b;
    float varianceBlueBlue = sums2.y / count - meanColor.b * meanColor.b + epsilon;
    float3 covariance = float3(sums2.z, sums2.w, sums3.x) / count - meanColor * meanMask;

    // Inverse of the symmetric 3x3 matrix through its adjugate.
    float inverse00 = varianceGreenGreen * varianceBlueBlue - varianceGreenBlue * varianceGreenBlue;
    float inverse01 = varianceRedBlue * varianceGreenBlue - varianceRedGreen * varianceBlueBlue;
    float inverse02 = varianceRedGreen * varianceGreenBlue - varianceRedBlue * varianceGreenGreen;
    float inverse11 = varianceRedRed * varianceBlueBlue - varianceRedBlue * varianceRedBlue;
    float inverse12 = varianceRedBlue * varianceRedGreen - varianceRedRed * varianceGreenBlue;
    float inverse22 = varianceRedRed * varianceGreenGreen - varianceRedGreen * varianceRedGreen;
    float determinant = varianceRedRed * inverse00 + varianceRedGreen * inverse01 + varianceRedBlue * inverse02;

    float3 slope = float3(inverse00 * covariance.r + inverse01 * covariance.g + inverse02 * covariance.b,
                          inverse01 * covariance.r + inverse11 * covariance.g + inverse12 * covariance.b,
                          inverse02 * covariance.r + inverse12 * covariance.g + inverse22 * covariance.b)
        / max(determinant, 1e-12f);
    float offset = meanMask - dot(slope, meanColor);
    coefficients.write(float4(slope, offset), position);
}

static float4 meanCoefficients(texture2d<float, access::read> blurredCoefficients,
                               texture2d<float, access::read> counts,
                               uint2 position) {
    return blurredCoefficients.read(position) / max(counts.read(position).y, 1e-12f);
}

// Rebuilds the mask at full resolution: q = mean(a) · I + mean(b), limited to [erode(p), dilate(p)] with the
// window radius. The linear model can push alpha far from the input wherever subject and background colors
// match (a dark face against dark hills); the limits let it change the mask only within one window of an
// edge. The coefficients and limits may live at a lower guide resolution; they are interpolated by hand
// because 32-bit float textures are not filterable on every GPU.
kernel void guidedReconstruct(texture2d<float, access::read> image [[texture(0)]],
                              texture2d<float, access::read> blurredCoefficients [[texture(1)]],
                              texture2d<float, access::read> counts [[texture(2)]],
                              texture2d<float, access::write> refinedMask [[texture(3)]],
                              texture2d<float, access::read> lowerLimit [[texture(4)]],
                              texture2d<float, access::read> upperLimit [[texture(5)]],
                              uint2 position [[thread_position_in_grid]]) {
    uint width = image.get_width();
    uint height = image.get_height();
    if (position.x >= width || position.y >= height) {
        return;
    }
    float guideWidth = float(blurredCoefficients.get_width());
    float guideHeight = float(blurredCoefficients.get_height());
    float sampleX = clamp((float(position.x) + 0.5f) * guideWidth / float(width) - 0.5f, 0.0f, guideWidth - 1.0f);
    float sampleY = clamp((float(position.y) + 0.5f) * guideHeight / float(height) - 0.5f, 0.0f, guideHeight - 1.0f);
    uint x0 = uint(floor(sampleX));
    uint y0 = uint(floor(sampleY));
    uint x1 = min(x0 + 1, uint(guideWidth) - 1);
    uint y1 = min(y0 + 1, uint(guideHeight) - 1);
    float weightX = sampleX - float(x0);
    float weightY = sampleY - float(y0);

    float4 top = mix(meanCoefficients(blurredCoefficients, counts, uint2(x0, y0)),
                     meanCoefficients(blurredCoefficients, counts, uint2(x1, y0)), weightX);
    float4 bottom = mix(meanCoefficients(blurredCoefficients, counts, uint2(x0, y1)),
                        meanCoefficients(blurredCoefficients, counts, uint2(x1, y1)), weightX);
    float4 coefficients = mix(top, bottom, weightY);
    float lower = mix(mix(lowerLimit.read(uint2(x0, y0)).r, lowerLimit.read(uint2(x1, y0)).r, weightX),
                      mix(lowerLimit.read(uint2(x0, y1)).r, lowerLimit.read(uint2(x1, y1)).r, weightX), weightY);
    float upper = mix(mix(upperLimit.read(uint2(x0, y0)).r, upperLimit.read(uint2(x1, y0)).r, weightX),
                      mix(upperLimit.read(uint2(x0, y1)).r, upperLimit.read(uint2(x1, y1)).r, weightX), weightY);
    float3 color = image.read(position).rgb;
    float refined = clamp(dot(coefficients.rgb, color) + coefficients.a, lower, upper);
    refinedMask.write(float4(saturate(refined), 0.0f, 0.0f, 1.0f), position);
}

// MARK: - Edge adjustment

// Blends two morphology results for a fractional edge shift.
// Keeps the smaller of two masks: the inner half of a symmetric fade.
kernel void minimumMasks(texture2d<float, access::read> first [[texture(0)]],
                         texture2d<float, access::read> second [[texture(1)]],
                         texture2d<float, access::write> output [[texture(2)]],
                         uint2 position [[thread_position_in_grid]]) {
    if (position.x >= output.get_width() || position.y >= output.get_height()) {
        return;
    }
    float value = min(first.read(position).r, second.read(position).r);
    output.write(float4(value, 0.0f, 0.0f, 1.0f), position);
}

kernel void blendMasks(texture2d<float, access::read> lower [[texture(0)]],
                       texture2d<float, access::read> upper [[texture(1)]],
                       texture2d<float, access::write> output [[texture(2)]],
                       constant float &fraction [[buffer(0)]],
                       uint2 position [[thread_position_in_grid]]) {
    if (position.x >= output.get_width() || position.y >= output.get_height()) {
        return;
    }
    float value = mix(lower.read(position).r, upper.read(position).r, fraction);
    output.write(float4(value, 0.0f, 0.0f, 1.0f), position);
}

// Mask channel. Core Image renders the mask premultiplied, so red is divided by alpha. mode 0 (automatic):
// alpha when any pixel is not opaque, else red; 1: red; 2: alpha. `minimum` holds the smallest alpha.
kernel void selectMaskChannel(texture2d<float, access::read> rendered [[texture(0)]],
                              texture2d<float, access::read> minimum [[texture(1)]],
                              texture2d<float, access::write> output [[texture(2)]],
                              constant float &mode [[buffer(0)]],
                              uint2 position [[thread_position_in_grid]]) {
    if (position.x >= output.get_width() || position.y >= output.get_height()) {
        return;
    }
    float4 value = rendered.read(position);
    float red = value.a > 1e-4f ? value.r / value.a : 0.0f;
    bool usesAlpha = mode > 1.5f || (mode < 0.5f && minimum.read(uint2(0, 0)).a < 0.999f);
    output.write(float4(saturate(usesAlpha ? value.a : red), 0.0f, 0.0f, 1.0f), position);
}

// Hard-step antialias. A mask is hard when almost no pixel at its edges is graded, as from a drawing tool or
// a thresholded model; its steps would show as a jagged line over a new background. A graded mask, such as the
// upscaled ramp of a Vision mask, a matte with fine strands or a mask with a 1 px antialiased edge, has many
// graded pixels there and stays as given.

// At an edge: the 3 × 3 window spans at least half of 0...1. A narrow window keeps the count to the pixels
// next to a step, where a 1 px antialiased edge has its graded pixels. r = graded and at an edge, g = at an edge.
kernel void hardStepStatistics(texture2d<float, access::read> mask [[texture(0)]],
                               texture2d<float, access::write> statistics [[texture(1)]],
                               uint2 position [[thread_position_in_grid]]) {
    int2 size = int2(mask.get_width(), mask.get_height());
    if (position.x >= uint(size.x) || position.y >= uint(size.y)) {
        return;
    }
    float lowest = 1.0f;
    float highest = 0.0f;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 sample = clamp(int2(position) + int2(dx, dy), int2(0), size - 1);
            float value = mask.read(uint2(sample)).r;
            lowest = min(lowest, value);
            highest = max(highest, value);
        }
    }
    float value = mask.read(position).r;
    float atEdge = highest - lowest >= 0.5f ? 1.0f : 0.0f;
    float graded = value > 0.1f && value < 0.9f ? 1.0f : 0.0f;
    statistics.write(float4(graded * atEdge, atEdge, 0.0f, 1.0f), position);
}

// Replaces the mask by its smoothed version at hard steps (5 × 5 range, the reach of the 0.8 px Gaussian),
// scaled by how hard the whole mask is: a share of graded edge pixels below 5 % counts as hard, above 15 % as
// graded.
kernel void antialiasHardSteps(texture2d<float, access::read> mask [[texture(0)]],
                               texture2d<float, access::read> minimum [[texture(1)]],
                               texture2d<float, access::read> maximum [[texture(2)]],
                               texture2d<float, access::read> smoothed [[texture(3)]],
                               texture2d<float, access::read> meanStatistics [[texture(4)]],
                               texture2d<float, access::write> output [[texture(5)]],
                               uint2 position [[thread_position_in_grid]]) {
    if (position.x >= output.get_width() || position.y >= output.get_height()) {
        return;
    }
    float2 means = meanStatistics.read(uint2(0, 0)).rg;
    float hardness = means.g > 0.0f ? 1.0f - smoothstep(0.05f, 0.15f, means.r / means.g) : 0.0f;
    float range = maximum.read(position).r - minimum.read(position).r;
    float value = mix(mask.read(position).r, smoothed.read(position).r, hardness * smoothstep(0.6f, 0.9f, range));
    output.write(float4(value, 0.0f, 0.0f, 1.0f), position);
}

// MARK: - Consistent colors
// Edge colors that follow the photo. The nearest surely-opaque and surely-clear pixels give a local subject
// color S and background color B; a pull-push pyramid spreads them outward. Seeds and fills carry the color
// premultiplied by a weight of at most 1 in rgb and the weight in alpha. A filled texture holds the color and,
// in alpha, whether any seed reached it.

// A pixel is a sure seed when every pixel of its 5 × 5 window is at least this opaque or at most this clear.
constant float kSureSubject = 0.98f;
constant float kSureBackground = 0.02f;
// Below this squared distance between S and B a mix cannot be measured, and it would not be visible either.
constant float kSeparationLow = 0.002f;
constant float kSeparationHigh = 0.02f;
// Squared distance of a pixel from the line B → S, relative to the squared length of the line: above the
// high value the pixel is not a mix of S and B, so it is subject that S does not represent.
constant float kFitLow = 0.1f;
constant float kFitHigh = 0.4f;

struct Seeds {
    float4 subject;
    float4 background;
};

static Seeds seedsAt(texture2d<float, access::read> image,
                     texture2d<float, access::read> minimumMask,
                     texture2d<float, access::read> maximumMask,
                     uint2 position) {
    float3 color = image.read(position).rgb;
    float subjectWeight = minimumMask.read(position).r >= kSureSubject ? 1.0f : 0.0f;
    float backgroundWeight = maximumMask.read(position).r <= kSureBackground ? 1.0f : 0.0f;
    Seeds seeds;
    seeds.subject = float4(color * subjectWeight, subjectWeight);
    seeds.background = float4(color * backgroundWeight, backgroundWeight);
    return seeds;
}

// Sum of up to four weighted colors, with the weight saturated at 1 and the color rescaled to it.
static float4 pullSum(float4 sum) {
    float weight = min(sum.a, 1.0f);
    return float4(sum.rgb / max(sum.a, kEpsilon) * weight, weight);
}

// First pull level, read straight from the image, so the full-size seeds need no texture.
kernel void pullFromImage(texture2d<float, access::read> image [[texture(0)]],
                          texture2d<float, access::read> minimumMask [[texture(1)]],
                          texture2d<float, access::read> maximumMask [[texture(2)]],
                          texture2d<float, access::write> coarseSubject [[texture(3)]],
                          texture2d<float, access::write> coarseBackground [[texture(4)]],
                          uint2 position [[thread_position_in_grid]]) {
    if (position.x >= coarseSubject.get_width() || position.y >= coarseSubject.get_height()) {
        return;
    }
    float4 subject = 0.0f;
    float4 background = 0.0f;
    for (uint dy = 0; dy < 2; dy++) {
        for (uint dx = 0; dx < 2; dx++) {
            uint2 fine = position * 2 + uint2(dx, dy);
            if (fine.x < image.get_width() && fine.y < image.get_height()) {
                Seeds seeds = seedsAt(image, minimumMask, maximumMask, fine);
                subject += seeds.subject;
                background += seeds.background;
            }
        }
    }
    coarseSubject.write(pullSum(subject), position);
    coarseBackground.write(pullSum(background), position);
}

kernel void pullDown(texture2d<float, access::read> fineSubject [[texture(0)]],
                     texture2d<float, access::read> fineBackground [[texture(1)]],
                     texture2d<float, access::write> coarseSubject [[texture(2)]],
                     texture2d<float, access::write> coarseBackground [[texture(3)]],
                     uint2 position [[thread_position_in_grid]]) {
    if (position.x >= coarseSubject.get_width() || position.y >= coarseSubject.get_height()) {
        return;
    }
    float4 subject = 0.0f;
    float4 background = 0.0f;
    for (uint dy = 0; dy < 2; dy++) {
        for (uint dx = 0; dx < 2; dx++) {
            uint2 fine = position * 2 + uint2(dx, dy);
            if (fine.x < fineSubject.get_width() && fine.y < fineSubject.get_height()) {
                subject += fineSubject.read(fine);
                background += fineBackground.read(fine);
            }
        }
    }
    coarseSubject.write(pullSum(subject), position);
    coarseBackground.write(pullSum(background), position);
}

// Bilinear sample of a coarser level at the center of a finer pixel, with clamped edges. Interpolated by hand:
// hardware filtering uses reduced-precision weights.
static float4 coarseSample(texture2d<float, access::read> coarse, uint2 position, uint2 fineSize) {
    float2 size = float2(coarse.get_width(), coarse.get_height());
    float2 sample = clamp((float2(position) + 0.5f) * size / float2(fineSize) - 0.5f, float2(0.0f), size - 1.0f);
    uint2 low = uint2(floor(sample));
    uint2 high = min(low + 1, uint2(size) - 1);
    float2 weight = sample - float2(low);
    float4 top = mix(coarse.read(low), coarse.read(uint2(high.x, low.y)), weight.x);
    float4 bottom = mix(coarse.read(uint2(low.x, high.y)), coarse.read(high), weight.x);
    return mix(top, bottom, weight.y);
}

// Seed plus the coarser fill wherever the seed weight leaves room.
static float4 fillWith(float4 seed, float4 coarse) {
    return float4(seed.rgb + (1.0f - seed.a) * coarse.rgb, seed.a + (1.0f - seed.a) * coarse.a);
}

// Push step of one level. At the coarsest level (isTop = 1) the weighted color is normalized instead.
kernel void pushUp(texture2d<float, access::read> seedSubject [[texture(0)]],
                   texture2d<float, access::read> seedBackground [[texture(1)]],
                   texture2d<float, access::read> coarseSubject [[texture(2)]],
                   texture2d<float, access::read> coarseBackground [[texture(3)]],
                   texture2d<float, access::write> filledSubject [[texture(4)]],
                   texture2d<float, access::write> filledBackground [[texture(5)]],
                   constant float &isTop [[buffer(0)]],
                   uint2 position [[thread_position_in_grid]]) {
    uint2 size = uint2(filledSubject.get_width(), filledSubject.get_height());
    if (position.x >= size.x || position.y >= size.y) {
        return;
    }
    float4 subject = seedSubject.read(position);
    float4 background = seedBackground.read(position);
    if (isTop > 0.5f) {
        filledSubject.write(float4(subject.rgb / max(subject.a, kEpsilon), subject.a > 0.0f ? 1.0f : 0.0f), position);
        filledBackground.write(float4(background.rgb / max(background.a, kEpsilon), background.a > 0.0f ? 1.0f : 0.0f), position);
        return;
    }
    filledSubject.write(fillWith(subject, coarseSample(coarseSubject, position, size)), position);
    filledBackground.write(fillWith(background, coarseSample(coarseBackground, position, size)), position);
}

struct ConsistentTerms {
    float3 subject;
    float3 background;
    float photoCoverage;
    float trust;
};

// Full-resolution fill (the last push step, done in place of a texture) and the two-color terms of a pixel.
static ConsistentTerms consistentTerms(texture2d<float, access::read> image,
                                       texture2d<float, access::read> minimumMask,
                                       texture2d<float, access::read> maximumMask,
                                       texture2d<float, access::read> filledSubject,
                                       texture2d<float, access::read> filledBackground,
                                       uint2 position) {
    uint2 size = uint2(image.get_width(), image.get_height());
    Seeds seeds = seedsAt(image, minimumMask, maximumMask, position);
    float4 subject = fillWith(seeds.subject, coarseSample(filledSubject, position, size));
    float4 background = fillWith(seeds.background, coarseSample(filledBackground, position, size));
    float3 color = image.read(position).rgb;
    float3 axis = subject.rgb - background.rgb;
    float axisLength = max(dot(axis, axis), 1e-8f);
    float coverage = saturate(dot(color - background.rgb, axis) / axisLength);
    float3 offLine = color - (coverage * subject.rgb + (1.0f - coverage) * background.rgb);
    float fit = 1.0f - smoothstep(kFitLow, kFitHigh, dot(offLine, offLine) / axisLength);
    ConsistentTerms terms;
    terms.subject = subject.rgb;
    terms.background = background.rgb;
    terms.photoCoverage = coverage;
    terms.trust = smoothstep(kSeparationLow, kSeparationHigh, dot(axis, axis)) * fit * subject.a * background.a;
    return terms;
}

kernel void consistentTrust(texture2d<float, access::read> image [[texture(0)]],
                            texture2d<float, access::read> minimumMask [[texture(1)]],
                            texture2d<float, access::read> maximumMask [[texture(2)]],
                            texture2d<float, access::read> filledSubject [[texture(3)]],
                            texture2d<float, access::read> filledBackground [[texture(4)]],
                            texture2d<float, access::write> trust [[texture(5)]],
                            uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    ConsistentTerms terms = consistentTerms(image, minimumMask, maximumMask, filledSubject, filledBackground, position);
    trust.write(float4(terms.trust, 0.0f, 0.0f, 1.0f), position);
}

// Writes the premultiplied cutout. The trust is box-blurred, so one noisy pixel cannot flip between the
// estimate and the photo color. The step from the photo color is scaled back as a whole, never clipped per
// channel, so the hue stays. Sure subject keeps its photo color. Colors use the color mask; the cutout takes
// its alpha from `alphaMask`.
kernel void consistentComposite(texture2d<float, access::read> image [[texture(0)]],
                                texture2d<float, access::read> mask [[texture(1)]],
                                texture2d<float, access::read> minimumMask [[texture(2)]],
                                texture2d<float, access::read> maximumMask [[texture(3)]],
                                texture2d<float, access::read> filledSubject [[texture(4)]],
                                texture2d<float, access::read> filledBackground [[texture(5)]],
                                texture2d<float, access::read> blurredTrust [[texture(6)]],
                                texture2d<float, access::write> output [[texture(7)]],
                                texture2d<float, access::read> alphaMask [[texture(8)]],
                                texture2d<float, access::write> foreground [[texture(9), function_constant(writesForeground)]],
                                constant float &protectsSubject [[buffer(0)]],
                                uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    float3 color = image.read(position).rgb;
    float maskValue = saturate(mask.read(position).r);
    float alpha = saturate(alphaMask.read(position).r);
    float3 result = color;
    if (minimumMask.read(position).r < kSureSubject) {
        ConsistentTerms terms = consistentTerms(image, minimumMask, maximumMask, filledSubject, filledBackground, position);
        float coverage = terms.photoCoverage;
        if (protectsSubject > 0.5f && maskValue < kSureSubject) {
            coverage = max(coverage, maskValue);
        }
        float3 estimate = terms.subject
            + coverage * (color - coverage * terms.subject - (1.0f - coverage) * terms.background);
        float3 step = estimate - color;
        // Largest share of the step that keeps every channel inside 0...1 (or inside the input, for
        // extended-range colors). Written without infinities: Metal compiles with fast math.
        float scale = 1.0f;
        for (int channel = 0; channel < 3; channel++) {
            if (step[channel] > 1e-6f) {
                scale = min(scale, (max(color[channel], 1.0f) - color[channel]) / step[channel]);
            } else if (step[channel] < -1e-6f) {
                scale = min(scale, (min(color[channel], 0.0f) - color[channel]) / step[channel]);
            }
        }
        scale = max(scale, 0.0f);
        result = mix(color, color + step * scale, saturate(blurredTrust.read(position).r));
    }
    output.write(float4(result * alpha, alpha), position);
    if (writesForeground) {
        foreground.write(float4(result, 1.0f), position);
    }
}

// MARK: - Edge tint
// Gives the edge band the hue of the nearest core color, while each pixel keeps its brightness. The core is
// the surely-opaque color mask eroded by the band, so blended pixels that a too-wide mask calls opaque are
// outside it and lose the background hue too.

// Relative luminance of linear Display P3.
constant float3 kLuminance = float3(0.2289746f, 0.6917385f, 0.0792869f);
// Stands in for "no core pixel" in the luminance limit; above any linear color value.
constant float kNoCore = 1000.0f;

// The negative core luminance, so a minimum filter gives the brightest core pixel nearby, and the core as 0
// or 1, for the weight.
kernel void edgeTintSeeds(texture2d<float, access::read> image [[texture(0)]],
                          texture2d<float, access::read> coreMask [[texture(1)]],
                          texture2d<float, access::write> negativeLuminance [[texture(2)]],
                          texture2d<float, access::write> core [[texture(3)]],
                          uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    bool isCore = coreMask.read(position).r >= kSureSubject;
    float luminance = dot(image.read(position).rgb, kLuminance);
    negativeLuminance.write(float4(isCore ? -luminance : kNoCore, 0.0f, 0.0f, 1.0f), position);
    core.write(float4(isCore ? 1.0f : 0.0f, 0.0f, 0.0f, 1.0f), position);
}

// 1 where the photo pixel is a mix of the core color and the nearest clear background color, or where the two
// are too close to tell; toward 0 for subject that is no such mix, such as a dark shirt next to skin. Same
// test as consistent colors.
kernel void edgeTintGate(texture2d<float, access::read> image [[texture(0)]],
                         texture2d<float, access::read> coreMask [[texture(1)]],
                         texture2d<float, access::read> clearMask [[texture(2)]],
                         texture2d<float, access::read> filledCore [[texture(3)]],
                         texture2d<float, access::read> filledClear [[texture(4)]],
                         texture2d<float, access::write> gate [[texture(5)]],
                         uint2 position [[thread_position_in_grid]]) {
    uint2 size = uint2(image.get_width(), image.get_height());
    if (position.x >= size.x || position.y >= size.y) {
        return;
    }
    Seeds seeds = seedsAt(image, coreMask, clearMask, position);
    float4 core = fillWith(seeds.subject, coarseSample(filledCore, position, size));
    float4 clear = fillWith(seeds.background, coarseSample(filledClear, position, size));
    float value = 1.0f;
    if (core.a > 0.0f && clear.a > 0.0f) {
        float3 color = image.read(position).rgb;
        float3 axis = core.rgb - clear.rgb;
        float axisLength = max(dot(axis, axis), 1e-8f);
        float coverage = saturate(dot(color - clear.rgb, axis) / axisLength);
        float3 offLine = color - (coverage * core.rgb + (1.0f - coverage) * clear.rgb);
        float fit = 1.0f - smoothstep(kFitLow, kFitHigh, dot(offLine, offLine) / axisLength);
        value = 1.0f - smoothstep(kSeparationLow, kSeparationHigh, dot(axis, axis)) * (1.0f - fit);
    }
    gate.write(float4(value, 0.0f, 0.0f, 1.0f), position);
}

// The weight is 0 deep in the core and rises to `strength` at and beyond the core boundary, times the
// blurred gate. The target brightness is the pixel's own, but never above the brightest core pixel nearby: a
// blend with a light background must not make the edge brighter than the subject next to it. A darker pixel
// keeps its brightness; lifting it would paint dark subject parts in the core color.
kernel void edgeTintComposite(texture2d<float, access::read> image [[texture(0)]],
                              texture2d<float, access::read> alphaMask [[texture(1)]],
                              texture2d<float, access::read> coreMask [[texture(2)]],
                              texture2d<float, access::read> filledCore [[texture(3)]],
                              texture2d<float, access::read> brightestCore [[texture(4)]],
                              texture2d<float, access::read> blurredCore [[texture(5)]],
                              texture2d<float, access::read> blurredGate [[texture(6)]],
                              texture2d<float, access::read> colors [[texture(7)]],
                              texture2d<float, access::write> output [[texture(8)]],
                              texture2d<float, access::write> foreground [[texture(9), function_constant(writesForeground)]],
                              constant float &strength [[buffer(0)]],
                              uint2 position [[thread_position_in_grid]]) {
    uint2 size = uint2(image.get_width(), image.get_height());
    if (position.x >= size.x || position.y >= size.y) {
        return;
    }
    float3 color = colors.read(position).rgb;
    float alpha = saturate(alphaMask.read(position).r);
    float weight = strength * (1.0f - saturate(blurredCore.read(position).r)) * saturate(blurredGate.read(position).r);
    float3 result = color;
    if (weight > 0.0f) {
        float seedWeight = coreMask.read(position).r >= kSureSubject ? 1.0f : 0.0f;
        float4 core = fillWith(float4(image.read(position).rgb * seedWeight, seedWeight), coarseSample(filledCore, position, size));
        float coreLuminance = dot(core.rgb, kLuminance);
        if (core.a > 0.0f && coreLuminance > 1e-4f) {
            // Out-of-gamut input can have a negative luminance, which would invert the core color.
            float target = max(dot(color, kLuminance), 0.0f);
            float negativeBrightest = brightestCore.read(position).r;
            if (negativeBrightest < kNoCore) {
                target = min(target, -negativeBrightest);
            }
            float3 tinted = core.rgb * (target / coreLuminance);
            // Scaled down as a whole, so the hue stays; extended-range input keeps its own peak.
            float peak = max(tinted.r, max(tinted.g, tinted.b));
            float limit = max(1.0f, max(color.r, max(color.g, color.b)));
            if (peak > limit) {
                tinted *= limit / peak;
            }
            result = mix(color, tinted, weight);
        }
    }
    output.write(float4(result * alpha, alpha), position);
    if (writesForeground) {
        foreground.write(float4(result, 1.0f), position);
    }
}

// MARK: - Video

// Mixes the new mask with the previous frame's mask. Small differences are edge flicker and are smoothed;
// from 0.1 to 0.3 the smoothing fades out, so real motion passes through without a ghost.
kernel void temporalSmooth(texture2d<float, access::read> previous [[texture(0)]],
                           texture2d<float, access::read> current [[texture(1)]],
                           texture2d<float, access::write> output [[texture(2)]],
                           constant float &smoothing [[buffer(0)]],
                           uint2 position [[thread_position_in_grid]]) {
    if (position.x >= output.get_width() || position.y >= output.get_height()) {
        return;
    }
    float before = previous.read(position).r;
    float now = current.read(position).r;
    float keep = smoothing * (1.0f - smoothstep(0.1f, 0.3f, abs(now - before)));
    output.write(float4(mix(now, before, keep), 0.0f, 0.0f, 1.0f), position);
}
"""#
}
