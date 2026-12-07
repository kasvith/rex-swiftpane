# swiftpane

SwiftUI `#Preview`s in a Rex pane, for you and for coding agents. They redraw on every save and
are drawn in the pane with the kitty graphics protocol.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/kasvith/rex-swiftpane/main/install.sh | sh
```

This needs macOS 14 or later. The installer adds:

- **The `swiftpane` command**, in `~/.local/bin`. It's one universal binary, for Apple silicon
  and Intel.
- **The agent skill**, in `~/.agents/skills/swiftpane`, where Codex, Gemini CLI and OpenCode
  find it. If Claude Code or GitHub Copilot is installed, it also goes in `~/.claude/skills` or
  `~/.copilot/skills`. For any other agent that supports [Agent Skills](https://agentskills.io),
  copy `skills/swiftpane` into that agent's skills folder.
- **The Rex action** *SwiftUI Preview*, on `ctrl+cmd+p`, if you use Rex.

You can change what it installs with these variables:

- `SWIFTPANE_VERSION=0.1.0` installs that release instead of the latest.
- `SWIFTPANE_BIN_DIR=dir` puts the command somewhere else.

To uninstall, delete `~/.local/bin/swiftpane`, the `swiftpane` skill folders, and
`~/.config/rex/swiftpane.lua` with its `dofile` line in `init.lua`.

Live previews also need the Swift toolchain (`xcode-select --install`).

## Use

```sh
swiftpane path/to/View.swift [--preview N] [--dark] [--where]
```

The nearest project decides how the preview runs:

| File is in… | Preview | Keys |
|---|---|---|
| a Swift package, or no project | **Live and interactive macOS.** The preview runs in an offscreen window. Your clicks, drags, scrolling and typing reach it as real AppKit events. Rebuilds on save, no Xcode project needed. | `⌃N`/`⌃P` preview, `⌃D` dark, `⌃C` quit |
| an Xcode project | Static snapshots from Xcode's agent tools (`xcrun mcpbridge` → `RenderPreview`). iOS works too. | `n`/`p` preview, `d` dark, `r` render, `q` quit |

How a live preview is built:

1. swiftpane finds the file's `#Preview` blocks and generates one view for each.
   `@Previewable` works.
2. It runs `swift build --target` for the file's target.
3. It links the result into the preview app with `@testable import` and the target's objects.
   A loose file is compiled straight into the app instead.

In Rex the preview floats on the pane at the size a Mac app's first window would open at.
A split view fills the pane. swiftpane also reports building, live and failed to Rex through the
Program Status Protocol (OSC 7501).

Rex fades panes that don't have focus, including this one. To keep the preview at full color,
set Settings › Interface › Inactive Panes › Content opacity to 100%.

An agent drives a live preview through the files in the `--where` folder:

- `control`, a FIFO for commands: `click`, `drag`, `scroll`, `type`, `key`, `preview N`,
  `dark on|off`
- `frame.png`, the current frame
- `ui.txt`, the accessibility tree
- `state.json`, the current preview and its size

This also works with no pane: run `swiftpane File.swift </dev/null >/dev/null 2>&1 &`, and the
preview gets an 800 × 592 window.

Xcode mode needs Xcode 27 with external agents allowed (Settings › Intelligence), or headless
mode (`sudo xcrun mcp-server enable`). Each new build of swiftpane needs approving in Xcode again.

Known limits of live mode:

- Previews can't use `private` or `fileprivate` symbols of their file.
- macOS only.
- Hover effects don't fire.
- Captures the screen at 20 fps while things change and 2 fps when still, which is about 3% CPU
  when idle.

## Develop

```sh
make            # bin/swiftpane, then its self-test
make dist       # dist/swiftpane-macos.tar.gz: the universal binary, the skill, the Rex action
make install    # make dist, then install.sh from that archive
```

`make` builds the version and `host/PreviewHost.swift` into the binary. A binary in a checkout
uses `host/PreviewHost.swift` from the checkout instead, so edits to it apply on the next save.

To use your checkout in Rex, add `dofile("…/rex/swiftpane.lua")` to `~/.config/rex/init.lua`.
In this repo, agents find the skill through `.claude/skills` and `.agents/skills`, which link to
`skills/swiftpane`.

To publish a release, push a tag such as `v0.1.0`. `.github/workflows/release.yml` builds the
archive and attaches it to a GitHub release, where `install.sh` downloads it.

## License

MIT. See [LICENSE](LICENSE).
