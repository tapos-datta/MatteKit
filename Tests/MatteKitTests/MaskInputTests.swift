import CoreGraphics
import CoreImage
import Testing
@testable import MatteKit

/// How MatteKit reads the mask image and the image's own alpha.
@Suite("Mask input")
struct MaskInputTests {
    private static let size = 64
    private static let photo = SceneFactory.makeCGImage(width: size, height: size) { x, _ in
        x < size / 2 ? (220, 80, 40) : (30, 90, 200)
    }

    /// Alpha of the cutout at (x, y), 0...255.
    private static func alpha(_ result: MatteResult, x: Int, y: Int) throws -> UInt8 {
        let bytes = Readback.bytes(of: try result.cgImage())
        return bytes[(y * size + x) * 4 + 3]
    }

    /// 8-bit alpha-only image, opaque where `isOpaque` is true.
    private static func alphaOnlyMask(_ isOpaque: (Int, Int) -> Bool) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size where isOpaque(x, y) {
                bytes[y * size + x] = 255
            }
        }
        let context = CGContext(
            data: &bytes,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        )!
        return context.makeImage()!
    }

    /// 8-bit premultiplied RGBA cutout: `color` where `isOpaque`, transparent elsewhere.
    private static func cutoutMask(color: (UInt8, UInt8, UInt8), _ isOpaque: (Int, Int) -> Bool) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size where isOpaque(x, y) {
                bytes.replaceSubrange((y * size + x) * 4..<(y * size + x) * 4 + 4, with: [color.0, color.1, color.2, 255])
            }
        }
        let context = CGContext(
            data: &bytes,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    /// 16-bit gray mask of one value in `colorSpace`.
    private static func grayMask(value: Float, colorSpace: CGColorSpace) -> CGImage {
        var samples = [UInt16](repeating: UInt16((value * 65535).rounded()), count: size * size)
        let context = CGContext(
            data: &samples,
            width: size,
            height: size,
            bitsPerComponent: 16,
            bytesPerRow: size * 2,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        )!
        return context.makeImage()!
    }

    @Test func alphaOnlyMaskIsReadFromAlpha() async throws {
        let mask = Self.alphaOnlyMask { x, _ in x < Self.size / 2 }
        let result = try await MatteProcessor().refine(image: Self.photo, mask: mask)
        #expect(try Self.alpha(result, x: 10, y: 20) >= 250)
        #expect(try Self.alpha(result, x: 50, y: 20) <= 5)
    }

    /// A cutout PNG used as a mask: a blue subject has no red, so a red read would give an empty cutout.
    @Test func cutoutMaskIsReadFromAlpha() async throws {
        let mask = Self.cutoutMask(color: (0, 0, 255)) { x, _ in x < Self.size / 2 }
        let result = try await MatteProcessor().refine(image: Self.photo, mask: mask)
        #expect(try Self.alpha(result, x: 10, y: 20) >= 250)
        #expect(try Self.alpha(result, x: 50, y: 20) <= 5)
    }

    @Test func channelSettingChoosesTheChannel() async throws {
        let mask = Self.grayMask(value: 0.3, colorSpace: CGColorSpaceCreateDeviceGray())
        let processor = try MatteProcessor()
        var configuration = MatteConfiguration.photo
        for (channel, expected) in [(MaskChannel.automatic, 77), (.red, 77), (.alpha, 255)] {
            configuration.maskChannel = channel
            let result = try await processor.refine(image: Self.photo, mask: mask, configuration: configuration)
            let value = Int(try Self.alpha(result, x: 32, y: 32))
            #expect(abs(value - expected) <= 2, "\(channel): \(value), expected \(expected)")
        }
    }

    /// Stored values are kept whatever the mask's color space: 0.5 stays 0.5.
    @Test(arguments: ["linearGray", "genericGrayGamma2_2", "deviceGray"])
    func grayMaskKeepsStoredValues(colorSpaceName: String) async throws {
        let names: [String: CFString] = [
            "linearGray": CGColorSpace.linearGray,
            "genericGrayGamma2_2": CGColorSpace.genericGrayGamma2_2,
        ]
        let colorSpace = names[colorSpaceName].flatMap { CGColorSpace(name: $0) } ?? CGColorSpaceCreateDeviceGray()
        let mask = Self.grayMask(value: 0.5, colorSpace: colorSpace)
        let result = try await MatteProcessor().refine(image: Self.photo, mask: mask)
        let value = Int(try Self.alpha(result, x: 32, y: 32))
        #expect(abs(value - 128) <= 2, "\(colorSpaceName): \(value)")
    }

    /// The image's alpha is not part of the input: a half-transparent pixel keeps its color and the mask
    /// alone sets the alpha.
    @Test func imageAlphaIsIgnored() async throws {
        let color: (UInt8, UInt8, UInt8) = (200, 120, 40)
        var bytes = [UInt8](repeating: 0, count: Self.size * Self.size * 4)
        for index in 0..<(Self.size * Self.size) {
            // Premultiplied by alpha 0.5.
            bytes.replaceSubrange(index * 4..<index * 4 + 4, with: [color.0 / 2, color.1 / 2, color.2 / 2, 128])
        }
        let context = CGContext(
            data: &bytes,
            width: Self.size,
            height: Self.size,
            bitsPerComponent: 8,
            bytesPerRow: Self.size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let image = context.makeImage()!
        let mask = Self.grayMask(value: 1.0, colorSpace: CGColorSpaceCreateDeviceGray())
        let result = try await MatteProcessor().refine(image: image, mask: mask)
        let pixels = Readback.bytes(of: try result.cgImage())
        let center = (32 * Self.size + 32) * 4
        #expect(pixels[center + 3] == 255)
        for (channel, expected) in [color.0, color.1, color.2].enumerated() {
            #expect(abs(Int(pixels[center + channel]) - Int(expected)) <= 3, "channel \(channel): \(pixels[center..<center + 4])")
        }
    }
}
