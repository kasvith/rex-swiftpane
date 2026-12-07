// swiftpane: a live SwiftUI #Preview in a terminal pane (Rex, or any terminal with kitty graphics).
//
//   swiftpane Path/To/View.swift [--preview N] [--dark] [--where]
//
// In an Xcode project it renders through Xcode's MCP server (`xcrun mcpbridge` → RenderPreview):
// static snapshots, iOS included. Keys: n/p next/prev #Preview · d light/dark · r re-render · q quit.
//
// In a Swift package, or a loose file, it builds a small macOS app around the preview
// (host/PreviewHost.swift) that runs live in the pane: click, drag, scroll and type into it.
// Keys: ^N/^P next/prev #Preview · ^D light/dark · ^C quit. `--where` prints its work directory,
// where agents find frame.png, ui.txt and the control FIFO.
//
// Build with `make`: it adds the version and host/PreviewHost.swift (swiftpaneVersion,
// embeddedHostSource), so the installed binary is one file.
import Foundation

struct Failure: Error, CustomStringConvertible { let description: String }

// MARK: - MCP client (JSON-RPC over the bridge's stdio)

final class XcodeMCP {
    private let proc = Process(), toBridge = Pipe(), fromBridge = Pipe()
    private var buffer = Data(), lastID = 0

    init() throws {
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        proc.arguments = ["mcpbridge"]
        proc.standardInput = toBridge
        proc.standardOutput = fromBridge
        proc.standardError = FileHandle.nullDevice  // it would draw over the preview
        try proc.run()
        _ = try request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                       "clientInfo": ["name": "swiftpane", "version": swiftpaneVersion]])
        try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    /// Calls an Xcode tool and returns its structuredContent; a tool error throws its text.
    func tool(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
        let r = try request("tools/call", ["name": name, "arguments": args])
        let text = (r["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        if r["isError"] as? Bool == true { throw Failure(description: text) }
        return r["structuredContent"] as? [String: Any] ?? [:]
    }

    private func request(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        lastID += 1
        try send(["jsonrpc": "2.0", "id": lastID, "method": method, "params": params])
        while true {
            let msg = try JSONSerialization.jsonObject(with: readLine()) as? [String: Any] ?? [:]
            guard msg["id"] as? Int == lastID else { continue }  // skip notifications
            if let e = msg["error"] as? [String: Any] { throw Failure(description: "\(method): \(e["message"] ?? e)") }
            return msg["result"] as? [String: Any] ?? [:]
        }
    }

    private func send(_ msg: [String: Any]) throws {
        try toBridge.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: msg) + [10])
    }

    private func readLine() throws -> Data {
        while true {
            if let nl = buffer.firstIndex(of: 10) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer = buffer.subdata(in: (nl + 1)..<buffer.endIndex)
                return line
            }
            let chunk = fromBridge.fileHandleForReading.availableData  // read(upToCount:) waits for the full count
            guard !chunk.isEmpty else {
                throw Failure(description: "xcrun mcpbridge exited. Is Xcode installed, and are external agents allowed in Settings › Intelligence?")
            }
            buffer.append(chunk)
        }
    }
}

// MARK: - Project lookup

/// The nearest .xcworkspace (preferred) or .xcodeproj in the file's folder or above it.
func findProject(for file: URL) -> URL? {
    var dir = file.deletingLastPathComponent()
    while dir.path != "/" {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        if let hit = names.first(where: { $0.hasSuffix(".xcworkspace") }) ?? names.first(where: { $0.hasSuffix(".xcodeproj") }) {
            return dir.appendingPathComponent(hit)
        }
        dir = dir.deletingLastPathComponent()
    }
    return nil
}

/// Xcode tools take paths in the project's own structure ("App/Views/Foo.swift"), not filesystem paths.
/// Pick the project file that shares the longest run of trailing path components with ours.
func projectPath(of file: URL, among matches: [String]) -> String? {
    let ours = Array(file.pathComponents.reversed())
    func shared(_ m: String) -> Int { zip(ours, m.split(separator: "/").reversed()).prefix { $0 == $1 }.count }
    return matches.max { shared($0) < shared($1) }
}

/// ponytail: counts `#Preview` / `PreviewProvider` lines, so one inside a comment counts too.
func previewCount(in file: URL) -> Int {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let n = text.split(separator: "\n").filter {
        let t = $0.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("#Preview") || t.contains(": PreviewProvider")
    }.count
    return max(n, 1)
}

