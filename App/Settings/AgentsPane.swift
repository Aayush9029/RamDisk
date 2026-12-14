import RamDiskCore
import SwiftUI

struct AgentsPane: View {
    let model: AppModel

    private static let retentionChoices = [0: "Never", 1: "After 1 hour", 6: "After 6 hours", 24: "After 1 day", 168: "After 1 week"]
    private static let command = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/\(RamDiskConstants.supportFolderName)/bin/ramdisk").path

    private static let instruction = """
    Use ramdisk_create_workspace for disposable output and give the estimated peak size in bytes. \
    Keep code, repositories, chat history, databases, secrets, builds and deliverables on permanent storage. \
    For verbose commands, use pipefail and pipe output to "\(command)" capture. Read only a byte-limited excerpt from the returned path. \
    Use one scratch directory for each task and remove it with ramdisk_remove_workspace when finished. Do not mount or eject the disk.
    """

    private static let t3Setup = """
    Use T3 Code’s shared MCP settings to enable a local stdio server named ramdisk for all projects. \
    Set the executable to "\(command)" with one argument, mcp. Set RAMDISK_CLIENT=t3code and RAMDISK_T3_TASK_LOGS=1 \
    on that server to include new Antigravity task logs. Keep other servers unchanged. Then check the connection.
    """

    var body: some View {
        SettingsPaneLayout {
            SettingsPanel {
                SettingsControlRow(
                    title: "Temporary Files",
                    description: "Connect an agent, then paste this prompt into a new session. Your projects and chats stay on the SSD.",
                    symbol: "text.bubble",
                    tint: .blue
                ) {
                    CopyButton(title: "Copy Prompt", text: Self.instruction)
                }
            }
            SettingsPanel {
                ForEach(model.status.agents) { agent in
                    if agent.id != model.status.agents.first?.id { SettingsCardDivider() }
                    SettingsControlRow(title: agent.kind.displayName, description: agent.detail) {
                        CategoryIcon(category: agent.kind.category, size: 26)
                    } control: {
                        connection(for: agent)
                    }
                }
            }
            SettingsPanel {
                SettingsControlRow(
                    title: "Remove Idle Workspaces",
                    description: "Delete an agent’s temporary folder after this period without changes. A folder whose session ended goes after 6 hours, and a folder of a deleted T3 Code thread goes after 10 minutes.",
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
        }
    }

    @ViewBuilder
    private func connection(for agent: AgentStatus) -> some View {
        if agent.kind == .t3Code {
            if agent.isConnected {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout.weight(.medium))
            } else if agent.isInstalled {
                CopyButton(title: "Copy Setup", text: Self.t3Setup)
            }
        } else {
            SettingsSwitch(isOn: agent.isConnected) { model.setAgent(agent.kind, connected: $0) }
                .disabled(!agent.isInstalled)
                .accessibilityLabel(agent.kind.displayName)
        }
    }
}
