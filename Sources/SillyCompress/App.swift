import SwiftUI

@main
struct SillyCompressApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .containerBackground(.regularMaterial, for: .window)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 680, height: 620)
    }
}
