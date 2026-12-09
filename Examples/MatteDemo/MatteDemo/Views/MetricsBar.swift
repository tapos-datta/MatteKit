import SwiftUI

/// Image size, mask time, refine plus export time, and peak memory of the last run.
struct MetricsBar: View {
    let metrics: DemoMetrics?

    var body: some View {
        HStack(spacing: 0) {
            item("Size", value: metrics.map { "\(Int($0.imageSize.width))×\(Int($0.imageSize.height))" })
            item("Mask", value: metrics.map { $0.maskTime.map(Self.format) ?? "cached" })
            item("Refine", value: metrics.map { Self.format($0.refineTime) })
            item("Peak", value: metrics.map { "\(Int($0.peakMemory.megabytes.rounded())) MB" })
        }
        .padding(.vertical, 6)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("metricsBar")
    }

    private func item(_ title: String, value: String?) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value ?? "—")
                .font(.caption.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }

    static func format(_ duration: Duration) -> String {
        "\(Int(duration.milliseconds.rounded())) ms"
    }
}

#Preview {
    VStack {
        MetricsBar(metrics: DemoMetrics(
            imageSize: CGSize(width: 4032, height: 3024),
            maskTime: .milliseconds(184),
            refineTime: .milliseconds(97),
            peakMemory: 612 * 1_048_576
        ))
        MetricsBar(metrics: nil)
    }
}