// MARK: - Terminal

var savedTermios = termios()

func enterScreen() {
    tcgetattr(STDIN_FILENO, &savedTermios)
    var raw = savedTermios
    raw.c_lflag &= ~tcflag_t(ICANON | ECHO)  // keys arrive one at a time, unechoed; ctrl-c still works
    withUnsafeMutableBytes(of: &raw.c_cc) { $0[Int(VMIN)] = 0; $0[Int(VTIME)] = 0 }  // reads never block
    tcsetattr(STDIN_FILENO, TCSANOW, &raw)
    put("\u{1b}[?1049h\u{1b}[?25l")  // alternate screen, hide cursor
    atexit {
        put("\u{1b}_Ga=d,q=2\u{1b}\\\u{1b}[?25h\u{1b}[?1049l")
        tcsetattr(STDIN_FILENO, TCSANOW, &savedTermios)
    }
    for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig) { _ in exit(0) } }
}

func put(_ s: String) { FileHandle.standardOutput.write(Data(s.utf8)) }

func key() -> Character? {
    var byte: UInt8 = 0
    return read(STDIN_FILENO, &byte, 1) == 1 ? Character(UnicodeScalar(byte)) : nil
}

func termSize() -> winsize { var w = winsize(); _ = ioctl(STDOUT_FILENO, TIOCGWINSZ, &w); return w }

/// The top row: `left` from column 3 in the pane's own colors, `right` dimmed and flush right (dropped
/// when there's no room). Autowrap is off while drawing, so a long row is cut at the edge.
/// host/PreviewHost.swift draws the same row.
func headerRow(_ left: String, _ right: String, cols: Int) -> String {
    func width(_ s: String) -> Int { s.replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression).count }
    let gap = cols - 4 - width(left) - width(right)
    let line = gap > 0 ? left + String(repeating: " ", count: gap) + "\u{1b}[0;2m" + right : left
    return "\u{1b}[?7l\u{1b}[1;1H\u{1b}[0m\u{1b}[2K\u{1b}[1;3H" + line + "\u{1b}[0m\u{1b}[?7h"
}

func bold(_ s: String) -> String { "\u{1b}[1m" + s + "\u{1b}[22m" }
let working = "\u{1b}[33m●\u{1b}[39m ", failed = "\u{1b}[31m✕\u{1b}[39m "

/// Tells Rex what swiftpane is doing, with the Program Status Protocol (OSC 7501): Rex shows a
/// spinner while it builds and marks the session when a build fails.
func reportStatus(_ state: String, _ message: String) {
    let line = String(message.split(separator: "\n").first ?? "").filter { !$0.isASCII || $0.asciiValue! >= 32 }.prefix(400)
    put("\u{1b}]7501;state=\(state):app=swiftpane:msg=\(Data(line.utf8).base64EncodedString())\u{1b}\\")
}

/// Clears the pane and draws the PNG under the header row, scaled to fit and centered.
func draw(png: Data, left: String, right: String) {
    let ws = termSize()
    let cols = Int(ws.ws_col), rows = Int(ws.ws_row) - 1
    // Pixel size of one cell; guess 8x16 if the terminal doesn't report pixels.
    let cw = ws.ws_xpixel > 0 ? Double(ws.ws_xpixel) / Double(cols) : 8
    let ch = ws.ws_ypixel > 0 ? Double(ws.ws_ypixel) / Double(ws.ws_row) : 16
    let w = png.count > 24 ? Double(png[16..<20].reduce(0) { $0 << 8 | Int($1) }) : 1  // PNG IHDR width
    let h = png.count > 24 ? Double(png[20..<24].reduce(0) { $0 << 8 | Int($1) }) : 1  // and height
    let scale = min(Double(cols) * cw / w, Double(rows) * ch / h)
    let c = max(1, Int(w * scale / cw)), r = max(1, Int(h * scale / ch))

    var out = "\u{1b}_Ga=d,q=2\u{1b}\\\u{1b}[2J" + headerRow(left, right, cols: cols) + "\u{1b}[2;\((cols - c) / 2 + 1)H"
    // Kitty graphics protocol: send the PNG base64-encoded in 4096-byte chunks (q=2: no replies).
    let b64 = Array(png.base64EncodedString().utf8)
    for start in stride(from: 0, to: b64.count, by: 4096) {
        let chunk = String(decoding: b64[start..<min(start + 4096, b64.count)], as: UTF8.self)
        let more = start + 4096 < b64.count ? 1 : 0
        out += "\u{1b}_G" + (start == 0 ? "a=T,f=100,q=2,c=\(c),r=\(r)," : "") + "m=\(more);" + chunk + "\u{1b}\\"
    }
    put(out)
}

