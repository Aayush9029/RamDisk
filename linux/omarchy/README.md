# RAM Disk for Omarchy

Keeps `/tmp` in RAM (a capped tmpfs) and shows it in the Omarchy bar. Click the bar item for usage and
actions; ••• opens the settings: keep `/tmp` in RAM or on the SSD, its size, when to warn, and auto-clear.

## Install

```bash
cp -r linux/omarchy ~/.config/omarchy/plugins/framework.ramdisk
cd ~/.config/omarchy/plugins/framework.ramdisk
./install.ts                      # CLI link, root helper + sudoers rule, monitor service
omarchy bar put framework.ramdisk --section right
```

`./install.ts --uninstall` removes everything except the `/tmp` mount settings. Needs Bun.

## How it works

- **Monitor** — `ramdisk daemon`, run by the `ramdisk.service` user unit. Samples free space with statfs
  every 2 s (tmpfs emits no "space changed" event, and fanotify would need root), rescans the per-item
  breakdown when inotify sees `/tmp` change, and warns or auto-clears at the threshold, re-arming once usage
  drops 5 points below it. Publishes `$XDG_RUNTIME_DIR/ramdisk/status.json`.
- **Bar widget** — `BarWidget.qml` watches that file (no polling) and runs `ramdisk` commands for its controls.
- **CLI** — `ramdisk status | clear [--all] | set auto-clear|threshold|size|backing <v> | open`.
- **Root helper** — `system/ramdisk-mount`, installed root-owned to `/usr/local/lib/ramdisk/`. It writes
  `/etc/systemd/system/tmp.mount.d/ramdisk.conf` and remounts `/tmp`, or masks `tmp.mount` to move `/tmp` to the
  SSD from the next boot. `/etc/sudoers.d/ramdisk` allows only that path without a password. It is bash
  because sudo would otherwise run a user-owned `bun` as root.

Clearing removes whole top-level items, least recently used first (`/tmp` is mounted `strictatime`, so file
access times are real). It never touches items another process has open, items used in the last 10 minutes,
other users' files, or session sockets and state (X11, tmux, ssh, Claude, AppImage mounts).

**Open /tmp** uses Folio's list view when Folio is the file manager: Folio's column view always starts at `/`.

Settings live in `~/.config/ramdisk/config.json`.
