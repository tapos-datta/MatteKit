import SwiftUI

/// The live camera: raw and refined frames in the split view over the chosen background, with the frame times.
struct LiveView: View {
    @Bindable var model: LiveCameraModel
    @State private var background = CanvasBackgroundStyle()
    @State private var isSettingsPresented = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                MetricsBar(items: Self.metricsItems(for: model.frame))
            }
            .navigationTitle("Live")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .sheet(isPresented: $isSettingsPresented) {
                SettingsSheet(settings: $model.settings, showsVideoControls: true, onReset: model.resetSettings)
            }
        }
        .task { await model.start() }
        .onDisappear { model.stop() }
    }

    private var canvas: some View {
        ZStack {
            CanvasBackgroundView(style: background)
            if let frame = model.frame {
                SplitCompareView(left: frame.raw, right: frame.refined)
            } else if model.message == nil {
                ProgressView()
            }
        }
        .clipped()
        .overlay(alignment: .bottom) {
            if let message = model.message {
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                    .accessibilityIdentifier("liveMessage")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                BackgroundPicker(style: $background)
            } label: {
                Label("Background", systemImage: "square.on.square")
            }
            Button {
                Task { await model.switchCamera() }
            } label: {
                Label("Switch camera", systemImage: "arrow.triangle.2.circlepath.camera")
            }
            Button {
                isSettingsPresented = true
            } label: {
                Label("Settings", systemImage: "slider.horizontal.3")
            }
        }
    }

    /// Frame size, then the median and p95 of the Vision mask and of the refine over the last frames.
    static func metricsItems(for frame: LiveFrame?) -> [MetricsItem] {
        func times(_ statistics: BenchmarkStatistics?) -> String? {
            statistics.map { "\(Int($0.median.rounded())) / \(Int($0.percentile95.rounded())) ms" }
        }
        return [
            MetricsItem(title: "Size", value: frame.map { "\(Int($0.size.width))×\(Int($0.size.height))" }),
            MetricsItem(title: "Mask median / p95", value: times(frame?.maskStatistics)),
            MetricsItem(title: "Refine median / p95", value: times(frame?.refineStatistics)),
        ]
    }
}

#Preview {
    LiveView(model: LiveCameraModel())
}
