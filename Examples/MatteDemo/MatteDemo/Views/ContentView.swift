import SwiftUI

/// iPhone: the image on top and the controls below. iPad (regular width): the image on the left and every
/// control, settings included, in a column on the right.
struct ContentView: View {
    @Bindable var model: DemoModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var background = CanvasBackgroundStyle()
    @State private var showsMask = false
    @State private var isSettingsPresented = false
    @State private var isBenchmarkPresented = false

    var body: some View {
        NavigationStack {
            Group {
                if horizontalSizeClass == .regular {
                    regularLayout
                } else {
                    compactLayout
                }
            }
            .navigationTitle("MatteDemo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .sheet(isPresented: $isSettingsPresented) {
                SettingsSheet(settings: $model.settings, onReset: model.resetSettings)
            }
            .sheet(isPresented: $isBenchmarkPresented, onDismiss: model.benchmarkDidEnd) {
                BenchmarkSheet(model: model)
            }
        }
    }

    private var canvasWithMetrics: some View {
        VStack(spacing: 0) {
            ResultCanvas(
                result: model.result,
                photoPreview: model.photoPreview,
                status: model.status,
                notice: model.notice,
                background: background,
                showsMask: showsMask
            )
            MetricsBar(metrics: model.result?.metrics)
        }
    }

    private var compactLayout: some View {
        VStack(spacing: 0) {
            canvasWithMetrics
            Form {
                PhotoInputSection(model: model)
                ViewOptionsSection(background: $background, showsMask: $showsMask)
            }
            .frame(height: 300)
        }
    }

    private var regularLayout: some View {
        HStack(spacing: 0) {
            canvasWithMetrics
            Divider()
            Form {
                PhotoInputSection(model: model)
                ViewOptionsSection(background: $background, showsMask: $showsMask)
                SettingsSections(settings: $model.settings, onReset: model.resetSettings)
            }
            .frame(width: 380)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            ExportMenu(model: model)
            Button {
                isBenchmarkPresented = true
            } label: {
                Label("Benchmark", systemImage: "speedometer")
            }
            .disabled(model.photo == nil)
            if horizontalSizeClass != .regular {
                Button {
                    isSettingsPresented = true
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
            }
        }
    }
}

#Preview("iPhone") {
    ContentView(model: .preview())
}

#Preview("iPad", traits: .landscapeLeft) {
    ContentView(model: .preview())
        .environment(\.horizontalSizeClass, .regular)
}
