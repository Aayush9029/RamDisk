# RAM Disk for Omarchy

Keeps `/tmp` in RAM (a capped tmpfs). `ramdisk` shows and controls it in a terminal, and a monitor warns when it fills up.

Run `ramdisk version` to check the installed plugin version.

## Install

```bash
cp -r linux/omarchy ~/.config/omarchy/plugins/framework.ramdisk
cd ~/.config/omarchy/plugins/framework.ramdisk
./install.ts                      # CLI link, root helper + sudoers rule, monitor service
```

The bar widget is optional and off by default. The command and the monitor work without it:

```bash
omarchy plugin enable framework.ramdisk --section right   # show it
omarchy plugin disable framework.ramdisk                  # hide it
```

Do not run `omarchy plugin remove`, because the command runs from the plugin folder. Use `./install.ts --uninstall` first.

To update, copy the new files over the old ones and run the installer again:

```bash
cp -r linux/omarchy/. ~/.config/omarchy/plugins/framework.ramdisk/
~/.config/omarchy/plugins/framework.ramdisk/install.ts
```

The installer links the command to `~/.local/bin/ramdisk`. `./install.ts --uninstall` removes everything except the `/tmp` mount settings. Needs Bun.

## Command line

| Command | Result |
|---------|--------|
| `ramdisk` | Show the disk, its largest items and the memory use |
| `ramdisk -w` | The same screen, live, with a usage graph and keys to clear (`c`), open (`o`) and quit (`q`) |
| `ramdisk status [--json\|--text\|-w]` | The same screen in a terminal and JSON when piped. Also works when the monitor is stopped. |
| `ramdisk config [--json]` | Show the settings |
| `ramdisk config get <setting>` | Print one setting |
| `ramdisk config set <setting> <value>` | Change one setting. `ramdisk set` does the same. |
| `ramdisk clear [--all] [--dry-run]` | Remove unused items down to the target, or all of them. `--dry-run` only lists them. |
| `ramdisk path`, `ramdisk tmp` | Print `/tmp` |
| `ramdisk open` | Open `/tmp` in the file manager |

| Setting | Values |
|---------|--------|
| `auto-clear` | `on` or `off` |
| `threshold` | `50` to `99` percent |
| `target` | `10` to `95` percent, below the threshold |
| `min-age` | `1` to `1440` minutes since the last use |
| `size` | `1` to `64` GiB, applied live. A size below the current use is refused. |
| `backing` | `ram` or `ssd`, from the next boot |

`size` and `backing` run the root helper, so they need the installed sudo rule. There is no `mount` or `eject`: systemd
mounts `/tmp` at boot. The exit code is 0 for success, 1 for a failure and 64 for incorrect arguments.

Run the tests with `bun test` in this folder.

## How it works

- **Monitor** — `ramdisk daemon`, run by the `ramdisk.service` user unit. Samples free space with statfs
  every 2 s (tmpfs emits no "space changed" event, and fanotify would need root), rescans the per-item
  breakdown when inotify sees `/tmp` change, and warns or auto-clears at the threshold, re-arming once usage
  drops 5 points below it. Publishes `$XDG_RUNTIME_DIR/ramdisk/status.json`.
- **Bar widget** (optional) — `BarWidget.qml` watches that file (no polling) and runs `ramdisk` commands for its controls.
- **CLI** — `ramdisk`, described below. The bar uses the same commands.
- **Root helper** — `system/ramdisk-mount`, installed root-owned to `/usr/local/lib/ramdisk/`. It writes
  `/etc/systemd/system/tmp.mount.d/ramdisk.conf` and remounts `/tmp`, or masks `tmp.mount` to move `/tmp` to the
  SSD from the next boot. `/etc/sudoers.d/ramdisk` allows only that path without a password. It is bash
  because sudo would otherwise run a user-owned `bun` as root.

Clearing removes whole top-level items, least recently used first (`/tmp` is mounted `strictatime`, so file
access times are real). It never touches items another process has open, items used in the last 10 minutes (`min-age`),
other users' files, or session sockets and state (X11, tmux, ssh, Claude, AppImage mounts).

**Open /tmp** uses Folio's list view when Folio is the file manager: Folio's column view always starts at `/`.

Settings live in `~/.config/ramdisk/config.json`.
