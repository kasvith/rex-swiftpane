---
name: swiftpane
description: Show a live SwiftUI #Preview in a Rex pane beside the conversation, and check or drive it, while designing or changing SwiftUI views. Use when editing SwiftUI views inside a Rex terminal, or when asked to preview, design, click through, or check how a view looks. Covers Xcode projects (iOS and macOS snapshots) and Swift packages or loose files (live, interactive macOS).
---

`swiftpane File.swift` shows that file's `#Preview` in a Rex pane and keeps it up to date as the
file changes. Which kind of preview you get depends on what's nearest to the file:

- **An Xcode project.** Xcode renders static snapshots through `xcrun mcpbridge` → `RenderPreview`.
  iOS works. Keys: `n`/`p` next/previous preview, `d` dark, `r` re-render.
- **A Swift package, or no project at all.** A live macOS app that the user can click, type into
  and scroll. It rebuilds on every save, usually in 3–10 s. Keys: `^N`/`^P` next/previous
  preview, `^D` dark. Plain keys go to the preview itself.

## Open it once, then just edit

Look for an existing pane first (`rex block ls`, label `preview`). To switch files,
`rex block close` that pane and open a new one:

```sh
rex split -b "$REX_BLOCK" --split=right --ratio 40 --focus=false --label preview -- \
  /Users/kasun/work/rex-swiftpane/bin/swiftpane path/to/View.swift   # [--preview N] [--dark]
```

`rex block call -b <pane> program_status` says what swiftpane is doing: `working` while it builds,
`idle` once the preview is live, `error` with the reason when the build fails. The capture
(`rex capture -b <pane> --trim`) shows the compiler errors, each under its `File.swift:line:col`.

## Live previews: see and drive them

`swiftpane --where File.swift` prints the work directory. It holds:

- `frame.png`: the current frame, at 2× pixels.
- `ui.txt`: the accessibility tree, one element per line, such as
  `Button "+" x=348 y=172 w=32 h=24`. Coordinates are points from the preview's top-left.
- `state.json`: the current preview index, all preview names, dark mode, and the preview's own size.
- `control`: a FIFO. Write one command per line, for example
  `echo "click 364 184" > "$dir/control"`:
  - `click X Y`
  - `drag X1 Y1 X2 Y2`
  - `scroll X Y DY`, where a negative DY scrolls down
  - `type TEXT`
  - `key return|tab|escape|delete|up|down|left|right`
  - `preview N`
  - `dark on|off`

To press a control, click the center of its frame from `ui.txt`. To check the result, re-read
`ui.txt` (a `StaticText` or `CheckBox` value changes). Reading `frame.png` costs more, so read it
only when the question is how the view looks. Wait about 0.5 s after a command before reading.

## Limits

- Live previews build the `#Preview` body in a separate module through `@testable import`.
  A preview that uses `private` or `fileprivate` symbols of its file won't build, so make those
  `internal`.
- Live previews are macOS only. Code that only builds for iOS needs an Xcode project, which gets
  the snapshot mode.
- In Xcode snapshot mode, a literal edit re-renders in about 1 s, a structural edit takes about
  25 s, and the first render takes 1–2 min. To look at a render yourself, call the `xcode` MCP
  server's `RenderPreview`:
  - take `workspaceIdentifier` from `XcodeListWorkspaces`, and pass the identifier, not the path
  - take `sourceFilePath` from `XcodeGlob`
  - read the PNG at `snapshot.path`
