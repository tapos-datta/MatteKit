/// Metal source of the Blur-Fusion kernels.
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

// Blur-Fusion foreground estimation kernels. All colors are linear Display P3.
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
// exponent alpha; the cutout keeps the mask itself as alpha.
kernel void fuseAndComposite(texture2d<float, access::read> image [[texture(0)]],
                             texture2d<float, access::read> mask [[texture(1)]],
                             texture2d<float, access::read> blurredForeground [[texture(2)]],
                             texture2d<float, access::read> blurredBackground [[texture(3)]],
                             texture2d<float, access::write> output [[texture(4)]],
                             texture2d<float, access::write> foreground [[texture(5), function_constant(writesForeground)]],
                             constant float &exponent [[buffer(0)]],
                             uint2 position [[thread_position_in_grid]]) {
    if (position.x >= image.get_width() || position.y >= image.get_height()) {
        return;
    }
    float3 color = image.read(position).rgb;
    float alpha = saturate(mask.read(position).r);
    ForegroundEstimate estimate = estimateForeground(color,
                                                     colorAlpha(alpha, exponent),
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
                          inverse02 * covariance.r + inverse12 * covariance.g + inverse22 * covariance.b) / determinant;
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
