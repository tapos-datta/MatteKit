import SwiftUI

@main
struct MatteDemoApp: App {
    @State private var model = DemoModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
