import RamDiskCore
import SwiftUI

/// The panel content for a mounted disk.
struct DiskView: View {
    let model: AppModel
    var dismiss: () -> Void

    @State private var isRevealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var disk: DiskState { model.disk }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(value: ByteFormat.string(disk.used), caption: "of \(ByteFormat.whole(disk.capacity)) · \(PercentFormat.string(disk.usedFraction)) used") {
                PanelMenu(model: model, dismiss: dismiss)
            }
            .animation(.snappy(duration: 0.3), value: disk.used)

            .help(workspaceSummary)

            if showsStatus {
                StatusLine(model: model)
                    .padding(.top, 5)
            }

            chart
                .padding(.top, 14)

            LegendGrid(model: model)
                .padding(.top, 10)

            Divider()
                .padding(.top, 14)

            HStack(spacing: 10) {
                MemoryRow(memory: model.status.memory, diskHeld: disk.memoryHeld)
                let suggestion = Suggestion.forPanel(status: model.status, clearing: model.clearing)
                if let action = suggestion.action {
                    Button(actionTitle(action)) {
                        switch action {
                        case .clear(let category): model.clear(category)
                        case .reclaim: model.reclaimMemory()
                        }
                    }
                    .buttonStyle(PanelButtonStyle())
                    .disabled(model.clearing != nil || model.isBusy)
                    .help(suggestion.text)
                }
            }
            .frame(minHeight: 24)
            .padding(.top, 10)
        }
        .task(id: model.introToken) {
            await playIntro()
        }
    }

    private func actionTitle(_ action: Suggestion.Action) -> String {
        switch action {
        case .clear(let category): "Clear \(category.displayName)"
        case .reclaim: "Reclaim \(ByteFormat.string(disk.reclaimable))"
        }
    }

    private var workspaceSummary: String {
        guard let budget = model.status.workspaceBudget else { return "Disk usage" }
        return StatusLine.availability(budget: budget, workspaces: model.status.workspaces)
    }

    private var showsStatus: Bool {
        switch model.status.activity {
        case .scanning: return false
        case .idle:
            if let freed = model.status.lastFreed, freed.bytes > 0, Date().timeIntervalSince(freed.date) < 8 { return true }
            return model.status.workspaceBudget == 0
        default: return true
        }
    }

    private var chart: some View {
        UsageChart(
            disk: disk,
            isRevealed: isRevealed,
            hovered: model.hovered,
            clearing: model.clearing,
            hover: { model.hovered = $0 }
        )
        .animation(reduceMotion ? nil : .smooth(duration: 0.7), value: isRevealed)
        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: disk)
    }

    private func playIntro() async {
        if !reduceMotion {
            isRevealed = false
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
        }
        isRevealed = true
    }
}

private struct UsageChart: View {
    static let width = CGFloat(DotBar.defaultColumns) * DotBar.pitch

    let disk: DiskState
    let isRevealed: Bool
    let hovered: UsageCategory?
    let clearing: UsageCategory?
    var hover: (UsageCategory?) -> Void

    private var revealedFraction: Double { isRevealed ? disk.usedFraction : 0 }

    /// A category can be too narrow to see. The other categories stay bright then, and the legend shows the selection.
    private var focused: UsageCategory? {
        hovered.flatMap { disk.share(of: $0) * Self.width >= 1 ? $0 : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            rail
            if disk.categories.contains(where: { $0.bytes > 0 }) {
                breakdown
                    .padding(.top, 12)
                    .help("Share of used space by category")
            }
        }
        .frame(width: Self.width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk use")
        .accessibilityValue("\(PercentFormat.string(disk.usedFraction)) of \(ByteFormat.string(disk.capacity))")
    }

    private var rail: some View {
        Rectangle()
            .fill(.primary.opacity(0.1))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(.primary.opacity(0.8))
                    .frame(width: Self.width * revealedFraction)
            }
            .frame(height: 6)
            .clipShape(.rect(cornerRadius: 2, style: .continuous))
    }

    private var breakdown: some View {
        HStack(spacing: 0) {
            ForEach(UsageCategory.displayOrder) { category in
                segment(category)
            }
        }
        .frame(width: Self.width, height: 18, alignment: .leading)
        .background(.primary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
        .contentShape(.rect)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hover(category(at: point.x))
            case .ended: hover(nil)
            }
        }
    }

    private func segment(_ category: UsageCategory) -> some View {
        let width = Self.width * disk.share(of: category)
        return Rectangle()
            .fill(category.chartColor)
            .overlay {
                if clearing == category {
                    ClearingPulse()
                }
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(.black.opacity(0.35))
                    .frame(width: width > 4 && width < Self.width - 1 ? 1 : 0)
            }
            .frame(width: isRevealed ? width : 0)
            .opacity(focused == nil || focused == category ? 1 : 0.28)
            .animation(.easeOut(duration: 0.15), value: focused)
    }

    private func category(at x: CGFloat) -> UsageCategory? {
        var end: CGFloat = 0
        for category in UsageCategory.displayOrder {
            end += Self.width * disk.share(of: category)
            if x < end { return category }
        }
        return nil
    }
}

private struct ClearingPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Color.white.opacity(0.3)
        } else {
            Color.white.phaseAnimator([0.0, 0.45]) { content, opacity in
                content.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 0.6)
            }
        }
    }
}

private enum PercentFormat {
    static func string(_ fraction: Double) -> String {
        if fraction <= 0 { return "0%" }
        if fraction < 0.01 { return "<1%" }
        if fraction > 0.99, fraction < 1 { return ">99%" }
        return "\(Int((fraction * 100).rounded()))%"
    }
}

