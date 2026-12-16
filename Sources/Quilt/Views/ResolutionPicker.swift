import QuiltCore
import SwiftUI

struct ResolutionPicker: View {
    @Binding var selection: ResolutionSetting

    var body: some View {
        Picker("Resolution", selection: $selection) {
            ForEach(ResolutionSetting.allCases) { setting in
                Text(setting.title).tag(setting)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help("Max uses the largest source resolution. Lower targets never upscale and apply to new drops.")
    }
}
