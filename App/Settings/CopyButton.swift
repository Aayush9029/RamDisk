import SwiftUI

struct CopyButton: View {
    let title: String
    let text: String
    @State private var copied = false

    var body: some View {
        SettingsActionButton(title: copied ? "Copied" : title) {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}
