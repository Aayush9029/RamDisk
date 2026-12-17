<p align="center"><img src="assets/readme/ramdisk-icon.png" alt="" width="96" height="96"></p>
<h1 align="center">RamDisk for Mac</h1>

RamDisk gives coding agents a place in memory for temporary files and command logs. Your code, chats and databases stay on disk.

[**Download for Mac**](https://github.com/Aayush9029/RamDisk/releases/latest) · [Website](https://aayush9029.github.io/RamDisk/) · [Setup guides](https://aayush9029.github.io/RamDisk/blog/)

<p>
  <img src="assets/readme/panel.jpg" alt="RamDisk showing example storage use for five coding agents" width="48%">
  <img src="assets/readme/agents.jpg" alt="Agent connections and the Copy Prompt button in Settings" width="48%">
</p>

## Why I made it

My Mac averaged **557 GB of SSD writes a day** over 12 days. That included everything on the Mac. I wanted to stop writing the same temporary logs to the SSD over and over. [Here’s what I measured.](https://aayush9029.github.io/RamDisk/blog/ssd-writes/)

## Get started

1. Drag RamDisk to Applications and open it. Choose **Create Disk** to use the suggested size.
2. In **Settings → Agents**, connect Codex, Claude Code, Antigravity or OpenCode. For T3 Code, click **Copy Setup** and paste the request into a local thread.
3. Use **Copy Prompt** in a new session. The agent can now ask for a temporary folder.

RamDisk removes a folder that an agent leaves idle for a day, or for 6 hours after its session ends. When you delete a T3 Code thread, its folders go too. New folders use the SSD when RAM is low. Growing logs can switch to the SSD with [`ramdisk capture`](https://aayush9029.github.io/RamDisk/blog/capture-logs/). Ordinary open files stay where they started.

**Keep Contents** saves changes every ten minutes and before a safe eject. A crash can lose recent changes. Keep important files on disk.

Free and open source for Apple silicon Macs running macOS 26 or later.

## Linux (Omarchy)

[`linux/omarchy`](linux/omarchy) is a separate, smaller version for Omarchy. It keeps `/tmp` in RAM with a size cap, shows usage in the bar, and clears the least recently used items when `/tmp` gets full. See its [README](linux/omarchy/README.md).
