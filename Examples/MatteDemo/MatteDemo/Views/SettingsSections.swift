import SwiftUI

/// The MatteKit settings. A photo is processed again after a short pause, without running Vision again; the live
/// camera uses a change from the next frame.
struct SettingsSections: View {
    @Binding var settings: DemoSettings
    var showsVideoControls = false
    let onReset: () -> Void

    var body: some View {
        if showsVideoControls {
            Section("Video") {
                ValueSlider(
                    title: "Smoothing",
                    value: $settings.temporalSmoothing,
                    range: DemoSettings.temporalSmoothingRange,
                    step: 0.05,
                    format: { $0.formatted(.number.precision(.fractionLength(2))) }
                )
            }
        }

        Section {
            Picker("Color method", selection: $settings.colorMethod) {
                ForEach(DemoSettings.ColorMethod.allCases) { method in
                    Text(method.title).tag(method)
                }
            }
            .pickerStyle(.segmented)
            if settings.colorMethod == .blurFusion {
                ValueSlider(
                    title: "Color exponent",
                    value: $settings.colorExponent,
                    range: DemoSettings.colorExponentRange,
                    step: 0.1,
                    format: { $0.formatted(.number.precision(.fractionLength(1))) }
                )
            }
            ValueSlider(
                title: "Edge tint",
                value: $settings.edgeTint,
                range: DemoSettings.edgeTintRange,
                step: 0.05,
                format: { $0.formatted(.number.precision(.fractionLength(2))) }
            )
        } header: {
            Text("Color")
        } footer: {
            Text(settings.colorMethod.footer + " Edge tint gives the edge the hue of the nearby subject and removes background hue.")
        }

        Section("Edge") {
            Picker("Inward feather", selection: $settings.inwardFeatherMode) {
                ForEach(DemoSettings.InwardFeatherMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            if settings.inwardFeatherMode == .custom {
                ValueSlider(
                    title: "Inward feather",
                    value: $settings.inwardFeatherPixels,
                    range: DemoSettings.inwardFeatherRange,
                    step: 1.0,
                    format: { "\(Int($0)) px" }
                )
            }
            ValueSlider(
                title: "Edge shift",
                value: $settings.edgeShift,
                range: DemoSettings.edgeShiftRange,
                step: 0.5,
                format: { "\($0.formatted(.number.precision(.fractionLength(1)))) px" }
            )
            ValueSlider(
                title: "Feather",
                value: $settings.feather,
                range: DemoSettings.featherRange,
                step: 0.5,
                format: { "\($0.formatted(.number.precision(.fractionLength(1)))) px" }
            )
        }

        Section {
            Toggle("Guided filter", isOn: $settings.usesGuidedFilter)
            if settings.usesGuidedFilter {
                Toggle("Automatic radius", isOn: $settings.usesAutomaticGuidedRadius)
                if !settings.usesAutomaticGuidedRadius {
                    ValueSlider(
                        title: "Radius",
                        value: $settings.guidedRadius,
                        range: DemoSettings.guidedRadiusRange,
                        step: 1.0,
                        format: { "\(Int($0)) px" }
                    )
                }
            }
        } header: {
            Text("Mask refinement")
        } footer: {
            Text("For rough or low-resolution masks. It can harm a precise mask.")
        }

        if settings.colorMethod == .blurFusion {
            Section {
                Picker("Large-pass scale", selection: $settings.largePassScale) {
                    ForEach(DemoSettings.LargePassScale.allCases) { scale in
                        Text(scale.title).tag(scale)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Speed")
            } footer: {
                Text("The large pass estimates smooth background colors, so a lower scale saves time with little loss.")
            }
        }

        Section {
            Button("Reset to recommended", action: onReset)
        }
    }
}

/// A slider with its title and current value on one line above it.
struct ValueSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let step: Float
    let format: (Float) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
        }
    }
}

/// The settings on iPhone. The medium height keeps the image visible while the user changes a value.
struct SettingsSheet: View {
    @Binding var settings: DemoSettings
    var showsVideoControls = false
    let onReset: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                SettingsSections(settings: $settings, showsVideoControls: showsVideoControls, onReset: onReset)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }
}

#Preview {
    @Previewable @State var settings = DemoSettings(configuration: MaskSource.visionForeground.recommendedConfiguration)
    Form {
        SettingsSections(settings: $settings, onReset: {})
    }
}

private extension DemoSettings.ColorMethod {
    var footer: String {
        switch self {
        case .consistent:
            "Changes an edge color only where the photo shows background in it, never more than a soft mask allows."
        case .consistentPhoto:
            "Follows the photo alone: removes more halo, and may touch subject colors where the photo is ambiguous."
        case .blurFusion:
            "The 0.3 method, driven by the mask alpha. A mask that is too thin can turn edges dark."
        }
    }
}
