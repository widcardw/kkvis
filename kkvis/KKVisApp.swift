import SwiftUI

@main struct KKVisApp: App {
#if os(macOS)
    @State private var keyDisplayModel = KeyDisplayModel()
    @State private var keyOverlayController = KeyOverlayController()
#endif

    var body: some Scene {
#if os(macOS)
        WindowGroup("按键可视化") {
            ContentView(model: keyDisplayModel, overlayController: keyOverlayController)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 680, height: 700)
#else
        WindowGroup {
            ContentView()
        }
#endif
    }
}
