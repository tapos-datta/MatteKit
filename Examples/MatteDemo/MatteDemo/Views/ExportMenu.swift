import SwiftUI

/// Saves the PNG cutout to Photos or opens the share sheet.
struct ExportMenu: View {
    let model: DemoModel

    var body: some View {
        Menu {
            if let result = model.result {
                ShareLink(
                    item: PNGExport(matte: result.matte),
                    preview: SharePreview("Cutout", image: Image(decorative: result.refined, scale: 1.0))
                ) {
                    Label("Share PNG", systemImage: "square.and.arrow.up")
                }
                Button {
                    Task { await model.saveToPhotos() }
                } label: {
                    Label("Save to Photos", systemImage: "photo.badge.plus")
                }
            }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .disabled(model.result == nil)
    }
}
