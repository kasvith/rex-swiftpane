---
name: swiftpane
description: Preview SwiftUI views while designing or changing them, see how they look, and click through them. Runs a file's #Preview live on macOS (Swift packages and single files, no Xcode project needed) or renders it through Xcode (Xcode projects, iOS included), next to the conversation in a Rex terminal pane or in the background. Use when editing SwiftUI views, or when asked to preview, design, check, screenshot or click through a SwiftUI view.
license: MIT
compatibility: macOS 14 or later with Xcode or the Swift toolchain, and the swiftpane command (github.com/kasvith/rex-swiftpane). Shows the preview in a Rex pane when run in Rex; works without Rex in the background.
metadata:
  homepage: https://github.com/kasvith/rex-swiftpane
---

# swiftpane

`swiftpane File.swift` builds the file's `#Preview` and keeps it up to date as the file
changes. What it does depends on what's nearest to the file:

- **A Swift package, or no project at all**: a live macOS preview you can click, type into and
  scroll. It rebuilds on every save, usually in 3–10 s.
- **An Xcode project**: Xcode renders snapshots of it (iOS too). It needs Xcode 27 with
  external agents allowed. The first render takes 1–2 minutes.

If `swiftpane` isn't installed, tell the user to install it:
`curl -fsSL https://raw.githubusercontent.com/kasvith/rex-swiftpane/main/install.sh | sh`

## Show it to the user (Rex)

When `REX_BLOCK` is set, you're in Rex. Open the preview in a pane beside the conversation,
once, then just edit the file. First look for an existing pane (`rex block ls`, label `preview`).
To switch files, close that pane with `rex block close` and open a new one:

```sh
rex split -b "$REX_BLOCK" --split=right --ratio 40 --focus=false --label preview -- \
  swiftpane path/to/View.swift   # [--preview N] [--dark]
```

The user can click and type in the pane. `⌃N`/`⌃P` switch previews and `⌃D` switches
light and dark (`n`, `p`, `d` for Xcode snapshots).

`rex block call -b <pane> program_status` says what swiftpane is doing. It's `working` while it
builds, `idle` once the preview is live, and `error`, with the reason, when the build fails.
`rex capture -b <pane> --trim` shows the compiler errors, each under its `File.swift:line:col`.

## Without Rex

Run a live preview in the background. It draws nothing, but you can still see and drive it
through its files (below). Stop it when you're done.

```sh
swiftpane path/to/View.swift </dev/null >/dev/null 2>&1 &
```

## See and drive a live preview

`swiftpane --where File.swift` prints the preview's work folder. It holds:

- `frame.png`: the current frame, at 2× pixels.
- `ui.txt`: the accessibility tree, one element per line, such as
  `Button "+" x=348 y=172 w=32 h=24`. Coordinates are points from the frame's top-left.
- `state.json`: the current preview's index, the names of all previews, dark mode, and the
  preview's size.
- `host.log`: what the preview printed. Read it when the preview stops.
- `control`: a FIFO that takes one command per line, for example
  `echo "click 364 184" > "$dir/control"`:
  - `click X Y`
  - `drag X1 Y1 X2 Y2`
  - `scroll X Y DY`, where a negative DY scrolls down
  - `type TEXT`
  - `key return|tab|escape|delete|up|down|left|right`
  - `preview N`
  - `dark on|off`

To press a control, click the center of its frame in `ui.txt`. To check what happened, read
`ui.txt` again: a `StaticText` or `CheckBox` value changes. `frame.png` costs more to read, so
read it only when the question is how the view looks. Wait about 0.5 s after a command, and after
a save wait until `frame.png` changes.

## Limits

- A live preview builds the `#Preview` body in a separate module with `@testable import`. A
  preview that uses `private` or `fileprivate` symbols from its file won't build; make those
  `internal`.
- Live previews are macOS only. Code that builds only for iOS needs an Xcode project.
- In an Xcode project there's no work folder. To look at a render yourself, use Xcode's MCP
  tools (`xcrun mcpbridge`), and call `RenderPreview` with these arguments:
  - `workspaceIdentifier`: the identifier from `XcodeListWorkspaces`, not the path.
  - `sourceFilePath`: the file's project path, found with `XcodeGlob`.

  The result's `snapshot.path` is the PNG.
