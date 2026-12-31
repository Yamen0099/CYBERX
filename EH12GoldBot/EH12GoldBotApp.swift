import SwiftUI

@main
struct EH12GoldBotApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
                .tint(EH.gold)
                .environment(\.layoutDirection, .rightToLeft)
        }
    }
}
