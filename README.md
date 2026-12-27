<p align="center"><img src="assets/readme/ramdisk-icon.png" alt="" width="96" height="96"></p>
<h1 align="center">RamDisk for Mac</h1>

RamDisk gives coding agents a place in memory for temporary files and command logs. Your code, chats and databases stay on disk.

[**Download for Mac**](https://github.com/Aayush9029/RamDisk/releases/latest) · [Website](https://aayush9029.github.io/RamDisk/) · [Setup guides](https://aayush9029.github.io/RamDisk/blog/)

<p>
  <img src="assets/readme/panel.jpg" alt="RamDisk showing example storage use for five coding agents" width="48%">
</p>

## Why I made it

My Mac averaged **557 GB of SSD writes a day** over 12 days. That included everything on the Mac. I wanted to stop writing the same temporary logs to the SSD over and over. [Here’s what I measured.](https://aayush9029.github.io/RamDisk/blog/ssd-writes/)

## Get started

1. Drag RamDisk to Applications and open it. Choose **Create Disk** to use the suggested size.
2. Add the [command line tool](#command-line) to your path.
3. Run `ramdisk workspace example --bytes 104857600` for a temporary folder with an estimated peak size of 100 MiB. Use the returned path for scratch files. Adjust idle cleanup in **Settings → General**.

RamDisk removes a folder that an agent leaves idle for a day, or for 6 hours after its session ends. When you delete a T3 Code thread, its folders go too. New folders use the SSD when RAM is low. Growing logs can switch to the SSD with [`ramdisk capture`](https://aayush9029.github.io/RamDisk/blog/capture-logs/). Ordinary open files stay where they started.

**Keep Contents** saves changes every ten minutes and before a safe eject. A crash can lose recent changes. Keep important files on disk.

Free and open source for Apple silicon Macs running macOS 26 or later.

## Command line

The app includes the `ramdisk` command. Open the app once, then add the command to a folder on your `PATH`:

```bash
mkdir -p ~/.local/bin
ln -s "$HOME/Library/Application Support/RamDisk/bin/ramdisk" ~/.local/bin/ramdisk
```

The link stays valid when you update the app.

Run `ramdisk` to see the disk, the memory and the agent folders. `ramdisk -w` keeps the view live, with keys to clear, eject, open and mount.

| Command | Result |
|---------|--------|
| `ramdisk [-w] [--json]` | See the disk |
| `ramdisk mount`, `ramdisk eject [--force]` | Create or eject the disk |
| `ramdisk clear <builds\|caches\|tmp> [--yes]` | Empty one folder. A script must add `--yes`. |
| `ramdisk config [setting] [value]` | Show or change the settings, such as `ramdisk config size 8GB` |
| `ramdisk agents [connect\|disconnect <agent>]` | Show or connect the agents |
| `ramdisk workspace`, `capture`, `remove` | Make a folder, save piped output, delete a folder |

`ramdisk help <command>` explains one command, and `ramdisk help all` lists the rest. Colors and bars appear only in a terminal. Piped output stays plain, and `NO_COLOR` turns the colors off.

| Setting | Values |
|---------|--------|
| `size` | `256MB` up to the memory of the Mac, such as `8GB` |
| `name` | Up to 27 letters, digits, spaces, hyphens and underscores |
| `mount-at-login`, `keep-contents`, `memory-alerts` | `on` or `off` |
| `retention` | `1h` to `365d`, or `off` |
| `disk-alert` | `1` to `99` percent, or `off` |

A new `size` or `name` does not change a mounted disk. It applies at the next mount, or when you run `ramdisk reclaim`. With `keep-contents` off, an eject deletes the files on the disk.

The exit code is 0 for success, 1 for a failure, 64 for incorrect arguments and 69 when the helper does not respond.

### Keeping temporary files across ejects

Leave **Keep Contents** enabled and use `ramdisk tmp` or choose **Open Temporary Folder**.
While mounted, hold Option in the menu to change **Show in Finder** to **Open Temporary Folder**.
The same path points to the managed volume’s `tmp` while
mounted and the verified SSD copy after eject. Files edited there while ejected
return on the next mount. Close writers before switching. Open file descriptors
stay with their original filesystem. This does not redirect macOS system temporary
directories or relocate active agent workspaces.

## Linux (Omarchy)

[`linux/omarchy`](linux/omarchy) is a separate, smaller version for Omarchy. It keeps `/tmp` in RAM with a size cap, shows usage in the bar, and clears the least recently used items when `/tmp` gets full. It has its own `ramdisk` command with the same style of `status` and `config`. See its [README](linux/omarchy/README.md).
