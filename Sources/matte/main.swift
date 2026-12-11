import CoreImage
import Foundation
import MatteKit

/// Command-line front end: `matte <image> [--mask <mask>] -o <output.png> [options]`.

struct CommandLineOptions {
    var inputURL: URL
    var maskURL: URL?
    var outputURL: URL
    var foregroundURL: URL?
    var maskOutputURL: URL?
    var visionTarget: VisionMaskProvider.Target
    var configuration: MatteConfiguration
}

struct CommandLineError: Error, CustomStringConvertible {
    let description: String
}

let usage = """
    Usage: matte <image> [--mask <mask>] -o <output.png> [options]

    Cleans the edge colors of a cutout and writes a PNG with the mask as alpha.
    Without --mask, Apple Vision makes the mask.

    Mask:
      --mask <path>              Mask image: its alpha when it has transparency, else its red channel
                                 (black or transparent = background).
      --subject <kind>           Vision subject when --mask is left out: foreground (default) or person.
      --guided-filter            Snap the mask to image edges (guided filter).
      --guided-radius <px>       Guided filter radius. Default: 3 % of the short side. Turns the filter on.
      --guided-epsilon <value>   Guided filter regularization. Default: 0.0001. Turns the filter on.
      --edge-shift <px>          Move the mask boundary, -16 to 16. Negative shrinks.
      --feather <px>             Soften the mask boundary (Gaussian sigma), 0 to 32.
      --inward-feather <auto|px> Mark a band inside the boundary as unsure for colors, 0 to 32. The alpha
                                 keeps the mask. Default: 0 (off).

    Output:
      -o, --output <path>        Output PNG path.
      --foreground-output <path> Also write the decontaminated colors (no alpha) as PNG.
      --mask-output <path>       Also write the final mask as PNG.

    Foreground estimation:
      --colors <method>          consistent (default): change an edge color only where the photo shows
                                 background in it, and never more than the mask allows where it is soft.
                                 consistent-photo: follow the photo alone; removes more halo.
                                 blur-fusion: the 0.3 method, driven by the mask alpha.
      --edge-tint <0-1>          Give the edge band the hue of the nearby subject, keeping its brightness.
                                 Removes background hue at the edge. 0 = off.
                                 Default: 1 for Vision masks, 0.5 with --mask.
      --large-blur <auto|px>     blur-fusion: kernel of the large pass. Default: auto.
      --small-blur <px>          blur-fusion: kernel of the small pass. Default: 7.
      --large-pass-scale <0.25-1.0>
                                 blur-fusion: resolution scale of the large pass. Default: 1.0.
      --color-exponent <1-4>     blur-fusion: mask exponent for color estimation only. 2 removes more halo.
                                 Default: 2 for Vision masks, 1 with --mask.

      -h, --help                 Show this help.
    """

