import AppKit
import SwiftUI
import QuiltMedia

@main
struct QuiltApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Quilt", id: "main") {
            ContentView(
                queue: appDelegate.queue,
                dropHighlight: appDelegate.dropHighlight
            ) { reopen in
                appDelegate.reopenMainWindow = reopen
            }
            .frame(minWidth: 560, minHeight: 420)
        }
        .defaultSize(width: 640, height: 520)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let queue = JobQueue()
    let dropHighlight = DropHighlight()
    var reopenMainWindow: (@MainActor () -> Void)?
    private var isTerminatingAfterConfirmation = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminatingAfterConfirmation else { return .terminateNow }
        guard queue.hasUnfinishedJobs else { return .terminateNow }

        let prompt = QuitPrompt(
            unfinishedCount: queue.unfinishedJobCount,
            hasProcessing: queue.activeJobID != nil
        )
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: prompt.confirmTitle)
        alert.addButton(withTitle: prompt.declineTitle)
        NSApp.activate()

        guard alert.runModal() == .alertFirstButtonReturn else {
            Task { @MainActor [weak self] in
                self?.reopenMainWindow?()
            }
            return .terminateCancel
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.queue.cancelAllForQuit()
            self.isTerminatingAfterConfirmation = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
