import CoreImage
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Picks the photo, the mask source and, for "Own mask", the mask image.
struct PhotoInputSection: View {
    @Bindable var model: DemoModel
    @State private var photoItem: PhotosPickerItem?
    @State private var maskItem: PhotosPickerItem?
    @State private var isImportingMask = false

    var body: some View {
        // The picker label closure is Sendable, so it cannot read the main-actor model itself.
        let photoTitle = model.photo == nil ? "Choose photo" : "Change photo"
        Section {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label(photoTitle, systemImage: "photo")
            }
            Picker("Mask", selection: $model.source) {
                ForEach(MaskSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            if model.source == .ownMask {
                PhotosPicker(selection: $maskItem, matching: .images) {
                    Label("Mask from Photos", systemImage: "circle.lefthalf.filled")
                }
                Button {
                    isImportingMask = true
                } label: {
                    Label("Mask from Files", systemImage: "folder")
                }
            }
        } header: {
            Text("Input")
        } footer: {
            if model.source == .ownMask {
                Text(model.ownMask == nil ? "A mask is a gray image: white is the subject, black is the background." : "Mask picked.")
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { model.photo = await load(item, kind: "photo") }
        }
        .onChange(of: maskItem) { _, item in
            guard let item else { return }
            Task { model.ownMask = await load(item, kind: "mask") }
        }
        .fileImporter(isPresented: $isImportingMask, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                model.ownMask = importImage(at: url)
            case .failure(let error):
                model.show(notice: error.localizedDescription)
            }
        }
    }

    private func load(_ item: PhotosPickerItem, kind: String) async -> CIImage? {
        do {
            guard let data = try await item.loadTransferable(type: Data.self), let image = ImageLoading.image(from: data) else {
                model.show(notice: "The \(kind) could not be read.")
                return nil
            }
            return image
        } catch {
            model.show(notice: error.localizedDescription)
            return nil
        }
    }

    private func importImage(at url: URL) -> CIImage? {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let data = try? Data(contentsOf: url), let image = ImageLoading.image(from: data) else {
            model.show(notice: "The mask could not be read.")
            return nil
        }
        return image
    }
}

enum ImageLoading {
    /// Decodes an image file, turns it upright by its EXIF orientation, and moves it to the origin.
    /// The data is decoded lazily, so a 12 MP photo costs no memory until it is rendered.
    static func image(from data: Data) -> CIImage? {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        let extent = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    }
}

#Preview {
    Form {
        PhotoInputSection(model: .preview())
    }
}
