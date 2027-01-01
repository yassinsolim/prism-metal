import SwiftUI

@main
struct PrismMetalApp: App {
    @State private var model = StudioModel()

    var body: some Scene {
        WindowGroup {
            StudioView(model: model)
                .preferredColorScheme(.dark)
                .tint(.orange)
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 760)
        #endif
    }
}