/// Xcode's preview failures are a nested report with the whole compiler command line in it.
/// Keep the `file:line:col: error:` lines when there are any.
func readableError(_ raw: String) -> String {
    var text = raw
    if let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any], let data = obj["data"] as? String {
        text = data
    }
    text = text.replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression)  // swift build colors
    var seen = Set<String>()
    let errors = text.split(separator: "\n")
        .map { $0.replacingOccurrences(of: #"^[|\s]+"#, with: "", options: .regularExpression) }
        .filter { $0.contains(": error: ") && seen.insert($0).inserted }
    return errors.isEmpty ? text : errors.joined(separator: "\n")
}

/// Shows a failure: a red title, then the message wrapped to fit under it. A compiler error reads
/// as its place in bold (file name, line, column) with the message on the line below.
func drawError(_ message: String, title: String, hint: String) {
    let ws = termSize()
    let cols = max(1, Int(ws.ws_col)), width = max(10, cols - 4), room = max(1, Int(ws.ws_row) - 2)
    var rows: [String] = []
    func wrap(_ text: Substring, indent: String = "") {
        var rest = text
        repeat { rows.append(indent + rest.prefix(width - indent.count)); rest = rest.dropFirst(width - indent.count) } while !rest.isEmpty
    }
    for line in message.split(separator: "\n", omittingEmptySubsequences: false) {
        if let m = line.firstMatch(of: #/^(.+?):(\d+):(\d+): error: (.*)$/#) {
            rows.append(bold("\(URL(fileURLWithPath: String(m.1)).lastPathComponent):\(m.2):\(m.3)"))
            wrap(m.4, indent: "  ")
            rows.append("")
        } else {
            wrap(line)
        }
    }
    put("\u{1b}_Ga=d,q=2\u{1b}\\\u{1b}[2J" + headerRow(failed + bold(title), hint, cols: cols)
        + rows.prefix(room).enumerated().map { "\u{1b}[\($0 + 3);3H" + $1 }.joined())
}

// MARK: - Live mode: macOS SwiftUI from a SwiftPM package or a loose file, no Xcode project

struct PreviewBlock: Equatable {
    var name: String?          // the Swift string literal, quotes included
    var previewables: [String] // `@Previewable` declarations, without the attribute
    var body: String
}

/// Index just past the string literal that starts at i: handles """, escapes and \( ) interpolation.
func skipString(_ c: [Character], _ i: Int) -> Int {
    let multi = i + 2 < c.count && c[i + 1] == "\"" && c[i + 2] == "\""
    var j = i + (multi ? 3 : 1)
    while j < c.count {
        if c[j] == "\\" {
            if j + 1 < c.count, c[j + 1] == "(", let close = matching(c, j + 1) { j = close + 1 } else { j += 2 }
        } else if c[j] == "\"" && (!multi || (j + 2 < c.count && c[j + 1] == "\"" && c[j + 2] == "\"")) {
            return j + (multi ? 3 : 1)
        } else if c[j] == "\n" && !multi {
            return j
        } else {
            j += 1
        }
    }
    return j
}

/// Index of the bracket that closes the one at i, skipping strings and comments.
func matching(_ c: [Character], _ i: Int) -> Int? {
    var depth = 0, j = i
    while j < c.count {
        switch c[j] {
        case "\"": j = skipString(c, j); continue
        case "/" where j + 1 < c.count && c[j + 1] == "/":
            while j < c.count && c[j] != "\n" { j += 1 }
            continue
        case "/" where j + 1 < c.count && c[j + 1] == "*":
            j += 2
            while j + 1 < c.count && !(c[j] == "*" && c[j + 1] == "/") { j += 1 }
            j += 2
            continue
        case "(", "[", "{": depth += 1
        case ")", "]", "}":
            depth -= 1
            if depth == 0 { return j }
        default: break
        }
        j += 1
    }
    return nil
}

/// The file's `#Preview` blocks, in order.
/// ponytail: a bracket scanner, not a Swift parser. `#Preview` must start its line, and each
/// `@Previewable` declaration must sit on a line of its own. Swap in swift-syntax if that bites.
func previewBlocks(in source: String) -> [PreviewBlock] {
    let c = Array(source)
    func skipSpace(_ k: Int) -> Int { var k = k; while k < c.count, c[k].isWhitespace { k += 1 }; return k }
    var blocks: [PreviewBlock] = [], i = 0
    while i < c.count {
        let start = i
        while i < c.count, c[i] == " " || c[i] == "\t" { i += 1 }
        if String(c[i..<min(i + 8, c.count)]) == "#Preview" {
            var k = skipSpace(i + 8), name: String?
            if k < c.count, c[k] == "(", let close = matching(c, k) {
                let a = skipSpace(k + 1)
                if c[a] == "\"" { name = String(c[a..<skipString(c, a)]) }
                k = skipSpace(close + 1)
            }
            if k < c.count, c[k] == "{", let end = matching(c, k) {
                var block = PreviewBlock(name: name, previewables: [], body: "")
                var rest: [Substring] = []
                for line in String(c[(k + 1)..<end]).split(separator: "\n", omittingEmptySubsequences: false) {
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("@Previewable") {
                        block.previewables.append(t.dropFirst("@Previewable".count).trimmingCharacters(in: .whitespaces))
                    } else {
                        rest.append(line)
                    }
                }
                block.body = rest.joined(separator: "\n")
                blocks.append(block)
                i = end + 1
            }
        }
        if i == start || i < c.count && c[i] != "\n" { while i < c.count, c[i] != "\n" { i += 1 } }
        i += 1
    }
    return blocks
}

/// Swift source for the preview host: one view per #Preview, built the way the macro builds it.
func previewsSource(_ blocks: [PreviewBlock], imports: [String], module: String?, fallbackName: String) -> String {
    var lines = ["// Generated by swiftpane on every save. Don't edit.", "import SwiftUI"] + imports
    if let module { lines.append("@testable import \(module)") }
    for (i, b) in blocks.enumerated() {
        lines += ["", "struct SwiftpanePreview\(i): View {"] + b.previewables.map { "    " + $0 }
        lines += ["    var body: some View {", "        AnyView(swiftpaneBuild {", b.body, "        })", "    }", "}"]
    }
    lines += ["", "let swiftpanePreviews: [SwiftpanePreview] = ["]
    for i in blocks.indices {
        lines.append("    SwiftpanePreview(name: \(blocks[i].name ?? "\"\(fallbackName)\""), make: { AnyView(SwiftpanePreview\(i)()) }),")
    }
    return (lines + ["]", ""]).joined(separator: "\n")
}

