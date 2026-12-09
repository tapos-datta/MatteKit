import SwiftUI

/// The image area: the comparison, the mask, the picked photo, or a hint, over the chosen background.
struct ResultCanvas: View {
    let result: DemoResult?
    let photoPreview: CGImage?
    let status: DemoStatus
    let notice: String?
    let background: CanvasBackgroundStyle
    let showsMask: Bool

    var body: some View {
        ZStack {
            CanvasBackgroundView(style: background)
            content
        }
        .clipped()
        .overlay(alignment: .bottom) { statusOverlay }
        .overlay(alignment: .top) { noticeOverlay }
    }

    @ViewBuilder
    private var content: some View {
        if let result {
            if showsMask {
                SplitCompareView(left: nil, right: result.mask)
            } else {
                SplitCompareView(left: result.plain, right: result.refined)
            }
        } else if let photoPreview {
            SplitCompareView(left: nil, right: photoPreview)
        } else {
            ContentUnavailableView(
                "No photo",
                systemImage: "photo.on.rectangle",
                description: Text("Choose a photo below. The app bundles no sample photos.")
            )
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch status {
        case .idle:
            EmptyView()
        case .processing:
            ProgressView()
                .padding(10)
                .background(.regularMaterial, in: Capsule())
                .padding()
        case .message(let text):
            Text(text)
                .font(.callout)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
                .accessibilityIdentifier("statusMessage")
        }
    }

    @ViewBuilder
    private var noticeOverlay: some View {
        if let notice {
            Text(notice)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding()
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

#Preview("Hint") {
    ResultCanvas(result: nil, photoPreview: nil, status: .idle, notice: nil, background: CanvasBackgroundStyle(), showsMask: false)
}

#Preview("Message") {
    ResultCanvas(
        result: nil,
        photoPreview: SyntheticImages.render(SyntheticImages.scene().image),
        status: .message("Vision does not run in the Simulator. Choose “Own mask”, or run the app on an iPhone."),
        notice: "Saved to Photos",
        background: CanvasBackgroundStyle(),
        showsMask: false
    )
}
