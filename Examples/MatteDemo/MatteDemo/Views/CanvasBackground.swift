import SwiftUI

/// The color behind the cutout. A dark or saturated background shows halo that a white one hides.
struct CanvasBackgroundStyle: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case checkerboard
        case white
        case black
        case darkGreen
        case magenta
        case custom

        var id: Self { self }

        var title: String {
            switch self {
            case .checkerboard: "Checkerboard"
            case .white: "White"
            case .black: "Black"
            case .darkGreen: "Dark green"
            case .magenta: "Magenta"
            case .custom: "Custom"
            }
        }
    }

    var kind = Kind.checkerboard
    var customColor = Color.orange

    /// The fill color, or `nil` for the checkerboard.
    var color: Color? {
        switch kind {
        case .checkerboard: nil
        case .white: .white
        case .black: .black
        case .darkGreen: Color(red: 0.05, green: 0.25, blue: 0.10)
        case .magenta: Color(red: 1.0, green: 0.0, blue: 1.0)
        case .custom: customColor
        }
    }
}

struct CanvasBackgroundView: View {
    let style: CanvasBackgroundStyle

    static let squareSize: CGFloat = 12.0

    var body: some View {
        if let color = style.color {
            color
        } else {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.92)))
                let columns = Int((size.width / Self.squareSize).rounded(.up))
                let rows = Int((size.height / Self.squareSize).rounded(.up))
                var squares = Path()
                for row in 0..<rows {
                    for column in 0..<columns where (row + column).isMultiple(of: 2) {
                        squares.addRect(CGRect(
                            x: CGFloat(column) * Self.squareSize,
                            y: CGFloat(row) * Self.squareSize,
                            width: Self.squareSize,
                            height: Self.squareSize
                        ))
                    }
                }
                context.fill(squares, with: .color(Color(white: 0.75)))
            }
        }
    }
}

struct BackgroundPicker: View {
    @Binding var style: CanvasBackgroundStyle

    var body: some View {
        Picker("Background", selection: $style.kind) {
            ForEach(CanvasBackgroundStyle.Kind.allCases) { kind in
                Text(kind.title).tag(kind)
            }
        }
        if style.kind == .custom {
            ColorPicker("Custom color", selection: $style.customColor, supportsOpacity: false)
        }
    }
}

/// How the result is shown: the background and the mask toggle.
struct ViewOptionsSection: View {
    @Binding var background: CanvasBackgroundStyle
    @Binding var showsMask: Bool

    var body: some View {
        Section("View") {
            BackgroundPicker(style: $background)
            Toggle("Show final mask", isOn: $showsMask)
        }
    }
}

#Preview {
    @Previewable @State var background = CanvasBackgroundStyle(kind: .custom)
    @Previewable @State var showsMask = false
    VStack(spacing: 0) {
        CanvasBackgroundView(style: background)
        Form {
            ViewOptionsSection(background: $background, showsMask: $showsMask)
        }
    }
}
