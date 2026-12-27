import RamDiskCore
import SwiftUI

extension UsageCategory {
    var barColor: BarColor { BarColor(hexColor) }

    var symbol: String {
        switch self {
        case .claudeCode: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .antigravity: "arrow.up"
        case .t3Code: "bolt.fill"
        case .openCode: "curlybraces"
        case .builds: "hammer.fill"
        case .caches: "shippingbox.fill"
        case .temp: "clock.fill"
        case .other: "doc.fill"
        case .system: "gearshape.fill"
        }
    }

    var appIcon: String? {
        switch self {
        case .claudeCode: "AgentClaudeCode"
        case .codex: "AgentCodex"
        case .antigravity: "AgentAntigravity"
        case .t3Code: "AgentT3Code"
        case .openCode: "AgentOpenCode"
        case .builds: "IconBuilds"
        case .caches: "IconCaches"
        case .system: "IconSystem"
        default: nil
        }
    }

    var itemNoun: (one: String, many: String) {
        switch self {
        case .claudeCode, .codex, .antigravity, .t3Code, .openCode: ("workspace", "workspaces")
        case .builds: ("build folder", "build folders")
        default: ("item", "items")
        }
    }

    func detail(for usage: CategoryUsage) -> String {
        switch self {
        case .system:
            return "APFS keeps this space for its own records."
        default:
            guard usage.itemCount > 0 else { return "Empty." }
            let noun = usage.itemCount == 1 ? itemNoun.one : itemNoun.many
            guard usage.itemCount > 1, let largest = usage.largestName else {
                return "\(usage.itemCount) \(noun)."
            }
            return "\(usage.itemCount) \(noun). The largest is \(largest) at \(ByteFormat.string(usage.largestBytes))."
        }
    }
}

/// An agent shows its app icon. Each other category shows a symbol in its bar color.
struct CategoryIcon: View {
    let category: UsageCategory
    var size: CGFloat = 14

    var body: some View {
        if let appIcon = category.appIcon {
            Image(appIcon)
                .resizable()
                .interpolation(.high)
                .padding(category == .antigravity ? size * 0.08 : 0)
                .frame(width: size, height: size)
                .background {
                    if category == .antigravity {
                        RoundedRectangle(cornerRadius: size * 0.225).fill(.white)
                    }
                }
                .overlay {
                    if category.agent != nil {
                        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                            .strokeBorder(.primary.opacity(0.18), lineWidth: 0.5)
                    }
                }
                .accessibilityHidden(true)
        } else {
            Image(systemName: category.symbol)
                .font(.system(size: size * 0.7, weight: .semibold))
                .foregroundStyle(category.barColor.color)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}
