import SwiftUI

@main
struct MatteDemoApp: App {
    @State private var model = DemoModel()
    @State private var liveModel = LiveCameraModel()

    var body: some Scene {
        WindowGroup {
            // `tabItem`, not `Tab`, because the app supports iOS 17.
            TabView {
                ContentView(model: model)
                    .tabItem { Label("Photo", systemImage: "photo") }
                LiveView(model: liveModel)
                    .tabItem { Label("Live", systemImage: "camera") }
            }
        }
    }
}