func parseOptions(_ arguments: [String]) throws -> CommandLineOptions? {
    var inputPath: String?
    var maskPath: String?
    var outputPath: String?
    var foregroundPath: String?
    var maskOutputPath: String?
    var visionTarget = VisionMaskProvider.Target.foregroundSubjects
    var configuration = MatteConfiguration.photo
    var usesGuidedFilter = false
    var guidedRadius: Int?
    var guidedEpsilon: Float?
    // Explicit values for the settings whose default depends on the mask source.
    var colorExponent: Float?
    var edgeTint: Float?
    var inwardFeather: FeatherWidth??

    var index = 0
    func nextValue(for flag: String) throws -> String {
        index += 1
        guard index < arguments.count else { throw CommandLineError(description: "\(flag) needs a value.") }
        return arguments[index]
    }
    func nextNumber(for flag: String, in range: ClosedRange<Float>) throws -> Float {
        guard let value = Float(try nextValue(for: flag)), range.contains(value) else {
            throw CommandLineError(description: "\(flag) must be from \(range.lowerBound) to \(range.upperBound).")
        }
        return value
    }

    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "-h", "--help":
            return nil
        case "--mask":
            maskPath = try nextValue(for: argument)
        case "-o", "--output":
            outputPath = try nextValue(for: argument)
        case "--foreground-output":
            foregroundPath = try nextValue(for: argument)
        case "--mask-output":
            maskOutputPath = try nextValue(for: argument)
        case "--subject":
            switch try nextValue(for: argument) {
            case "foreground": visionTarget = .foregroundSubjects
            case "person": visionTarget = .person(quality: .accurate)
            default: throw CommandLineError(description: "--subject must be 'foreground' or 'person'.")
            }
        case "--guided-filter":
            usesGuidedFilter = true
        case "--guided-radius":
            guard let radius = Int(try nextValue(for: argument)), radius > 0 else {
                throw CommandLineError(description: "--guided-radius must be a positive integer.")
            }
            guidedRadius = radius
            usesGuidedFilter = true
        case "--guided-epsilon":
            guidedEpsilon = try nextNumber(for: argument, in: 0.000001...1.0)
            usesGuidedFilter = true
        case "--edge-shift":
            configuration.edge.shift = try nextNumber(for: argument, in: -16.0...16.0)
        case "--feather":
            configuration.edge.feather = try nextNumber(for: argument, in: 0.0...32.0)
        case "--large-blur":
            let value = try nextValue(for: argument)
            if value == "auto" {
                configuration.largeBlurSize = .automatic
            } else if let pixels = Int(value), pixels > 0 {
                configuration.largeBlurSize = .pixels(pixels)
            } else {
                throw CommandLineError(description: "--large-blur must be 'auto' or a positive integer.")
            }
        case "--small-blur":
            guard let pixels = Int(try nextValue(for: argument)), pixels > 0 else {
                throw CommandLineError(description: "--small-blur must be a positive integer.")
            }
            configuration.smallBlurSize = pixels
        case "--large-pass-scale":
            configuration.largePassScale = try nextNumber(for: argument, in: 0.25...1.0)
        case "--colors":
            switch try nextValue(for: argument) {
            case "consistent": configuration.colorEstimation = .consistent(protectsSubject: true)
            case "consistent-photo": configuration.colorEstimation = .consistent(protectsSubject: false)
            case "blur-fusion": configuration.colorEstimation = .blurFusion
            default: throw CommandLineError(description: "--colors must be consistent, consistent-photo or blur-fusion.")
            }
        case "--edge-tint":
            edgeTint = try nextNumber(for: argument, in: 0.0...1.0)
        case "--color-exponent":
            colorExponent = try nextNumber(for: argument, in: 1.0...4.0)
        case "--inward-feather":
            let value = try nextValue(for: argument)
            if value == "auto" {
                inwardFeather = .some(.automatic)
            } else if let pixels = Float(value), (0.0...32.0).contains(pixels) {
                inwardFeather = .some(pixels == 0.0 ? nil : .pixels(pixels))
            } else {
                throw CommandLineError(description: "--inward-feather must be 'auto' or from 0 to 32.")
            }
        default:
            if argument.hasPrefix("-") {
                throw CommandLineError(description: "Unknown option \(argument).")
            }
            guard inputPath == nil else {
                throw CommandLineError(description: "Give only one input image.")
            }
            inputPath = argument
        }
        index += 1
    }

    guard let inputPath else { throw CommandLineError(description: "Give an input image.") }
    guard let outputPath else { throw CommandLineError(description: "-o is required.") }
    if usesGuidedFilter {
        configuration.maskRefinement = .guidedFilter(radius: guidedRadius, epsilon: guidedEpsilon ?? 0.0001)
    }
    configuration.outputsForeground = foregroundPath != nil
    if maskPath == nil {
        let recommended = VisionMaskProvider(target: visionTarget).recommendedConfiguration
        configuration.colorMaskExponent = recommended.colorMaskExponent
        configuration.edge.inwardFeather = recommended.edge.inwardFeather
        configuration.edgeTint = recommended.edgeTint
    }
    if let edgeTint {
        configuration.edgeTint = edgeTint
    }
    if let colorExponent {
        configuration.colorMaskExponent = colorExponent
    }
    if let inwardFeather {
        configuration.edge.inwardFeather = inwardFeather
    }
    return CommandLineOptions(
        inputURL: URL(fileURLWithPath: inputPath),
        maskURL: maskPath.map { URL(fileURLWithPath: $0) },
        outputURL: URL(fileURLWithPath: outputPath),
        foregroundURL: foregroundPath.map { URL(fileURLWithPath: $0) },
        maskOutputURL: maskOutputPath.map { URL(fileURLWithPath: $0) },
        visionTarget: visionTarget,
        configuration: configuration
    )
}

func loadImage(_ url: URL) throws -> CIImage {
    guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
        throw CommandLineError(description: "Cannot read \(url.path).")
    }
    return image
}

func writePNG(_ image: CIImage, to url: URL, colorSpace: CGColorSpace, context: CIContext) throws {
    try context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: colorSpace)
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

do {
    guard let options = try parseOptions(Array(CommandLine.arguments.dropFirst())) else {
        print(usage)
        exit(0)
    }
    let image = try loadImage(options.inputURL)

    let start = Date()
    let processor = try MatteProcessor()
    let result: MatteResult
    if let maskURL = options.maskURL {
        result = try await processor.refine(image: image, mask: try loadImage(maskURL), configuration: options.configuration)
    } else {
        result = try await processor.cutout(
            image: image,
            provider: VisionMaskProvider(target: options.visionTarget),
            configuration: options.configuration
        )
    }
    try result.pngData().write(to: options.outputURL)

    let context = CIContext()
    if let foregroundURL = options.foregroundURL, let foreground = result.foreground {
        try writePNG(foreground, to: foregroundURL, colorSpace: result.colorSpace, context: context)
    }
    if let maskOutputURL = options.maskOutputURL {
        // The mask holds stored values in sRGB terms, so an sRGB PNG keeps them unchanged.
        try writePNG(result.mask, to: maskOutputURL, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, context: context)
    }
    let milliseconds = Int(Date().timeIntervalSince(start) * 1000)
    print("Wrote \(options.outputURL.path) (\(Int(image.extent.width))x\(Int(image.extent.height)), \(milliseconds) ms)")
} catch let error as CommandLineError {
    printError("matte: \(error.description)\n\n\(usage)")
    exit(2)
} catch MatteError.noForegroundFound {
    printError("matte: no subject found in the image. Give a mask with --mask.")
    exit(1)
} catch {
    printError("matte: \(error)")
    exit(1)
}
