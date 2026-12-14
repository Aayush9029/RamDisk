export type Article = {
  group: "start" | "agent" | "usage"
  slug: string
  title: string
  summary: string
  icon?: string
  body: string
  related: string[]
}

const cli = 'rd="$HOME/Library/Application Support/RamDisk/bin/ramdisk"'
const prompt = (text: string) => `<div class="prompt"><p id="example">${text}</p><button type="button" class="copy" data-copy="example" hidden>Copy prompt</button></div>`
const example = prompt("Use ramdisk_create_workspace with name smoke-test and expectedBytes 67108864. Tell me the path. Write one line to a file there and read it back. Remove only the folder you just made with ramdisk_remove_workspace. Leave the project alone.")
const screenshot = (name: string, caption: string) => `<figure><img src="@root@assets/${name}.webp" loading="lazy" alt="${caption}"><figcaption>${caption}</figcaption></figure>`

export const articles: Article[] = [
  {
    group: "start", slug: "get-started", title: "Your first temporary folder in RAM",
    summary: "Install RamDisk and check where one small test file goes.",
    related: ["disk-size", "capture-logs"],
    body: `
    <p>When an agent runs a test suite, you usually want the failing test name and a few lines of context. The rest of the output can disappear once you’ve fixed it. That’s a good first job for RamDisk.</p>
    <h2>Install the menu bar app</h2>
    <ol>
      <li><a href="https://github.com/Aayush9029/RamDisk/releases/latest">Download the disk image</a> on an Apple silicon Mac running macOS 26 or later. Drag RamDisk to Applications and open it from there.</li>
      <li>If macOS asks to allow the helper, open System Settings, then General and Login Items &amp; Extensions. Allow RamDisk to run in the background.</li>
      <li>Click the disk in the menu bar. Start with the suggested size and choose <strong>Create Disk</strong>. The amount of memory in use grows as files are added.</li>
    </ol>
    ${screenshot("create", "A Mac with 48 GB of memory starts with a 6 GB suggestion.")}
    <h2>Connect one agent</h2>
    <p>Open the menu marked with three dots, then Settings and Agents. Turn on your agent. For <a href="@root@blog/t3-code/">T3 Code</a>, use Copy Setup and paste that request into a local thread. Open a new session after connecting.</p>
    <p>RamDisk uses the Model Context Protocol, or MCP, to give the agent a few tools. It can check space, request a folder, list workspaces and remove a folder when it finishes.</p>
    <p>An agent can forget a folder. RamDisk removes a folder after a day without changes, or after 6 hours when its session ended. When you delete a T3 Code thread, its folders go after 10 minutes. Choose the period in <strong>Settings → Agents</strong>. Run <code>ramdisk workspaces</code> to list the folders and <code>ramdisk log</code> to read the history.</p>
    ${screenshot("agents", "The Agents pane shows which connections are ready.")}
    <h2>Check the path yourself</h2>
    ${example}
    <p>A path starting with <code>/Volumes/RamDisk/</code> is in RAM if you kept the default disk name. A path under <code>Library/Application Support/RamDisk/Overflow</code> is on the SSD. Both answers mean the agent got a folder. Check the available workspace budget and memory pressure if you expected RAM.</p>
    <h2>Keep the important files on disk</h2>
    <p>Use Copy Prompt in Settings for future jobs. Leave source code, repository clones, chat history, credentials, databases, large builds and finished work where they are. Never point your whole Mac’s <code>TMPDIR</code> at a volume that can disappear. A forced restart can lose anything since the last successful save.</p>
    <p>To disconnect, turn off the same agent in Settings or remove the shared server in T3 Code. Eject through RamDisk once your jobs have stopped.</p>`
  },
  {
    group: "start", slug: "ssd-writes", title: "Why my Mac’s 557 GB a day got my attention",
    summary: "What the SSD counter measured, how I checked it and what a RAM disk can change.",
    related: ["antigravity", "capture-logs"],
    body: `
    <p>I checked my Mac after reading <a href="https://x.com/hqmank/status/2132049588609524118">a report about Antigravity task logs</a>. The internal drive had received about 6.74 trillion bytes of writes in just over twelve days. That works out to roughly <strong>557 GB a day</strong>.</p>
    <p>It’s a whole-Mac average since boot. It includes builds, downloads, swap, backups, apps and the operating system. That one counter can’t tell me how much came from agents, how much flash actually wore out, or how much RamDisk will save.</p>
    <h2>How a small file can cause a lot of writes</h2>
    <p>Imagine a test runner printing a little more output every second. If a tool replaces the entire log each time, a 10 MB log can generate another 10 MB of writes just to add one line. The file barely changes size.</p>
    <p>That distinction matters in the <a href="https://discuss.ai.google.dev/t/antigravity-is-about-to-kill-my-ssd/208954">Antigravity incident</a>. The report describes one very large line of search output. Limiting the search to a few lines didn’t help. A byte limit would have.</p>
    <h2>A smaller test I could repeat</h2>
    <p>I overwrote the same 1 MiB file twelve times with fresh data, syncing it after each write. I ran this three times in each location, alternating between the internal SSD and the RAM disk. I read the internal drive’s macOS block-storage write counter before and after each run.</p>
    <ul>
      <li><strong>File on SSD</strong> — 12 MiB in each of the three runs.</li>
      <li><strong>File in RAM</strong> — 0, 96 and 32 KiB of writes to the internal drive. The median was 32 KiB.</li>
    </ul>
    <p>The RAM volume still received the writes. The app doing the writing could still report all twelve. The internal drive counter includes other activity on the Mac during these short windows. The test ended before later backups, and a Mac under pressure can write memory to swap. It measures one repeatable operation, so I wouldn’t multiply this result by a workday.</p>
    <h2>Check your own workload</h2>
    <ol>
      <li>Open Activity Monitor and choose <a href="https://support.apple.com/guide/activity-monitor/actmntr1005/mac">Disk</a>. Note the process’s Bytes Written and the time. Run a typical task and take the difference. Record the task and how long it took.</li>
      <li>Repeat with the same inputs and limit the command output by bytes. Look at the change in total disk traffic too. Per-process numbers can include writes to a RAM volume.</li>
      <li>Use the <a href="https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac">Memory pane</a> to check pressure and swap. Include a full save cycle if you’re testing Keep Contents.</li>
    </ol>
    <p>I’d start by fixing a runaway command. Then I’d give the remaining temporary writes a place in RAM. The goal is to avoid writing the same disposable bytes over and over.</p>`
  },
  {
    group: "agent", slug: "codex", title: "Using RamDisk with Codex", icon: "codex.webp",
    summary: "Send noisy test output to scratch storage and leave sessions and worktrees in place.",
    related: ["capture-logs", "t3-code"],
    body: `
    <p>For a big test suite, ask Codex to keep the complete log in a temporary folder and bring only the useful lines into your session. It can edit your source files in the original repository while the test output lives elsewhere.</p>
    <h2>Connect Codex once</h2>
    <ol>
      <li>Open RamDisk, create a disk and choose Settings, then Agents. Turn on <strong>Codex</strong>.</li>
      <li>RamDisk adds a local server called <code>ramdisk</code> in <code>~/.codex/config.toml</code>. If you use a custom Codex home, check which configuration your session reads.</li>
      <li>Start a new session. With the Codex CLI installed, you can check registration in Terminal.</li>
    </ol>
    <pre><code>codex mcp get ramdisk</code></pre>
    <p>The command should point to RamDisk’s helper with the argument <code>mcp</code>. If you already have a different server under that name, resolve the name conflict first. See the <a href="https://developers.openai.com/codex/mcp/">Codex MCP guide</a> for custom setups.</p>
    <h2>Try a real test run</h2>
    ${prompt("Run the project’s usual tests from the existing checkout. Pipe verbose output through RamDisk capture with pipefail enabled. Keep the exit status, show at most 4 KB around the first failure, and remove your temporary log folder when done. Leave build products and the repository on the SSD.")}
    <p>If your session limits writes to the project, use the approved temporary locations for that session. A new folder returned by an MCP tool does not expand a sandbox’s permissions.</p>
    <h2>Leave Codex’s own data alone</h2>
    <p>Codex keeps configuration, sessions and other persistent state in its home directory. Don’t move or symlink the entire directory. An <a href="https://github.com/openai/codex/issues/28224">earlier report about feedback database writes</a> led to upstream fixes. Check your installed version before diagnosing that specific problem.</p>
    <p>RamDisk handles scratch space the agent requests. It doesn’t intercept every write by the Codex process. To undo the connection, turn Codex off in Agents and start a fresh session.</p>`
  },
  {
    group: "agent", slug: "claude-code", title: "Using RamDisk with Claude Code", icon: "claude.webp",
    summary: "Connect your local profiles and give each parallel task its own folder.",
    related: ["disk-size", "save-and-eject"],
    body: `
    <p>Two Claude Code sessions can run in the same checkout and both want a file called <code>output.log</code>. Give each session a private workspace. Neither needs to know what the other named its files.</p>
    <h2>Connect your profiles</h2>
    <ol>
      <li>Run Claude Code once so its configuration exists. In RamDisk, open Settings and choose Agents.</li>
      <li>Turn on <strong>Claude Code</strong>. RamDisk adds a local MCP server to the user configuration at <code>~/.claude.json</code> and any existing <code>~/.claude-profiles/&lt;name&gt;/.claude.json</code> profiles. It shows the number connected when it finds several.</li>
      <li>Open a new Claude session and run <code>/mcp</code>, or check from Terminal with <code>claude mcp get ramdisk</code>.</li>
    </ol>
    <p>Using a custom configuration directory? Check the active profile before changing anything. Anthropic’s <a href="https://code.claude.com/docs/en/mcp">MCP guide</a> explains how user and project scope differ. A company policy can also restrict which tools are available.</p>
    <h2>Give the agent a narrow job</h2>
    ${prompt("Use a separate RamDisk workspace for each task’s disposable files. Estimate peak bytes before requesting it. Keep code edits, git worktrees, project dependencies and anything I’ll want to open later on the SSD. Clean up only the path you requested.")}
    <p>Use the exact returned path, including the random suffix. The second session may get an SSD folder while the first uses RAM. Both jobs can continue.</p>
    <h2>Why leave the rest of Claude Code on disk?</h2>
    <p>Claude’s session files, project settings and resumable work have a different lifetime from test output. Even a temporary directory can hold a link to something durable. Leaving <a href="https://code.claude.com/docs/en/env-vars">the process-wide temporary directory setting</a> alone avoids moving those files as a side effect.</p>
    <p>To disconnect the detected profiles, switch off Claude Code in Agents. Existing conversations stay in place.</p>`
  },
  {
    group: "agent", slug: "antigravity", title: "Keeping Antigravity task logs small", icon: "antigravity.webp",
    summary: "Limit command output and see when RamDisk can catch a new task log automatically.",
    related: ["ssd-writes", "capture-logs"],
    body: `
    <p>A long-running command can be expensive even if it produces only a trickle of new text. In <a href="https://discuss.ai.google.dev/t/antigravity-is-about-to-kill-my-ssd/208954">one incident reported on Google’s forum</a>, affected Antigravity builds repeatedly wrote out a growing task log when its contents changed. Check your version and install upstream updates.</p>
    <h2>First, control the output</h2>
    <p>Exclude generated directories from searches. Limit the number of bytes returned to the agent. A single line of minified JSON can be hundreds of megabytes, so <code>head -n 20</code> alone can still be expensive. For a file you’ve already saved, try <code>head -c 4096 "$log"</code>.</p>
    <h2>Connect the standalone app or CLI</h2>
    <ol>
      <li>Create a disk in RamDisk. Open Settings, choose Agents and turn on <strong>Antigravity</strong>. This registers the local tools and opts in to handling new task logs.</li>
      <li>Open a new Antigravity session. Check the server with <code>agy mcp list</code> if you use the CLI. The <a href="https://antigravity.google/docs/cli/mcp/">global configuration</a> is in <code>~/.gemini/config/mcp_config.json</code>.</li>
      <li>Ask for an ordinary temporary workspace to check the connection. The separate task-log feature watches for eligible directories automatically.</li>
    </ol>
    ${example}
    <h2>What happens automatically?</h2>
    <p>With the disk mounted, the helper looks for fresh session folders in known Antigravity locations. If it finds a new session before the <code>.system_generated/tasks</code> folder exists, it can mount a small separate APFS volume at that location. This volume shares the main disk’s space. It leaves the surrounding session records and existing task folders on the SSD.</p>
    <p>When the task directory already exists, memory is tight, or the agent uses a different layout, it stays on disk. The helper watches up to eight active log volumes. The number of tools you connect is independent of that limit.</p>
    <pre><code>${cli}
"$rd" status --json</code></pre>
    <p>Look for <code>taskLogSources</code> and <code>taskLogVolumes</code>. The first tells you which connections allow this behavior. The second counts current log volumes. Zero is normal between jobs or for sessions the helper didn’t catch.</p>
    <h2>When a session finishes</h2>
    <p>Idle logs return to disk after about half an hour. Disconnecting, memory pressure or a safe eject also starts a transfer. RamDisk checks the saved data before retiring a volume. If a writer is busy, let it finish and try again. A crash can still lose the latest changes.</p>
    <p>Running Antigravity inside <a href="@root@blog/t3-code/">T3 Code</a>? That connection has its own opt-in. Turning one off leaves the other alone.</p>`
  },
  {
    group: "agent", slug: "t3-code", title: "One RamDisk connection for T3 Code", icon: "t3.webp",
    summary: "Share the local tools across providers while keeping projects and thread history on disk.",
    related: ["antigravity", "disk-size"],
    body: `
    <p>A local T3 Code thread may start in a folder called <code>scratch</code>. That folder can contain real projects and finished work. Leave it where it is. RamDisk supplies separate folders for the disposable files created during a task.</p>
    <h2>Connect the local environment</h2>
    <ol>
      <li>Open RamDisk, create a disk and go to Settings, then Agents.</li>
      <li>Next to T3 Code, choose <strong>Copy Setup</strong>. If it already says Connected, you can skip to the test below.</li>
      <li>Paste the setup request into a local T3 Code thread. It asks T3 to register the RamDisk helper as a shared MCP server. Check the server in T3’s <a href="https://t3.codes/docs/tools">MCP settings</a>, then start a new thread.</li>
    </ol>
    <p>The server runs the full local path to <code>Library/Application Support/RamDisk/bin/ramdisk</code> in your home directory, with <code>mcp</code> as its only argument. The setup request supplies the absolute path, including spaces.</p>
    <h2>What the two settings do</h2>
    <p><code>RAMDISK_CLIENT=t3code</code> groups requests from the shared server under T3 Code in the menu bar. Any connected local provider that supports the tools can request scratch space. This connection doesn’t install RamDisk on a remote machine.</p>
    <p><code>RAMDISK_T3_TASK_LOGS=1</code> lets RamDisk handle newly detected Antigravity task log directories inside T3. To keep those logs on your SSD, remove just this variable in the shared server’s settings. You can still request ordinary folders.</p>
    <h2>Check a new thread</h2>
    ${example}
    <p>Try the same request in a second local provider. The folders should have different names. The agent should use exactly the path it received, even when the second request lands on disk.</p>
    <h2>Keep long commands out of the conversation</h2>
    <p>The build output can be much larger than the error you care about. Ask the agent to use <a href="@root@blog/capture-logs/">RamDisk capture</a> and return a small excerpt. Leave T3’s own database, attachments, thread history and project roots on the SSD.</p>
    <p>To disconnect all local providers, disable or remove the shared RamDisk server in T3 Code. Standalone agent connections have their own switches in RamDisk.</p>`
  },
  {
    group: "agent", slug: "opencode", title: "Using RamDisk with OpenCode", icon: "opencode.webp",
    summary: "Set up a local MCP server and test it without changing your project configuration.",
    related: ["get-started", "capture-logs"],
    body: `
    <p>OpenCode can use a local MCP server to request a temporary folder for a large search result, an intermediate report or a command log. Keep your repository and persistent tool configuration on the SSD.</p>
    <h2>Use the switch in Settings</h2>
    <ol>
      <li>Run OpenCode once and confirm your user configuration directory exists.</li>
      <li>Choose Settings in RamDisk and open Agents. Turn on <strong>OpenCode</strong>.</li>
      <li>Start a new OpenCode session. Check the connection with <code>opencode mcp list</code> or ask the agent to call <code>ramdisk_status</code>.</li>
    </ol>
    <p>RamDisk looks for <code>~/.config/opencode/opencode.json</code>. When only <code>opencode.jsonc</code> exists, it checks that file. A file containing comments needs a manual edit to preserve them.</p>
    <h2>For a configuration with comments</h2>
    <p>Use Copy Path in RamDisk’s General settings. In the <code>mcp</code> object of your existing configuration, add the following entry with that full path. Keep the path and <code>mcp</code> as two separate array elements. Preserve your other servers and add a separating comma if needed.</p>
    <pre><code>"ramdisk": {
  "type": "local",
  "command": [
    "/Users/yourname/Library/Application Support/RamDisk/bin/ramdisk",
    "mcp"
  ],
  "enabled": true
}</code></pre>
    <p>See <a href="https://opencode.ai/docs/mcp-servers/">OpenCode’s MCP server documentation</a> if you use a custom config path or restrict tools by agent. For a commented config, check the connection in OpenCode itself because RamDisk’s switch reads plain JSON.</p>
    <h2>Verify that cleanup works</h2>
    ${example}
    <p>Ask the agent to list workspaces after the test. Its test path should be gone. Leave the other sessions’ folders alone. To disconnect a manually configured server, remove only the entry you added.</p>`
  },
  {
    group: "usage", slug: "disk-size", title: "Is 4, 6 or 12 GB enough for several agents?",
    summary: "Estimate peak files per job and recognize the point where a larger disk stops helping.",
    related: ["capture-logs", "save-and-eject"],
    body: `
    <p>Four chat sessions that mainly read files can use almost no scratch space. A single compiler log can be larger than all four sessions combined. The useful number is the largest collection of temporary files that has to exist at the same time.</p>
    <h2>Start with one eighth of memory</h2>
    <p>RamDisk suggests one eighth of your Mac’s memory, rounded down to a whole GB, with a minimum suggestion of 1 GB and a maximum suggestion of 8 GB. A 16 GB Mac starts at 2 GB. A 32 GB Mac starts at 4 GB. A 48 GB Mac starts at 6 GB. You can choose a different size.</p>
    ${screenshot("disk", "The slider sets capacity. The disk uses more memory as files are added.")}
    <h2>Budget for simultaneous jobs</h2>
    <p>When an agent asks for a workspace, it can give a peak estimate in bytes. Without one, RamDisk reserves 256 MiB. The estimate helps plan space. Actual usage varies, and individual files can grow beyond the estimate.</p>
    <p>For a quick example, assume a fresh disk, no existing files and plenty of free memory. RamDisk holds back 20% of the volume for headroom, with a minimum of 128 MiB.</p>
    <ul>
      <li>A <strong>4 GB</strong> disk has roughly 3.2 GB available before filesystem overhead. Eight requests of 256 MiB each fit into about 2 GB.</li>
      <li>A <strong>6 GB</strong> disk starts with about 4.8 GB. Eight jobs requesting 512 MiB each need 4 GB.</li>
      <li>A <strong>12 GB</strong> disk starts with about 9.6 GB. Twelve jobs requesting 1 GiB each still exceed that budget.</li>
    </ul>
    <p>The app uses binary units for capacity. Each GB on its slider is 1,024 MiB. Try the <a href="@root@#size">sizing calculator</a> with your own estimates.</p>
    <h2>Check what the helper can offer now</h2>
    <pre><code>${cli}
"$rd" status</code></pre>
    <p>The workspace budget considers current disk free space, memory pressure, remaining memory and outstanding reservations. It subtracts active estimates conservatively, even if some files have already been written. When macOS reports warning or critical pressure, new jobs go to disk.</p>
    <p>Start small and check the menu while your busiest jobs overlap. If the disk is full but <a href="https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac">memory pressure</a> stays green, try a little more space. If the disk is nearly empty and the budget is zero, increasing the disk size won’t resolve memory pressure. Leave room for the apps doing the work.</p>
    <p>Keep large build trees, Xcode DerivedData, package stores and repository clones on permanent storage. Moving them can make macOS swap more and leave less room for the compiler.</p>`
  },
  {
    group: "usage", slug: "capture-logs", title: "Catch a growing log before it fills the disk",
    summary: "Stream output, keep the exit code and read only the few bytes you need.",
    related: ["antigravity", "disk-size"],
    body: `
    <p>A regular file stays on the volume where it was opened. If an agent underestimates how big it will get, the write can fail. For command output, there’s another option. RamDisk can own the stream, then move the bytes it has already collected to the SSD and keep reading.</p>
    <h2>Try it with a harmless command</h2>
    <p>Open RamDisk once to install the helper. Paste this into zsh or bash on your Mac. It prints the returned path, reads a short excerpt and removes its own test workspace.</p>
    <pre><code>${cli}
set -o pipefail
log=$(printf 'example output\\n' | "$rd" capture demo --bytes 1048576)
if [ -n "$log" ]; then
  printf '%s\\n' "$log"
  head -c 4096 "$log"
  "$rd" remove "$(dirname "$log")"
fi</code></pre>
    <p>The <code>--bytes</code> value is the maximum the stream should use in RAM. If a new request doesn’t fit, it starts on the SSD. If it grows past the limit in RAM, capture copies the prefix and continues on the SSD. The command runs once.</p>
    <h2>Keep a failed test visible</h2>
    <p>In a Swift package, this example stores the log, prints the last 4 KiB and returns the pipeline’s exit status. Change <code>swift test</code> to your own command as needed. The subshell keeps the shell options local.</p>
    <pre><code>(
  ${cli}
  set -o pipefail
  result=0
  log=$(swift test 2&gt;&amp;1 | "$rd" capture tests --bytes 268435456) || result=$?
  if [ -n "$log" ]; then
    tail -c 4096 "$log"
    "$rd" remove "$(dirname "$log")" || exit 1
  fi
  exit "$result"
)</code></pre>
    <p>Keep the log until you’ve extracted anything you need. If it’s a deliverable, save it to a permanent location first. The capture command prints a path on standard output and diagnostics on standard error. Keep the two separate when you read its answer.</p>
    <h2>Choose a limit in bytes</h2>
    <p>Twenty lines can be megabytes of minified JSON. Cap the excerpt with <code>head -c</code> or <code>tail -c</code>. To reduce the work at the source, narrow the search and skip generated files. Capture still needs enough space on the SSD to handle an overflow. Stop a runaway process instead of letting it log forever.</p>`
  },
  {
    group: "usage", slug: "save-and-eject", title: "What gets saved when you eject?",
    summary: "Check the last copy, handle a busy volume and know what can be lost after a crash.",
    related: ["get-started", "ssd-writes"],
    body: `
    <p>RAM loses its contents when the Mac shuts down. A temporary workspace should only hold files you can recreate. RamDisk can also keep a verified copy on the SSD so you can pick up where you left off after a normal eject.</p>
    <h2>Leave Keep Contents on</h2>
    <p>New disks have Keep Contents enabled by default. While mounted, the helper checks for changes about every ten minutes. It stages an updated copy, reuses unchanged files where possible and checks the result before replacing the last verified copy.</p>
    <p>Backups cost SSD writes. When a log changes repeatedly between saves, only its state at the next successful save needs to be copied. Remove disposable outputs when a job finishes to avoid keeping them in later copies.</p>
    <h2>Before a planned restart</h2>
    <ol>
      <li>Pause jobs writing to the disk. Move finished reports and any other files you need to a permanent folder.</li>
      <li>Open the menu bar panel and click the three dots. Choose <strong>Save Now</strong> to request an extra copy, then choose <strong>Eject</strong>.</li>
      <li>Wait for the app to show the disk creation panel. On the next mount, with Keep Contents enabled, it restores the saved files and checks them.</li>
    </ol>
    <p>During a safe eject the helper saves managed task logs back to their original folders. It then does a final check of the main disk while it’s read-only. If it can’t save or a file is in use, the app can refuse the eject. Close the writer, make sure the SSD has space and try again.</p>
    <h2>Where do the files live?</h2>
    <p>In Finder, use Go to Folder and enter <code>~/Library/Application Support/RamDisk</code>. The latest verified main copy is in <code>Snapshot</code>. Fallback workspaces are under <code>Overflow</code>. Managed Antigravity logs have separate recovery files under <code>TaskLogs</code> while in use. Leave these folders in place while the helper is running.</p>
    <h2>What can still be lost?</h2>
    <p>A crash, power failure or forced removal can lose changes since the last successful copy. With Keep Contents off, the main disk’s contents disappear on eject. The copy is a recovery aid for temporary storage. Keep the only copy of your work, private credentials and databases on permanent storage with your usual backups.</p>`
  }
]
