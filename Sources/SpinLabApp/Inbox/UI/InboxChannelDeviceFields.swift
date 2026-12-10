import SwiftUI

/// Which device each channel measured, asked when one Sample owns several channels of an RT file. The
/// values start from the file name; nothing is guessed from the channel number.
struct InboxChannelDeviceFields: View {
    let channels: [String]
    let disabled: Bool
    /// The file name says the whole piece was measured, so a blank field means that.
    let wholePiece: Bool
    let device: (String) -> Binding<String>

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.sm) {
                ForEach(channels, id: \.self) { channel in
                    Text("\(channel) device")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField(wholePiece ? "wafer" : "e.g. 30deg", text: device(channel))
                        .disabled(disabled)
                        .accessibilityIdentifier("inbox.channelDevice.\(channel)")
                }
            }
            if !wholePiece && channels.contains(where: { device($0).wrappedValue.isEmpty }) {
                Text("Without a device for every channel that has data, the file is stored but no dataset is made.")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }
}
