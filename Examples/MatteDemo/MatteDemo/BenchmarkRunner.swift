import CoreImage
import Observation

/// Runs the benchmark cases one after another and keeps their rows for the benchmark sheet.
@MainActor
@Observable
final class BenchmarkRunner {
    var maximumSide = BenchmarkMaximumSide.full
    private(set) var rows: [BenchmarkRow] = []
    private(set) var completedCases = 0
    private(set) var totalCases = 0
    private(set) var imageSize: CGSize?
    private(set) var errorMessage: String?
    private(set) var isRunning = false
    private var task: Task<Void, Never>?

    var progress: Double {
        totalCases == 0 ? 0.0 : Double(completedCases) / Double(totalCases)
    }

    var report: String? {
        guard let imageSize, !rows.isEmpty else { return nil }
        return Benchmark.report(rows: rows, imageSize: imageSize, deviceName: Benchmark.deviceName)
    }

    func start(model: DemoModel) {
        task?.cancel()
        task = Task { await run(model: model) }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func run(model: DemoModel) async {
        isRunning = true
        rows = []
        errorMessage = nil
        completedCases = 0
        defer { isRunning = false }

        do {
            let input = try await model.benchmarkInput()
            let maximumSide = maximumSide
            let (image, mask) = try await Task.detached(priority: .userInitiated) {
                try maximumSide.prepared(image: input.image, mask: input.mask)
            }.value
            let cases = Benchmark.cases(from: input.configuration)
            imageSize = image.extent.size
            totalCases = cases.count
            for (caseIndex, benchmarkCase) in cases.enumerated() {
                let row = try await Benchmark.run(
                    benchmarkCase,
                    image: image,
                    mask: mask,
                    processor: input.processor,
                    isFirstCase: caseIndex == 0
                )
                rows.append(row)
                completedCases += 1
            }
        } catch is CancellationError {
            errorMessage = "Cancelled."
        } catch {
            errorMessage = DemoModel.describe(error)
        }
    }
}