/// Runs a command and returns its output; a nonzero exit throws it.
@discardableResult
func run(_ argv: [String], in dir: URL? = nil, errors: Bool = true) throws -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = argv
    p.currentDirectoryURL = dir
    p.standardInput = FileHandle.nullDevice  // never let a build read the pane's keys
    p.standardOutput = out
    p.standardError = errors ? out : FileHandle.nullDevice
    try p.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure(description: text) }
    return text
}

func findPackage(for file: URL) -> URL? {
    var dir = file.deletingLastPathComponent()
    while dir.path != "/" {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) { return dir }
        dir = dir.deletingLastPathComponent()
    }
    return nil
}

struct LiveTarget {
    var root: URL            // package root, or the file's folder
    var target: String?      // SwiftPM target name (nil for a loose file)
    var module: String?      // its module name, for @testable import
    var work: URL            // generated sources, the host binary, frame.png, ui.txt, control
}

func liveTarget(for file: URL, package: URL?) throws -> LiveTarget {
    guard let package else {
        let id = file.path.utf8.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1) }  // stable across runs
        let work = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("swiftpane/\(file.deletingPathExtension().lastPathComponent)-\(String(id, radix: 36))")
        return LiveTarget(root: file.deletingLastPathComponent(), work: work)
    }
    let json = try run(["swift", "package", "describe", "--type", "json"], in: package, errors: false)
    let targets = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["targets"] as? [[String: Any]] ?? []
    let owner = targets
        .filter { file.path.hasPrefix(package.appendingPathComponent($0["path"] as? String ?? "").path + "/") }
        .max { ($0["path"] as? String ?? "").count < ($1["path"] as? String ?? "").count }
    guard let owner, let name = owner["name"] as? String else {
        throw Failure(description: "\(file.lastPathComponent) isn't in any target of \(package.lastPathComponent)/Package.swift.")
    }
    return LiveTarget(root: package, target: name, module: owner["c99name"] as? String ?? name,
                      work: package.appendingPathComponent(".build/swiftpane"))
}

