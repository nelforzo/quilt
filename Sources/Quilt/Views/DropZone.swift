import SwiftUI

struct DropZone: View {
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "film.stack")
                .font(.system(size: 42, weight: .regular))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary)

            Text("Drop videos here")
                .font(.title2.weight(.semibold))

            Text("Drop one or more videos. Each drop becomes one video, sorted oldest first and stitched together.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .padding(14)
        )
        .accessibilityElement(children: .combine)
    }
}
