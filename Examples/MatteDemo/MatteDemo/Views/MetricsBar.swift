import SwiftUI

/// One labelled value of a metrics bar; `nil` shows a dash.
struct MetricsItem: Identifiable {
    let title: String
    let value: String?

    var id: String { title }
}

/// A row of measured values under the image, for the photo and for the live camera.
struct MetricsBar: View {
    let items: [MetricsItem]

    /// Image size, mask time, refine plus export time, and peak memory of the last photo run.
    init(metrics: DemoMetrics?) {
        items = [
            MetricsItem(title: "Size", value: metrics.map { "\(Int($0.imageSize.width))×\(Int($0.imageSize.height))" }),
            MetricsItem(title: "Mask", value: metrics.map { $0.maskTime.map(Self.format) ?? "cached" }),
            MetricsItem(title: "Refine", value: metrics.map { Self.format($0.refineTime) }),
            MetricsItem(title: "Peak", value: metrics.map { "\(Int($0.peakMemory.megabytes.rounded())) MB" }),
        ]
    }

    init(items: [MetricsItem]) {
        self.items = items
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                self.item(item.title, value: item.value)
            }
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
