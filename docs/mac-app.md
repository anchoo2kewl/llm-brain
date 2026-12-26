# Mac app

Brain Hub for macOS is a native app (SwiftUI and AppKit, no web view). It shows the hub's terminals in
[Ghostty](https://ghostty.org)'s terminal engine (libghostty), with panes like tmux. The source is in `app-mac/`. Linux uses the Tauri app in `app/` ([desktop-app.md](desktop-app.md)).

## Install

Get `BrainHub-mac-<version>.zip` from the GitHub release (tag `client-v<version>`). It is a universal app (Apple Silicon
and Intel), macOS 14 or later. Unzip it and move `Brain Hub.app` to `/Applications`.

The app has an ad-hoc signature only. If macOS blocks the first start, open System Settings, Privacy and Security, and
press Open Anyway, or run `xattr -dr com.apple.quarantine "/Applications/Brain Hub.app"`.

The app uses the same bundle identifier and the same hub list file as the Tauri app, so it replaces it on a Mac and keeps
your hubs: `~/Library/Application Support/app.llmbrain.hub/hubs.json`.

A hub can have several addresses: its URL, plus more DNS names or IPs of the same hub under **Other addresses** in
Settings (all within the loopback and tailnet allow-list). Every 30 seconds, and whenever a request fails, the app asks
each address at once and uses the fastest one that answers as the same hub (the same node name). Terminals get every
address too: `brain-attach` dials the fastest on each connect, so a terminal moves off an address that went down.

## Build

You need Swift 6 (the Command Line Tools are enough) or Xcode, Go, and libghostty.

libghostty (`GhosttyKit.xcframework`) is built from the Ghostty commit in `app-mac/ghostty.commit`, the one place that
pins it. Building it needs Xcode (Metal shaders), so the `mac-app` workflow builds it on a GitHub runner with Zig and
keeps it as the artifact `GhosttyKit-<commit>`. `./fetch-ghostty.sh` puts it in `app-mac/Vendor/` (git-ignored): with
Xcode and Zig it builds it, otherwise it downloads that artifact with the GitHub CLI. To move to another Ghostty
commit, change `ghostty.commit` and push; the workflow builds the new one.

```sh
cd app-mac
./fetch-ghostty.sh      # once, and after ghostty.commit changes
swift test              # the non-UI logic
./build-app.sh          # dist/Brain Hub.app and dist/BrainHub-mac-<version>.zip
./build-app.sh --arch arm64 --arch x86_64   # universal (needs Xcode)
```

The version comes from `app/src-tauri/tauri.conf.json`, so one `client-v*` tag releases both apps. The
`client-release` workflow builds the universal zip and attaches it to the release.

If `swift build` fails to link `Package.swift` with "Undefined symbols ... PackageDescription.Package", the Command Line
Tools have stale `*.private.swiftinterface` files from an older install in `usr/lib/swift/pm/ManifestAPI` and
`usr/lib/swift/pm/PluginAPI`. Reinstall the Command Line Tools, or remove those four files (they say Swift 5.10 in
their first lines).

## The window

- **Sidebar**: each machine of the cluster and its open terminals, two short lines each: the state dot, the name and
  the age; then the account, the tool mark, the model and the context used (the session label: name · account · CLI ·
  model, also in the tooltip, the window subtitle and Copy Reference). The selected row also shows the blue context bar and
  a grid: state and for how long, where it runs, the account, totals, your last input, the agent's last output and
  when it started. The session with the latest activity or input is at the top; status and selection never move
  a row. One row is selected: the accent bar and the bold name. The dot pulses red, slowly, when a session needs an
  answer. Child sessions show under their parent: click the chevron on the left, or press → and ←. Ending a parent asks
  once and ends its child sessions too. **Make Standalone** in a child's context menu, or a drag of the child onto
  the list, makes it independent. Ended sessions go to the
  collapsed "Ended" group at the bottom. The summary is in the row's tooltip and in the window subtitle; **Show
  Details** in the context menu opens the grid on another row too. See [design.md](design.md).
- **Quota mark**: when a session's account is out of quota, its row and its pane show "Out of quota until 18:00" (the
  hub's reset time). Use **Move to Account** in the row's menu, or wait for the reset.
- **Restart CLI…** in a live row's menu restarts a frozen CLI in the same terminal; it continues its conversation.
  **Continue…** in an ended row's menu opens the Continue page of the terminal's hub in the window, where you pick
  the agent.
- **Hub menu**: **Accounts** opens Settings → Accounts in the window, on the hub that holds the machine you pick (a
  peer hub for a peer's machine): account names, each CLI's login, Sign in, Add account. Sign in opens the
  "SIGN IN: <name> (<CLI>)" terminal in front. **Clients…** opens the selected hub's Clients page.
- **Panes**: a window starts with one pane. Split it up to 9 panes. Click a terminal in the sidebar to show it in the
  focused pane. Closing a pane only removes the view: the terminal keeps running on its machine. **End Terminal**
  stops it.
- **New Terminal** (⌘T): pick the machine, the CLI (Claude Code, Codex, Antigravity or a shell), a folder and a title.
- **Search** (⌘K): conversations on every machine of the cluster. Return continues the selected one in a new terminal;
  **Move** moves the conversation, with its context, to another machine.
- The terminal reconnects by itself after a network drop or sleep, and says why when the hub or the machine is offline.
- Copy and paste: the hub's tmux has the mouse on, so a drag selects in tmux and copies to the Mac clipboard, and the
  wheel scrolls tmux's history. Shift-drag selects locally; then ⌘C. ⌘V pastes. Option is Meta.
- Theme and colors come from your Ghostty config (`~/.config/ghostty/config`), if you have one. The app's own
  rules win over it: the bundled JetBrainsMono Nerd Font, its menus and tmux keys own the shortcuts (Ghostty key bindings are off), Option is Meta, and
  a remote program cannot read the clipboard.

- **Updates**: the app checks for a new release when it starts, every hour, and after a wake from sleep. It
  downloads the release, verifies its SHA-256 digest and its code signature, and installs it over itself.
- **Restart to Update**: after the app installed a newer version of itself (by its own check or the MCP
  `desktop_update` tool), a green button shows in the toolbar until you restart. One click restarts into it.
  Sessions run on the hub, so nothing is lost. With **Automatically Install Updates** off, an **Update Available**
  button shows instead; click it to install.
- **Pasted images**: a preview shows at the top right of the pane until you press Return. Its red × hides the preview
  only; the path stays in the CLI's input.
- **Settings → Hubs** shows each hub's version and its update state, and "App 0.1.x · Hub 0.1.y" at the bottom.

- **Screenshots for docs**: `BRAINHUB_SNAPSHOT=/path/shot.png` makes the app write its front window to that PNG
  5 seconds after launch (`BRAINHUB_SNAPSHOT_DELAY` changes the delay). It needs no Screen Recording permission.

## From any terminal

`brain-attach` is the small program each pane runs. It also works on its own, in any terminal (Ghostty, iTerm,
Terminal):

```sh
"/Applications/Brain Hub.app/Contents/MacOS/brain-attach" --hub https://hub.<tailnet>.ts.net 42
```

42 is the terminal's number (the hub shows it). It reconnects after a network drop, follows the window size, and exits
when the terminal ends, saying why. Build it from `attach/` with `go build`.

## Notifications

When a terminal rings the bell (its agent finished and waits for you) and you are not looking at it, the app shows a
notification, puts the count of waiting terminals on the Dock icon and in the menu-bar item. Click the notification
to show that terminal. The app asks for permission on the first start; you can change it in System Settings,
Notifications, Brain Hub.

## Keys

| Keys | Does |
| --- | --- |
| ⌘T | New terminal |
| ⌘K | Search conversations |
| ⌘J | Next session that needs you (the longest wait first) |
| ⌘1 … ⌘9 | Show terminal 1 … 9 (sidebar order) in the focused pane |
| ⌘D, ⇧⌘D | Split right, split down |
| ⌘], ⌘[ | Next pane, previous pane |
| ⇧⌘↩ | Zoom the pane |
| ⌘W, ⌥⌘W | Close the pane (asks first when its agent is still working); the window goes with its last pane. In other windows and sheets, ⌘W closes them |
| ⇧⌘W | End the terminal (stops it on its machine) |
| ⇧⌘R | Reconnect |
| ⌘0 | Show the terminal window, from any state |
| ⌘N | New window (Window, Merge All Windows makes tabs) |
| ⌘/, ⌘? | Help, Keyboard Shortcuts: every shortcut and the tmux bindings in effect |
| ⌘, | Settings |
| ⌃` | Bring Brain Hub forward from any app (change it in Settings, Keys) |

After the last window closes the app keeps running: click the Dock icon, use ⌘0, the menu-bar item's
**Show Terminals**, or the global key to get a window back.

### tmux keys

The app reads your tmux config (`~/.tmux.conf`, else `~/.config/tmux/tmux.conf`) and uses its prefix and bindings, on
top of tmux's defaults (prefix C-b, `%` and `"` split, arrows and `o` move, `x` closes, `z` zooms, `c` new terminal,
`n`/`p` next and previous terminal (in start order, so a row that moves up does not change the cycle), `0`–`9` terminal by number, `[` copy mode, C-arrows and M-arrows resize). It
understands `set -g prefix`, `set -g base-index`, `unbind` (also `-a`, `-n`) and `bind` (also `-n` and `-r`) for
`split-window`, `select-pane`, `resize-pane` (also `-Z`), `kill-pane`, `new-window`, `next-window`,
`previous-window`, `select-window`, `copy-mode` and `send-prefix`. Other lines are ignored. Press the prefix twice to
send it to the terminal. Settings, Keys shows every binding and the line it came from, and can set another prefix.

## Code

| File | What |
| --- | --- |
| `Sources/BrainHubCore/` | The non-UI logic, with tests: hub URL allow-list, API types, websocket frames, hub list, panes, tmux config |
| `Sources/BrainHub/TerminalEngine.swift` | libghostty: the Ghostty app, and one surface (an NSView) per pane with keys, IME, mouse and clipboard. The only file that imports GhosttyKit |
| `Sources/BrainHub/TerminalSession.swift` | One terminal: runs `brain-attach` in the surface, and when it exits asks the hub whether the terminal ended or it should start again |
| `../attach/` | `brain-attach`, bundled in `Contents/MacOS`: the websocket, resize, keep-alive pings and reconnect |
| `Sources/BrainHub/Panes.swift` | Panes of a window and the tmux key handling |

The hub API it uses: `GET /api/terminals`, `/api/live-sessions`, `/api/inbox`, `/api/cluster/nodes`, `/api/search`,
`/terminals/{id}/status`; `POST /terminals/new`, `/terminals/{id}/rename`, `/api/terminals/{id}/close`,
`/api/sessions/{id}/continue`, `/api/sessions/{id}/move`; and, through `brain-attach`, the websocket `/terminals/{id}/ws` (binary frames are
terminal bytes, a text frame `{"t":"resize","cols":N,"rows":N}` resizes, close code 4000 carries the reason). Like the
Tauri app, it talks only to loopback and tailnet hosts.

### Chat history

Select the clock in the bottom right of a terminal with a transcript. The Mac requests the latest 16 messages from that Hub.
Scroll to the top for older messages or to the bottom for newer messages. On macOS 14, use the page buttons.
The window keeps at most 32 messages. Select Latest to refresh the tail. Select Done to return to the terminal.
Older servers can show the latest messages but need an update for backward paging.
