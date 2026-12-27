# RamDisk

A macOS menu bar app that creates a RAM disk and lets coding agents work on it. The panel shows the disk use for each agent as a dot-matrix bar. Status: active.

## Commands

| Task | Command |
|------|---------|
| Build the website and guides | `cd web && bun run build` |
| Generate the Xcode project | `xcodegen generate` |
| Package tests | `swift test --package-path RamDiskKit` |
| Linux CLI tests | `cd linux/omarchy && bun test` |
| Debug build | `xcodebuild -project RamDisk.xcodeproj -scheme RamDisk -configuration Debug -derivedDataPath .derived build` |
| Release build | `xcodebuild -project RamDisk.xcodeproj -scheme RamDisk -configuration Release -derivedDataPath /tmp/ramdisk-derived CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application: Optimal Life Technologies, Inc (6Q29HJZ4AG)" OTHER_CODE_SIGN_FLAGS="--timestamp" build` |
| Distribution build | Add `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` to the Release build. If the helper keeps `get-task-allow`, sign `ramdisk-helper` and then the app again with `--options runtime --timestamp` before notarization. |
| Install | `ditto /tmp/ramdisk-derived/Build/Products/Release/RamDisk.app /Applications/RamDisk.app` |

`project.yml` is the source of the Xcode project. After a change to targets or build settings, run `xcodegen generate` and commit `RamDisk.xcodeproj`.

GitHub Pages serves `docs/` from `main`. Edit `web/`, rebuild, and commit the generated pages with the source.

## Architecture

- `App/`: the menu bar app (`com.optimalapps.RamDisk`, macOS 26). `AppModel` polls the helper and holds the UI state. `Panel/` is the glass panel, `Bar/DotBar.metal` is the SwiftUI shader for the dot-matrix bar, `Settings/` is the Settings window.
- `Helper/`: the entry point of `ramdisk-helper` and the launch agent template. One binary is the launch agent, the `ramdisk` CLI, and the MCP server (`ramdisk mcp`).
- `RamDiskKit/RamDiskCore`: models, the XPC protocol, `HelperConnection`, the category colors, and the suggestion logic. The app and the helper share it.
- `RamDiskKit/RamDiskEngine`: `HelperCore` (the actor that owns the disk state), `DiskManager` (`hdiutil` and `diskutil`), `UsageScanner`, `MemoryMonitor`, `AgentIntegrations`, `Workspaces`, and `MCPServer`.
- The app registers the helper with `SMAppService.agent` and talks to it through the Mach service `com.optimalapps.RamDisk.agent`. No administrator password is necessary, because `hdiutil attach ram://` runs as the user.
- The helper stores `config.json`, `bin/ramdisk`, `Snapshot/`, `TaskLogs/`, and `Overflow/` in `~/Library/Application Support/RamDisk`. Agent configurations point at the `bin/ramdisk` link.
- The CLI and MCP server send workspace requests through the helper actor. Workspace estimates survive restarts and snapshots. New requests fall back to private SSD storage when the helper, disk, or memory budget is unavailable. `ramdisk capture` also handles mid-stream overflow.
- `CommandLine.swift` lists every CLI command in `commands`, which makes the help. Keep the default help short: a command in the `more` group shows only in `ramdisk help all`. `Dashboard.swift` and `Terminal.swift` draw the colored screens for a terminal. Agents and scripts parse the piped output, so do not change its format or remove a command. `Setting.swift` names and validates the `ramdisk config` keys. The CLI rejects a value that the helper would clamp.
- `linux/omarchy` is a separate Bun implementation. `src/terminal.ts` and `src/dashboard.ts` draw the same terminal screens as the Swift CLI, so change both together. `src/settings.ts` has its setting rules, and `BarWidget.qml` runs the same CLI and shows its stderr as an error, so print notes on stdout.
- T3 Code manages its own shared MCP configuration. `AgentIntegrations` reads it. `RAMDISK_T3_TASK_LOGS=1` and `RAMDISK_ANTIGRAVITY_TASK_LOGS=1` on the respective MCP servers enable temporary APFS volumes for new Antigravity task folders independently. Keep existing folders and all durable provider state on disk.
- Each workspace carries extended attributes: the estimate, the process of the MCP server that made it, and the T3 Code thread. `WorkspacePolicy` removes a workspace after the retention period without changes, after 6 hours when its session ended, and after 10 minutes when T3 Code deleted its thread and root thread. `T3Threads` reads `~/.t3/userdata/statev2.sqlite` read-only; a failed read removes nothing. The rules cover the RAM disk and `Overflow/`.
- An idle workspace holds only a small part of its estimate (`WorkspaceAllocator.rightSize`), so the budget follows real use.
- `EventLog` appends workspace events to `events.jsonl` in the support folder. `ramdisk log` and `ramdisk workspaces` read the history and the live list.
- `Snapshot` skips sockets and pipes. One socket in a workspace must not fail the backup or block a helper update.
- The disk holds `agents/<claude|codex|antigravity|t3code|opencode>/<workspace>`, `builds/`, `caches/` and `tmp/`. `UsageCategory.relativePath` defines this layout.

## Rules

- Keep the App Sandbox off. macOS rejects a launch agent without a sandbox from a sandboxed app, and a sandboxed helper cannot run `hdiutil`.
- macOS binds an agent label to the first app path that registers it, and a later registration from a different path does not change it. Thus a Debug build has its own bundle ID (`com.optimalapps.RamDisk.debug`), label, and support folder (`RamDisk-Debug`). Run a Release build only from `/Applications`. If a label points at a deleted path, `sfltool resetbtm` clears all background item records.
- The app binary is `RamDisk` and the helper is `ramdisk-helper`. Do not name the helper `ramdisk`: the two names collide on a case-insensitive disk.
- The RAM disk can retain pages after files are deleted. `HelperCommand.reclaimMemory` saves a verified copy, makes a new disk, and restores the files. Keep the restoration marker until setup and recovery finish. Detach only after all child volumes have been saved and retired.
- The bar width is `DotBar.defaultColumns` cells of `DotBar.pitch` points. The panel width comes from these two values, so the shader cells stay square.
- `AgentIntegrations` edits the user's agent configuration files. Test it only with a temporary home folder.
- Only the user mounts the disk: the app, `ramdisk mount`, or "Mount at Login" when the app launches. The MCP server and `ramdisk workspace` never mount it, so an ejected disk stays ejected.
- The launch agent has `RunAtLoad` off, and launchd starts the helper on demand. Quit tries to save and eject the disk within a short timeout, unregisters the helper, and always exits cleanly; a busy volume or unresponsive helper stays mounted instead of force-ejecting or cancelling Quit.
