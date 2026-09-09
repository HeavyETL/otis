import AppKit
import SwiftUI

extension Logo {
    static func image(
        _ mode: DictationMode,
        pointSize: CGFloat
    ) -> NSImage? {
        let svg = switch mode {
        case .verbatim: Logo.verbatim
        case .dictation: Logo.dictation
        case .command: Logo.command
        }
        guard let data = svg.data(using: .utf8),
              let image = NSImage(data: data)
        else { return nil }
        image.size = NSSize(
            width: pointSize,
            height: pointSize
        )
        image.isTemplate = true
        return image
    }
}

struct LogoMark: View {
    var size: CGFloat
    var mode: DictationMode = .command

    var body: some View {
        Group {
            if let nsImage = Logo.image(
                mode,
                pointSize: size
            ) {
                Image(nsImage: nsImage)
                    .renderingMode(.template)
                    .resizable()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "waveform")
                    .resizable()
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}
