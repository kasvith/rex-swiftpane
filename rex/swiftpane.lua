-- swiftpane for Rex: open a live SwiftUI #Preview beside the focused pane.
-- Load it from ~/.config/rex/init.lua with:  dofile("/path/to/rex-swiftpane/rex/swiftpane.lua")

local here = debug and debug.getinfo and debug.getinfo(1, "S").source:match("^@(.*)/rex/[^/]+$")
local swiftpane = (here or "/Users/kasun/work/rex-swiftpane") .. "/bin/swiftpane"

local function rexcli(...)
  return rex.exec{ "rex", ... }
end

rex.action{
  name = "swift_preview",
  title = "SwiftUI Preview",
  run = function(ctx)
    -- The pane's working directory, from the program running in it.
    local proc = rex.json.decode(rexcli("block", "call", "-b", ctx.block_id, "process").stdout)
    local cwd = (proc.foreground and proc.foreground.cwd) or proc.home

    local found = rex.exec{ "grep", "-rlE", "--include=*.swift", "--exclude-dir=.build",
                            "--exclude-dir=DerivedData", "^[[:space:]]*#Preview|struct .*: *PreviewProvider", cwd }.stdout
    local files = {}
    for path in found:gmatch("[^\n]+") do files[#files + 1] = path:sub(#cwd + 2) end
    table.sort(files)
    if #files == 0 then return "No #Preview in any .swift file under " .. cwd end

    local file = #files == 1 and files[1] or rex.ui.pick{ title = "SwiftUI preview", items = files }
    if not file then return end
    rexcli("split", "-b", ctx.block_id, "--split=right", "--ratio", "35", "--label", "preview",
           "-c", cwd, "--", swiftpane, file)
  end,
}

rex.bind("ctrl+cmd+p", "swift_preview")
