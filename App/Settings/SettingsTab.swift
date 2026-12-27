import SwiftUI

enum SettingsTab: String, Hashable, CaseIterable {
    case disk
    case general

    var title: String {
        switch self {
        case .disk: "Disk"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .disk: "externaldrive"
        case .general: "gearshape"
        }
    }

    var fill: Color {
        switch self {
        case .disk: .blue
        case .general: .indigo
        }
    }
}
