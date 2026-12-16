import SwiftUI

@main
struct QuiltApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Text("Quilt")
                    .font(.largeTitle.weight(.semibold))
                Text("Drop videos here")
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 560, minHeight: 420)
        }
        .windowResizability(.contentMinSize)
    }
}
