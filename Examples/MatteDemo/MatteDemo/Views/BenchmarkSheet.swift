import SwiftUI
import UIKit

/// Runs every benchmark case on the current photo and mask, and copies the results as a text table.
struct BenchmarkSheet: View {
    let model: DemoModel
    @State private var runner = BenchmarkRunner()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Maximum side", selection: $runner.maximumSide) {
                        ForEach(BenchmarkMaximumSide.allCases) { side in
                            Text(side.title).tag(side)
                        }
                    }
                    .disabled(runner.isRunning)
                    if runner.isRunning {
                        ProgressView(value: runner.progress) {
                            Text("Case \(runner.completedCases + 1) of \(max(runner.totalCases, 1))")
                        }
                        Button("Cancel", role: .cancel) { runner.cancel() }
                    } else {
                        Button("Run benchmark") { runner.start(model: model) }
                    }
                } footer: {
                    Text("\(Benchmark.warmUpRuns) warm-up and \(Benchmark.measuredRuns) measured runs for each case. Times are refine plus export to CGImage. Keep the app in front while it runs.")
                }

                if let errorMessage = runner.errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.secondary)
                    }
                }

                if !runner.rows.isEmpty {
                    Section {
                        BenchmarkTable(rows: runner.rows)
                        if let report = runner.report, !runner.isRunning {
                            Button {
                                UIPasteboard.general.string = report
                                model.show(notice: "Results copied")
                            } label: {
                                Label("Copy results", systemImage: "doc.on.doc")
                            }
                        }
                    } header: {
                        if let imageSize = runner.imageSize {
                            // Verbatim: a localized string would print the sizes with grouping separators.
                            Text(verbatim: "\(Int(imageSize.width))×\(Int(imageSize.height))")
                        }
                    }
                }
            }
            .navigationTitle("Benchmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        runner.cancel()
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled(runner.isRunning)
    }
}

struct BenchmarkTable: View {
    let rows: [BenchmarkRow]

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text("Case").gridColumnAlignment(.leading)
                Text("Median")
                Text("p95")
                Text("Peak")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            ForEach(rows) { row in
                GridRow {
                    Text(row.title)
                    Text("\(row.statistics.median.formatted(.number.precision(.fractionLength(1)))) ms")
                    Text("\(row.statistics.percentile95.formatted(.number.precision(.fractionLength(1)))) ms")
                    Text("\(Int(row.peakMemory.megabytes.rounded())) MB")
                }
                .font(.caption.monospacedDigit())
            }
        }
    }
}

#Preview {
    Form {
        BenchmarkTable(rows: [
            BenchmarkRow(id: 0, title: "exp 1 · scale 1.0", statistics: BenchmarkStatistics(samples: [96, 98, 101, 120])!, peakMemory: 604 * 1_048_576),
            BenchmarkRow(id: 1, title: "exp 2 · scale 0.5", statistics: BenchmarkStatistics(samples: [71, 74, 75, 90])!, peakMemory: 540 * 1_048_576),
        ])
    }
}
