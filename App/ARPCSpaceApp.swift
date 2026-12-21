import RealityKit
import SwiftUI

@main
struct ARPCSpaceApp: App {
    @StateObject private var catalog = CatalogStore()
    @StateObject private var spaces = SpaceStore()
    @StateObject private var settings = SettingsStore()

    init() {
        BillboardMarker.registerComponent()
    }

    var body: some SwiftUI.Scene {
        WindowGroup {
            HomeView()
                .environmentObject(catalog)
                .environmentObject(spaces)
                .environmentObject(settings)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}
