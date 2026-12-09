import CoreTransferable
import MatteKit
import UniformTypeIdentifiers

/// The cutout as a PNG file for the share sheet. The PNG is encoded only when the user shares it, because
/// encoding a 12 MP cutout takes about half a second.
struct PNGExport: Transferable {
    let matte: MatteResult

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { export in
            try export.matte.pngData()
        }
        .suggestedFileName("cutout.png")
    }
}
