import SwiftUI

/// Shows `left` and `right` on top of each other, split by a handle the user drags. Pinch zooms and drag
/// pans both images together, so that hair edges can be compared pixel by pixel. With no `left`, it shows
/// `right` alone. Double tap resets the zoom.
struct SplitCompareView: View {
    let left: CGImage?
    let right: CGImage

    static let maximumZoom: CGFloat = 32.0
    /// From this zoom on, pixels are drawn as squares instead of being smoothed.
    static let pixelZoom: CGFloat = 4.0
    static let handleWidth: CGFloat = 44.0

    @State private var split: CGFloat = 0.5
    @State private var zoom: CGFloat = 1.0
    @State private var zoomAtGestureStart: CGFloat?
    @State private var offset: CGSize = .zero
    @State private var offsetAtGestureStart: CGSize?

    var body: some View {
        GeometryReader { geometry in
            let splitX = geometry.size.width * split
            ZStack(alignment: .leading) {
                layer(right)
                if let left {
                    layer(left)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: splitX)
                        }
                    labels
                    handle(height: geometry.size.height)
                        .offset(x: splitX - Self.handleWidth / 2.0)
                        .highPriorityGesture(
                            DragGesture(coordinateSpace: .named("SplitCompareView"))
                                .onChanged { value in
                                    split = min(max(value.location.x / max(geometry.size.width, 1.0), 0.0), 1.0)
                                }
                        )
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .coordinateSpace(.named("SplitCompareView"))
            .gesture(magnifyGesture.simultaneously(with: panGesture))
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    zoom = 1.0
                    offset = .zero
                }
            }
        }
    }

    private func layer(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1.0)
            .resizable()
            .interpolation(zoom >= Self.pixelZoom ? .none : .high)
            .aspectRatio(contentMode: .fit)
            .scaleEffect(zoom)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var labels: some View {
        // A material capsule keeps the labels readable on every background, white and checkerboard included.
        HStack {
            label("Plain")
            Spacer()
            label("MatteKit")
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
    }

    private func handle(height: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(.white)
                .frame(width: 2)
                .shadow(radius: 1)
            Image(systemName: "arrow.left.and.right.circle.fill")
                .font(.title)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, .white)
                .accessibilityHidden(true)
        }
        .frame(width: Self.handleWidth, height: height)
        .contentShape(Rectangle())
        .accessibilityElement()
        .accessibilityLabel("Split")
        .accessibilityIdentifier("splitHandle")
        .accessibilityValue("\(Int((split * 100.0).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: split = min(split + 0.1, 1.0)
            case .decrement: split = max(split - 0.1, 0.0)
            @unknown default: break
            }
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomAtGestureStart ?? zoom
                zoomAtGestureStart = start
                zoom = min(max(start * value.magnification, 1.0), Self.maximumZoom)
            }
            .onEnded { _ in
                zoomAtGestureStart = nil
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let start = offsetAtGestureStart ?? offset
                offsetAtGestureStart = start
                offset = CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height)
            }
            .onEnded { _ in
                offsetAtGestureStart = nil
            }
    }
}

#Preview {
    let scene = SyntheticImages.scene()
    let photo = SyntheticImages.render(scene.image)!
    let mask = SyntheticImages.render(scene.mask)!
    return ZStack {
        CanvasBackgroundView(style: CanvasBackgroundStyle())
        SplitCompareView(left: mask, right: photo)
    }
}
