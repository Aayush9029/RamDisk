import RamDiskCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let model: AppModel

    @AppStorage("settingsTab") private var selectedTab: SettingsTab = .disk
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: sidebarSelection) {
                sidebarRow(.disk)
                sidebarRow(.general)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(SettingsLayout.sidebarWidth)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            // Two fixed columns in a fixed window can put AppKit in a layout loop that widens the window until it aborts.
            pane
                .id(selectedTab)
                .transition(.opacity)
                .navigationTitle(selectedTab.title)
        }
        .navigationSplitViewStyle(.balanced)
        .animation(.easeOut(duration: 0.16), value: selectedTab)
        .alert("RamDisk", isPresented: Binding(
            get: { model.isSettingsVisible && model.errorMessage != nil },
            set: { if !$0 { model.dismissError() } }
        )) {
            Button("OK", role: .cancel) { model.dismissError() }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var sidebarSelection: Binding<SettingsTab?> {
        Binding(get: { selectedTab }, set: { selectedTab = $0 ?? selectedTab })
    }

    private func sidebarRow(_ tab: SettingsTab) -> some View {
        HStack(spacing: 11) {
            SettingsIconTile(symbol: tab.symbol, fill: tab.fill, size: 25)
            Text(tab.title)
                .font(.body.weight(.medium))
        }
        .padding(.vertical, 5)
        .tag(tab)
    }

    @ViewBuilder
    private var pane: some View {
        switch selectedTab {
        case .disk: DiskPane(model: model)
        case .general: GeneralPane(model: model)
        }
    }
}

private struct DiskPane: View {
    let model: AppModel

    @State private var name = ""
    @State private var size = 0.0
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled

    private static let step = Double(DiskConfiguration.gigabyte / 2)

    private var configuration: DiskConfiguration { model.status.configuration }
    private var steppedSize: Double { (size / Self.step).rounded() * Self.step }

