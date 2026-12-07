# swiftpane

SwiftUI `#Preview`s in a Rex pane, for you and for coding agents. They redraw on every save and
are drawn in the pane with the kitty graphics protocol.

```sh
swiftc -O swiftpane.swift -o bin/swiftpane      # build
bin/swiftpane --self-test                       # check the parsers
bin/swiftpane path/to/View.swift [--preview N] [--dark] [--where]
```

The nearest project decides how the preview runs:

| File is in… | Preview | Keys |
|---|---|---|
| an Xcode project | Static snapshots from Xcode's agent tools (`xcrun mcpbridge` → `RenderPreview`). iOS works too. | `n`/`p` preview · `d` dark · `r` render · `q` quit |
| a Swift package, or no project | **Live and interactive macOS.** `host/PreviewHost.swift` runs the preview in an offscreen window, and your clicks, drags, scrolling and typing reach it as real AppKit events. Rebuilds on save, no Xcode project needed. | `^N`/`^P` preview · `^D` dark · `^C` quit |

How a live preview is built: swiftpane finds the file's `#Preview` blocks and generates one view
for each (`@Previewable` works). Then it runs `swift build --target` for the file's target and
links the result with `@testable import` and the target's objects. A loose file is compiled
straight into the host instead. An agent drives the preview through `control` (a FIFO) and
reads `frame.png` and `ui.txt` (the accessibility tree) in the `--where` directory.

- **Rex**: `dofile("…/rex/swiftpane.lua")` in `~/.config/rex/init.lua` adds the *SwiftUI Preview*
  action on `ctrl+cmd+p`.
- **Agents**: `.claude/skills/swiftpane/SKILL.md`. Symlink it into `~/.claude/skills/` to use
  it in other projects.
- **Xcode mode**: needs Xcode 27 with external agents allowed (Settings › Intelligence) or
  headless mode (`sudo xcrun mcp-server enable`). Each rebuild of swiftpane needs approving
  in Xcode again.

The preview floats on the pane with the terminal's background around it, at the size a Mac app's
first window would open at (a split view fills the pane), and
swiftpane reports building, live and failed to Rex through the Program Status Protocol (OSC 7501).
Rex fades panes without focus, including this one: set Settings › Interface › Inactive Panes ›
Content opacity to 100% to keep the preview at full color.

Known limits of live mode:

- Previews can't use `private` or `fileprivate` symbols of their file.
- macOS only.
- Hover effects don't fire.
- Captures the screen at 20 fps while things change and 2 fps when still, which is about 3% CPU
  when idle.