/// Builds the live preview app for the file and returns its path.
/// For a package: `swift build` the file's target, then compile the previews against its module
/// (`@testable import`) and link its objects. Every other object under .build goes in an archive,
/// so the linker takes only the members it needs. The host's entry point is _swiftpane_main,
/// so the app's own @main (_main) can come along without clashing.
func buildLive(_ t: LiveTarget, file: URL, hostSource: URL) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: t.work, withIntermediateDirectories: true)
    let source = try String(contentsOf: file, encoding: .utf8)
    let imports = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0.hasPrefix("import ") && $0 != "import SwiftUI" }
    let previews = t.work.appendingPathComponent("Previews.swift")
    try previewsSource(previewBlocks(in: source), imports: imports, module: t.module,
                       fallbackName: file.deletingPathExtension().lastPathComponent)
        .write(to: previews, atomically: true, encoding: .utf8)

    let next = t.work.appendingPathComponent("host.new"), host = t.work.appendingPathComponent("host")
    var swiftc = ["swiftc", "-parse-as-library", "-Onone", "-module-name", "SwiftpaneHost", "-o", next.path,
                  "-Xlinker", "-e", "-Xlinker", "_swiftpane_main", previews.path, hostSource.path]
    if let target = t.target {
        try run(["swift", "build", "--target", target], in: t.root)
        // Works with both SwiftPM build systems: find the target by the object built from this file.
        var objects: [URL] = [], moduleDirs = Set<String>()
        let build = t.root.appendingPathComponent(".build")
        guard let walker = fm.enumerator(at: build, includingPropertiesForKeys: nil) else { throw Failure(description: "no .build") }
        for case let url as URL in walker where !url.path.contains("/swiftpane/") {
            if url.pathExtension == "o" { objects.append(url) }
            if url.pathExtension == "swiftmodule" {
                // Either Dir/M.swiftmodule (a file) or Dir/M.swiftmodule/<triple>.swiftmodule: -I Dir.
                let parent = url.deletingLastPathComponent()
                moduleDirs.insert(parent.pathExtension == "swiftmodule" ? parent.deletingLastPathComponent().path : parent.path)
            }
        }
        let base = file.deletingPathExtension().lastPathComponent
        func modified(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        guard let own = objects.filter({ ["\(base).o", "\(base).swift.o"].contains($0.lastPathComponent) }).max(by: { modified($0) < modified($1) }) else {
            throw Failure(description: "swift build made no object for \(file.lastPathComponent).")
        }
        func dir(_ u: URL) -> String { u.deletingLastPathComponent().path }
        // Other builds of the same target (another variant directory) would bring duplicate symbols.
        let variants = Set(objects.filter { ["\(base).o", "\(base).swift.o"].contains($0.lastPathComponent) }.map(dir))
        let others = objects.filter { !variants.contains(dir($0)) }
        swiftc += moduleDirs.sorted().flatMap { ["-I", $0] } + objects.filter { dir($0) == dir(own) }.map(\.path)
        if !others.isEmpty {
            let archive = t.work.appendingPathComponent("deps.a")
            try? fm.removeItem(at: archive)
            try run(["libtool", "-static", "-no_warning_for_no_symbols", "-o", archive.path] + others.map(\.path))
            swiftc.append(archive.path)
        }
    } else {
        swiftc.append(file.path)  // a loose file compiles into the host's own module
    }
    try run(swiftc, in: t.work)
    _ = rename(next.path, host.path)  // the running preview keeps the old file until it's swapped
    return host
}

