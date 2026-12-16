import AppKit
import QuiltCore
import QuiltMedia
import SwiftUI

struct ContentView: View {
    let queue: JobQueue
    let dropHighlight: DropHighlight
    let registerReopen: (@escaping @MainActor () -> Void) -> Void

    @Environment(\.openWindow) private var openWindow

    init(
        queue: JobQueue,
        dropHighlight: DropHighlight,
        registerReopen: @escaping (@escaping @MainActor () -> Void) -> Void = { _ in }
    ) {
        self.queue = queue
        self.dropHighlight = dropHighlight
        self.registerReopen = registerReopen
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                Divider()
                queueArea
            }

            if dropHighlight.isTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(.easeInOut(duration: 0.12), value: dropHighlight.isTargeted)
        .dropDestination(for: URL.self) { urls, _ in
            let _ = queue.enqueue(urls: urls)
            return true
        } isTargeted: { targeted in
            dropHighlight.isTargeted = targeted
        }
        .onAppear {
            registerReopen {
                openWindow(id: "main")
            }
        }
        .alert(
            alertTitle(for: queue.pendingConfirmation),
            isPresented: confirmationPresented,
            presenting: queue.pendingConfirmation
        ) { prompt in
            Button(confirmTitle(for: prompt), role: .destructive) {
                Task { await queue.confirm(prompt) }
            }
            Button(declineTitle(for: prompt), role: .cancel) {
                queue.declinePendingConfirmation()
            }
        } message: { prompt in
            Text(promptMessage(for: prompt))
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            ResolutionPicker(selection: resolutionBinding)

            Text("Drop one or more videos anywhere — each drop becomes one video.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help("Dropped videos are sorted oldest first and stitched into one video.")

            Spacer(minLength: 8)

            Button("Clear Finished") {
                queue.clearFinished()
            }
            .controlSize(.small)
            .disabled(!hasFinishedJobs)
            .help("Remove completed and failed jobs from the list")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var resolutionBinding: Binding<ResolutionSetting> {
        Binding(
            get: { queue.resolutionSetting },
            set: { queue.resolutionSetting = $0 }
        )
    }

    private var hasFinishedJobs: Bool {
        queue.jobs.contains(where: \.isFinished)
    }

    // MARK: - Queue

    @ViewBuilder
    private var queueArea: some View {
        if queue.jobs.isEmpty {
            DropZone(isTargeted: dropHighlight.isTargeted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(queue.jobs) { job in
                        JobRow(job: job, queue: queue)
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Confirmation alert

    private var confirmationPresented: Binding<Bool> {
        Binding(
            get: { queue.pendingConfirmation != nil },
            set: { isPresented in
                if !isPresented {
                    queue.declinePendingConfirmation()
                }
            }
        )
    }

    private func alertTitle(for prompt: ConfirmationPrompt?) -> String {
        switch prompt {
        case .cancelJob(let cancel):
            cancel.title
        case .quit(let quit):
            quit.title
        case nil:
            ""
        }
    }

    private func promptMessage(for prompt: ConfirmationPrompt) -> String {
        switch prompt {
        case .cancelJob(let cancel):
            cancel.message
        case .quit(let quit):
            quit.message
        }
    }

    private func confirmTitle(for prompt: ConfirmationPrompt) -> String {
        switch prompt {
        case .cancelJob(let cancel):
            cancel.confirmTitle
        case .quit(let quit):
            quit.confirmTitle
        }
    }

    private func declineTitle(for prompt: ConfirmationPrompt) -> String {
        switch prompt {
        case .cancelJob(let cancel):
            cancel.declineTitle
        case .quit(let quit):
            quit.declineTitle
        }
    }
}
