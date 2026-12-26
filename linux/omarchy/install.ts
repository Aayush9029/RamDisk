#!/usr/bin/env bun
// Installs the RAM disk plugin's system pieces: CLI link, root helper + sudoers rule, monitor service.
// Re-run after changing anything under system/. Pass --uninstall to remove them all.

import { $ } from "bun"
import { homedir, userInfo } from "node:os"
import { join } from "node:path"

const here = import.meta.dir
const home = homedir()
const user = userInfo().username
const units = join(home, ".config/systemd/user")
const uninstall = process.argv.includes("--uninstall")

if (uninstall) {
  await $`systemctl --user disable --now ramdisk.service`.nothrow()
  await $`rm -f ${units}/ramdisk.service ${home}/.local/bin/ramdisk`
  await $`sudo rm -rf /usr/local/lib/ramdisk /etc/sudoers.d/ramdisk`
  await $`systemctl --user daemon-reload`
  console.log("Removed. /tmp keeps its current mount settings (/etc/systemd/system/tmp.mount.d/ramdisk.conf).")
  process.exit(0)
}

await $`mkdir -p ${home}/.local/bin`
await $`ln -sfn ${here}/bin/ramdisk.ts ${home}/.local/bin/ramdisk`
await $`sudo install -D -o root -g root -m 0755 ${here}/system/ramdisk-mount /usr/local/lib/ramdisk/ramdisk-mount`

const rule = `${user} ALL=(root) NOPASSWD: /usr/local/lib/ramdisk/ramdisk-mount\n`
await $`echo ${rule} | sudo tee /etc/sudoers.d/ramdisk.new >/dev/null`
await $`sudo visudo -cf /etc/sudoers.d/ramdisk.new >/dev/null`
await $`sudo chmod 0440 /etc/sudoers.d/ramdisk.new`
await $`sudo mv /etc/sudoers.d/ramdisk.new /etc/sudoers.d/ramdisk`

await $`install -D -m 0644 ${here}/system/ramdisk.service ${units}/ramdisk.service`
await $`systemctl --user daemon-reload`
await $`systemctl --user enable --now ramdisk.service`
await $`systemctl --user restart ramdisk.service`
console.log("Installed. Monitor:", (await $`systemctl --user is-active ramdisk.service`.nothrow().text()).trim())