private extension DiskState {
    var usedFraction: Double {
        guard capacity > 0 else { return 0 }
        return min(1, Double(used) / Double(capacity))
    }

    /// The part of the used space that the category holds, from 0 to 1.
    func share(of category: UsageCategory) -> Double {
        let total = categories.reduce(0.0) { $0 + Double($1.bytes) }
        return total > 0 ? Double(self[category].bytes) / total : 0
    }
}

private extension UsageCategory {
    /// The file system cost is neutral, because its red reads as a warning next to the T3 Code pink.
    var chartColor: Color {
        self == .system ? BarColor(0x677084).color : barColor.color
    }
}

private struct StatusLine: View {
    let model: AppModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            content
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .frame(height: 16, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        switch model.status.activity {
        case .creating:
            label("Creating the disk")
        case .ejecting:
            label("Ejecting")
        case .savingSnapshot:
            label("Saving a copy to the SSD")
        case .restoringSnapshot:
            label("Restoring the saved copy")
        case .scanning: EmptyView()
        case .clearing(let category, let path):
            label("Clearing \(category.displayName.lowercased())")
            pathText(path)
        case .idle:
            idle
        }
    }

    @ViewBuilder
    private var idle: some View {
        if let freed = model.status.lastFreed, Date().timeIntervalSince(freed.date) < 8, freed.bytes > 0 {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.green)
            label("Freed \(ByteFormat.string(freed.bytes)).")
        } else if model.status.workspaceBudget == 0 {
            Image(systemName: "externaldrive.fill").foregroundStyle(.orange)
            label("New workspaces use the SSD.")
        }
    }

    static func availability(budget: UInt64, workspaces: WorkspaceSummary?) -> String {
        guard let workspaces, workspaces.onDisk > 0 else { return "\(ByteFormat.string(budget)) available for new workspaces" }
        return "\(ByteFormat.string(budget)) available · \(ByteFormat.string(workspaces.diskBytes)) of workspaces on the SSD"
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .fontWeight(.medium)
            .foregroundStyle(.primary.opacity(0.88))
    }

    private func pathText(_ path: String) -> some View {
        Text(path)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.primary.opacity(0.4))
            .truncationMode(.middle)
    }
}

private struct LegendGrid: View {
    let model: AppModel

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(UsageCategory.displayOrder.filter { model.disk[$0].bytes > 0 }) { category in
                LegendRow(
                    category: category,
                    usage: model.disk[category],
                    share: model.disk.share(of: category),
                    isDimmed: model.hovered != nil && model.hovered != category,
                    isHighlighted: model.hovered == category,
                    hover: { model.hovered = $0 ? category : (model.hovered == category ? nil : model.hovered) },
                    reveal: { model.reveal(category) },
                    clear: { model.clear(category) }
                )
            }
        }
        .padding(.horizontal, -6)
    }
}

private struct LegendRow: View {
    let category: UsageCategory
    let usage: CategoryUsage
    let share: Double
    let isDimmed: Bool
    let isHighlighted: Bool
    var hover: (Bool) -> Void
    var reveal: () -> Void
    var clear: () -> Void

    var body: some View {
        Button(action: reveal) {
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(category.chartColor)
                    .frame(width: 3, height: 14)
                    .padding(.trailing, 7)
                CategoryIcon(category: category)
                    .padding(.trailing, 6)
                Text(category.displayName)
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Text(ByteFormat.string(usage.bytes))
                    .foregroundStyle(.primary.opacity(0.8))
                    .contentTransition(.numericText())
                    .fixedSize()
                if isHighlighted {
                    Text(PercentFormat.string(share))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }
            }
            .monospacedDigit()
            .font(.system(size: 12))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(.primary.opacity(isHighlighted ? 0.07 : 0), in: .rect(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isDimmed ? 0.5 : 1)
        .animation(.easeOut(duration: 0.15), value: isDimmed)
        .animation(.easeOut(duration: 0.15), value: isHighlighted)
        .onHover(perform: hover)
        .contextMenu {
            if category.relativePath != nil {
                Button("Show in Finder", systemImage: "folder", action: reveal)
            }
            if category.isClearable {
                Button("Clear \(category.displayName)", systemImage: "trash", role: .destructive, action: clear)
                    .disabled(usage.bytes == 0)
            }
        }
        .accessibilityLabel("\(category.displayName), \(ByteFormat.string(usage.bytes)), \(PercentFormat.string(share)) of used space")
        .accessibilityHint(category.detail(for: usage))
        .help(category.detail(for: usage))
    }
}

private struct MemoryRow: View {
    let memory: MemoryStats
    let diskHeld: UInt64

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(pressureColor).frame(width: 7, height: 7)
                .accessibilityLabel(pressureText)
            Text("Memory").fontWeight(.medium)
            Text("\(ByteFormat.string(memory.used)) of \(ByteFormat.whole(memory.total))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if memory.pressure != .normal {
                Text(pressureText).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .help("RamDisk holds \(ByteFormat.string(diskHeld)) of Mac memory.")
    }

    private var pressureColor: Color {
        switch memory.pressure {
        case .normal: .green
        case .warning: .yellow
        case .critical: .red
        }
    }

    private var pressureText: String {
        switch memory.pressure {
        case .normal: "Normal pressure"
        case .warning: "High pressure"
        case .critical: "Critical pressure"
        }
    }
}
