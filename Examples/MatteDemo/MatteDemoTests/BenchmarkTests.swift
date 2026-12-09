import CoreImage
import MatteKit
import Testing
@testable import MatteDemo

struct BenchmarkTests {
    @Test func emptySamplesHaveNoStatistics() {
        #expect(BenchmarkStatistics(samples: []) == nil)
    }

    @Test func medianOfOddCountIsMiddleValue() {
        #expect(BenchmarkStatistics(samples: [5, 1, 3])?.median == 3)
    }

    @Test func medianOfEvenCountIsMeanOfMiddleValues() {
        #expect(BenchmarkStatistics(samples: [4, 1, 3, 2])?.median == 2.5)
    }

    @Test func percentile95OfTwentySamplesIsNineteenthValue() {
        let samples = (1...20).map(Double.init).shuffled()
        #expect(BenchmarkStatistics(samples: samples)?.percentile95 == 19)
    }

    @Test func percentile95OfOneSampleIsThatSample() {
        #expect(BenchmarkStatistics(samples: [42])?.percentile95 == 42)
    }

    @Test func casesCoverEveryExponentAndScale() {
        let cases = Benchmark.cases(from: .photo)
        #expect(cases.count == Benchmark.colorExponents.count * Benchmark.largePassScales.count)
        #expect(Set(cases.map(\.id)).count == cases.count)
        #expect(cases.contains { $0.configuration.colorMaskExponent == 2.0 && $0.configuration.largePassScale == 0.25 })
    }

    @Test func maximumSideScalesLongSideToWholePixels() {
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 4032, height: 3024))
        let scaled = BenchmarkMaximumSide.side2048.scaled(image)
        #expect(scaled.extent.origin == .zero)
        #expect(scaled.extent.width == 2048)
        #expect(scaled.extent.height == scaled.extent.height.rounded())
        #expect(BenchmarkMaximumSide.full.scaled(image).extent == image.extent)
        #expect(BenchmarkMaximumSide.side4096.scaled(image).extent == image.extent)
    }

    @Test func reportHasOneLinePerRow() {
        let rows = [
            BenchmarkRow(id: 0, title: "exp 1 · scale 1.0", statistics: BenchmarkStatistics(samples: [10, 12])!, peakMemory: 100 * 1_048_576),
            BenchmarkRow(id: 1, title: "exp 2 · scale 0.5", statistics: BenchmarkStatistics(samples: [8, 9])!, peakMemory: 90 * 1_048_576),
        ]
        let report = Benchmark.report(rows: rows, imageSize: CGSize(width: 4032, height: 3024), deviceName: "iPhone")
        let lines = report.split(separator: "\n")
        #expect(lines.count == 3 + rows.count)
        #expect(report.contains("4032×3024"))
        #expect(lines.last?.contains("90") == true)
    }

    @Test func runMeasuresRefineOnSyntheticScene() async throws {
        let scene = SyntheticImages.scene(width: 300, height: 400)
        let processor = try MatteProcessor()
        let benchmarkCase = Benchmark.cases(from: .photo)[0]
        let row = try await Benchmark.run(benchmarkCase, image: scene.image, mask: scene.mask, processor: processor)
        #expect(row.statistics.median > 0)
        #expect(row.statistics.percentile95 >= row.statistics.median)
        #expect(row.peakMemory > 0)
    }
}