/// What the live preview watches: every .swift file in the package (or just the loose file).
func sourceStamp(_ t: LiveTarget, file: URL) -> String {
    guard t.target != nil else { return "\(modifiedDate(file) ?? .distantPast)" }
    var count = 0, latest = Date.distantPast
    guard let walker = FileManager.default.enumerator(at: t.root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else { return "" }
    for case let url as URL in walker where url.pathExtension == "swift" {
        count += 1
        latest = max(latest, modifiedDate(url) ?? .distantPast)
    }
    return "\(count) \(latest)"
}

func modifiedDate(_ u: URL) -> Date? { try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date }

var liveChild: pid_t = 0

/// Starts the preview in our own process group, which is the pane's foreground group. (Foundation's
/// Process starts a new group, and the terminal then stops the child when it touches the tty.)
func spawn(_ path: String, env: [String: String], log: String) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 2, log, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    let argv = [strdup(path)] + [nil]
    let envp = env.map { strdup("\($0)=\($1)") } + [nil]
    defer { (argv + envp).forEach { free($0) } }
    var pid: pid_t = 0
    let err = posix_spawn(&pid, path, &actions, nil, argv, envp)
    guard err == 0 else { throw Failure(description: "can't start the preview: \(String(cString: strerror(err)))") }
    return pid
}

func stopChild() {
    guard liveChild > 0 else { return }
    kill(liveChild, SIGTERM)
    var status: Int32 = 0
    waitpid(liveChild, &status, 0)
    liveChild = 0
}

func runLive(file: URL, package: URL?, index startIndex: Int, dark startDark: Bool) -> Never {
    enterScreen()
    atexit { if liveChild > 0 { kill(liveChild, SIGTERM) } }
    atexit { reportStatus("idle", "Closed") }
    func building(_ what: String) {
        reportStatus("working", "Building \(file.lastPathComponent)")
        put(headerRow(bold(file.lastPathComponent), working + what, cols: Int(termSize().ws_col)))
    }
    building("Building")

    let target: LiveTarget
    do { target = try liveTarget(for: file, package: package) } catch {
        reportStatus("error", "\(error)")
        drawError("\(error)", title: "Can't preview \(file.lastPathComponent)", hint: "⌃C quit")
        while true { sleep(60) }
    }
    // A checkout builds with its own host/PreviewHost.swift, so edits to it apply on the next save.
    // An installed binary writes out the copy it carries.
    var hostSource = Bundle.main.executableURL!.resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("host/PreviewHost.swift")
    if !FileManager.default.fileExists(atPath: hostSource.path) {
        hostSource = target.work.appendingPathComponent("PreviewHost.swift")
        try? FileManager.default.createDirectory(at: target.work, withIntermediateDirectories: true)
        try? embeddedHostSource.write(to: hostSource, atomically: true, encoding: .utf8)
    }
    var index = startIndex, dark = startDark

    func restart() {
        let started = Date()
        do {
            let host = try buildLive(target, file: file, hostSource: hostSource)
            stopChild()
            // The preview saves its position and appearance; carry them into the new build.
            if let data = try? Data(contentsOf: target.work.appendingPathComponent("state.json")),
               let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                index = state["preview"] as? Int ?? index
                dark = state["dark"] as? Bool ?? dark
            }
            var env = ProcessInfo.processInfo.environment
            env["SWIFTPANE_DIR"] = target.work.path
            env["SWIFTPANE_INDEX"] = "\(index)"
            env["SWIFTPANE_DARK"] = dark ? "1" : "0"
            env["SWIFTPANE_BUILD_SECONDS"] = String(format: "%.1f", Date().timeIntervalSince(started))
            liveChild = try spawn(host.path, env: env, log: target.work.appendingPathComponent("host.log").path)
            reportStatus("idle", "Live, built in \(env["SWIFTPANE_BUILD_SECONDS"]!)s")
        } catch {
            stopChild()
            let message = readableError("\(error)")
            reportStatus("error", "Build failed: " + message)
            drawError(message, title: "Build failed", hint: "Fix it and save to rebuild     ⌃C quit")
        }
    }

    var stamp = sourceStamp(target, file: file), exitStatus: Int32 = 0
    restart()
    // ponytail: polls mtimes every 0.3s; FSEvents would be the upgrade for very large packages.
    while true {
        usleep(300_000)
        let now = sourceStamp(target, file: file)
        if now != stamp {
            stamp = now
            // The preview stays usable during the build and shows that it's rebuilding.
            let control = open(target.work.appendingPathComponent("control").path, O_WRONLY | O_NONBLOCK)
            if liveChild > 0, control >= 0 { _ = write(control, "building\n", 9) } else { building("Rebuilding") }
            if control >= 0 { close(control) }
            reportStatus("working", "Building \(file.lastPathComponent)")
            restart()
        } else if liveChild > 0, waitpid(liveChild, &exitStatus, WNOHANG) == liveChild {
            liveChild = 0
            let log = (try? String(contentsOf: target.work.appendingPathComponent("host.log"), encoding: .utf8)) ?? ""
            let how = exitStatus & 0x7f == 0 ? "exited with status \(exitStatus >> 8)" : "crashed (signal \(exitStatus & 0x7f))"
            reportStatus("error", "The preview \(how)")
            drawError(String(log.suffix(2000)), title: "The preview \(how)", hint: "Save to restart     ⌃C quit")
        }
    }
}

