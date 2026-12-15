import SwiftUI

@main
struct LotScannerApp: App {
    @StateObject private var lot = LotStore()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(lot)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task {
                    _ = PriceList.shared
                    await lot.runTestIfAsked()
                }
        }
    }
}
