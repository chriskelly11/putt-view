import SwiftUI

@main
struct PuttingSimApp: App {
    @StateObject private var store = SessionStore()

    var body: some Scene {
        WindowGroup {
            CounterView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