    var body: some View {
        SettingsPaneLayout {
            SettingsPanel {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(ByteFormat.whole(UInt64(steppedSize)))
                            .font(.system(size: 27, weight: .semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("of \(ByteFormat.whole(model.physicalMemory)) memory")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((steppedSize / Double(model.physicalMemory) * 100).rounded()))%")
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .animation(.snappy(duration: 0.2), value: steppedSize)

                    DotBar(
                        widths: AnimatableVector(values: [steppedSize / Double(model.physicalMemory)]),
                        scan: 0,
                        colors: [BarColor(0x3D8BFF)],
                        rows: 9
                    )
                    .animation(.spring(duration: 0.35, bounce: 0.1), value: steppedSize)

                    PanelSlider(
                        value: $size,
                        range: Self.step * 2...Double(model.physicalMemory),
                        step: Self.step,
                        tint: .accentColor,
                        onEnded: commitSize
                    )
                    .accessibilityLabel("Disk size")
                    .accessibilityValue(ByteFormat.whole(UInt64(steppedSize)))

                    HStack(spacing: 12) {
                        if steppedSize > Double(model.physicalMemory) * 0.3 {
                            Label("A large disk can make macOS write more to swap.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        } else {
                            Text("The disk uses memory as it fills. New workspaces use the SSD when memory runs low.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if UInt64(steppedSize) != model.suggestedSize {
                            Button("Use \(ByteFormat.whole(model.suggestedSize))") {
                                size = Double(model.suggestedSize)
                                commitSize()
                            }
                            .controlSize(.small)
                            .help("Use the suggested size for this Mac")
                        }
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: CGFloat(DotBar.defaultColumns) * DotBar.pitch)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
            }

            SettingsPanel {
                SettingsControlRow(title: "Name", symbol: "externaldrive", tint: .blue) {
                    SettingsTextField(placeholder: "RamDisk", text: $name, isMonospaced: false)
                        .frame(width: 200)
                        .onSubmit(commitName)
                }

                SettingsCardDivider()

                SettingsControlRow(title: "Mount at Login", description: "Open RamDisk and mount the disk when you sign in.", symbol: "power", tint: .gray) {
                    SettingsSwitch(isOn: launchesAtLogin && configuration.mountAtLogin, onChange: setMountAtLogin)
                        .accessibilityLabel("Mount at login")
                }

                SettingsCardDivider()

                SettingsControlRow(
                    title: "Keep Contents",
                    description: "Save changes to the SSD every 10 minutes and before ejecting. Restore them the next time the disk mounts.",
                    symbol: "clock.arrow.circlepath",
                    tint: .green
                ) {
                    SettingsSwitch(isOn: configuration.keepContents) { value in
                        model.update { $0.keepContents = value }
                    }
                    .accessibilityLabel("Keep contents")
                }
            }

            if model.needsRemount {
                SettingsPanel {
                    SettingsControlRow(
                        title: "Remount Necessary",
                        description: configuration.keepContents
                            ? "The mounted disk uses the old name or size. A remount restores its contents."
                            : "The mounted disk uses the old name or size. A remount erases the disk.",
                        symbol: "exclamationmark.triangle",
                        tint: .orange
                    ) {
                        SettingsActionButton(title: "Remount", action: model.remount)
                            .disabled(model.isBusy)
                    }
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: configuration) { load() }
    }

    private func load() {
        name = configuration.volumeName
        size = Double(configuration.sizeBytes)
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func setMountAtLogin(_ enabled: Bool) {
        if enabled && SMAppService.mainApp.status != .enabled {
            do {
                try SMAppService.mainApp.register()
            } catch {
                if SMAppService.mainApp.status != .requiresApproval {
                    model.errorMessage = error.localizedDescription
                    return
                }
            }
            if SMAppService.mainApp.status == .requiresApproval { model.openLoginItems() }
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
        model.update { $0.mountAtLogin = enabled }
    }

    private func commitName() {
        name = DiskConfiguration.sanitizedName(name)
        model.update { $0.volumeName = name }
    }

    private func commitSize() {
        size = steppedSize
        model.update { $0.sizeBytes = UInt64(size) }
    }
}

private struct GeneralPane: View {
    let model: AppModel

    private static let retentionChoices = [0: "Never", 1: "After 1 hour", 6: "After 6 hours", 24: "After 1 day", 168: "After 1 week"]
    private static let alertChoices = [0: "Off", 75: "At 75%", 90: "At 90%", 95: "At 95%"]

    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled

    private static let toolPath = "~/Library/Application Support/\(RamDiskConstants.supportFolderName)/bin/ramdisk"

    var body: some View {
        SettingsPaneLayout {
            SettingsPanel {
                SettingsControlRow(
                    title: "Launch at Login",
                    description: "Open RamDisk automatically when you log in.",
                    symbol: "power",
                    tint: .gray
                ) {
                    SettingsSwitch(isOn: launchesAtLogin, onChange: setLaunchesAtLogin)
                }
            }

            SettingsPanel {
                SettingsControlRow(
                    title: "Disk Almost Full",
                    description: "Send a notification when the disk reaches this level.",
                    symbol: "externaldrive.badge.exclamationmark",
                    tint: .orange
                ) {
                    SettingsMenuPicker(
                        values: Self.alertChoices.keys.sorted(),
                        selection: model.status.configuration.diskAlertPercent,
                        title: { Self.alertChoices[$0] ?? "At \($0)%" }
                    ) { percent in
                        model.update { $0.diskAlertPercent = percent }
                    }
                }

                SettingsCardDivider()

                SettingsControlRow(
                    title: "High Memory Pressure",
                    description: "Send a notification when macOS reports high memory pressure.",
                    symbol: "gauge.with.needle",
                    tint: .pink
                ) {
                    SettingsSwitch(isOn: model.status.configuration.memoryAlerts) { value in
                        model.update { $0.memoryAlerts = value }
                    }
                }
            }

            SettingsPanel {
                SettingsControlRow(
                    title: "Remove Idle Workspaces",
                    description: "Remove temporary workspaces after this long without changes.",
                    symbol: "trash",
                    tint: .red
                ) {
                    SettingsMenuPicker(
                        values: Self.retentionChoices.keys.sorted(),
                        selection: model.status.configuration.workspaceRetentionHours,
                        title: { Self.retentionChoices[$0] ?? "\($0) hours" }
                    ) { hours in
                        model.update { $0.workspaceRetentionHours = hours }
                    }
                }
            }

            SettingsPanel {
                SettingsControlRow(title: "Command Line Tool", description: Self.toolPath, symbol: "terminal", tint: .black) {
                    CopyButton(title: "Copy Path", text: (Self.toolPath as NSString).expandingTildeInPath)
                }
            }
        }
    }

    private func setLaunchesAtLogin(_ isOn: Bool) {
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            if SMAppService.mainApp.status != .requiresApproval { model.errorMessage = error.localizedDescription }
        }
        if SMAppService.mainApp.status == .requiresApproval { model.openLoginItems() }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }
}
