<p align="center">
  <img src="assets/readme/ramdisk-icon.png" alt="RamDisk app icon" width="120" height="120">
  <h1 align="center">RamDisk for macOS</h1>
</p>

<p align="center">
  RamDisk is a native macOS menu bar app that gives your coding agents a disk in memory, and shows what each agent uses.
</p>

<p align="center">
  <img src="assets/readme/panel.png" alt="The RamDisk panel with Codex, OpenCode, T3 Code, and Claude Code on a 12 GB disk" width="560">
</p>

## Agents

Connect Claude Code, Codex, or OpenCode in Settings. Each agent can request a private scratch directory for temporary files, reproducible caches, or command output. Keep source code, worktrees, credentials, chat history, databases, build trees, and finished work on permanent storage. RamDisk leaves the system temporary directory alone.

- Choose a disk size from 1 GB to all the memory in your Mac. The disk takes memory only as it fills.
- See the disk use for each agent, and the memory pressure, in one panel.
- Turn on Keep Contents to save a verified copy before ejecting and restore it at the next mount.
- Use the `ramdisk` command line tool for the same actions in a terminal.

### T3 Code

Add `ramdisk` as a shared stdio MCP server in T3 Code. Copy the absolute command path from RamDisk’s General settings. Use `mcp` as its single argument and set `RAMDISK_CLIENT=t3code`. New sessions can call `ramdisk_create_workspace` with an estimated peak size in `expectedBytes`. Use the returned path, then call `ramdisk_remove_workspace` when finished. An existing session can use the CLI immediately.

To cache Antigravity task logs, set `RAMDISK_T3_TASK_LOGS=1` on that server. RamDisk can mount a temporary APFS volume at the new `.system_generated/tasks` folder of a T3 Antigravity session. Existing folders, session history, and neighboring files stay in place. Up to eight such volumes share the RAM disk’s capacity. RamDisk moves the logs back to the same path on the SSD after 30 minutes of inactivity, under pressure, when disabled, or before eject. A busy volume can delay this until writers close. If a file with the same name appears during the move, RamDisk preserves both versions and reports the recovery path.

### Terminal

```sh
rd="$HOME/Library/Application Support/RamDisk/bin/ramdisk"
"$rd" status
dir=$("$rd" workspace search --bytes 67108864)
printf '%s\n' "temporary output" > "$dir/result.txt"
"$rd" remove "$dir"

set -o pipefail
log=$(find . -type f -print | "$rd" capture files --bytes 33554432)
head -c 4096 "$log"
"$rd" remove "$(dirname "$log")"
```

Each request reserves its estimate, which defaults to 256 MiB. RamDisk withholds 20% of the volume from the allocation budget for unexpected growth and checks memory pressure and available memory. A new request goes to `~/Library/Application Support/RamDisk/Overflow` when the disk is ejected, the helper is offline, or the estimated size exceeds the budget. Neither the MCP server nor a workspace request mounts the disk.

The estimate determines where a workspace starts. Files in that directory can exceed the estimate. Use `capture` for long command output. It copies the existing bytes to the SSD and continues the same stream there if it outgrows its limit. An arbitrary application writing to an open file can still run out of space. Limit output by bytes before passing it back to an agent, since a single line can be very large.

### Saving and ejecting

With Keep Contents enabled, RamDisk checks for changes every ten minutes. It verifies a staged copy before replacing the previous backup in `~/Library/Application Support/RamDisk/Snapshot`. Eject through the app or `ramdisk eject`. RamDisk checks the final contents read-only and cancels a normal eject if the copy fails or files are busy. It keeps Antigravity log backups separately under `TaskLogs`. Unexpected power loss or a forced detach can lose writes since the last successful backup. Keep important files on the SSD.

## RAM Disk and SSD

Repeated writes to a temporary file can stay in memory. Backups, overflow, agent history, and macOS swap still write to the SSD. Start with a small disk and use the panel to check memory pressure and actual usage.

| Task | RAM disk against the SSD |
|---|---|
| **Save a file 1,000 times with a full flush (Node.js `fsync`)** | **27x faster** |
| **Save a file 1,000 times with `F_FULLFSYNC` (C)** | **20x faster** |
| **Write 2 GB** | **1.8x faster** |
| **Rewrite one file 20,000 times** | **1.6x faster** |
| Unpack a `node_modules` folder with 27,000 files | 1.1x faster |
| Delete 80,000 files | 1.1x faster |
| Create 20,000 small files, 200 `git commit`, `swift build` | the same |

Measured on a MacBook Pro with 48 GB of memory, as the median of three runs.

## Build

RamDisk needs macOS 26 and Xcode 26.

```sh
xcodegen generate
xcodebuild -project RamDisk.xcodeproj -scheme RamDisk -configuration Release build
```
