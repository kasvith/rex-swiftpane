-- swiftpane for Rex: open a live SwiftUI #Preview beside the focused pane, on ctrl+cmd+p.
-- install.sh copies this to ~/.config/rex/swiftpane.lua and loads it from init.lua with dofile.

-- The swiftpane built in a checkout (rex/../bin), else the installed one, else whatever is on PATH.
local installed = os.getenv("HOME") .. "/.local/bin/swiftpane"  -- install.sh sets this line
local here = debug and debug.getinfo and debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$")
local function exists(path) local f = path and io.open(path, "r"); if f then f:close() return path end end
local swiftpane = exists(here and here .. "/../bin/swiftpane") or exists(installed) or "swiftpane"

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
