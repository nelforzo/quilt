import AppKit
import QuiltMedia
import SwiftUI

struct JobRow: View {
    let job: Job
    let queue: JobQueue

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 6) {
                phaseContent
            }

            Spacer(minLength: 8)

            if showsDismissIcon {
                Button {
                    queue.dismissJob(id: job.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
        )
    }

    private var showsDismissIcon: Bool {
        if case .completed = job.phase { return true }
        return false
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch job.phase {
        case .waiting:
            Image(systemName: "clock")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
        case .inspecting:
            ProgressView()
                .controlSize(.small)
        case .encoding:
            Image(systemName: "film")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch job.phase {
        case .waiting:
            VStack(alignment: .leading, spacing: 4) {
                Text(DisplayFormat.videoCount(job.inputURLs.count))
                    .font(.headline)
                Text("\(job.resolutionSetting.title) resolution · Waiting")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                cancelButton
                    .padding(.top, 2)
            }

        case .inspecting:
            VStack(alignment: .leading, spacing: 4) {
                Text(DisplayFormat.videoCount(job.inputURLs.count))
                    .font(.headline)
                Text("Inspecting… · \(job.resolutionSetting.title) resolution")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                cancelButton
                    .padding(.top, 2)
            }

        case .encoding(let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Stitching \(DisplayFormat.videoCount(job.inputURLs.count))")
                        .font(.headline)
                    Spacer(minLength: 8)
                    Text("\(Int((clampedProgress(progress.progress) * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: clampedProgress(progress.progress))
                    .progressViewStyle(.linear)

                HStack(spacing: 6) {
                    Text("Clip \(progress.clipIndex) of \(progress.clipCount)")
                    Text("·")
                    Text(DisplayFormat.resolution(progress.outputResolution))
                    Spacer(minLength: 8)
                    cancelButton
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

        case .completed(let completion):
            VStack(alignment: .leading, spacing: 5) {
                Text(completion.outputURL.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(completion.outputURL.path)

                Text(
                    "\(DisplayFormat.resolution(completion.resolution)) · "
                        + "\(DisplayFormat.duration(completion.duration)) · "
                        + "\(DisplayFormat.fileSize(completion.fileSize))"
                )
                .font(.callout)
                .foregroundStyle(.secondary)

                if let skipped = job.skippedSummary {
                    Text(skipped)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([completion.outputURL])
                    }
                    Button("Play") {
                        NSWorkspace.shared.open(completion.outputURL)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
            }

        case .failed(let failure):
            VStack(alignment: .leading, spacing: 5) {
                Text(failure.message)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(failure.message)

                if let skipped = job.skippedSummary {
                    Text(skipped)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("Dismiss") {
                    queue.dismissJob(id: job.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel") {
            queue.requestCancel(jobID: job.id)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Cancel this job")
    }

    private func clampedProgress(_ value: Double) -> Double {
        min(1, max(0, value))
    }
}