// MARK: - Main

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...i + 1) }
    return args[i + 1]
}
var index = Int(option("--preview") ?? "0") ?? 0
var dark = args.contains("--dark")
args.removeAll { $0 == "--dark" }

if args.first == "--self-test" {
    let f = URL(fileURLWithPath: "/w/Demo/Demo/Views/Card.swift")
    precondition(projectPath(of: f, among: ["Demo/Other/Card.swift", "Demo/Demo/Views/Card.swift"]) == "Demo/Demo/Views/Card.swift")
    precondition(projectPath(of: f, among: ["App/Views/Card.swift"]) == "App/Views/Card.swift")  // project renamed vs folder
    precondition(projectPath(of: f, among: []) == nil)
    let report = #"{"data":"PreviewFailedError\n|  |  /w/V.swift:16:18: error: cannot find 'x' in scope\n|  |  16 |  Text(x)\n|  |  Failed frontend command: swift-frontend -c ..."}"#
    precondition(readableError(report) == "/w/V.swift:16:18: error: cannot find 'x' in scope")
    precondition(readableError("[2 / 6] build\n/w/V.swift:3:5: \u{1b}[1;31merror: \u{1b}[1;39mno 'x'\u{1b}[0;0m\n")
        == "/w/V.swift:3:5: error: no 'x'")
    let src = #"""
    import SwiftUI
    struct V: View { var body: some View { Text("#Preview {") } }
    #Preview("Braces { in a name") {
        @Previewable @State var n = 1
        Text("} \(n > 0 ? "{" : "}")")  // } in a comment
    }
      #Preview { V() }
    """#
    let blocks = previewBlocks(in: src)
    precondition(blocks.count == 2)
    precondition(blocks[0].name == #""Braces { in a name""#)
    precondition(blocks[0].previewables == ["@State var n = 1"])
    precondition(blocks[0].body.contains(#"Text("} \(n > 0 ? "{" : "}")")"#))
    precondition(blocks[1] == PreviewBlock(name: nil, previewables: [], body: " V() "))
    precondition(previewsSource(blocks, imports: [], module: "App", fallbackName: "V")
        .contains(#"SwiftpanePreview(name: "V", make: { AnyView(SwiftpanePreview1()) })"#))
    print("ok"); exit(0)
}

if args.first == "--version" { print("swiftpane \(swiftpaneVersion)"); exit(0) }
let whereOnly = args.contains("--where")
args.removeAll { $0 == "--where" }
guard let arg = args.first, !arg.hasPrefix("-") else {
    print("""
    usage: swiftpane File.swift [--preview N] [--dark] [--where]
           swiftpane --version

    Shows the file's SwiftUI #Preview in this terminal pane and redraws it on every save.
    In a Swift package, or a file with no project, the preview is live: click, type and scroll in it.
    In an Xcode project, Xcode renders it (iOS too). --where prints the live preview's work folder.
    """)
    exit(["--help", "-h"].contains(args.first ?? "") ? 0 : 2)
}
let file = URL(fileURLWithPath: arg).standardizedFileURL

// Whichever is nearer the file wins: an Xcode project renders through Xcode (static snapshots,
// iOS included); a Swift package, or no project at all, runs live and interactive on macOS.
let package = findPackage(for: file)
let depth = { (u: URL?) in u.map { $0.pathComponents.count } ?? -1 }
guard let project = findProject(for: file), depth(project.deletingLastPathComponent()) >= depth(package) else {
    if whereOnly {
        do { print(try liveTarget(for: file, package: package).work.path); exit(0) } catch { print(error); exit(1) }
    }
    runLive(file: file, package: package, index: index, dark: dark)
}
if whereOnly { print("swiftpane: \(file.lastPathComponent) renders through Xcode; there's no live work directory"); exit(1) }

enterScreen()
let cols = Int(termSize().ws_col)
put(headerRow(bold("Opening \(project.lastPathComponent) in Xcode"), "Approve swiftpane if Xcode asks", cols: cols))

let xcode: XcodeMCP, workspace: String, source: String
do {
    xcode = try XcodeMCP()
    let opened = try xcode.tool("XcodeOpenWorkspace", ["path": project.path])
    workspace = opened["workspaceIdentifier"] as? String ?? project.path
    let found = try xcode.tool("XcodeGlob", ["pattern": "**/" + file.lastPathComponent, "workspaceIdentifier": workspace])
    guard let p = projectPath(of: file, among: found["matches"] as? [String] ?? []) else {
        throw Failure(description: "\(file.lastPathComponent) isn't part of \(project.lastPathComponent).")
    }
    source = p
} catch {
    drawError("\(error)", title: "Can't preview \(file.lastPathComponent)", hint: "Press any key to quit")
    while key() == nil { usleep(100_000) }
    exit(1)
}

var image: Data?, header = (left: "", right: [String]())

func render() {
    let count = previewCount(in: file)
    index = (index % count + count) % count
    let cols = Int(termSize().ws_col)
    put(headerRow(bold(file.lastPathComponent), working + "Rendering preview \(index + 1) of \(count)", cols: cols))
    reportStatus("working", "Rendering \(file.lastPathComponent)")
    let started = Date()
    var call: [String: Any] = ["sourceFilePath": source, "workspaceIdentifier": workspace,
                               "previewDefinitionIndexInFile": index, "timeout": 300]
    if dark { call["previewVariantOverrides"] = ["Color Scheme": "Dark Appearance"] }
    do {
        let r = try xcode.tool("RenderPreview", call)
        let problems = (r["errors"] as? [[String: Any]] ?? []).compactMap { $0["message"] as? String }
        guard let path = (r["snapshot"] as? [String: Any])?["path"] as? String,
              let png = FileManager.default.contents(atPath: path) else {
            throw Failure(description: problems.isEmpty ? "Xcode returned no snapshot." : problems.joined(separator: "\n"))
        }
        let dest = r["renderedDestination"] as? [String: Any] ?? [:]
        let device = [dest["deviceModelName"], dest["platformName"], dest["systemVersion"]].compactMap { $0 as? String }.joined(separator: " ")
        let name = r["displayName"] as? String ?? file.lastPathComponent
        header = (bold(name) + "   \u{1b}[2m\(device)\u{1b}[22m" + (problems.first.map { "   \u{1b}[33m⚠ \($0)\u{1b}[39m" } ?? ""),
                  (count > 1 ? ["n p preview"] : []) + ["d \(dark ? "light" : "dark")", "r render", "q quit"])
        image = png
        draw(png: png, left: header.left, right: header.right.joined(separator: "     "))
        reportStatus("idle", "Rendered \(name) in " + String(format: "%.1fs", Date().timeIntervalSince(started)))
    } catch {
        image = nil
        let message = readableError("\(error)")
        reportStatus("error", "Render failed: " + message)
        drawError(message, title: "Couldn't render preview \(index + 1)", hint: "Fix it and save, or r to retry     q quit")
    }
}

func modified() -> Date? { try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date }

var seen = modified(), size = (termSize().ws_col, termSize().ws_row)
render()
// ponytail: polls the file and pane size every 0.2s, and keys go unread while a render runs.
// Move to DispatchSource + a reader thread if that ever feels laggy.
while true {
    switch key() {
    case "q": exit(0)
    case "n": index += 1; render()
    case "p": index -= 1; render()
    case "d": dark.toggle(); render()
    case "r": render()
    default: break
    }
    let now = modified(), ws = termSize()
    if now != seen { seen = now; render() }
    else if (ws.ws_col, ws.ws_row) != size, let png = image { draw(png: png, left: header.left, right: header.right.joined(separator: "     ")) }
    size = (ws.ws_col, ws.ws_row)
    usleep(200_000)
}
